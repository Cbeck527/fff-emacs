;;; fff.el --- Backend-neutral fff helper client -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Chris
;; Keywords: files, matching, tools

;;; Commentary:

;; Process and JSONL protocol client for the fff Emacs helper.

;;; Code:

(require 'json)
(require 'project)
(require 'subr-x)

(defgroup fff nil
  "Find files and grep with a long-lived fff helper process."
  :group 'tools)

(defcustom fff-helper-program "fff-emacs-helper"
  "Program used to start the fff helper."
  :type 'string
  :group 'fff)

(defcustom fff-log-buffer-name "*fff-log*"
  "Buffer used for fff client diagnostics and helper stderr."
  :type 'string
  :group 'fff)

(defcustom fff-log-requests nil
  "When non-nil, log JSONL requests and responses to `fff-log-buffer-name'."
  :type 'boolean
  :group 'fff)

(defcustom fff-request-timeout 5
  "Seconds to wait for synchronous helper requests."
  :type 'number
  :group 'fff)

(defvar fff--process nil)
(defvar fff--next-id 0)
(defvar fff--pending (make-hash-table :test 'eql))
(defvar fff--buffer "")

(defun fff--log (format-string &rest args)
  "Append a diagnostic message built from FORMAT-STRING and ARGS."
  (with-current-buffer (get-buffer-create fff-log-buffer-name)
    (goto-char (point-max))
    (insert (format-time-string "[%Y-%m-%d %H:%M:%S] "))
    (insert (apply #'format format-string args))
    (insert "\n")))

;;;###autoload
(defun fff-show-log ()
  "Show the fff diagnostic log buffer."
  (interactive)
  (display-buffer (get-buffer-create fff-log-buffer-name)))

(defun fff--make-request (method params)
  "Build a request alist for METHOD and PARAMS."
  (setq fff--next-id (1+ fff--next-id))
  (let ((request `((id . ,fff--next-id)
                   (method . ,method))))
    (if params
        (append request `((params . ,params)))
      request)))

(defun fff--encode-request (request)
  "Encode REQUEST as one JSON Lines message."
  (concat (json-serialize request) "\n"))

(defun fff--alist-get (key alist)
  "Return KEY from ALIST, accepting symbol or string JSON keys."
  (or (alist-get key alist)
      (alist-get (symbol-name key) alist nil nil #'string=)))

(defun fff--compact-alist (alist)
  "Return ALIST without entries whose value is nil."
  (seq-filter (lambda (entry) (cdr entry)) alist))

(defun fff--project-root ()
  "Return the current project root."
  (expand-file-name (project-root (project-current t))))

;;;###autoload
(defun fff-project-root ()
  "Return the current project root."
  (fff--project-root))

(defun fff--request-root ()
  "Return the expanded project root for helper requests."
  (expand-file-name (fff-project-root)))

(defun fff--live-process-p ()
  "Return non-nil when the helper process is running."
  (and fff--process
       (process-live-p fff--process)))

(defun fff--pending-count ()
  "Return the number of pending helper requests."
  (hash-table-count fff--pending))

(defun fff--diagnostics ()
  "Return a human-readable fff diagnostic summary."
  (string-join
   (list
    (format "Helper program: %s" fff-helper-program)
    (format "Resolved helper: %s" (or (executable-find fff-helper-program) "not found"))
    (format "Process live: %s" (if (fff--live-process-p) "yes" "no"))
    (format "Process status: %s" (if fff--process (process-status fff--process) "none"))
    (format "Pending requests: %d" (fff--pending-count))
    (format "Log buffer: %s" fff-log-buffer-name)
    (format "Request logging: %s" (if fff-log-requests "enabled" "disabled")))
   "\n"))

;;;###autoload
(defun fff-diagnostics ()
  "Show fff helper state and logging hints."
  (interactive)
  (let ((diagnostics (fff--diagnostics)))
    (fff--log "%s" diagnostics)
    (with-current-buffer (get-buffer-create fff-log-buffer-name)
      (goto-char (point-max))
      (insert "\n")
      (insert diagnostics)
      (insert "\n"))
    (fff-show-log)))

;;;###autoload
(defun fff-start ()
  "Start the fff helper process if needed."
  (interactive)
  (unless (fff--live-process-p)
    (fff--log "starting helper: %s" fff-helper-program)
    (setq fff--buffer "")
    (setq fff--pending (make-hash-table :test 'eql))
    (setq fff--process
          (make-process
           :name "fff-helper"
           :buffer "*fff-helper*"
           :command (list fff-helper-program)
           :connection-type 'pipe
           :coding 'utf-8
           :stderr (get-buffer-create fff-log-buffer-name)
           :filter #'fff--process-filter
           :sentinel #'fff--process-sentinel
           :noquery t)))
  fff--process)

;;;###autoload
(defun fff-stop ()
  "Stop the fff helper process."
  (interactive)
  (when (fff--live-process-p)
    (ignore-errors
      (fff-request "shutdown" nil #'ignore #'ignore))
    (delete-process fff--process))
  (setq fff--process nil)
  (clrhash fff--pending)
  (setq fff--buffer ""))

;;;###autoload
(defun fff-restart ()
  "Restart the fff helper process."
  (interactive)
  (fff-stop)
  (fff-start))

(defun fff-request (method params callback &optional errback)
  "Send METHOD with PARAMS to the helper.
CALLBACK receives successful result alists.  ERRBACK receives error alists."
  (let* ((process (fff-start))
         (request (fff--make-request method params))
         (id (fff--alist-get 'id request)))
    (puthash id (cons callback errback) fff--pending)
    (let ((encoded (fff--encode-request request)))
      (when fff-log-requests
        (fff--log "request: %s" (string-trim-right encoded)))
      (condition-case error
          (process-send-string process encoded)
        (error
         (remhash id fff--pending)
         (signal (car error) (cdr error)))))
    id))

(defun fff-request-sync (method params &optional timeout)
  "Send METHOD with PARAMS and wait for a response.
TIMEOUT defaults to `fff-request-timeout'."
  (let ((done nil)
        result
        error
        request-id)
    (unwind-protect
        (progn
          (setq request-id
                (fff-request
                 method
                 params
                 (lambda (value)
                   (setq result value)
                   (setq done t))
                 (lambda (value)
                   (setq error value)
                   (setq done t))))
          (let ((deadline (+ (float-time) (or timeout fff-request-timeout)))
                (process fff--process))
            (while (and (not done)
                        (fff--live-process-p)
                        (< (float-time) deadline))
              (accept-process-output process 0.05)))
          (cond
           (done
            (if error
                (error "fff request failed: %s" (or (fff--alist-get 'message error) error))
              result))
           ((not (fff--live-process-p))
            (error "fff helper exited before responding"))
           (t
            (error "fff request timed out"))))
      (when (and request-id (not done))
        (remhash request-id fff--pending)))))

(defun fff-search-files (query callback &optional errback limit current-file)
  "Search project files for QUERY, then call CALLBACK."
  (fff-request
   "search_files"
   (fff--compact-alist
    `((root . ,(fff--request-root))
      (query . ,query)
      (limit . ,(or limit 50))
      (current_file . ,current-file)))
   callback
   errback))

(defun fff-search-files-sync (query &optional limit current-file)
  "Synchronously search project files for QUERY."
  (fff-request-sync
   "search_files"
   (fff--compact-alist
    `((root . ,(fff--request-root))
      (query . ,query)
      (limit . ,(or limit 50))
      (current_file . ,current-file)))))

(defun fff-grep-files (query callback &optional errback limit mode smart-case current-file)
  "Search project file contents for QUERY, then call CALLBACK."
  (fff-request
   "grep"
   (fff--compact-alist
    `((root . ,(fff--request-root))
      (query . ,query)
      (limit . ,(or limit 50))
      (mode . ,(or mode "plain_text"))
      (smart_case . ,(if (null smart-case) t smart-case))
      (current_file . ,current-file)))
   callback
   errback))

(defun fff-grep-files-sync (query &optional limit mode smart-case current-file)
  "Synchronously grep project files for QUERY."
  (fff-request-sync
   "grep"
   (fff--compact-alist
    `((root . ,(fff--request-root))
      (query . ,query)
      (limit . ,(or limit 50))
      (mode . ,(or mode "plain_text"))
      (smart_case . ,(if (null smart-case) t smart-case))
      (current_file . ,current-file)))))

(defun fff-track-selection (query path &optional callback errback)
  "Track that PATH was selected for QUERY."
  (fff-request
   "track_selection"
   (fff--compact-alist
    `((root . ,(fff--request-root))
      (query . ,query)
      (path . ,(expand-file-name path))))
   (or callback #'ignore)
   errback))

(defun fff--process-filter (_process output)
  "Handle helper process OUTPUT."
  (setq fff--buffer (concat fff--buffer output))
  (let ((newline (string-match-p "\n" fff--buffer)))
    (while newline
      (let ((line (substring fff--buffer 0 newline)))
        (setq fff--buffer (substring fff--buffer (1+ newline)))
        (unless (string-empty-p line)
          (condition-case error
              (progn
                (when fff-log-requests
                  (fff--log "response: %s" line))
                (fff--dispatch-response line))
            (error
             (fff--log "failed to parse helper response: %s; line=%S" error line)))))
      (setq newline (string-match-p "\n" fff--buffer)))))

(defun fff--dispatch-response (line)
  "Parse and dispatch one JSON response LINE."
  (let* ((response (json-parse-string line :object-type 'alist :array-type 'list))
         (id (fff--alist-get 'id response))
         (ok (fff--alist-get 'ok response))
         (callbacks (gethash id fff--pending)))
    (remhash id fff--pending)
    (when callbacks
      (if ok
          (funcall (car callbacks) (fff--alist-get 'result response))
        (when (cdr callbacks)
          (funcall (cdr callbacks) (fff--alist-get 'error response)))))))

(defun fff--process-sentinel (_process event)
  "Handle helper process EVENT."
  (fff--log "helper process event: %s" (string-trim event))
  (unless (string-match-p "\\`finished" event)
    (maphash
     (lambda (_id callbacks)
       (when (cdr callbacks)
         (funcall (cdr callbacks)
                  `((code . "process_exited")
                    (message . ,(string-trim event))))))
     fff--pending))
  (clrhash fff--pending)
  (setq fff--process nil))

(provide 'fff)

;;; fff.el ends here

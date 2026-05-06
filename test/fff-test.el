;;; fff-test.el --- Tests for fff.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'fff)
(require 'fff-consult)

(ert-deftest fff-test-make-request-increments-ids ()
  (let ((fff--next-id 0))
    (let ((first (fff--make-request "health" nil))
          (second (fff--make-request "shutdown" nil)))
      (should (= (alist-get 'id first) 1))
      (should (= (alist-get 'id second) 2)))))

(ert-deftest fff-test-encode-request-adds-one-json-line ()
  (let* ((request '((id . 7)
                    (method . "search_files")
                    (params . ((root . "/tmp/demo")
                               (query . "main")
                               (limit . 50)))))
         (encoded (fff--encode-request request)))
    (should (string-suffix-p "\n" encoded))
    (should-not (string-match-p "\n." encoded))
    (should (equal (json-parse-string encoded :object-type 'alist :array-type 'list)
                   '((id . 7)
                     (method . "search_files")
                     (params . ((root . "/tmp/demo")
                                (query . "main")
                                (limit . 50))))))))

(ert-deftest fff-test-search-files-omits-nil-current-file ()
  (let ((captured nil))
    (cl-letf (((symbol-function 'fff-project-root)
               (lambda () "/tmp/demo/"))
              ((symbol-function 'fff-request)
               (lambda (method params callback &optional errback)
                 (setq captured (list method params callback errback))
                 17)))
      (fff-search-files "main" #'ignore))
    (let ((params (cadr captured)))
      (should (equal (car captured) "search_files"))
      (should (equal (alist-get 'root params) "/tmp/demo/"))
      (should-not (assq 'current_file params)))))

(ert-deftest fff-test-search-files-expands-project-root ()
  (let ((captured nil)
        (home (file-name-as-directory (expand-file-name "~"))))
    (cl-letf (((symbol-function 'fff-project-root)
               (lambda () "~/src/fff-emacs/"))
              ((symbol-function 'fff-request)
               (lambda (_method params _callback &optional _errback)
                 (setq captured params)
                 18)))
      (fff-search-files "main" #'ignore))
    (should
     (equal (alist-get 'root captured)
            (expand-file-name "src/fff-emacs/" home)))))

(ert-deftest fff-test-search-files-sync-uses-sync-request ()
  (let ((captured nil))
    (cl-letf (((symbol-function 'fff-project-root)
               (lambda () "/tmp/demo/"))
              ((symbol-function 'fff-request-sync)
               (lambda (method params &optional timeout)
                 (setq captured (list method params timeout))
                 '((items . [])))))
      (should (equal (fff-search-files-sync "main") '((items . [])))))
    (should (equal (car captured) "search_files"))
    (should-not (assq 'current_file (cadr captured)))))

(ert-deftest fff-test-request-sync-removes-pending-on-timeout ()
  (let ((fff-request-timeout 0)
        (fff--process nil)
        (fff--pending (make-hash-table :test 'eql)))
    (cl-letf (((symbol-function 'fff-start)
               (lambda () 'fake-process))
              ((symbol-function 'fff--live-process-p)
               (lambda () t))
              ((symbol-function 'process-send-string)
               (lambda (_process _string)))
              ((symbol-function 'accept-process-output)
               (lambda (&rest _args) nil)))
      (should-error
       (fff-request-sync "health" nil)
       :type 'error)
      (should (= (hash-table-count fff--pending) 0)))))

(ert-deftest fff-test-request-removes-pending-when-send-fails ()
  (let ((fff--pending (make-hash-table :test 'eql))
        (fff--next-id 0))
    (cl-letf (((symbol-function 'fff-start)
               (lambda () 'fake-process))
              ((symbol-function 'process-send-string)
               (lambda (_process _string)
                 (error "send failed"))))
      (should-error
       (fff-request "health" nil #'ignore)
       :type 'error)
      (should (= (hash-table-count fff--pending) 0)))))

(ert-deftest fff-test-project-root-uses-project-current ()
  (cl-letf (((symbol-function 'project-current)
             (lambda (&optional _maybe-prompt)
               (list 'transient "/tmp/demo/")))
            ((symbol-function 'project-root)
             (lambda (project)
               (cadr project))))
    (should (equal (fff--project-root) "/tmp/demo/"))))

(ert-deftest fff-test-log-writes-to-debug-buffer ()
  (let ((fff-log-buffer-name " *fff-test-log*"))
    (when (get-buffer fff-log-buffer-name)
      (kill-buffer fff-log-buffer-name))
    (fff--log "request %s" "health")
    (with-current-buffer fff-log-buffer-name
      (should (string-match-p "request health" (buffer-string))))
    (kill-buffer fff-log-buffer-name)))

(ert-deftest fff-test-process-filter-logs-invalid-json ()
  (let ((fff-log-buffer-name " *fff-test-log*")
        (fff--buffer ""))
    (when (get-buffer fff-log-buffer-name)
      (kill-buffer fff-log-buffer-name))
    (fff--process-filter nil "not-json\n")
    (with-current-buffer fff-log-buffer-name
      (should (string-match-p "failed to parse helper response" (buffer-string))))
    (kill-buffer fff-log-buffer-name)))

(ert-deftest fff-test-diagnostics-include-helper-state ()
  (let ((fff-helper-program "/tmp/fff-emacs-helper")
        (fff--process nil)
        (fff--pending (make-hash-table :test 'eql)))
    (puthash 7 (cons #'ignore #'ignore) fff--pending)
    (let ((diagnostics (fff--diagnostics)))
      (should (string-match-p "Helper program: /tmp/fff-emacs-helper" diagnostics))
      (should (string-match-p "Process live: no" diagnostics))
      (should (string-match-p "Pending requests: 1" diagnostics)))))

(ert-deftest fff-test-file-candidate-display-keeps-relative-path ()
  (should
   (equal
    (fff-consult--file-candidate-display
     '((relative_path . "src/main.rs")
       (path . "/tmp/demo/src/main.rs")))
    "src/main.rs")))

(ert-deftest fff-test-format-file-candidates-attaches-candidate-and-query ()
  (let* ((candidate '((relative_path . "src/main.rs")
                      (path . "/tmp/demo/src/main.rs")))
         (formatted (car (fff-consult--format-candidates
                          '((items . (((relative_path . "src/main.rs")
                                        (path . "/tmp/demo/src/main.rs")))))
                          #'fff-consult--file-candidate-display
                          "main"))))
    (should (equal formatted "src/main.rs"))
    (should (equal (get-text-property 0 'fff-candidate formatted) candidate))
    (should (equal (get-text-property 0 'consult--candidate formatted) candidate))
    (should (equal (get-text-property 0 'fff-query formatted) "main"))))

(ert-deftest fff-test-format-file-candidates-highlights-query-parts ()
  (let ((formatted (car (fff-consult--format-candidates
                         '((items . (((relative_path . "internal/manager/task_generate.go")
                                       (path . "/tmp/demo/internal/manager/task_generate.go")))))
                         #'fff-consult--file-candidate-display
                         "task generate"))))
    (should (eq (get-text-property 17 'face formatted) 'consult-highlight-match))
    (should (eq (get-text-property 22 'face formatted) 'consult-highlight-match))))

(ert-deftest fff-test-candidate-at-point-accepts-looked-up-candidate ()
  (let ((candidate '((relative_path . "src/main.rs")
                     (path . "/tmp/demo/src/main.rs"))))
    (should (equal (fff-consult--candidate-at-point candidate) candidate))))

(ert-deftest fff-test-candidate-at-point-handles-nil-selection ()
  (should-not (fff-consult--candidate-at-point nil)))

(ert-deftest fff-test-consult-read-preserves-helper-order ()
  (let ((captured-options nil)
        (original-require (symbol-function 'require)))
    (cl-letf (((symbol-function 'require)
               (lambda (feature &optional filename noerror)
                 (if (eq feature 'consult)
                     t
                   (funcall original-require feature filename noerror))))
              ((symbol-function 'consult--dynamic-collection)
               (lambda (function &rest _)
                 function))
              ((symbol-function 'consult--read)
               (lambda (_table &rest options)
                 (setq captured-options options)
                 "src/main.rs")))
      (fff-consult--read-dynamic
       "Find file: "
       (lambda (_input) '((items . nil)))
       #'fff-consult--file-candidate-display
       'file))
    (should (memq :sort captured-options))
    (should (eq (plist-get captured-options :sort) nil))))

(ert-deftest fff-test-project-prompt-includes-abbreviated-root ()
  (cl-letf (((symbol-function 'fff-project-root)
             (lambda () (expand-file-name "~/src/demo/"))))
    (should (equal (fff-consult--project-prompt "Find file")
                   "Find file in ~/src/demo/: "))))

(ert-deftest fff-test-consult-read-keeps-async-split-wrapper ()
  (let ((captured-options nil)
        (original-require (symbol-function 'require)))
    (cl-letf (((symbol-function 'require)
               (lambda (feature &optional filename noerror)
                 (if (eq feature 'consult)
                     t
                   (funcall original-require feature filename noerror))))
              ((symbol-function 'consult--dynamic-collection)
               (lambda (function &rest _)
                 function))
              ((symbol-function 'consult--read)
               (lambda (_table &rest options)
                 (setq captured-options options)
                 "src/main.rs")))
      (fff-consult--read-dynamic
       "Find file: "
       (lambda (_input) '((items . nil)))
       #'fff-consult--file-candidate-display
       'file))
    (should (eq (plist-get captured-options :async-wrap) #'consult--async-wrap))))

(ert-deftest fff-test-grep-candidate-display-includes-location-and-content ()
  (should
   (equal
    (fff-consult--grep-candidate-display
     '((relative_path . "src/main.rs")
       (line . 2)
       (column . 4)
       (content . "println!(\"needle\");")))
    "src/main.rs:2:println!(\"needle\");")))

(ert-deftest fff-test-grep-candidate-display-adds-consult-group ()
  (let ((formatted (fff-consult--grep-candidate-display
                    '((relative_path . "src/main.rs")
                      (line . 2)
                      (column . 4)
                      (content . "println!(\"needle\");")))))
    (should (equal (get-text-property 0 'consult--prefix-group formatted)
                   "src/main.rs"))
    (should (eq (get-text-property 0 'face formatted) 'consult-file))
    (should (eq (get-text-property 12 'face formatted) 'consult-line-number))))

(ert-deftest fff-test-format-grep-candidates-keeps-file-group-face ()
  (let ((formatted (car (fff-consult--format-candidates
                         '((items . (((relative_path . "pkg/ffmpeg/transcoder.go")
                                       (path . "/tmp/demo/pkg/ffmpeg/transcoder.go")
                                       (line . 30)
                                       (column . 8)
                                       (content . "ffmpeg path")
                                       (ranges . (((start . 0) (end . 6))))))))
                         #'fff-consult--grep-candidate-display
                         "ffmpeg path"
                         t))))
    (should (eq (get-text-property 0 'face formatted) 'consult-file))
    (should (eq (get-text-property (length "pkg/ffmpeg/transcoder.go:30:")
                                   'face
                                   formatted)
                'consult-highlight-match))))

(ert-deftest fff-test-grep-candidate-display-highlights-match-ranges ()
  (let ((formatted (fff-consult--grep-candidate-display
                    '((relative_path . "src/main.rs")
                      (line . 2)
                      (column . 4)
                      (content . "println!(\"needle\");")
                      (ranges . (((start . 10) (end . 16))))))))
    (should
     (eq (get-text-property (+ (length "src/main.rs:2:") 10)
                            'face
                            formatted)
         'consult-highlight-match))))

(ert-deftest fff-test-consult-read-accepts-group-function ()
  (let ((captured-options nil)
        (original-require (symbol-function 'require)))
    (cl-letf (((symbol-function 'require)
               (lambda (feature &optional filename noerror)
                 (if (eq feature 'consult)
                     t
                   (funcall original-require feature filename noerror))))
              ((symbol-function 'consult--dynamic-collection)
               (lambda (function &rest _)
                 function))
              ((symbol-function 'consult--read)
               (lambda (_table &rest options)
                 (setq captured-options options)
                 "src/main.rs")))
      (fff-consult--read-dynamic
       "Grep: "
       (lambda (_input) '((items . nil)))
       #'fff-consult--grep-candidate-display
       'consult-grep
       nil
       #'consult--prefix-group))
    (should (eq (plist-get captured-options :group) #'consult--prefix-group))))

(ert-deftest fff-test-grep-action-opens-line-and-column ()
  (let ((file (make-temp-file "fff-grep-action-" nil ".txt"
                              "one\n0123456789\nthree\n")))
    (unwind-protect
        (progn
          (fff-consult--open-grep-candidate
           `((path . ,file)
             (line . 2)
             (column . 3)))
          (should (equal (buffer-file-name) file))
          (should (= (line-number-at-pos) 2))
          (should (= (current-column) 3)))
      (when-let* ((buffer (find-buffer-visiting file)))
        (kill-buffer buffer))
      (delete-file file))))

;;; fff-test.el ends here

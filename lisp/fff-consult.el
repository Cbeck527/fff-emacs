;;; fff-consult.el --- Consult frontend for fff -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Chris
;; Keywords: files, matching, tools

;;; Commentary:

;; Consult commands built on top of the backend-neutral fff helper client.

;;; Code:

(require 'fff)
(require 'seq)
(require 'subr-x)

(declare-function consult--async-wrap "consult")
(declare-function consult--dynamic-collection "consult")
(declare-function consult--prefix-group "consult")
(declare-function consult--read "consult")

(defun fff-consult--value (key candidate)
  "Return KEY from CANDIDATE."
  (fff--alist-get key candidate))

(defun fff-consult--file-candidate-display (candidate)
  "Return display text for file CANDIDATE."
  (fff-consult--value 'relative_path candidate))

(defun fff-consult--grep-candidate-display (candidate)
  "Return display text for grep CANDIDATE."
  (let* ((file (fff-consult--value 'relative_path candidate))
         (line (number-to-string (fff-consult--value 'line candidate)))
         (content (copy-sequence (fff-consult--value 'content candidate)))
         (file-end (length file))
         (line-start (1+ file-end))
         (line-end (+ line-start (length line)))
         display)
    (fff-consult--highlight-byte-ranges
     content
     (fff-consult--value 'ranges candidate))
    (setq display (concat file ":" line ":" content))
    (add-text-properties
     0
     file-end
     `(face consult-file consult--prefix-group ,file)
     display)
    (put-text-property line-start line-end 'face 'consult-line-number display)
    display))

(defun fff-consult--query-parts (query)
  "Return highlightable search parts from QUERY."
  (seq-filter
   (lambda (part) (>= (length part) 2))
   (split-string (string-trim (or query "")) "[[:space:]]+" t)))

(defun fff-consult--highlight-query-parts (display query)
  "Highlight QUERY parts in DISPLAY."
  (let ((case-fold-search t)
        (copy (copy-sequence display)))
    (dolist (part (fff-consult--query-parts query))
      (let ((start 0)
            (regexp (regexp-quote part)))
        (while (string-match regexp copy start)
          (add-face-text-property
           (match-beginning 0)
           (match-end 0)
           'consult-highlight-match
           nil
           copy)
          (setq start (match-end 0)))))
    copy))

(defun fff-consult--byte-offset-to-char-index (string byte-offset)
  "Return the character index in STRING for BYTE-OFFSET."
  (let ((index 0)
        (bytes 0)
        (length (length string)))
    (while (and (< index length) (< bytes byte-offset))
      (setq bytes (+ bytes (string-bytes (substring string index (1+ index)))))
      (setq index (1+ index)))
    index))

(defun fff-consult--highlight-byte-ranges (display ranges)
  "Highlight byte RANGES in DISPLAY."
  (dolist (range ranges display)
    (let* ((start (fff-consult--byte-offset-to-char-index
                   display
                   (fff-consult--value 'start range)))
           (end (fff-consult--byte-offset-to-char-index
                 display
                 (fff-consult--value 'end range))))
      (when (< start end)
        (add-face-text-property
         start
         end
         'consult-highlight-match
         nil
         display)))))

(defun fff-consult--propertize-candidate (display candidate query)
  "Attach CANDIDATE data and QUERY to DISPLAY."
  (propertize
   display
   'fff-candidate candidate
   'consult--candidate candidate
   'fff-query query))

(defun fff-consult--lookup-selection (selected candidates &rest _)
  "Return SELECTED with text properties preserved from CANDIDATES."
  (or (car (member selected candidates))
      selected))

(defun fff-consult--candidate-at-point (selection)
  "Return the helper candidate attached to SELECTION."
  (cond
   ((stringp selection)
    (or (get-text-property 0 'fff-candidate selection)
        (get-text-property 0 'consult--candidate selection)))
   ((listp selection) selection)
   (t nil)))

(defun fff-consult--query-at-point (selection)
  "Return the helper query attached to SELECTION."
  (if (stringp selection)
      (or (get-text-property 0 'fff-query selection) "")
    ""))

(defun fff-consult--open-file-candidate (candidate)
  "Open file CANDIDATE."
  (find-file (fff-consult--value 'path candidate)))

(defun fff-consult--open-grep-candidate (candidate)
  "Open grep CANDIDATE and jump to its line and column."
  (find-file (fff-consult--value 'path candidate))
  (goto-char (point-min))
  (forward-line (1- (fff-consult--value 'line candidate)))
  (move-to-column (fff-consult--value 'column candidate)))

(defun fff-consult--items (result)
  "Return items from helper RESULT."
  (or (fff-consult--value 'items result) nil))

(defun fff-consult--format-candidates
    (result format-fn query &optional skip-query-highlight)
  "Format RESULT candidates with FORMAT-FN and attach QUERY metadata."
  (mapcar
   (lambda (candidate)
     (let ((display (funcall format-fn candidate)))
       (unless skip-query-highlight
         (setq display (fff-consult--highlight-query-parts display query)))
       (fff-consult--propertize-candidate display candidate query)))
   (fff-consult--items result)))

(defun fff-consult--report-error (error)
  "Display helper ERROR."
  (message "fff: %s" (or (fff-consult--value 'message error) error)))

(defun fff-consult--project-prompt (action)
  "Return a minibuffer prompt for ACTION in the current project."
  (format "%s in %s: " action (abbreviate-file-name (fff-project-root))))

(defun fff-consult--read-dynamic
    (prompt request-fn format-fn category &optional initial group skip-query-highlight)
  "Read a dynamic fff candidate with PROMPT.
REQUEST-FN receives input and returns a helper result.
FORMAT-FN formats candidates.
CATEGORY is passed to Consult."
  (require 'consult)
  (consult--read
   (consult--dynamic-collection
    (lambda (input)
      (condition-case error
          (fff-consult--format-candidates
           (funcall request-fn input)
           format-fn
           input
           skip-query-highlight)
        (error
         (fff-consult--report-error error)
         nil))))
   :prompt prompt
   :category category
   :lookup #'fff-consult--lookup-selection
   :require-match t
   :sort nil
   :group group
   :async-wrap #'consult--async-wrap
   :initial initial))

;;;###autoload
(defun fff-find-file ()
  "Find a project file with fff."
  (interactive)
  (let* ((selection
          (fff-consult--read-dynamic
           (fff-consult--project-prompt "Find file")
           #'fff-search-files-sync
           #'fff-consult--file-candidate-display
           'file))
         (candidate (fff-consult--candidate-at-point selection)))
    (unless candidate
      (user-error "No file selected"))
    (fff-consult--open-file-candidate candidate)
    (fff-track-selection
     (fff-consult--query-at-point selection)
     (fff-consult--value 'path candidate))))

;;;###autoload
(defun fff-grep ()
  "Grep project files with fff."
  (interactive)
  (fff-consult--grep-read nil))

(defun fff-consult--grep-read (&optional initial)
  "Read a grep candidate, optionally starting with INITIAL."
  (let* ((selection
          (fff-consult--read-dynamic
           (fff-consult--project-prompt "Grep")
           #'fff-grep-files-sync
           #'fff-consult--grep-candidate-display
           'consult-grep
           initial
           #'consult--prefix-group
           t))
         (candidate (fff-consult--candidate-at-point selection)))
    (unless candidate
      (user-error "No grep match selected"))
    (fff-consult--open-grep-candidate candidate)
    (fff-track-selection
     (fff-consult--query-at-point selection)
     (fff-consult--value 'path candidate))))

;;;###autoload
(defun fff-grep-symbol-at-point ()
  "Grep for the symbol at point with fff."
  (interactive)
  (fff-consult--grep-read (thing-at-point 'symbol t)))

(provide 'fff-consult)

;;; fff-consult.el ends here

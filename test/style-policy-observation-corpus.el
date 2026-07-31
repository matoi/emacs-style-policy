;;; style-policy-observation-corpus.el --- Observation benchmark -*- lexical-binding: t; -*-

(require 'benchmark)
(require 'style-policy)

(defconst style-policy-corpus-thresholds '(5 10 20))
(defvar python-indent-guess-indent-offset-verbose)

(defun style-policy-corpus--manifest ()
  (let ((manifest
         (or (getenv "STYLE_POLICY_OBSERVATION_CORPUS")
             (expand-file-name
              "observation-corpus-manifest.el"
              (file-name-directory
               (or load-file-name buffer-file-name))))))
    (unless (file-readable-p manifest)
      (error "Observation corpus manifest is not readable: %s" manifest))
    (with-temp-buffer
      (insert-file-contents manifest)
      (goto-char (point-min))
      (eval (read (current-buffer)) t))))

(defun style-policy-corpus--files (specification)
  (let ((root (plist-get specification :root))
        (regexp (plist-get specification :regexp))
        (limit (plist-get specification :limit)))
    (when (file-directory-p root)
      (let ((files
             (seq-remove
              (lambda (file)
                (string-match-p
                 "/\\(?:\\.git\\|\\.venv\\|node_modules\\|target\\|build\\|vendor\\)/"
                 file))
              (directory-files-recursively root regexp))))
        (if limit (seq-take files limit) files)))))

(defun style-policy-corpus--rejection-category (observation threshold)
  (let ((rejection (plist-get observation :rejection))
        (lines (or (plist-get observation :relevant-lines) 0)))
    (cond
     ((null rejection) "unknown")
     ((< lines threshold) "insufficient relevant lines")
     ((string-match-p "below minimum quality" rejection)
      "below minimum quality")
     ((string-match-p "no best guess" rejection) "no best guess")
     (t rejection))))

(defun style-policy-corpus--evaluate-specification (specification threshold)
  (let ((expected-width (plist-get specification :indent-width))
        (expected-tabs (plist-get specification :indent-tabs-mode))
        (mode (plist-get specification :mode))
        (dtrt-mode (plist-get specification :dtrt-mode))
        (correct 0)
        (wrong 0)
        (abstained 0)
        (tabs-correct 0)
        (tabs-wrong 0)
        (tabs-unknown 0)
        (elapsed 0.0)
        (rejections (make-hash-table :test #'equal))
        errors)
    (dolist (file (style-policy-corpus--files specification))
      (with-temp-buffer
        (insert-file-contents file)
        (let ((python-indent-guess-indent-offset-verbose nil))
          (funcall mode))
        (when dtrt-mode (setq major-mode dtrt-mode))
        (let ((style-policy-observation-min-relevant-lines threshold)
              observation)
          (setq elapsed
                (+ elapsed
                   (benchmark-elapse
                     (setq observation (style-policy--observe)))))
          (cond
           ((not (plist-get observation :reliable))
            (setq abstained (1+ abstained))
            (let ((category
                   (style-policy-corpus--rejection-category
                    observation threshold)))
              (puthash category (1+ (gethash category rejections 0))
                       rejections)))
           ((= (plist-get observation :indent-width) expected-width)
            (setq correct (1+ correct))
            (cond
             ((not (style-policy--plist-has-p
                    observation :indent-tabs-mode))
              (setq tabs-unknown (1+ tabs-unknown)))
             ((eq (plist-get observation :indent-tabs-mode) expected-tabs)
              (setq tabs-correct (1+ tabs-correct)))
             (t
              (setq tabs-wrong (1+ tabs-wrong))
              (push
               (list :file file
                     :expected-width expected-width
                     :expected-tabs expected-tabs
                     :observation observation)
               errors))))
           (t
            (setq wrong (1+ wrong))
            (push
             (list :file file
                   :expected-width expected-width
                   :expected-tabs expected-tabs
                   :observation observation)
             errors))))))
    (let ((total (+ correct wrong abstained)))
      (list :name (plist-get specification :name)
            :threshold threshold
            :total total
            :correct correct
            :wrong wrong
            :abstained abstained
            :tabs-correct tabs-correct
            :tabs-wrong tabs-wrong
            :tabs-unknown tabs-unknown
            :coverage (if (zerop total) 0.0
                        (/ (float (+ correct wrong)) total))
            :precision (if (zerop (+ correct wrong)) 0.0
                         (/ (float correct) (+ correct wrong)))
            :average-ms (if (zerop total) 0.0
                          (* 1000.0 (/ elapsed total)))
            :rejections
            (let (items)
              (maphash (lambda (reason count)
                         (push (cons reason count) items))
                       rejections)
              (sort items (lambda (left right)
                            (> (cdr left) (cdr right)))))
            :errors (nreverse errors)))))

(defun style-policy-corpus--print-result (result)
  (princ
   (format "| %s | %d | %d | %d | %d | %.1f%% | %.1f%% | %.1f%% | %.1f%% | %.3f |\n"
           (plist-get result :name)
           (plist-get result :threshold)
           (plist-get result :total)
           (plist-get result :correct)
           (plist-get result :wrong)
           (* 100.0 (plist-get result :coverage))
           (* 100.0 (plist-get result :precision))
           (let ((known (+ (plist-get result :tabs-correct)
                           (plist-get result :tabs-wrong))))
             (if (zerop (+ known (plist-get result :tabs-unknown))) 0.0
               (* 100.0
                  (/ (float known)
                     (+ known (plist-get result :tabs-unknown))))))
           (let ((known (+ (plist-get result :tabs-correct)
                           (plist-get result :tabs-wrong))))
             (if (zerop known) 0.0
               (* 100.0 (/ (float (plist-get result :tabs-correct))
                           known))))
           (plist-get result :average-ms)))
  (when-let ((rejections (plist-get result :rejections)))
    (princ
     (format "  rejections: %s\n"
             (mapconcat
              (lambda (item) (format "%s=%d" (car item) (cdr item)))
              rejections ", "))))
  (dolist (error (plist-get result :errors))
    (princ (format "  WRONG: %s expected width=%s tabs=%S; got %S\n"
                   (plist-get error :file)
                   (plist-get error :expected-width)
                   (plist-get error :expected-tabs)
                   (plist-get error :observation)))))

(let ((specifications (style-policy-corpus--manifest))
      results)
  (princ "| Corpus | Min lines | Files | Width correct | Width wrong | Width coverage | Width precision | Tabs coverage | Tabs precision | Avg ms |\n")
  (princ "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n")
  (dolist (threshold style-policy-corpus-thresholds)
    (dolist (specification specifications)
      (unless (file-directory-p (plist-get specification :root))
        (error "Corpus root for %s is missing: %s"
               (plist-get specification :name)
               (plist-get specification :root)))
      (let ((result
             (style-policy-corpus--evaluate-specification
              specification threshold)))
        (push result results)
        (style-policy-corpus--print-result result))))
  (when (and (equal (getenv "STYLE_POLICY_OBSERVATION_FAIL_ON_ERROR") "1")
             (seq-some (lambda (result)
                         (or (> (plist-get result :wrong) 0)
                             (> (plist-get result :tabs-wrong) 0)))
                       results))
    (kill-emacs 1)))

;;; style-policy-observation-corpus.el ends here

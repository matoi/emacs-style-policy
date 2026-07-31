;;; style-policy.el --- Context-aware editing and formatting policy -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Matoi

;; Author: Matoi
;; URL: https://github.com/matoi/emacs-style-policy
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience, tools

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; style-policy observes the indentation already present in a file, compares
;; it with EditorConfig and formatter configuration, and decides which editing
;; and formatting features are safe to enable.
;;
;; Enable it globally with `style-policy-mode'.  Inspect a decision with
;; `style-policy-explain'.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)

(defgroup style-policy nil
  "Context-aware editing and formatting policy."
  :group 'convenience
  :prefix "style-policy-")

(defcustom style-policy-owned-remote-owners nil
  "Remote repository owner names considered to belong to the user.

For example, a value of (\"alice\") classifies both
https://github.com/alice/example and git@github.com:alice/example as owned."
  :type '(repeat string)
  :group 'style-policy)

(defcustom style-policy-owned-directory-roots nil
  "Directory roots whose Git repositories are considered owned.

Remote ownership is checked first.  These paths are useful for repositories
without an origin remote."
  :type '(repeat directory)
  :group 'style-policy)

(defcustom style-policy-git-auto-format-key "emacs.autoFormat"
  "Repository-local Git configuration key for auto-format overrides."
  :type 'string
  :group 'style-policy)

(defcustom style-policy-enable-editorconfig t
  "Whether `style-policy-mode' should enable EditorConfig when available."
  :type 'boolean
  :group 'style-policy)

(defcustom style-policy-enable-ws-butler t
  "Whether decisions should control `ws-butler-mode' when available."
  :type 'boolean
  :group 'style-policy)

(defcustom style-policy-enable-apheleia t
  "Whether decisions should control `apheleia-mode' when available."
  :type 'boolean
  :group 'style-policy)

(defcustom style-policy-enable-aggressive-indent t
  "Whether decisions should control `aggressive-indent-mode' when available."
  :type 'boolean
  :group 'style-policy)

(defcustom style-policy-aggressive-indent-modes
  '(emacs-lisp-mode lisp-interaction-mode lisp-mode scheme-mode clojure-mode)
  "Modes in which broad-format permission controls aggressive-indent."
  :type '(repeat symbol)
  :group 'style-policy)

(defcustom style-policy-observation-min-relevant-lines 20
  "Minimum number of indented lines required for a reliable observation."
  :type 'integer
  :group 'style-policy)

(defcustom style-policy-observation-min-quality 95.0
  "Minimum percentage of matching lines for an indentation observation."
  :type 'float
  :group 'style-policy)

(defcustom style-policy-observation-min-distinct-levels 2
  "Minimum number of distinct matching indentation columns."
  :type 'integer
  :group 'style-policy)

(defcustom style-policy-observation-max-lines 5000
  "Maximum number of lines inspected in one buffer."
  :type 'integer
  :group 'style-policy)

(defcustom style-policy-observation-min-offset 2
  "Smallest indentation width considered by the fallback observer."
  :type 'integer
  :group 'style-policy)

(defcustom style-policy-observation-max-offset 8
  "Largest indentation width considered by the fallback observer."
  :type 'integer
  :group 'style-policy)

(defcustom style-policy-mode-indent-variables
  '((c-mode c-basic-offset)
    (c++-mode c-basic-offset)
    (objc-mode c-basic-offset)
    (java-mode c-basic-offset)
    (c-ts-mode c-ts-mode-indent-offset)
    (c++-ts-mode c-ts-mode-indent-offset)
    (java-ts-mode java-ts-mode-indent-offset)
    (js-mode js-indent-level)
    (js-ts-mode js-indent-level)
    (typescript-ts-mode typescript-ts-mode-indent-offset)
    (tsx-ts-mode typescript-ts-mode-indent-offset)
    (json-mode js-indent-level)
    (json-ts-mode json-ts-mode-indent-offset)
    (python-mode python-indent-offset)
    (python-ts-mode python-indent-offset)
    (ruby-mode ruby-indent-level)
    (ruby-ts-mode ruby-indent-level)
    (sh-mode sh-basic-offset)
    (bash-ts-mode sh-basic-offset)
    (css-mode css-indent-offset)
    (css-ts-mode css-indent-offset)
    (yaml-mode yaml-indent-offset)
    (yaml-ts-mode yaml-indent-offset)
    (rust-mode rust-indent-offset)
    (rust-ts-mode rust-ts-mode-indent-offset)
    (go-ts-mode go-ts-mode-indent-offset)
    (web-mode (web-mode-markup-indent-offset
               web-mode-code-indent-offset
               web-mode-css-indent-offset)))
  "Mapping from major modes to their logical indentation variables."
  :type '(repeat (list symbol sexp))
  :group 'style-policy)

(defcustom style-policy-fallback-formatters
  '((js-mode . prettier)
    (js-ts-mode . prettier)
    (typescript-ts-mode . prettier-typescript)
    (tsx-ts-mode . prettier-typescript)
    (json-mode . prettier-json)
    (json-ts-mode . prettier-json)
    (css-mode . prettier-css)
    (css-ts-mode . prettier-css)
    (python-mode . black)
    (python-ts-mode . black)
    (c-mode . clang-format)
    (c++-mode . clang-format)
    (objc-mode . clang-format)
    (c-ts-mode . clang-format)
    (c++-ts-mode . clang-format)
    (rust-mode . rustfmt)
    (rust-ts-mode . rustfmt)
    (go-mode . gofmt)
    (go-ts-mode . gofmt)
    (emacs-lisp-mode . lisp-indent))
  "Fallback formatter mapping used when Apheleia cannot supply one."
  :type '(alist :key-type symbol :value-type symbol)
  :group 'style-policy)

(defcustom style-policy-prettier-node-program "node"
  "Node.js executable used to call Prettier's configuration API."
  :type 'string
  :group 'style-policy)

(defcustom style-policy-clang-format-program "clang-format"
  "The clang-format executable used to resolve indentation configuration."
  :type 'string
  :group 'style-policy)

(defcustom style-policy-adjust-apheleia-stylua-command t
  "Whether to make Apheleia pass the current file path to StyLua.

Apheleia's default command only searches the current directory for
stylua.toml.  Passing the file path and enabling parent search makes the
formatter use the same configuration that style-policy discovers.  A
user-customized Apheleia definition is never replaced."
  :type 'boolean
  :group 'style-policy)

(defvar-local style-policy-auto-format 'auto
  "Buffer override for automatic formatting.

The value `auto' requests normal policy evaluation.  Non-nil forces automatic
formatting on and nil forces it off.")

(put 'style-policy-auto-format 'safe-local-variable
     (lambda (value) (memq value '(auto t nil))))

(cl-defstruct (style-policy-decision
               (:constructor style-policy--make-decision))
  "A resolved editing and formatting decision."
  root kind override observation editorconfig formatters effective-formatters
  formatter-results formatter formatter-config formatter-style
  formatter-statuses conflicts auto-format reason
  indent-tabs-mode indent-width tab-width indent-sources
  trim-trailing-whitespace)

(defvar-local style-policy-current-decision nil
  "Most recent `style-policy-decision' for the current buffer.")

(defvar-local style-policy--original-variables nil)
(defvar-local style-policy--original-modes nil)
(defvar-local style-policy--baseline-captured nil)
(defvar-local style-policy--applying nil)
(defvar style-policy--enabled-editorconfig nil)
(defvar style-policy--original-apheleia-stylua-command nil)

;; These are dynamically bound while calling dtrt-indent internals.  Declaring
;; them keeps byte compilation independent of whether dtrt-indent is installed.
(defvar dtrt-indent-min-relevant-lines)
(defvar dtrt-indent-min-quality)
(defvar dtrt-indent-min-matching-indentations)
(defvar dtrt-indent-max-lines)
(defvar apheleia-formatters)
(defvar apheleia-formatter)
(defvar apheleia-mode)

(defun style-policy--plist-has-p (plist property)
  "Determine whether PLIST has PROPERTY, including a nil value."
  (and (plist-member plist property) t))

(defun style-policy--style-conflicts (left right)
  "Return indentation properties on which LEFT and RIGHT disagree."
  (seq-filter
   (lambda (property)
     (and (style-policy--plist-has-p left property)
          (style-policy--plist-has-p right property)
          (not (equal (plist-get left property)
                      (plist-get right property)))))
   '(:indent-tabs-mode :indent-width :tab-width)))

(defun style-policy--reliable-observation-p (observation)
  "Return non-nil when OBSERVATION is suitable for overriding declarations."
  (and observation (plist-get observation :reliable)))

(defun style-policy--first-property (property sources)
  "Return (VALUE . SOURCE) for PROPERTY from the first member of SOURCES.

Each member of SOURCES is a cons cell of a source symbol and a plist."
  (catch 'found
    (dolist (source sources)
      (when (style-policy--plist-has-p (cdr source) property)
        (throw 'found (cons (plist-get (cdr source) property) (car source)))))))

(cl-defun style-policy--decide
    (&key root kind (override 'auto) observation editorconfig formatters
          formatter-results formatter formatter-config formatter-style
          formatter-statuses)
  "Resolve a side-effect-free style decision.

ROOT and KIND identify the project.  OVERRIDE controls automatic formatting.
OBSERVATION and EDITORCONFIG describe the discovered style.  FORMATTERS is the
user-selected pipeline, and FORMATTER-RESULTS describes project configuration,
style, and availability for each member.  The singular FORMATTER arguments are
accepted for compatibility with callers constructing a one-formatter input."
  (let* ((reliable (style-policy--reliable-observation-p observation))
         (observed-style (and reliable observation))
         (editor-conflicts
          (and reliable
               (style-policy--style-conflicts observation editorconfig)))
         (forced-on (eq override t))
         (forced-off (null override))
         (configured-formatters
          (or formatters (and formatter (list formatter))))
         (results
          (or formatter-results
              (mapcar
               (lambda (candidate)
                 (list
                  :formatter candidate
                  :config (and (eq candidate formatter) formatter-config)
                  :style (and (eq candidate formatter) formatter-style)
                  :status
                  (seq-find
                   (lambda (status)
                     (eq (plist-get status :formatter) candidate))
                   formatter-statuses)))
               configured-formatters)))
         (results-with-conflicts
          (mapcar
           (lambda (result)
             (let ((copy (copy-sequence result)))
               (plist-put
                copy :conflicts
                (and reliable
                     (plist-get result :style)
                     (style-policy--style-conflicts
                      observation (plist-get result :style))))))
           results))
         (effective-formatters
          (cond
           (forced-off nil)
           ((or forced-on (memq kind '(owned non-vcs)))
            configured-formatters)
           ((eq kind 'external)
            (cl-loop
             for result in results-with-conflicts
             when (and (plist-get result :config)
                       (null (plist-get result :conflicts)))
             collect (plist-get result :formatter)))))
         (resolved-results
          (mapcar
           (lambda (result)
             (let* ((copy (copy-sequence result))
                    (candidate (plist-get result :formatter))
                    (included (memq candidate effective-formatters))
                    (exclusion-reason
                     (cond
                      (included nil)
                      (forced-off 'explicitly-disabled)
                      ((and (eq kind 'external)
                            (null (plist-get result :config)))
                       'no-applicable-project-configuration)
                      ((and (eq kind 'external)
                            (plist-get result :conflicts))
                       'conflicts-with-existing-code)
                      (t 'not-selected))))
               (setq copy (plist-put copy :included (and included t)))
               (plist-put copy :reason exclusion-reason)))
           results-with-conflicts))
         (effective-statuses
          (delq
           nil
           (mapcar
            (lambda (candidate)
              (let ((result
                     (seq-find
                      (lambda (item)
                        (eq (plist-get item :formatter) candidate))
                      resolved-results)))
                (or (plist-get result :status)
                    (seq-find
                     (lambda (status)
                       (eq (plist-get status :formatter) candidate))
                     formatter-statuses))))
            effective-formatters)))
         (unavailable
          (seq-find (lambda (status)
                      (eq (plist-get status :available) nil))
                    effective-statuses))
         (external-conflict
          (and
           (eq kind 'external)
           (seq-some
            (lambda (result)
              (and (plist-get result :config)
                   (plist-get result :conflicts)))
            resolved-results)))
         (auto-format
          (cond
           (unavailable nil)
           (forced-on t)
           (forced-off nil)
           ((memq kind '(owned non-vcs)) t)
           ((eq kind 'external)
            (and effective-formatters t))
           (t nil)))
         (reason
          (cond
           (unavailable 'formatter-unavailable)
           (forced-on 'explicitly-enabled)
           (forced-off 'explicitly-disabled)
           ((eq kind 'owned) 'owned-project)
           ((eq kind 'non-vcs) 'outside-git)
           ((and (eq kind 'external) effective-formatters)
            'external-project-with-formatter-config)
           (external-conflict 'formatter-conflicts-with-existing-code)
           ((eq kind 'external) 'external-project-without-formatter-config)
           (t 'unsupported-context)))
         (formatter-first
          (memq kind '(owned non-vcs)))
         (effective-formatter
          (style-policy--principal-formatter effective-formatters))
         (fallback-formatter
          (or formatter
              (style-policy--principal-formatter configured-formatters)))
         (resolved-formatter (or effective-formatter fallback-formatter))
         (resolved-result
          (seq-find
           (lambda (result)
             (eq (plist-get result :formatter) resolved-formatter))
           resolved-results))
         (resolved-config
          (if resolved-result
              (plist-get resolved-result :config)
            formatter-config))
         (resolved-style
          (if resolved-result
              (plist-get resolved-result :style)
            formatter-style))
         (sources
          (if formatter-first
              `((formatter . ,resolved-style)
                (observation . ,observed-style)
                (editorconfig . ,editorconfig))
            `((observation . ,observed-style)
              (formatter . ,resolved-style)
              (editorconfig . ,editorconfig))))
         (tabs (style-policy--first-property :indent-tabs-mode sources))
         (width (style-policy--first-property :indent-width sources))
         (tab-width-choice
          (style-policy--first-property :tab-width sources))
         (trim (if (style-policy--plist-has-p editorconfig
                                              :trim-trailing-whitespace)
                   (plist-get editorconfig :trim-trailing-whitespace)
                 t))
         (conflicts
          (append
           (mapcar (lambda (property)
                     (list :between 'observation 'editorconfig
                           :property property))
                   editor-conflicts)
           (mapcar (lambda (property)
                     (list :between 'observation 'formatter
                           :property property))
                   (and resolved-result
                        (plist-get resolved-result :conflicts))))))
    (style-policy--make-decision
     :root root
     :kind kind
     :override override
     :observation observation
     :editorconfig editorconfig
     :formatters configured-formatters
     :effective-formatters effective-formatters
     :formatter-results resolved-results
     :formatter resolved-formatter
     :formatter-config resolved-config
     :formatter-style resolved-style
     :formatter-statuses formatter-statuses
     :conflicts conflicts
     :auto-format auto-format
     :reason reason
     :indent-tabs-mode (car tabs)
     :indent-width (car width)
     :tab-width (car tab-width-choice)
     :indent-sources `((indent-tabs-mode . ,(cdr tabs))
                       (indent-width . ,(cdr width))
                       (tab-width . ,(cdr tab-width-choice)))
     :trim-trailing-whitespace trim)))

(defun style-policy--process (program directory &rest arguments)
  "Run PROGRAM with ARGUMENTS in DIRECTORY and return (STATUS . OUTPUT)."
  (when-let ((executable (executable-find program)))
    (with-temp-buffer
      (let ((default-directory (file-name-as-directory directory)))
        (condition-case nil
            (let ((status (apply #'process-file executable nil t nil arguments)))
              (cons status (string-trim (buffer-string))))
          (file-error nil))))))

(defun style-policy--git-root (directory)
  "Return the Git work-tree root containing DIRECTORY, or nil."
  (when-let ((result (style-policy--process
                      "git" directory "rev-parse" "--show-toplevel")))
    (when (zerop (car result))
      (file-name-as-directory (expand-file-name (cdr result))))))

(defun style-policy--git-config (root key)
  "Read repository-local Git configuration KEY at ROOT."
  (when-let ((result (style-policy--process
                      "git" root "config" "--local" "--get" key)))
    (when (zerop (car result)) (cdr result))))

(defun style-policy--boolean-string (value)
  "Parse Git-style boolean VALUE, returning `invalid' when unknown."
  (pcase (and value (downcase value))
    ((or "true" "yes" "on" "1") t)
    ((or "false" "no" "off" "0") nil)
    (_ 'invalid)))

(defun style-policy--git-override (root)
  "Return the explicit auto-format override for ROOT, or `auto'."
  (if-let ((value (and root
                       (style-policy--git-config
                        root style-policy-git-auto-format-key))))
      (let ((parsed (style-policy--boolean-string value)))
        (if (eq parsed 'invalid) 'auto parsed))
    'auto))

(defun style-policy--remote-owner (url)
  "Extract a repository owner name from remote URL."
  (cond
   ((string-match "\\`[^@/]+@[^:]+:\\([^/]+\\)/" url)
    (match-string 1 url))
   ((string-match "\\`[[:alpha:]][[:alnum:]+.-]*://[^/]+/\\([^/]+\\)/" url)
    (match-string 1 url))))

(defun style-policy--origin-url (root)
  "Return the origin URL at Git ROOT, or nil."
  (when-let ((result (style-policy--process
                      "git" root "config" "--get" "remote.origin.url")))
    (when (zerop (car result)) (cdr result))))

(defun style-policy--owned-root-p (root)
  "Return non-nil when ROOT is classified as owned."
  (or
   (seq-some
    (lambda (directory)
      (let ((owned (file-name-as-directory (expand-file-name directory))))
        (or (equal (file-name-as-directory (expand-file-name root)) owned)
            (file-in-directory-p root owned))))
    style-policy-owned-directory-roots)
   (when-let* ((url (style-policy--origin-url root))
               (owner (style-policy--remote-owner url)))
     (member owner style-policy-owned-remote-owners))))

(defun style-policy--project-kind (root)
  "Classify ROOT as `non-vcs', `owned', or `external'."
  (cond
   ((null root) 'non-vcs)
   ((style-policy--owned-root-p root) 'owned)
   (t 'external)))

(defun style-policy--editorconfig-value (properties key)
  "Return KEY from EditorConfig PROPERTIES, whether hash table or alist."
  (cond
   ((hash-table-p properties)
    (let* ((missing (make-symbol "missing"))
           (value (gethash key properties missing)))
      (if (not (eq value missing))
          value
        ;; Hash tables supplied by third-party EditorConfig backends do not
        ;; necessarily use `equal' for their string keys.
        (catch 'found
          (maphash (lambda (candidate candidate-value)
                     (when (equal candidate (symbol-name key))
                       (throw 'found candidate-value)))
                   properties)))))
   ((listp properties)
    (or (alist-get key properties)
        (alist-get (symbol-name key) properties nil nil #'equal)))))

(defun style-policy--positive-number (value)
  "Convert positive numeric string VALUE to an integer, or nil."
  (cond
   ((and (integerp value) (> value 0)) value)
   ((and (stringp value) (string-match-p "\\`[0-9]+\\'" value))
    (let ((number (string-to-number value)))
      (and (> number 0) number)))))

(defun style-policy--editorconfig-style (properties)
  "Translate EditorConfig PROPERTIES to the common style plist."
  (let* ((indent-style (style-policy--editorconfig-value
                        properties 'indent_style))
         (indent-size (style-policy--editorconfig-value
                       properties 'indent_size))
         (tab-width-property
          (style-policy--editorconfig-value properties 'tab_width))
         (trim (style-policy--editorconfig-value
                properties 'trim_trailing_whitespace))
         result)
    (pcase indent-style
      ("tab" (setq result (plist-put result :indent-tabs-mode t)))
      ("space" (setq result (plist-put result :indent-tabs-mode nil))))
    (when-let ((number (style-policy--positive-number indent-size)))
      (setq result (plist-put result :indent-width number)))
    (when-let ((number (style-policy--positive-number tab-width-property)))
      (setq result (plist-put result :tab-width number))
      (when (equal indent-size "tab")
        (setq result (plist-put result :indent-width number))))
    (pcase trim
      ("true" (setq result
                     (plist-put result :trim-trailing-whitespace t)))
      ("false" (setq result
                      (plist-put result :trim-trailing-whitespace nil))))
    result))

(defun style-policy--editorconfig-properties ()
  "Return EditorConfig properties applicable to the current file."
  (or (and (boundp 'editorconfig-properties-hash)
           editorconfig-properties-hash)
      (when (and buffer-file-name
                 (fboundp 'editorconfig-call-get-properties-function))
        (condition-case nil
            (editorconfig-call-get-properties-function buffer-file-name)
          (error nil)))))

(defun style-policy--indentation-prefix ()
  "Return the whitespace prefix on the current line."
  (buffer-substring-no-properties
   (line-beginning-position)
   (progn (back-to-indentation) (point))))

(defun style-policy--fallback-observation ()
  "Conservatively observe indentation in the current buffer.

This fallback is used when dtrt-indent diagnostic internals are unavailable."
  (save-excursion
    (goto-char (point-min))
    (let ((line-count 0)
          (indents nil)
          (hard-tabs 0)
          (soft-tabs 0))
      (while (and (< line-count style-policy-observation-max-lines)
                  (not (eobp)))
        (setq line-count (1+ line-count))
        (let ((prefix (style-policy--indentation-prefix)))
          (unless (or (string-empty-p prefix)
                      (looking-at-p "[[:space:]]*$"))
            (let ((state (syntax-ppss (point))))
              (unless (or (nth 3 state) (nth 4 state))
                (let ((column (current-indentation)))
                  (when (> column 0)
                    (push column indents)
                    (if (string-match-p "\\t" prefix)
                        (setq hard-tabs (1+ hard-tabs))
                      (setq soft-tabs (1+ soft-tabs)))))))))
        (forward-line 1))
      (let* ((total (length indents))
             (candidates
              (cl-loop for offset from style-policy-observation-min-offset
                       to style-policy-observation-max-offset
                       for matching = (seq-filter
                                       (lambda (column)
                                         (zerop (% column offset)))
                                       indents)
                       for quality = (if (zerop total) 0.0
                                       (* 100.0 (/ (float (length matching))
                                                   total)))
                       for levels = (length (delete-dups (copy-sequence matching)))
                       when (and (>= quality style-policy-observation-min-quality)
                                 (>= levels
                                     style-policy-observation-min-distinct-levels))
                       collect (list offset quality levels)))
             (best (car (sort candidates
                              (lambda (left right)
                                (if (= (cadr left) (cadr right))
                                    (> (car left) (car right))
                                  (> (cadr left) (cadr right)))))))
             (enough (>= total style-policy-observation-min-relevant-lines))
             (tabs-known
              (and enough
                   (or (zerop hard-tabs) (zerop soft-tabs)
                       (>= hard-tabs (* 4 soft-tabs))
                       (>= soft-tabs (* 4 hard-tabs)))))
             result)
        (when (and enough best)
          (setq result (list :reliable t
                             :indent-width (car best)
                             :confidence (/ (cadr best) 100.0)
                             :relevant-lines total
                             :engine 'fallback)))
        (when tabs-known
          (setq result
                (plist-put result :indent-tabs-mode (> hard-tabs soft-tabs))))
        (or result
            (list :reliable nil :relevant-lines total :engine 'fallback))))))

(defun style-policy--dtrt-observation ()
  "Return a conservative indentation observation using dtrt-indent."
  (when (and (fboundp 'dtrt-indent--calc-histogram)
             (fboundp 'dtrt-indent--analyze))
    (condition-case nil
        (let* ((mapping
                (and (fboundp 'dtrt-indent--search-hook-mapping)
                     (cdr (dtrt-indent--search-hook-mapping major-mode))))
               (language (or (car-safe mapping) 'default))
               (dtrt-indent-min-relevant-lines
                style-policy-observation-min-relevant-lines)
               (dtrt-indent-min-quality style-policy-observation-min-quality)
               (dtrt-indent-min-matching-indentations
                style-policy-observation-min-distinct-levels)
               (dtrt-indent-max-lines style-policy-observation-max-lines)
               (result
                (dtrt-indent--analyze
                 (dtrt-indent--calc-histogram language)))
               (best (alist-get :best-guess result))
               (rejected (alist-get :rejected result))
               (tabs-known (alist-get :change-indent-tabs-mode result))
               observation)
          (setq observation
                (list :reliable (and best (not rejected))
                      :confidence (alist-get :confidence result)
                      :relevant-lines (alist-get :total-lines result)
                      :engine 'dtrt-indent))
          (when (and best (not rejected))
            (setq observation
                  (plist-put observation :indent-width (car best))))
          (when tabs-known
            (setq observation
                  (plist-put observation :indent-tabs-mode
                             (alist-get :indent-tabs-mode-setting result))))
          observation)
      (error nil))))

(defun style-policy--observe ()
  "Observe indentation in the current buffer without changing settings."
  (or (style-policy--dtrt-observation)
      (style-policy--fallback-observation)))

(defun style-policy--active-formatters ()
  "Return formatter symbols selected for the current buffer."
  (let ((formatters
         (when (fboundp 'apheleia--get-formatters)
           (condition-case nil (apheleia--get-formatters) (error nil)))))
    (cond
     ((symbolp formatters) (list formatters))
     ((consp formatters) formatters)
     ((alist-get major-mode style-policy-fallback-formatters)
      (list (alist-get major-mode style-policy-fallback-formatters))))))

(defun style-policy--node-bin-executable (program directory boundary)
  "Find PROGRAM in a node_modules/.bin directory above DIRECTORY.

Do not search above BOUNDARY when it is non-nil."
  (catch 'found
    (dolist (parent (style-policy--parents directory boundary))
      (let ((candidate (expand-file-name
                        program
                        (expand-file-name "node_modules/.bin" parent))))
        (when (file-executable-p candidate)
          (throw 'found candidate))))))

(defun style-policy--formatter-definition (formatter)
  "Return Apheleia's command definition for FORMATTER, if available."
  (and (boundp 'apheleia-formatters)
       (alist-get formatter apheleia-formatters)))

(defun style-policy--fallback-formatter-program (formatter)
  "Return the conventional executable name for FORMATTER."
  (pcase (style-policy--formatter-family formatter)
    ('prettier "prettier")
    ('black "black")
    ('ruff "ruff")
    ('isort "isort")
    ('clang-format style-policy-clang-format-program)
    ('rustfmt "rustfmt")
    ('gofmt "gofmt")
    ('shfmt "shfmt")
    ('stylua "stylua")
    ('nixfmt "nixfmt")
    ('biome "biome")
    ('dprint "dprint")
    ('taplo "taplo")
    ('rubocop "rubocop")
    ('mix-format "mix")))

(defun style-policy--formatter-status (formatter directory boundary)
  "Describe whether FORMATTER can run from DIRECTORY within BOUNDARY."
  (let* ((definition (style-policy--formatter-definition formatter))
         (function (and (symbolp definition) definition))
         (command
          (cond
           (function nil)
           ((and (consp definition)
                 (equal (car definition) "apheleia-npx"))
            (cadr definition))
           ((and (consp definition) (stringp (car definition)))
            (car definition))
           (t (style-policy--fallback-formatter-program formatter))))
         (node-wrapper
          (and (consp definition)
               (equal (car definition) "apheleia-npx")))
         (available
          (cond
           (function (and (fboundp function) t))
           ((not command) 'unknown)
           (node-wrapper
            (cond
             ((or (style-policy--node-bin-executable
                   command directory boundary)
                  (executable-find command))
              t)
             ;; Apheleia's helper can also resolve Yarn PnP packages.  Avoid
             ;; declaring the formatter absent when static inspection cannot
             ;; tell whether the PnP manifest exports the requested binary.
             ((style-policy--find-named-config
               directory boundary '(".pnp.cjs"))
              'unknown)
             (t nil)))
           ((and (stringp command)
                 (string-prefix-p "apheleia-" command))
            ;; Internal wrapper scripts are added to exec-path only while
            ;; Apheleia starts the formatter.  The wrapper's own downstream
            ;; dependencies cannot in general be inspected without running it.
            'unknown)
           (t (and (executable-find command) t)))))
    (list :formatter formatter
          :command (or command function)
          :available available)))

(defun style-policy--formatter-statuses (formatters directory boundary)
  "Return availability records for FORMATTERS from DIRECTORY."
  (mapcar (lambda (formatter)
            (style-policy--formatter-status formatter directory boundary))
          formatters))

(defun style-policy--formatter-family (formatter)
  "Return the configuration family for FORMATTER."
  (let ((name (symbol-name formatter)))
    (cond
     ((string-prefix-p "prettier" name) 'prettier)
     ((string-match-p "\\`black\\(?:-macchiato\\)?\\'" name) 'black)
     ((string-prefix-p "ruff" name) 'ruff)
     ((string-match-p "\\`isort\\'" name) 'isort)
     ((string-match-p "clang-format" name) 'clang-format)
     ((string-match-p "rustfmt" name) 'rustfmt)
     ((string-match-p "gofmt" name) 'gofmt)
     ((string-match-p "shfmt" name) 'shfmt)
     ((string-match-p "stylua" name) 'stylua)
     ((string-match-p "nixfmt" name) 'nixfmt)
     ((string-match-p "\\`biome\\'" name) 'biome)
     ((string-match-p "\\`dprint\\'" name) 'dprint)
     ((string-match-p "\\`taplo\\'" name) 'taplo)
     ((string-match-p "\\`rubocop\\'" name) 'rubocop)
     ((string-match-p "\\`mix-format\\'" name) 'mix-format)
     ((string-match-p "lisp-indent" name) 'lisp-indent))))

(defun style-policy--parents (directory boundary)
  "Return DIRECTORY and its parents up to BOUNDARY, inclusive."
  (let ((current (file-name-as-directory (expand-file-name directory)))
        (limit (and boundary
                    (file-name-as-directory (expand-file-name boundary))))
        result done)
    (while (not done)
      (push current result)
      (let ((parent (file-name-directory (directory-file-name current))))
        (setq done (or (and limit (equal current limit))
                       (equal current parent)
                       (and limit (not (file-in-directory-p parent limit)))))
        (setq current parent)))
    (nreverse result)))

(defun style-policy--find-named-config (directory boundary names)
  "Find the nearest file named in NAMES between DIRECTORY and BOUNDARY."
  (catch 'found
    (dolist (parent (style-policy--parents directory boundary))
      (dolist (name names)
        (let ((candidate (expand-file-name name parent)))
          (when (file-regular-p candidate)
            (throw 'found candidate)))))))

(defun style-policy--file-matches-p (file regexp)
  "Check whether FILE matches REGEXP."
  (when (file-readable-p file)
    (with-temp-buffer
      (insert-file-contents file nil 0 200000)
      (re-search-forward regexp nil t))))

(defun style-policy--find-matching-config
    (directory boundary names filename regexp)
  "Find configuration while walking from DIRECTORY toward BOUNDARY.

Accept files named in NAMES, or FILENAME when it matches REGEXP."
  (or (style-policy--find-named-config directory boundary names)
      (catch 'found
        (dolist (parent (style-policy--parents directory boundary))
          (let ((candidate (expand-file-name filename parent)))
            (when (and (file-regular-p candidate)
                       (style-policy--file-matches-p candidate regexp))
              (throw 'found candidate)))))))

(defun style-policy--json-file-has-key-p (file key)
  "Return non-nil when JSON object in FILE has a top-level KEY."
  (when (file-readable-p file)
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents file)
          (let ((object (json-parse-buffer :object-type 'hash-table))
                (missing (make-symbol "missing")))
            (and (hash-table-p object)
                 (not (eq (gethash key object missing) missing)))))
      (error nil))))

(defun style-policy--prettier-config (directory boundary)
  "Find the nearest Prettier configuration from DIRECTORY through BOUNDARY."
  (catch 'found
    (dolist (parent (style-policy--parents directory boundary))
      (dolist (name
               '(".prettierrc" ".prettierrc.json" ".prettierrc.yml"
                 ".prettierrc.yaml" ".prettierrc.json5" ".prettierrc.toml"
                 ".prettierrc.js" ".prettierrc.cjs" ".prettierrc.mjs"
                 ".prettierrc.ts" ".prettierrc.cts" ".prettierrc.mts"
                 "prettier.config.js" "prettier.config.cjs"
                 "prettier.config.mjs" "prettier.config.ts"
                 "prettier.config.cts" "prettier.config.mts"))
        (let ((candidate (expand-file-name name parent)))
          (when (file-regular-p candidate)
            (throw 'found candidate))))
      (let ((package (expand-file-name "package.json" parent)))
        (when (and (file-regular-p package)
                   (style-policy--json-file-has-key-p package "prettier"))
          (throw 'found package))))))

(defun style-policy--shfmt-editorconfig-p (properties)
  "Return non-nil when applicable EditorConfig PROPERTIES configure shfmt."
  (seq-some
   (lambda (property)
     (style-policy--editorconfig-value properties property))
   '(shell_variant simplify binary_next_line switch_case_indent
     space_redirects keep_padding function_next_line minify)))

(defun style-policy--isort-config (directory boundary)
  "Find the nearest isort configuration from DIRECTORY through BOUNDARY."
  (catch 'found
    (dolist (parent (style-policy--parents directory boundary))
      (let ((dedicated (expand-file-name ".isort.cfg" parent)))
        (when (file-regular-p dedicated)
          (throw 'found dedicated)))
      (dolist (candidate-and-regexp
               '(("pyproject.toml"
                  . "^[[:space:]]*\\[tool\\.isort\\][[:space:]]*$")
                 ("setup.cfg" . "^[[:space:]]*\\[isort\\][[:space:]]*$")
                 ("tox.ini" . "^[[:space:]]*\\[isort\\][[:space:]]*$")))
        (let ((candidate
               (expand-file-name (car candidate-and-regexp) parent)))
          (when (and
                 (file-regular-p candidate)
                 (style-policy--file-matches-p
                  candidate (cdr candidate-and-regexp)))
            (throw 'found candidate)))))))

(defun style-policy--formatter-config
    (formatter directory boundary &optional editorconfig-properties)
  "Find FORMATTER configuration from DIRECTORY through BOUNDARY."
  (pcase (style-policy--formatter-family formatter)
    ('prettier (style-policy--prettier-config directory boundary))
    ('black
     (style-policy--find-matching-config
      directory boundary nil "pyproject.toml"
      "^[[:space:]]*\\[tool\\.black\\][[:space:]]*$"))
    ('ruff
     (style-policy--find-matching-config
      directory boundary '("ruff.toml" ".ruff.toml") "pyproject.toml"
      "^[[:space:]]*\\[tool\\.ruff\\(?:\\.format\\)?\\][[:space:]]*$"))
    ('isort (style-policy--isort-config directory boundary))
    ('clang-format
     (style-policy--find-named-config
      directory boundary '(".clang-format" "_clang-format")))
    ('shfmt
     ;; A generic EditorConfig file still does not authorize formatting.
     ;; Require a shfmt-only property resolved for the current file, then find
     ;; the contributing configuration for diagnostics.
     (and (style-policy--shfmt-editorconfig-p editorconfig-properties)
          (style-policy--find-matching-config
           directory boundary nil ".editorconfig"
           "^[[:space:]]*\\(shell_variant\\|simplify\\|binary_next_line\\|switch_case_indent\\|space_redirects\\|keep_padding\\|function_next_line\\|minify\\)[[:space:]]*=")))
    ('rustfmt
     (style-policy--find-named-config
      directory boundary '("rustfmt.toml" ".rustfmt.toml")))
    ('stylua
     (style-policy--find-named-config
      directory boundary '("stylua.toml" ".stylua.toml")))
    ('biome
     (style-policy--find-named-config
      directory boundary '("biome.json" "biome.jsonc")))
    ('dprint
     (style-policy--find-named-config
      directory boundary
      '("dprint.json" "dprint.jsonc" ".dprint.json" ".dprint.jsonc")))
    ('taplo
     (style-policy--find-named-config
      directory boundary '("taplo.toml" ".taplo.toml")))
    ('rubocop
     (style-policy--find-named-config
      directory boundary '(".rubocop.yml")))
    ('mix-format
     (style-policy--find-named-config
      directory boundary '(".formatter.exs")))
    (_ nil)))

(defun style-policy--json-object-style (object)
  "Translate a Prettier configuration OBJECT to a common style plist."
  (let ((result (list :indent-tabs-mode nil :indent-width 2 :tab-width 2)))
    (when (hash-table-p object)
      (let ((value (gethash "useTabs" object 'missing)))
        (unless (eq value 'missing)
          (setq result
                (plist-put result :indent-tabs-mode
                           (not (memq value '(nil :false :json-false)))))))
      (when-let ((width (style-policy--positive-number
                         (gethash "tabWidth" object))))
        (setq result (plist-put result :indent-width width))
        (setq result (plist-put result :tab-width width))))
    result))

(defun style-policy--node-package-root-for-executable (program directory)
  "Return the npm package root that owns PROGRAM from DIRECTORY."
  (when-let* ((executable
               (or (style-policy--node-bin-executable program directory nil)
                   (executable-find program)))
              (real (file-truename executable)))
    (catch 'found
      (dolist (parent (style-policy--parents
                       (file-name-directory real) nil))
        (let ((manifest (expand-file-name "package.json" parent)))
          (when (file-readable-p manifest)
            (condition-case nil
                (with-temp-buffer
                  (insert-file-contents manifest)
                  (let ((object (json-parse-buffer :object-type 'hash-table)))
                    (when (equal (gethash "name" object) program)
                      (throw 'found parent))))
              (error nil))))))))

(defun style-policy--node-resolve-module (specifier directory)
  "Resolve Node module SPECIFIER from DIRECTORY, returning its entry file."
  (let ((script
         (concat
          "import {createRequire} from 'node:module';"
          "const require=createRequire(import.meta.url);"
          "process.stdout.write(require.resolve(process.argv[1],"
          "{paths:[process.cwd()]}));")))
    (when-let ((result (style-policy--process
                        style-policy-prettier-node-program directory
                        "--input-type=module" "--eval" script specifier)))
      (and (zerop (car result)) (cdr result)))))

(defun style-policy--prettier-module (directory)
  "Return the Prettier module entry that applies in DIRECTORY.

Prefer a project-local package.  When the formatter is only installed as a
global executable, locate the npm package that owns that executable."
  (or (style-policy--node-resolve-module "prettier" directory)
      (when-let ((root (style-policy--node-package-root-for-executable
                        "prettier" directory)))
        (style-policy--node-resolve-module root directory))))

(defun style-policy--prettier-style (file directory)
  "Ask Prettier for indentation settings applying to FILE from DIRECTORY."
  (let ((script
         (concat
          "const imported=await import(process.argv[1]);"
          "const prettier=imported.default ?? imported;"
          "const value=await prettier.resolveConfig(process.argv[2],"
          "{editorconfig:true});"
          "process.stdout.write(JSON.stringify(value ?? {}));")))
    (when-let* ((module (style-policy--prettier-module directory))
                (result (style-policy--process
                         style-policy-prettier-node-program directory
                         "--input-type=module" "--eval" script module file)))
      (when (zerop (car result))
        (condition-case nil
            (style-policy--json-object-style
             (json-parse-string (cdr result) :object-type 'hash-table))
          (error nil))))))

(defun style-policy--clang-format-style (file directory)
  "Ask clang-format from DIRECTORY for settings applying to FILE."
  (when-let ((result
              (style-policy--process
               style-policy-clang-format-program directory
               "--dump-config" (concat "--assume-filename=" file))))
    (when (zerop (car result))
      (let ((text (cdr result)) style)
        (when (string-match "^IndentWidth:[[:space:]]*\\([0-9]+\\)" text)
          (setq style (plist-put style :indent-width
                                 (string-to-number (match-string 1 text)))))
        (when (string-match "^TabWidth:[[:space:]]*\\([0-9]+\\)" text)
          (setq style (plist-put style :tab-width
                                 (string-to-number (match-string 1 text)))))
        (when (string-match "^UseTab:[[:space:]]*\\([^[:space:]]+\\)" text)
          (setq style
                (plist-put
                 style :indent-tabs-mode
                 (not (member (downcase (match-string 1 text))
                              '("never" "false"))))))
        style))))

(defun style-policy--rustfmt-style (config)
  "Read basic indentation settings from rustfmt CONFIG."
  (let ((style (list :indent-tabs-mode nil :indent-width 4 :tab-width 4)))
    (when (file-readable-p config)
      (with-temp-buffer
        (insert-file-contents config)
        (when (re-search-forward
               "^[[:space:]]*hard_tabs[[:space:]]*=[[:space:]]*\\(true\\|false\\)"
               nil t)
          (setq style (plist-put style :indent-tabs-mode
                                 (equal (match-string 1) "true"))))
        (goto-char (point-min))
        (when (re-search-forward
               "^[[:space:]]*tab_spaces[[:space:]]*=[[:space:]]*\\([0-9]+\\)"
               nil t)
          (let ((width (string-to-number (match-string 1))))
            (setq style (plist-put style :indent-width width))
            (setq style (plist-put style :tab-width width))))))
    style))

(defun style-policy--stylua-style (config)
  "Read explicit indentation settings from StyLua CONFIG."
  (when (file-readable-p config)
    (with-temp-buffer
      (insert-file-contents config)
      (let (style)
        (when (re-search-forward
               "^[[:space:]]*indent_type[[:space:]]*=[[:space:]]*[\"']?\\(Tabs\\|Spaces\\)[\"']?"
               nil t)
          (setq style
                (plist-put style :indent-tabs-mode
                           (equal (downcase (match-string 1)) "tabs"))))
        (goto-char (point-min))
        (when (re-search-forward
               "^[[:space:]]*indent_width[[:space:]]*=[[:space:]]*\\([0-9]+\\)"
               nil t)
          (let ((width (string-to-number (match-string 1))))
            (setq style (plist-put style :indent-width width))
            (setq style (plist-put style :tab-width width))))
        style))))

(defun style-policy--formatter-style
    (formatter config file directory editorconfig)
  "Resolve FORMATTER indentation settings for FILE from DIRECTORY.

CONFIG is the formatter-specific configuration file, when present.
EDITORCONFIG is the already resolved generic EditorConfig style."
  (pcase (style-policy--formatter-family formatter)
    ('prettier (and config (style-policy--prettier-style file directory)))
    ('clang-format
     (and config (style-policy--clang-format-style file directory)))
    ('black '(:indent-tabs-mode nil :indent-width 4 :tab-width 4))
    ('ruff '(:indent-tabs-mode nil :indent-width 4 :tab-width 4))
    ('isort nil)
    ('rustfmt (and config (style-policy--rustfmt-style config)))
    ('gofmt '(:indent-tabs-mode t :indent-width 8 :tab-width 8))
    ('shfmt
     (or editorconfig
         '(:indent-tabs-mode t :indent-width 8 :tab-width 8)))
    ('stylua (and config (style-policy--stylua-style config)))
    ('nixfmt '(:indent-tabs-mode nil :indent-width 2 :tab-width 2))
    (_ nil)))

(defun style-policy--principal-formatter (formatters)
  "Return the formatter that best represents indentation in FORMATTERS.

Prefer a formatter with an indentation-style adapter.  If none has one,
return the first recognized formatter, then the first formatter."
  (or (seq-find
       (lambda (formatter)
         (memq (style-policy--formatter-family formatter)
               '(prettier black ruff clang-format rustfmt gofmt shfmt
                 stylua nixfmt)))
       formatters)
      (seq-find #'style-policy--formatter-family formatters)
      (car formatters)))

(defun style-policy--explicit-buffer-override (root)
  "Return the buffer or Git override applying at ROOT."
  (if (eq style-policy-auto-format 'auto)
      (style-policy--git-override root)
    style-policy-auto-format))

(defun style-policy--discover ()
  "Discover policy inputs for the current buffer and return a decision."
  (let* ((file (expand-file-name buffer-file-name))
         (directory (file-name-directory file))
         (root (style-policy--git-root directory))
         (kind (style-policy--project-kind root))
         (properties (style-policy--editorconfig-properties))
         (editorconfig (style-policy--editorconfig-style properties))
         (observation (style-policy--observe))
         (formatters (style-policy--active-formatters))
         (formatter-statuses
          (style-policy--formatter-statuses formatters directory root))
         (formatter-results
          (mapcar
           (lambda (formatter)
             (let* ((config
                     (style-policy--formatter-config
                      formatter directory root properties))
                    (style
                     (style-policy--formatter-style
                      formatter config file directory editorconfig))
                    (status
                     (seq-find
                      (lambda (candidate)
                        (eq (plist-get candidate :formatter) formatter))
                      formatter-statuses)))
               (list :formatter formatter :config config :style style
                     :status status)))
           formatters))
         (override (style-policy--explicit-buffer-override root)))
    (style-policy--decide
     :root root :kind kind :override override :observation observation
     :editorconfig editorconfig :formatters formatters
     :formatter-results formatter-results
     :formatter-statuses formatter-statuses)))

(defun style-policy--file-local-variable-p (variable)
  "Return non-nil when VARIABLE was explicitly set by file local variables."
  (or (assq variable file-local-variables-alist)
      (and (boundp 'dir-local-variables-alist)
           (assq variable dir-local-variables-alist))))

(defun style-policy--remember-variable (variable)
  "Save the original state of VARIABLE."
  (unless (assq variable style-policy--original-variables)
    (push (list variable (local-variable-p variable)
                (and (boundp variable) (symbol-value variable)))
          style-policy--original-variables)))

(defun style-policy--set-local (variable value)
  "Set VARIABLE buffer-locally to VALUE while remembering its old state."
  (unless (style-policy--file-local-variable-p variable)
    (style-policy--remember-variable variable)
    (set (make-local-variable variable) value)))

(defun style-policy--set-policy-local (variable value)
  "Set policy-owned VARIABLE buffer-locally to VALUE.

Unlike generic style variables, integration control variables must be
overridden even when their baseline came from file or directory locals."
  (style-policy--remember-variable variable)
  (set (make-local-variable variable) value))

(defun style-policy--indent-variables ()
  "Return indentation variables applicable to the current major mode."
  (let (result)
    (dolist (entry style-policy-mode-indent-variables)
      (when (derived-mode-p (car entry))
        (let ((variables (cadr entry)))
          (setq result
                (append result (if (listp variables) variables
                                 (list variables)))))))
    (delete-dups result)))

(defun style-policy--remember-mode (mode)
  "Save the original state of MODE."
  (unless (assq mode style-policy--original-modes)
    (push (cons mode (and (boundp mode) (symbol-value mode)))
          style-policy--original-modes)))

(defun style-policy--set-mode (mode enabled)
  "Set minor MODE according to ENABLED while remembering its old state."
  (when (and (fboundp mode)
             (not (style-policy--file-local-variable-p mode)))
    (style-policy--remember-mode mode)
    (funcall mode (if enabled 1 -1))))

(defun style-policy--capture-baseline ()
  "Capture style settings before style-policy changes the current buffer."
  (setq style-policy--original-variables nil
        style-policy--original-modes nil)
  (dolist (variable
           (append '(indent-tabs-mode tab-width)
                   (style-policy--indent-variables)
                   (and (boundp 'apheleia-formatter)
                        '(apheleia-formatter))
                   (and (boundp 'apheleia-formatters-respect-indent-level)
                        '(apheleia-formatters-respect-indent-level))))
    (style-policy--remember-variable variable))
  (when (and style-policy-enable-ws-butler
             (fboundp 'ws-butler-mode))
    (style-policy--remember-mode 'ws-butler-mode))
  (when (and style-policy-enable-apheleia
             (fboundp 'apheleia-mode))
    (style-policy--remember-mode 'apheleia-mode))
  (when (and style-policy-enable-aggressive-indent
             (style-policy--aggressive-indent-applicable-p)
             (fboundp 'aggressive-indent-mode))
    (style-policy--remember-mode 'aggressive-indent-mode))
  (setq style-policy--baseline-captured t))

(defun style-policy--aggressive-indent-applicable-p ()
  "Return non-nil when aggressive-indent is governed in this buffer."
  (seq-some #'derived-mode-p style-policy-aggressive-indent-modes))

(defun style-policy--apply-decision (decision)
  "Apply style-policy DECISION to the current buffer."
  (let ((style-policy--applying t)
        (width (style-policy-decision-indent-width decision))
        (tab-width-value (style-policy-decision-tab-width decision)))
    (when (alist-get 'indent-tabs-mode
                     (style-policy-decision-indent-sources decision))
      (style-policy--set-local
       'indent-tabs-mode (style-policy-decision-indent-tabs-mode decision)))
    (when width
      (dolist (variable (style-policy--indent-variables))
        (when (boundp variable)
          (style-policy--set-local variable width))))
    (when tab-width-value
      (style-policy--set-local 'tab-width tab-width-value))
    (when (and style-policy-enable-ws-butler
               (fboundp 'ws-butler-mode))
      (style-policy--set-mode
       'ws-butler-mode
       (style-policy-decision-trim-trailing-whitespace decision)))
    (when (and style-policy-enable-apheleia
               (fboundp 'apheleia-mode))
      (when (boundp 'apheleia-formatter)
        (let ((effective
               (style-policy-decision-effective-formatters decision)))
          (style-policy--set-policy-local
           'apheleia-formatter
           (if (and effective (null (cdr effective)))
               (car effective)
             effective))))
      (when (boundp 'apheleia-formatters-respect-indent-level)
        (style-policy--set-local
         'apheleia-formatters-respect-indent-level
         (not (style-policy-decision-formatter-config decision))))
      (style-policy--set-mode
       'apheleia-mode
       (and (style-policy-decision-auto-format decision)
            (not (bound-and-true-p apheleia-inhibit))
            (not (and (boundp 'apheleia-inhibit-functions)
                      (run-hook-with-args-until-success
                       'apheleia-inhibit-functions))))))
    (when (and style-policy-enable-aggressive-indent
               (style-policy--aggressive-indent-applicable-p)
               (fboundp 'aggressive-indent-mode))
      (style-policy--set-mode
       'aggressive-indent-mode
       (style-policy-decision-auto-format decision)))))

(defun style-policy--restore-baseline ()
  "Restore style settings captured when style-policy was enabled.

This changes buffer-local settings and managed minor modes, but never buffer
contents.  The captured baseline remains available for another application."
  (let ((style-policy--applying t))
    (dolist (entry style-policy--original-variables)
      (pcase-let ((`(,variable ,was-local ,value) entry))
        (if was-local
            (set (make-local-variable variable) value)
          (kill-local-variable variable))))
    (dolist (entry style-policy--original-modes)
      (when (fboundp (car entry))
        (funcall (car entry) (if (cdr entry) 1 -1))))
    (setq style-policy-current-decision nil)))

(defun style-policy--forget-baseline ()
  "Forget the style settings captured for the current buffer."
  (setq style-policy--original-variables nil
        style-policy--original-modes nil
        style-policy--baseline-captured nil))

(defun style-policy--restore ()
  "Restore and forget state saved before style-policy changed it."
  (style-policy--restore-baseline)
  (style-policy--forget-baseline))

;;;###autoload
(defun style-policy-refresh ()
  "Recompute and apply style policy for the current buffer."
  (interactive)
  (when (and buffer-file-name
             (not (file-remote-p buffer-file-name))
             (not style-policy--applying))
    (unless style-policy--baseline-captured
      (style-policy--capture-baseline))
    (style-policy--restore-baseline)
    (condition-case error-data
        (let ((decision (style-policy--discover)))
          (style-policy--apply-decision decision)
          (setq style-policy-current-decision decision))
      (error
       (style-policy--restore-baseline)
       (signal (car error-data) (cdr error-data))))
    (when (called-interactively-p 'interactive)
      (message "style-policy: %s (%s)"
               (if (style-policy-decision-auto-format
                    style-policy-current-decision)
                   "automatic formatting enabled"
                 "automatic formatting disabled")
               (style-policy-decision-reason
                style-policy-current-decision)))
    style-policy-current-decision))

(defun style-policy--after-editorconfig (&rest _properties)
  "Run after EditorConfig application to reapply style-policy."
  (when (bound-and-true-p style-policy-buffer-mode)
    (style-policy-refresh)))

(defun style-policy--apheleia-inhibit-p ()
  "Prevent global Apheleia from contradicting the current decision."
  (and style-policy-enable-apheleia
       (bound-and-true-p style-policy-buffer-mode)
       style-policy-current-decision
       (not (style-policy-decision-auto-format
             style-policy-current-decision))))

(defun style-policy--adjust-apheleia-formatters ()
  "Align safe built-in Apheleia commands with configuration discovery."
  (when (and style-policy-adjust-apheleia-stylua-command
             (boundp 'apheleia-formatters)
             (equal (alist-get 'stylua apheleia-formatters)
                    '("stylua" "-"))
             (null style-policy--original-apheleia-stylua-command))
    (setq style-policy--original-apheleia-stylua-command
          (cons t (copy-tree (alist-get 'stylua apheleia-formatters))))
    (setf (alist-get 'stylua apheleia-formatters)
          '("stylua" "--search-parent-directories"
            "--stdin-filepath" filepath "-"))))

(defun style-policy--restore-apheleia-formatters ()
  "Restore Apheleia command definitions changed by style-policy."
  (when (and (boundp 'apheleia-formatters)
             (car-safe style-policy--original-apheleia-stylua-command))
    (setf (alist-get 'stylua apheleia-formatters)
          (cdr style-policy--original-apheleia-stylua-command))
    (setq style-policy--original-apheleia-stylua-command nil)))

(defun style-policy--load-integrations ()
  "Load optional integration packages and register their hooks."
  (when style-policy-enable-editorconfig
    (when (require 'editorconfig nil t)
      (add-hook 'editorconfig-after-apply-functions
                #'style-policy--after-editorconfig)
      (unless (bound-and-true-p editorconfig-mode)
        (setq style-policy--enabled-editorconfig t)
        (editorconfig-mode 1))))
  (require 'dtrt-indent nil t)
  (when style-policy-enable-ws-butler (require 'ws-butler nil t))
  (when style-policy-enable-apheleia
    (when (require 'apheleia nil t)
      (style-policy--adjust-apheleia-formatters))
    (when (boundp 'apheleia-inhibit-functions)
      (add-hook 'apheleia-inhibit-functions
                #'style-policy--apheleia-inhibit-p)))
  (when style-policy-enable-aggressive-indent
    (require 'aggressive-indent nil t)))

(defun style-policy--unload-integrations ()
  "Remove hooks and global state installed for optional integrations."
  (style-policy--restore-apheleia-formatters)
  (when (boundp 'editorconfig-after-apply-functions)
    (remove-hook 'editorconfig-after-apply-functions
                 #'style-policy--after-editorconfig))
  (when (boundp 'apheleia-inhibit-functions)
    (remove-hook 'apheleia-inhibit-functions
                 #'style-policy--apheleia-inhibit-p))
  (when (and style-policy--enabled-editorconfig
             (fboundp 'editorconfig-mode))
    (editorconfig-mode -1)
    (setq style-policy--enabled-editorconfig nil)))

(defun style-policy--turn-on ()
  "Enable `style-policy-buffer-mode' in an applicable buffer."
  (when (and buffer-file-name
             (not (file-remote-p buffer-file-name))
             (or (derived-mode-p 'prog-mode)
                 (derived-mode-p 'text-mode)))
    (style-policy-buffer-mode 1)))

;;;###autoload
(define-minor-mode style-policy-buffer-mode
  "Apply context-aware style policy to the current buffer."
  :lighter " StylePolicy"
  (if style-policy-buffer-mode
      (progn
        ;; Globalized minor modes may request activation more than once.
        ;; Preserve the original baseline until an actual disable/enable cycle.
        (unless style-policy--baseline-captured
          (style-policy--capture-baseline))
        (style-policy-refresh))
    (style-policy--restore)))

;;;###autoload
(define-globalized-minor-mode style-policy-mode
  style-policy-buffer-mode style-policy--turn-on
  :group 'style-policy
  (if style-policy-mode
      (progn
        (style-policy--load-integrations)
        (dolist (buffer (buffer-list))
          (with-current-buffer buffer (style-policy--turn-on))))
    (style-policy--unload-integrations)))

;;;###autoload
(defun style-policy-explain ()
  "Display the current buffer's style-policy inputs and decision."
  (interactive)
  (unless style-policy-current-decision
    (style-policy-refresh))
  (if (not style-policy-current-decision)
      (user-error "Style-policy does not apply to this buffer")
    (let ((decision style-policy-current-decision))
      (with-help-window "*style-policy*"
        (princ (format "style-policy decision for %s\n\n"
                       (or buffer-file-name (buffer-name))))
        (princ (format "Project kind:       %s\n"
                       (style-policy-decision-kind decision)))
        (princ (format "Project root:       %s\n"
                       (or (style-policy-decision-root decision) "none")))
        (princ (format "Override:           %s\n"
                       (style-policy-decision-override decision)))
        (princ (format "Configured pipeline:%s\n"
                       (if-let
                           ((formatters
                             (style-policy-decision-formatters decision)))
                           (format " %s"
                                   (mapconcat #'symbol-name formatters " -> "))
                         " none")))
        (princ (format "Effective pipeline: %s\n"
                       (if-let
                           ((formatters
                             (style-policy-decision-effective-formatters
                              decision)))
                           (mapconcat #'symbol-name formatters " -> ")
                         "none")))
        (princ (format "Formatter:          %s\n"
                       (or (style-policy-decision-formatter decision) "none")))
        (princ (format "Formatter config:   %s\n"
                       (or (style-policy-decision-formatter-config decision)
                           "none")))
        (princ (format "Formatter status:   %S\n"
                       (or (style-policy-decision-formatter-statuses decision)
                           "none")))
        (princ (format "Auto-format:        %s\n"
                       (if (style-policy-decision-auto-format decision)
                           "enabled" "disabled")))
        (princ (format "Reason:             %s\n"
                       (style-policy-decision-reason decision)))
        (princ (format "Indent with tabs:   %S\n"
                       (style-policy-decision-indent-tabs-mode decision)))
        (princ (format "Indent width:       %S\n"
                       (style-policy-decision-indent-width decision)))
        (princ (format "Tab display width:  %S\n"
                       (style-policy-decision-tab-width decision)))
        (princ (format "Indent sources:     %S\n\n"
                       (style-policy-decision-indent-sources decision)))
        (princ "Observation:\n")
        (pp (style-policy-decision-observation decision))
        (princ "\nEditorConfig:\n")
        (pp (style-policy-decision-editorconfig decision))
        (princ "\nFormatter style:\n")
        (pp (style-policy-decision-formatter-style decision))
        (princ "\nFormatter pipeline details:\n")
        (pp (style-policy-decision-formatter-results decision))
        (princ "\nConflicts:\n")
        (pp (style-policy-decision-conflicts decision))))))

(provide 'style-policy)
;;; style-policy.el ends here

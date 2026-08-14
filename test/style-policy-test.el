;;; style-policy-test.el --- Tests for style-policy -*- lexical-binding: t; -*-

(require 'ert)
(require 'style-policy)

(defconst style-policy-test--observed-two-spaces
  '(:reliable t :indent-tabs-mode nil :indent-width 2
    :confidence 1.0 :relevant-lines 50))

(defconst style-policy-test--observed-four-spaces
  '(:reliable t :indent-tabs-mode nil :indent-width 4
    :confidence 1.0 :relevant-lines 50))

(ert-deftest style-policy-loads-required-integrations ()
  (dolist (feature '(apheleia editorconfig ws-butler))
    (should (featurep feature))))

(ert-deftest style-policy-selects-internal-indentation-for-zsh ()
  (with-temp-buffer
    (sh-mode)
    (sh-set-shell "zsh")
    (let ((apheleia-mode-alist nil)
          (style-policy-enable-apheleia t))
      (setq-local apheleia-formatter nil)
      (should (equal (style-policy--active-formatters)
                     '(style-policy-shell-indent))))))

(ert-deftest style-policy-does-not-force-zsh-indentation-on-other-shells ()
  (with-temp-buffer
    (sh-mode)
    (sh-set-shell "bash")
    (let ((apheleia-mode-alist nil)
          (style-policy-enable-apheleia t))
      (setq-local apheleia-formatter nil)
      (should-not (style-policy--active-formatters)))))

(ert-deftest style-policy-shell-indentation-formatter-preserves-buffer-style ()
  (let ((source (generate-new-buffer " *style-policy-shell-source*"))
        (scratch (generate-new-buffer " *style-policy-shell-scratch*"))
        callback-error
        callback-called)
    (unwind-protect
        (progn
          (with-current-buffer source
            (sh-mode)
            (sh-set-shell "zsh")
            (setq-local indent-tabs-mode nil
                        sh-basic-offset 2))
          (with-current-buffer scratch
            (insert "if true; then\necho value\nfi\n"))
          (style-policy--apheleia-indent-shell-buffer
           :buffer source
           :scratch scratch
           :callback
           (lambda (&optional error-data)
             (setq callback-called t
                   callback-error error-data)))
          (should callback-called)
          (should-not callback-error)
          (with-current-buffer scratch
            (should (equal (buffer-string)
                           "if true; then\n  echo value\nfi\n"))))
      (kill-buffer source)
      (kill-buffer scratch))))

(ert-deftest style-policy-external-without-formatter-config-is-safe ()
  (let ((decision
         (style-policy--decide
          :root "/repo/" :kind 'external
          :observation style-policy-test--observed-two-spaces
          :editorconfig '(:indent-tabs-mode nil :indent-width 2)
          :formatter 'prettier :formatter-config nil
          :formatter-style '(:indent-tabs-mode nil :indent-width 2))))
    (should-not (style-policy-decision-auto-format decision))
    (should (eq (style-policy-decision-reason decision)
                'external-project-without-formatter-config))))

(ert-deftest style-policy-external-with-matching-formatter-config-formats ()
  (let ((decision
         (style-policy--decide
          :root "/repo/" :kind 'external
          :observation style-policy-test--observed-two-spaces
          :editorconfig '(:indent-tabs-mode nil :indent-width 2)
          :formatter 'prettier :formatter-config "/repo/.prettierrc"
          :formatter-style '(:indent-tabs-mode nil :indent-width 2))))
    (should (style-policy-decision-auto-format decision))
    (should (eq (style-policy-decision-reason decision)
                'external-project-with-formatter-config))))

(ert-deftest style-policy-external-formatter-conflict-inhibits-formatting ()
  (let ((decision
         (style-policy--decide
          :root "/repo/" :kind 'external
          :observation style-policy-test--observed-four-spaces
          :editorconfig '(:indent-tabs-mode nil :indent-width 2)
          :formatter 'prettier :formatter-config "/repo/.prettierrc"
          :formatter-style '(:indent-tabs-mode nil :indent-width 2))))
    (should-not (style-policy-decision-auto-format decision))
    (should (= (style-policy-decision-indent-width decision) 4))
    (should (eq (alist-get 'indent-width
                           (style-policy-decision-indent-sources decision))
                'observation))
    (should (eq (style-policy-decision-reason decision)
                'formatter-conflicts-with-existing-code))))

(ert-deftest style-policy-external-pipeline-keeps-project-configured-steps ()
  (let* ((isort-status
          '(:formatter isort :command "isort" :available nil))
         (black-status
          '(:formatter black :command "black" :available t))
         (decision
          (style-policy--decide
           :kind 'external
           :observation style-policy-test--observed-two-spaces
           :formatters '(isort black)
           :formatter-results
           `((:formatter isort :config nil :style nil
              :status ,isort-status)
             (:formatter black :config "/repo/pyproject.toml"
              :style (:indent-tabs-mode nil :indent-width 2)
              :status ,black-status))
           :formatter-statuses (list isort-status black-status))))
    (should (style-policy-decision-auto-format decision))
    (should (equal (style-policy-decision-effective-formatters decision)
                   '(black)))
    (should (eq (style-policy-decision-formatter decision) 'black))
    ;; An unavailable formatter does not inhibit the pipeline after policy has
    ;; excluded it for lack of project configuration.
    (should (eq (style-policy-decision-reason decision)
                'external-project-with-formatter-config))
    (let ((isort-result
           (car (style-policy-decision-formatter-results decision))))
      (should-not (plist-get isort-result :included))
      (should (eq (plist-get isort-result :reason)
                  'no-applicable-project-configuration)))))

(ert-deftest style-policy-external-pipeline-removes-only-conflicting-step ()
  (let ((decision
         (style-policy--decide
          :kind 'external
          :observation style-policy-test--observed-four-spaces
          :formatters '(isort black)
          :formatter-results
          '((:formatter isort :config "/repo/.isort.cfg" :style nil
             :status (:formatter isort :available t))
            (:formatter black :config "/repo/pyproject.toml"
             :style (:indent-tabs-mode nil :indent-width 2)
             :status (:formatter black :available t))))))
    (should (style-policy-decision-auto-format decision))
    (should (equal (style-policy-decision-effective-formatters decision)
                   '(isort)))
    (should (= (style-policy-decision-indent-width decision) 4))
    (should (eq
             (plist-get
              (cadr (style-policy-decision-formatter-results decision))
              :reason)
             'conflicts-with-existing-code))))

(ert-deftest style-policy-owned-and-explicit-pipelines-are-not-filtered ()
  (let ((results
         '((:formatter isort :config nil :style nil)
           (:formatter black :config nil
            :style (:indent-tabs-mode nil :indent-width 4)))))
    (dolist (decision
             (list
              (style-policy--decide
               :kind 'owned :formatters '(isort black)
               :formatter-results results)
              (style-policy--decide
               :kind 'external :override t :formatters '(isort black)
               :formatter-results results)))
      (should (equal (style-policy-decision-effective-formatters decision)
                     '(isort black))))))

(ert-deftest style-policy-owned-project-prefers-formatter ()
  (let ((decision
         (style-policy--decide
          :root "/repo/" :kind 'owned
          :observation style-policy-test--observed-four-spaces
          :editorconfig '(:indent-tabs-mode nil :indent-width 4)
          :formatter 'prettier :formatter-config "/repo/.prettierrc"
          :formatter-style '(:indent-tabs-mode nil :indent-width 2))))
    (should (style-policy-decision-auto-format decision))
    (should (= (style-policy-decision-indent-width decision) 2))
    (should (eq (alist-get 'indent-width
                           (style-policy-decision-indent-sources decision))
                'formatter))))

(ert-deftest style-policy-non-vcs-formats-by-default ()
  (let ((decision
         (style-policy--decide
          :kind 'non-vcs :observation nil :editorconfig nil)))
    (should (style-policy-decision-auto-format decision))
    (should (eq (style-policy-decision-reason decision) 'outside-git))))

(ert-deftest style-policy-explicit-overrides-win ()
  (let ((off
         (style-policy--decide
          :kind 'owned :override nil
          :formatter 'prettier :formatter-config "/repo/.prettierrc"))
        (on
         (style-policy--decide
          :kind 'external :override t :formatter nil :formatter-config nil)))
    (should-not (style-policy-decision-auto-format off))
    (should (eq (style-policy-decision-reason off) 'explicitly-disabled))
    (should (style-policy-decision-auto-format on))
    (should (eq (style-policy-decision-reason on) 'explicitly-enabled))))

(ert-deftest style-policy-auto-format-override-does-not-change-indentation-source ()
  (let ((decision
         (style-policy--decide
          :kind 'external :override t
          :observation style-policy-test--observed-four-spaces
          :formatters '(black)
          :formatter-results
          '((:formatter black :config nil
             :style (:indent-tabs-mode nil :indent-width 2))))))
    (should (style-policy-decision-auto-format decision))
    (should (= (style-policy-decision-indent-width decision) 4))
    (should (eq (alist-get
                 'indent-width
                 (style-policy-decision-indent-sources decision))
                'observation))))

(ert-deftest style-policy-unavailable-formatter-disables-automatic-formatting ()
  (let ((decision
         (style-policy--decide
          :kind 'owned :override t :formatter 'black
          :formatter-statuses
          '((:formatter black :command "black" :available nil)))))
    (should-not (style-policy-decision-auto-format decision))
    (should (eq (style-policy-decision-reason decision)
                'formatter-unavailable))))

(ert-deftest style-policy-reports-missing-formatter-command ()
  (let ((apheleia-formatters '((black . ("black" "-")))))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (&rest _) nil)))
      (let ((status (style-policy--formatter-status
                     'black "/repo/" "/repo/")))
        (should (equal (plist-get status :command) "black"))
        (should-not (plist-get status :available))))))

(ert-deftest style-policy-observation-wins-over-editorconfig ()
  (let ((decision
         (style-policy--decide
          :kind 'external
          :observation style-policy-test--observed-four-spaces
          :editorconfig '(:indent-tabs-mode nil :indent-width 2))))
    (should (= (style-policy-decision-indent-width decision) 4))
    (should (equal (style-policy-decision-conflicts decision)
                   '((:between observation editorconfig
                      :property :indent-width))))))

(ert-deftest style-policy-unreliable-observation-falls-back ()
  (let ((decision
         (style-policy--decide
          :kind 'external
          :observation '(:reliable nil :indent-width 8)
          :editorconfig '(:indent-tabs-mode nil :indent-width 4)
          :formatter 'black :formatter-config "/repo/pyproject.toml"
          :formatter-style '(:indent-tabs-mode nil :indent-width 4))))
    (should (= (style-policy-decision-indent-width decision) 4))
    (should (eq (alist-get 'indent-width
                           (style-policy-decision-indent-sources decision))
                'formatter))))

(ert-deftest style-policy-editorconfig-preserves-explicit-false ()
  (let* ((properties (make-hash-table))
         style)
    (puthash 'indent_style "space" properties)
    (puthash 'indent_size "2" properties)
    (puthash 'trim_trailing_whitespace "false" properties)
    (setq style (style-policy--editorconfig-style properties))
    (should (style-policy--plist-has-p style :indent-tabs-mode))
    (should-not (plist-get style :indent-tabs-mode))
    (should (= (plist-get style :indent-width) 2))
    (should-not (plist-get style :trim-trailing-whitespace))))

(ert-deftest style-policy-editorconfig-indent-size-tab-uses-tab-width ()
  (let ((properties (make-hash-table)))
    (puthash "indent_style" "tab" properties)
    (puthash "indent_size" "tab" properties)
    (puthash "tab_width" "8" properties)
    (let ((style (style-policy--editorconfig-style properties)))
      (should (plist-get style :indent-tabs-mode))
      (should (= (plist-get style :indent-width) 8))
      (should (= (plist-get style :tab-width) 8)))))

(ert-deftest style-policy-does-not-dynamically-rebind-tab-width ()
  (let ((tab-width 8)
        (positive-number (symbol-function 'style-policy--positive-number))
        (make-decision (symbol-function 'style-policy--make-decision))
        (properties (make-hash-table :test #'equal)))
    (puthash 'indent_style "tab" properties)
    (puthash 'indent_size "4" properties)
    (puthash 'tab_width "8" properties)
    (cl-letf (((symbol-function 'style-policy--positive-number)
               (lambda (value)
                 (should (integerp tab-width))
                 (funcall positive-number value)))
              ((symbol-function 'style-policy--make-decision)
               (lambda (&rest arguments)
                 (should (integerp tab-width))
                 (apply make-decision arguments))))
      (let ((editorconfig (style-policy--editorconfig-style properties)))
        (style-policy--decide
         :kind 'external
         :editorconfig editorconfig
         :formatter 'clang-format)))))

(ert-deftest style-policy-prettier-defaults-and-false-are-preserved ()
  (let ((object (make-hash-table)))
    (puthash "useTabs" :false object)
    (let ((style (style-policy--json-object-style object)))
      (should-not (plist-get style :indent-tabs-mode))
      (should (= (plist-get style :indent-width) 2)))))

(ert-deftest style-policy-prettier-resolves-global-package-from-executable ()
  (unless (and (executable-find style-policy-prettier-node-program)
               (executable-find "prettier"))
    (ert-skip "Node and global Prettier are required"))
  (let ((directory (make-temp-file "style-policy-prettier" t)))
    (unwind-protect
        (let ((file (expand-file-name "example.js" directory)))
          (with-temp-file (expand-file-name ".prettierrc" directory)
            (insert "{\"useTabs\": true, \"tabWidth\": 3}\n"))
          (with-temp-file file (insert "const value = 1;\n"))
          (let ((style (style-policy--prettier-style file directory)))
            (should (plist-get style :indent-tabs-mode))
            (should (= (plist-get style :indent-width) 3))))
      (delete-directory directory t))))

(ert-deftest style-policy-stylua-reads-explicit-indentation ()
  (let ((config (make-temp-file "style-policy-stylua" nil ".toml")))
    (unwind-protect
        (progn
          (with-temp-file config
            (insert "indent_type = \"Spaces\"\nindent_width = 3\n"))
          (let ((style (style-policy--stylua-style config)))
            (should-not (plist-get style :indent-tabs-mode))
            (should (= (plist-get style :indent-width) 3))
            (should (= (plist-get style :tab-width) 3))))
      (delete-file config))))

(ert-deftest style-policy-adjusts-only-default-stylua-command ()
  (let ((was-bound (boundp 'apheleia-formatters))
        (old-value (and (boundp 'apheleia-formatters)
                        (symbol-value 'apheleia-formatters))))
    (unwind-protect
        (progn
          (set 'apheleia-formatters '((stylua . ("stylua" "-"))))
          (setq style-policy--original-apheleia-stylua-command nil)
          (style-policy--adjust-apheleia-formatters)
          (should (equal
                   (alist-get 'stylua (symbol-value 'apheleia-formatters))
                   '("stylua" "--search-parent-directories"
                     "--stdin-filepath" filepath "-")))
          (style-policy--restore-apheleia-formatters)
          (should (equal
                   (alist-get 'stylua (symbol-value 'apheleia-formatters))
                   '("stylua" "-")))
          (set 'apheleia-formatters
               '((stylua . ("stylua" "--config-path"
                            "/custom/stylua.toml" "-"))))
          (style-policy--adjust-apheleia-formatters)
          (should (equal
                   (alist-get 'stylua (symbol-value 'apheleia-formatters))
                   '("stylua" "--config-path" "/custom/stylua.toml" "-"))))
      (setq style-policy--original-apheleia-stylua-command nil)
      (if was-bound
          (set 'apheleia-formatters old-value)
        (makunbound 'apheleia-formatters)))))

(ert-deftest style-policy-shfmt-requires-specific-editorconfig-option ()
  (let ((directory (make-temp-file "style-policy-shfmt" t)))
    (unwind-protect
        (let ((config (expand-file-name ".editorconfig" directory))
              (properties (make-hash-table :test #'equal)))
          (with-temp-file config
            (insert "[*.sh]\nindent_style = space\nindent_size = 2\n"))
          (should-not (style-policy--formatter-config
                       'shfmt directory directory properties))
          (with-temp-file config
            (insert "[*.sh]\nindent_size = 2\nbinary_next_line = true\n"))
          ;; A property in the file does not authorize shfmt unless the
          ;; EditorConfig resolver says it applies to the current buffer.
          (should-not (style-policy--formatter-config
                       'shfmt directory directory properties))
          (puthash "binary_next_line" "true" properties)
          (should (equal (style-policy--formatter-config
                          'shfmt directory directory properties)
                         config)))
      (delete-directory directory t))))

(ert-deftest style-policy-prettier-dependency-is-not-configuration ()
  (let ((directory (make-temp-file "style-policy-prettier-config" t)))
    (unwind-protect
        (let ((package (expand-file-name "package.json" directory)))
          (with-temp-file package
            (insert "{\"devDependencies\":{\"prettier\":\"^3.0.0\"}}\n"))
          (should-not
           (style-policy--formatter-config 'prettier directory directory))
          (with-temp-file package
            (insert "{\"prettier\":{\"tabWidth\":2},"
                    "\"devDependencies\":{\"prettier\":\"^3.0.0\"}}\n"))
          (should (equal
                   (style-policy--formatter-config
                    'prettier directory directory)
                   package)))
      (delete-directory directory t))))

(ert-deftest style-policy-prettier-uses-nearest-config-of-any-kind ()
  (let ((root (make-temp-file "style-policy-prettier-root" t)))
    (unwind-protect
        (let* ((child (expand-file-name "child" root))
               (parent-config (expand-file-name ".prettierrc" root))
               (package (expand-file-name "package.json" child)))
          (make-directory child)
          (with-temp-file parent-config (insert "{}\n"))
          (with-temp-file package (insert "{\"prettier\":{}}\n"))
          (should (equal
                   (style-policy--formatter-config 'prettier child root)
                   package)))
      (delete-directory root t))))

(ert-deftest style-policy-finds-applicable-isort-config ()
  (let ((root (make-temp-file "style-policy-isort-root" t)))
    (unwind-protect
        (let* ((child (expand-file-name "child" root))
               (pyproject (expand-file-name "pyproject.toml" child))
               (parent-config (expand-file-name ".isort.cfg" root)))
          (make-directory child)
          (with-temp-file parent-config (insert "[settings]\nprofile=black\n"))
          (with-temp-file pyproject
            (insert "[project]\nname = \"example\"\n"))
          (should (equal
                   (style-policy--formatter-config 'isort child root)
                   parent-config))
          (with-temp-file pyproject
            (insert "[tool.isort]\nprofile = \"black\"\n"))
          (should (equal
                   (style-policy--formatter-config 'isort child root)
                   pyproject)))
      (delete-directory root t))))

(ert-deftest style-policy-finds-explicit-formatter-configs ()
  (let ((root (make-temp-file "style-policy-formatter-configs" t)))
    (unwind-protect
        (let ((cases
               '((biome "biome.jsonc")
                 (dprint ".dprint.json")
                 (taplo ".taplo.toml")
                 (rubocop ".rubocop.yml")
                 (mix-format ".formatter.exs"))))
          (dolist (case cases)
            (let* ((formatter (car case))
                   (config (expand-file-name (cadr case) root)))
              (with-temp-file config (insert "{}\n"))
              (should
               (equal
                (style-policy--formatter-config formatter root root)
                config))
              (delete-file config))))
      (delete-directory root t))))

(ert-deftest style-policy-new-formatter-adapters-have-fallback-programs ()
  (dolist (case '((biome . "biome")
                  (dprint . "dprint")
                  (taplo . "taplo")
                  (rubocop . "rubocop")
                  (mix-format . "mix")))
    (should (equal (style-policy--fallback-formatter-program (car case))
                   (cdr case)))))

(ert-deftest style-policy-nixfmt-has-fixed-indentation-style ()
  (should (equal
           (style-policy--formatter-style
            'nixfmt nil "/repo/example.nix" "/repo/" nil)
           '(:indent-tabs-mode nil :indent-width 2 :tab-width 2))))

(ert-deftest style-policy-remote-owner-parsing ()
  (should (equal (style-policy--remote-owner
                  "git@github.com:matoi/emacs-style-policy.git")
                 "matoi"))
  (should (equal (style-policy--remote-owner
                  "https://github.com/matoi/emacs-style-policy.git")
                 "matoi")))

(ert-deftest style-policy-principal-formatter-skips-unrecognized-pipeline-step ()
  (should (eq (style-policy--principal-formatter '(isort black)) 'black)))

(ert-deftest style-policy-finds-only-applicable-python-config ()
  (let ((directory (make-temp-file "style-policy-test" t)))
    (unwind-protect
        (let ((pyproject (expand-file-name "pyproject.toml" directory)))
          (with-temp-file pyproject
            (insert "[project]\nname = \"example\"\n"))
          (should-not
           (style-policy--formatter-config 'black directory directory))
          (with-temp-file pyproject
            (insert "[tool.black]\nline-length = 88\n"))
          (should (equal
                   (style-policy--formatter-config
                    'black directory directory)
                   pyproject)))
      (delete-directory directory t))))

(ert-deftest style-policy-dtrt-observer-requires-strong-evidence ()
  (with-temp-buffer
    (js-mode)
    (dotimes (_ 10)
      (insert "  first\n    second\n"))
    (let ((observation (style-policy--dtrt-observation)))
      (should (plist-get observation :reliable))
      (should (= (plist-get observation :indent-width) 2))
      (should (eq (plist-get observation :engine) 'dtrt-indent))
      (should-not (plist-get observation :indent-tabs-mode))))
  (with-temp-buffer
    (js-mode)
    (insert "  only-one-line\n")
    (let ((observation (style-policy--dtrt-observation)))
      (should-not (plist-get observation :reliable))
      (should (stringp (plist-get observation :rejection))))))

(ert-deftest style-policy-does-not-override-explicit-indentation-variable ()
  (with-temp-buffer
    (js-mode)
    (setq-local js-indent-level 7)
    (setq file-local-variables-alist '((js-indent-level . 7)))
    (let ((style-policy-enable-ws-butler nil)
          (style-policy-enable-apheleia nil)
          (style-policy-enable-aggressive-indent nil)
          (decision
           (style-policy--decide
            :kind 'non-vcs
            :observation style-policy-test--observed-two-spaces)))
      (style-policy--apply-decision decision)
      (should (= js-indent-level 7)))))

(ert-deftest style-policy-applies-effective-apheleia-pipeline-buffer-locally ()
  (with-temp-buffer
    (js-mode)
    (setq-local apheleia-formatter '(isort black))
    (setq-local apheleia-mode nil)
    (let ((style-policy-enable-ws-butler nil)
          (style-policy-enable-apheleia t)
          (style-policy-enable-aggressive-indent nil)
          (file-local-variables-alist
           '((apheleia-formatter . (isort black))))
          (decision
           (style-policy--decide
            :kind 'external
            :formatters '(isort black)
            :formatter-results
            '((:formatter isort :config nil :style nil)
              (:formatter black :config "/repo/pyproject.toml"
               :style (:indent-tabs-mode nil :indent-width 4))))))
      (cl-letf (((symbol-function 'apheleia-mode)
                 (lambda (argument)
                   (setq apheleia-mode (> argument 0)))))
        (style-policy--capture-baseline)
        (style-policy--apply-decision decision)
        (should (eq apheleia-formatter 'black))
        (should apheleia-mode)
        (style-policy--restore)
        (should (equal apheleia-formatter '(isort black)))
        (should-not apheleia-mode)))))

(ert-deftest style-policy-disabled-apheleia-integration-does-not-inhibit ()
  (with-temp-buffer
    (let ((style-policy-enable-apheleia nil)
          (style-policy-buffer-mode t)
          (style-policy-current-decision
           (style-policy--decide :kind 'external)))
      (should-not (style-policy--apheleia-inhibit-p)))))

(ert-deftest style-policy-refresh-reapplies-from-fixed-baseline ()
  (with-temp-buffer
    (js-mode)
    (setq buffer-file-name "/tmp/style-policy-refresh.js")
    (setq-local js-indent-level 7)
    (insert "const value = 1;\n")
    (let* ((style-policy-enable-ws-butler nil)
           (style-policy-enable-apheleia nil)
           (style-policy-enable-aggressive-indent nil)
           (first
            (style-policy--decide
             :kind 'owned
             :formatter-style
             '(:indent-tabs-mode nil :indent-width 2 :tab-width 2)))
           (second (style-policy--decide :kind 'owned))
           (decisions (list first first second))
           (contents (buffer-string)))
      (cl-letf (((symbol-function 'style-policy--discover)
                 (lambda () (pop decisions))))
        (style-policy-buffer-mode 1)
        (should (= js-indent-level 2))
        (should (equal (buffer-string) contents))
        ;; Repeated activation must not redefine the baseline as the currently
        ;; applied state.
        (style-policy-buffer-mode 1)
        (should (= js-indent-level 2))
        (style-policy-refresh)
        (should (= js-indent-level 7))
        (should (equal (buffer-string) contents))
        (style-policy-buffer-mode -1)
        (should (= js-indent-level 7))
        (should-not style-policy--baseline-captured)))))

(ert-deftest style-policy-refresh-failure-leaves-baseline ()
  (with-temp-buffer
    (js-mode)
    (setq buffer-file-name "/tmp/style-policy-refresh-error.js")
    (setq-local js-indent-level 7)
    (let ((style-policy-enable-ws-butler nil)
          (style-policy-enable-apheleia nil)
          (style-policy-enable-aggressive-indent nil)
          (decision
           (style-policy--decide
            :kind 'owned :formatter-style '(:indent-width 2))))
      (cl-letf (((symbol-function 'style-policy--discover)
                 (lambda () decision)))
        (style-policy-buffer-mode 1))
      (should (= js-indent-level 2))
      (cl-letf (((symbol-function 'style-policy--discover)
                 (lambda () (error "discovery failed"))))
        (should-error (style-policy-refresh)))
      (should (= js-indent-level 7))
      (should-not style-policy-current-decision)
      (style-policy-buffer-mode -1))))

(ert-deftest style-policy-explain-names-the-source-buffer ()
  (let ((help-buffer "*style-policy*"))
    (unwind-protect
        (with-temp-buffer
          (setq buffer-file-name "/tmp/example.zsh")
          (setq-local style-policy-current-decision
                      (style-policy--decide :kind 'owned))
          (save-window-excursion
            (style-policy-explain))
          (with-current-buffer help-buffer
            (goto-char (point-min))
            (should (looking-at
                     "style-policy decision for /tmp/example\\.zsh$"))))
      (when-let ((buffer (get-buffer help-buffer)))
        (kill-buffer buffer)))))

(ert-deftest style-policy-manual-format-uses-authorized-formatter ()
  (with-temp-buffer
    (let ((style-policy-current-decision
           (style-policy--make-decision
            :auto-format t
            :effective-formatters '(isort black)))
          called)
      (cl-letf (((symbol-function 'apheleia-format-buffer)
                 (lambda (formatter &optional _success-callback &rest _args)
                   (setq called formatter))))
        (style-policy-format-region-or-buffer))
      (should (equal called '(isort black))))))

(ert-deftest style-policy-manual-format-keeps-region-local ()
  (with-temp-buffer
    (insert "first\nsecond\n")
    (goto-char (point-min))
    (push-mark (line-end-position) t t)
    (let ((transient-mark-mode t)
          (style-policy-current-decision
           (style-policy--make-decision
            :auto-format t
            :effective-formatters '(black)
            :trim-trailing-whitespace t))
          formatter-called
          indented-range)
      (cl-letf (((symbol-function 'apheleia-format-buffer)
                 (lambda (&rest _args) (setq formatter-called t)))
                ((symbol-function 'indent-region)
                 (lambda (start end &rest _args)
                   (setq indented-range
                         (cons (marker-position start)
                               (marker-position end))))))
        (style-policy-format-region-or-buffer))
      (should-not formatter-called)
      (should (equal indented-range
                     (cons (point-min) (line-end-position)))))))

(ert-deftest style-policy-manual-format-honors-trailing-whitespace-policy ()
  (dolist (case '((nil . "value  \n") (t . "value\n")))
    (with-temp-buffer
      (insert "value  \n")
      (let ((style-policy-current-decision
             (style-policy--make-decision
              :trim-trailing-whitespace (car case))))
        (cl-letf (((symbol-function 'indent-region) #'ignore))
          (style-policy-format-region-or-buffer))
        (should (equal (buffer-string) (cdr case)))))))

(provide 'style-policy-test)
;;; style-policy-test.el ends here

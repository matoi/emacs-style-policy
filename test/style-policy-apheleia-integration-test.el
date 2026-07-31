;;; style-policy-apheleia-integration-test.el --- Apheleia integration tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'apheleia)
(require 'apheleia-formatters)
(require 'style-policy)

(ert-deftest style-policy-controls-real-apheleia-formatter-selection ()
  (with-temp-buffer
    (js-mode)
    (let ((apheleia-mode-alist '((js-mode . (isort black))))
          (style-policy-enable-ws-butler nil)
          (style-policy-enable-apheleia t)
          (style-policy-enable-aggressive-indent nil)
          (decision
           (style-policy--decide
            :kind 'external
            :formatters '(isort black)
            :formatter-results
            '((:formatter isort :config nil :style nil)
              (:formatter black :config "/repo/pyproject.toml"
               :style (:indent-tabs-mode nil :indent-width 4))))))
      (setq-local apheleia-formatter nil)
      (should (equal (apheleia--get-formatters) '(isort black)))
      (style-policy--capture-baseline)
      (unwind-protect
          (progn
            (style-policy--apply-decision decision)
            (should (eq apheleia-formatter 'black))
            (should (equal (apheleia--get-formatters) '(black)))
            (should apheleia-mode))
        (style-policy--restore))
      (should-not apheleia-formatter)
      (should (equal (apheleia--get-formatters) '(isort black)))
      (should-not apheleia-mode))))

(provide 'style-policy-apheleia-integration-test)
;;; style-policy-apheleia-integration-test.el ends here

;;; observation-corpus-manifest.el --- Local corpus definition -*- lexical-binding: t; -*-

;; This manifest intentionally refers to separately checked-out upstream
;; projects rather than vendoring their source.  Set STYLE_POLICY_GHQ_ROOT and
;; GOROOT when the defaults below do not match the local machine.

(let ((github-root
       (expand-file-name
        "github.com"
        (or (getenv "STYLE_POLICY_GHQ_ROOT") "~/ghq")))
      (goroot (or (getenv "GOROOT")
                  "/opt/homebrew/opt/go/libexec")))
  (list
   (list :name "C/ZMK"
         :root (expand-file-name "zmkfirmware/zmk-v0.4/app" github-root)
         :regexp "\\.[ch]\\'"
         :mode 'c-mode
         :indent-width 4
         :indent-tabs-mode nil
         :limit 1000)
   (list :name "JavaScript/ZMK docs"
         :root (expand-file-name "zmkfirmware/zmk-v0.4/docs/src" github-root)
         :regexp "\\.\\(?:js\\|jsx\\|ts\\|tsx\\|json\\)\\'"
         :mode 'js-mode
         :indent-width 2
         :indent-tabs-mode nil
         :limit 1000)
   (list :name "Python/ComfyUI"
         :root (expand-file-name "comfyanonymous/ComfyUI" github-root)
         :regexp "\\.py\\'"
         :mode 'python-mode
         :indent-width 4
         :indent-tabs-mode nil
         :limit 1000)
   (list :name "Rust/vibrato"
         :root (expand-file-name "daac-tools/vibrato" github-root)
         :regexp "\\.rs\\'"
         ;; c-mode supplies a suitable syntax table without requiring
         ;; rust-mode.  dtrt-mode selects dtrt-indent's Rust language rules.
         :mode 'c-mode
         :dtrt-mode 'rust-mode
         :indent-width 4
         :indent-tabs-mode nil
         :limit 1000)
   (list :name "Go standard library"
         :root (expand-file-name "src" goroot)
         :regexp "\\.go\\'"
         ;; The same arrangement keeps the corpus runnable without a
         ;; tree-sitter Go grammar in the batch Emacs installation.
         :mode 'c-mode
         :dtrt-mode 'go-ts-mode
         :indent-width 8
         :indent-tabs-mode t
         :limit 1000)))

;;; observation-corpus-manifest.el ends here

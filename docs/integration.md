# Integration guide

`style-policy` should be the single owner of automatic formatting decisions.
Packages still perform their specialized work, but their independent global
activation should normally be removed.

## Packages

Install style-policy itself through `package-vc`; package.el installs its
required dependency automatically:

```elisp
(require 'package-vc)
(unless (package-installed-p 'style-policy)
  (package-vc-install
   "https://github.com/matoi/emacs-style-policy"
   nil nil 'style-policy))

(require-package 'editorconfig)
(require-package 'apheleia)
(require-package 'aggressive-indent)
(require-package 'ws-butler)
```

dtrt-indent 1.28 or newer is required at load time.  The remaining integration
packages are optional; without one of them, that part of a decision is simply
not applied.

Install external formatter commands separately.  They may be user-global or
project-local; an envrc/direnv environment is a convenient way to expose
project-pinned commands through the buffer-local `exec-path`.  Missing known
commands are shown by `style-policy-explain` and inhibit automatic formatting.

## Activation

```elisp
(require 'style-policy)

(setq style-policy-owned-remote-owners '("matoi")
      style-policy-owned-directory-roots
      '("~/ghq/github.com/matoi/"))

(style-policy-mode 1)
```

## Existing configuration to replace

Remove independent global activation such as:

```elisp
(apheleia-global-mode +1)
(dtrt-indent-global-mode +1)
(editorconfig-mode +1)
(ws-butler-global-mode +1)
```

Also remove hooks that unconditionally enable `aggressive-indent-mode` or
`ethan-wspace-mode`.  style-policy enables aggressive-indent under the same
broad-format permission as Apheleia.  EditorConfig and ws-butler replace the
overlapping parts of ethan-wspace.

It is harmless if `apheleia-global-mode` remains enabled during migration:
style-policy disables it in buffers where formatting is unsafe and installs
an Apheleia inhibition function.  Removing the global activation still makes
ownership clearer.

Do not independently enable dtrt-indent mode.  style-policy calls its
diagnostic engine without allowing it to mutate indentation variables before
the other policy inputs have been compared.

## First checks

After activation, visit representative files and run:

```text
M-x style-policy-explain
```

Check at least:

- an owned project with formatter configuration;
- an owned project without formatter configuration;
- a multi-formatter pipeline in an owned project;
- a multi-formatter pipeline partially configured by an external project;
- an external repository with matching configuration;
- an external repository without formatter configuration;
- an external file whose existing indentation conflicts with configuration;
- a file outside Git; and
- Emacs Lisp in both owned and external repositories.

For an external repository requiring an exception, use repository-local Git
configuration rather than changing the global policy:

```sh
git config --local emacs.autoFormat true
git config --local emacs.autoFormat false
```

After changing formatter or EditorConfig files, use
`M-x style-policy-refresh`.  Refresh restores the style settings captured when
the buffer mode was enabled, then applies a newly discovered decision.  If
another package or a manual customization should become the new baseline,
disable and re-enable `style-policy-buffer-mode`.  Restoration affects only
style settings and managed minor modes, not the text being edited.

For a multi-formatter Apheleia pipeline, `style-policy-explain` shows both the
configured and effective pipelines.  In an external project, a formatter
without applicable project configuration, or one that conflicts with reliable
style observation, is removed buffer-locally.  Owned and non-VCS buffers retain
the configured pipeline unchanged.

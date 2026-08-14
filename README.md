# style-policy

`style-policy` is an Emacs library for choosing editing and formatting
behavior from the code that is already present, project configuration, and
the relationship of the project to its user.

The project is intentionally policy-oriented.  It coordinates existing
packages instead of replacing formatters, EditorConfig, or indentation
engines.

## Status

This repository contains an early implementation.  Its public API and policy
model may still change.

## Policy

When a file is opened, `style-policy`:

1. observes the indentation already used by the file;
2. reads applicable EditorConfig properties;
3. discovers the formatter pipeline and project configuration for each step;
4. classifies the file as non-VCS, owned, or external;
5. resolves conflicts and applies buffer-local settings; and
6. enables or disables broad formatting features.

A reliable observation of existing code wins over EditorConfig.  Formatter
configuration wins in owned projects.  In an external project, style-policy
derives an effective pipeline by retaining only formatters with applicable
project configuration and removing formatters whose resolved style conflicts
with reliable observation.  The original formatter order is preserved.

Automatic formatting is enabled by default for owned projects and files
outside Git.  In an external Git repository it requires at least one formatter
to remain in the effective pipeline.  An explicit override bypasses project
filtering, although a known unavailable formatter still prevents execution.

An `.editorconfig` file alone never authorizes whole-buffer formatting.
Project configuration is currently recognized for Prettier, Black, Ruff,
isort, clang-format, shfmt, rustfmt, StyLua, Biome, dprint, Taplo, RuboCop,
and mix format.  Formatters without an explicit project configuration format
are available in owned projects but require an override in external projects.

## Installation

On Emacs 29 or newer, install the repository with `package-vc`, then enable
the global mode:

```elisp
(require 'package-vc)
(unless (package-installed-p 'style-policy)
  (package-vc-install
   "https://github.com/matoi/emacs-style-policy"
   nil nil 'style-policy))
(require 'style-policy)

(setq style-policy-owned-remote-owners '("matoi")
      style-policy-owned-directory-roots
      '("~/ghq/github.com/matoi/"))
(style-policy-mode 1)
```

`package-vc` checks out the repository in package.el's package directory and
handles dependency installation, autoload generation, and byte compilation.
It does not update an already installed checkout in the snippet above.

dtrt-indent 1.28 or newer supplies indentation observations.  EditorConfig,
Apheleia, and ws-butler are also required dependencies because they provide
policy inputs and execute the resulting formatting and whitespace decisions.
`package-vc` installs these dependencies automatically.

The aggressive-indent integration remains optional and is disabled by
default.  Install the package and set
`style-policy-enable-aggressive-indent` to non-nil to let broad-format
permission control it in the configured Lisp modes.

Apheleia does not install formatter executables.  Install the tools selected
by `apheleia-mode-alist`, or provide them through a project environment such
as envrc/direnv.  `style-policy-explain` reports the command and its
availability for every formatter in the active pipeline.  A formatter known
to be unavailable in the effective pipeline disables automatic formatting
rather than failing on each save.

Prettier may be installed either in the project or as a user-global command.
style-policy resolves the API module belonging to the selected executable, so
a global executable remains usable for configuration inspection.  For
StyLua, the uncustomized Apheleia command is augmented with the current file
path and parent-directory search so that formatter execution and policy
discovery use the same `stylua.toml`.

Zsh buffers are an exception to the external-executable rule.  They use an
internal Apheleia formatter backed by Emacs's shell indentation engine.  It
still runs automatically only when the normal style-policy project decision
authorizes whole-buffer formatting.

style-policy invokes dtrt-indent's diagnostic engine without enabling
`dtrt-indent-mode` and binds conservative observation thresholds:

```elisp
(setq style-policy-observation-min-relevant-lines 5
      style-policy-observation-min-quality 95.0
      style-policy-observation-min-distinct-levels 2)
```

## Overrides

For one Git repository:

```sh
git config --local emacs.autoFormat true
git config --local emacs.autoFormat false
git config --local --unset emacs.autoFormat
```

A directory-local or file-local override can use
`style-policy-auto-format`.  Its value is `auto`, `t`, or `nil`.

```elisp
((nil . ((style-policy-auto-format . nil))))
```

## Diagnostics

Use `M-x style-policy-explain` to inspect the inputs, conflicts, decision,
formatter availability, and applied settings for the current buffer.  Use
`M-x style-policy-refresh` after changing project configuration.

`M-x style-policy-format-region-or-buffer` applies the same decision to an
explicit formatting request.  An active region is indented with the resolved
buffer-local indentation settings.  A whole buffer uses the authorized
Apheleia pipeline when available and otherwise falls back to Emacs
indentation.  Trailing whitespace follows EditorConfig policy, and the
command never unconditionally converts TAB characters.

When buffer policy is enabled, style-policy saves the buffer-local style
settings and managed minor-mode states that existed before it applied a
decision.  Refresh restores that fixed baseline, rediscovers the current
policy inputs, and applies a new decision from scratch.  Disabling
`style-policy-buffer-mode` restores the same baseline.  This process never
changes buffer contents.  To adopt settings changed by another package or by
the user as a new baseline, disable and re-enable the buffer mode.

## Development

```sh
make test
make check
make observation-corpus
make observation-check
```

`make observation-corpus` compares the 5, 10, and 20 relevant-line
thresholds against the configured multi-language corpus, reports inference
errors and rejection reasons, and prints coverage, precision, and average
runtime.  `make observation-check` additionally fails on an incorrect
inference.  See
[docs/observation-evaluation.md](docs/observation-evaluation.md) for the
corpus setup and recorded baseline.

To exercise the integration against a real Apheleia checkout:

```sh
make test-apheleia APHELEIA_DIR=/path/to/apheleia
```

See [docs/integration.md](docs/integration.md) when replacing independent
global formatting and whitespace hooks in an existing Emacs configuration.

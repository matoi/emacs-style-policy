# Design

## Responsibilities

`style-policy` has four layers:

1. **Observation** measures indentation in existing code.  dtrt-indent is
   used when its diagnostic API is available.
2. **Discovery** collects EditorConfig properties, active formatter
   configuration, formatter availability, Git ownership, and explicit
   overrides.
3. **Decision** is a side-effect-free policy function that produces a single
   decision record.
4. **Application** translates the decision into buffer-local variables and
   optional minor modes.

The separation keeps changes to policy testable without opening files or
starting external formatters.

## Precedence

Explicit auto-format overrides have the highest precedence for deciding
whether broad formatting is permitted.  A formatter known to be unavailable
still prevents automatic formatting because permission cannot make the
pipeline executable.  An availability result of `unknown` is diagnostic and
does not disable formatting.

Indentation values are resolved as follows:

- file-local indentation variables are left untouched;
- owned projects prefer resolved formatter values;
- otherwise, a reliable observation of existing code is preferred;
- resolved formatter values are the next fallback;
- EditorConfig is the final declared fallback; and
- major-mode defaults remain when no source has a value.

Observation and EditorConfig disagreement does not by itself disable
formatting.  It is recorded for diagnostics.

In external repositories, observation and formatter disagreement disables
automatic formatting unless explicitly overridden.  The existing code is
used for interactive indentation in that case.

## Project classification

- `non-vcs`: the file is not below a Git work tree;
- `owned`: a remote owner or configured path identifies the repository as
  belonging to the user;
- `external`: any other Git work tree.

The classification is intentionally customizable.  It is not inferred from
the current Git author identity.

## Integration boundaries

- EditorConfig declares generic editor properties.  Its presence alone is
  not permission to run a formatter.
- dtrt-indent supplies evidence, but style-policy owns the final value and
  does not enable `dtrt-indent-mode`.
- Apheleia is enabled only when the decision allows broad formatting.  When
  formatter-specific configuration exists, Apheleia is told not to inject
  Emacs indentation values into formatter command lines.
- Apheleia remains responsible for executing pipelines.  style-policy only
  performs a conservative static availability check; opaque helper scripts
  and Yarn PnP resolution may be reported as unknown.
- aggressive-indent follows the same broad-format permission as Apheleia.
- ws-butler is independent of broad formatting and is disabled only when
  EditorConfig explicitly sets `trim_trailing_whitespace = false`.
- ethan-wspace is outside this library because its responsibilities overlap
  EditorConfig and ws-butler.  Users should normally disable it when enabling
  style-policy.

## Formatter configuration

Configuration discovery is tied to the formatter selected for the current
buffer, not merely to the language.  For example, a `pyproject.toml` with a
Black table does not authorize Ruff, and a generic `pyproject.toml` does not
authorize either formatter.

Resolver adapters may obtain simple indentation properties from the
formatter itself.  The common result contains only:

- `indent-tabs-mode`;
- logical indentation width; and
- display tab width.

The library does not attempt to translate complete formatting styles into
Emacs indentation engines.

Current adapters include Prettier, Black, Ruff, clang-format, rustfmt, gofmt,
shfmt, StyLua, and nixfmt.  A generic `.editorconfig` never authorizes whole
buffer formatting.  For shfmt it counts as formatter-specific configuration
only when it contains a shfmt-only property such as `binary_next_line` or
`shell_variant`.

nixfmt does not have a native project configuration file.  Its default
indentation is therefore known (two spaces), but an external repository still
needs an explicit style-policy override before automatic formatting is
allowed.  Configuration for a separate orchestrator such as treefmt is not
treated as nixfmt configuration because Apheleia's direct nixfmt invocation
would not necessarily reproduce that orchestrator's arguments.

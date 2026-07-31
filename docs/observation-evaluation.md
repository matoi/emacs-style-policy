# Indentation observation evaluation

This evaluation tracks dtrt-indent accuracy, abstention reasons, and runtime
separately from the normal unit tests.  It is intended to reveal whether
style-policy needs a different threshold or an upstream dtrt-indent
improvement before any inference logic is added locally.

## Reproducing the evaluation

The default manifest is
`test/observation-corpus-manifest.el`.  It expects GitHub checkouts below
`~/ghq/github.com` and a Go installation below
`/opt/homebrew/opt/go/libexec`.  Override those locations with
`STYLE_POLICY_GHQ_ROOT` and `GOROOT`.

```sh
make observation-corpus
make observation-check
```

The runner reports every wrong inference and groups abstentions into
insufficient relevant lines, no best guess, and below minimum quality.  Set
`STYLE_POLICY_OBSERVATION_FAIL_ON_ERROR=1` to make any wrong width or
tabs/spaces inference fail the command; `make observation-check` sets it
automatically for continuous checks.  A different manifest can be selected
with `STYLE_POLICY_OBSERVATION_CORPUS`.

## Baseline

Recorded on 2026-07-31 with Emacs 30.2 and dtrt-indent 1.28 at commit
`8402da6bcc288709366e0b589fa79e744e877788`.  The commit is recorded only to
make this baseline reproducible; the package dependency accepts dtrt-indent
1.28 and all newer versions.

The corpus contains 2,086 files:

- ZMK C and headers, four spaces, commit
  `35fe566dbce13e11734e9f1fbe058b582af0b1f0`;
- ZMK documentation JavaScript and TypeScript, two spaces, the same commit;
- 685 ComfyUI Python files outside its local virtual environment, four spaces,
  commit
  `f19735759e8973bd2ead76f08d9cc45abc1f98e4`;
- vibrato Rust, four spaces, commit
  `4b19da33c0a6f4bcf1c8185c1a4eec794a7b126b`; and
- the first 1,000 Go source files from the Go 1.26.5 standard library, tabs.

| Minimum relevant lines | Correct widths | Wrong widths | Coverage | Precision | Average time |
|---:|---:|---:|---:|---:|---:|
| 5 | 1,470 | 0 | 70.5% | 100.0% | 6.35 ms |
| 10 | 1,405 | 0 | 67.4% | 100.0% | 6.35 ms |
| 20 | 1,274 | 0 | 61.1% | 100.0% | 6.36 ms |

Tabs/spaces precision was 100% whenever dtrt-indent returned that property.
It abstained from the tabs/spaces property for one Go file at each threshold,
while still correctly inferring width 8.

Abstention reasons were:

| Minimum relevant lines | Insufficient lines | No best guess | Below quality |
|---:|---:|---:|---:|
| 5 | 425 | 125 | 66 |
| 10 | 538 | 77 | 66 |
| 20 | 705 | 45 | 62 |

The five-line threshold increases coverage by 9.4 percentage points over
twenty lines without an observed precision or runtime regression.  It is
therefore the current style-policy default.  This is still more conservative
than dtrt-indent's own default of two relevant lines.

The baseline does not prove correctness for all languages or deliberately
mixed-style files.  Future evaluations should extend the manifest before
lowering quality requirements or changing dtrt-indent's candidate analysis.

## Algorithm investigation

An investigation of dtrt-indent 1.28 found that it builds a histogram of
indentation columns, scores candidate widths from 2 through 8 by how many
columns they divide evenly, and merges candidates that are close multiples.
Its reported confidence is the winning candidate's matching percentage; it
does not include the sample size, the margin over the runner-up, or the
uncertainty introduced by factor merging.

Several experimental changes were evaluated against the same corpus.  These
were research prototypes only and are not part of style-policy:

| Prototype | Correct widths | Wrong widths | Abstentions | Coverage |
|---|---:|---:|---:|---:|
| Unmodified dtrt-indent 1.28 | 1,470 | 0 | 616 | 70.5% |
| Factor-merge deviation reduced from 20 to 10 | 1,476 | 4 | 606 | 70.9% |
| Improved Python and Go syntax filtering | 1,490 | 0 | 596 | 71.4% |
| Syntax filtering plus transition-supported factor merge | 1,494 | 0 | 592 | 71.6% |
| Syntax filtering plus minimum-observed-indent recovery | 1,508 | 0 | 578 | 72.3% |

Reducing the factor-merge deviation globally is unsafe.  It recovers some
two-space files, including the pattern reported in dtrt-indent issue
[#68](https://github.com/jscheid/dtrt-indent/issues/68), but caused
four-space C and Python files to be inferred as two spaces.

The syntax-filtering result is more useful when separated by language:

| Language | Files | Baseline coverage | Improved coverage | Change |
|---|---:|---:|---:|---:|
| Python | 685 | 554 (80.9%) | 571 (83.4%) | +2.5 points |
| Go | 1,000 | 679 (67.9%) | 682 (68.2%) | +0.3 points |
| Rust | 57 | 48 (84.2%) | 48 (84.2%) | no change |

Python-specific handling of triple-quoted strings, comments, and continuation
lines produced a measurable local improvement.  Go raw-string handling had
little effect on coverage, and the attempted Rust filtering had none.  These
gains may justify small upstream fixes, but do not justify maintaining a
style-policy fork.

Most abstentions are evidence scarcity rather than parser failure.  At the
five-line threshold, 425 of the 616 abstentions have too few relevant lines.
Increasing coverage substantially would therefore require accepting weaker
evidence or combining file contents with project, EditorConfig, or formatter
information.  That information belongs in style-policy's policy decision
rather than in a fork of dtrt-indent's per-file inference.

Hard-tab files also expose a semantic limitation.  dtrt-indent calculates
indentation with Emacs's current `tab-width`, so the same tab-indented file can
produce numeric widths of 2, 4, or 8 as `tab-width` changes, each with high
confidence.  The file supports an inference that hard tabs are used, but does
not necessarily support an inference of their display width.  style-policy
should not treat that numeric result as independent file evidence.

## Decision

style-policy will use unmodified dtrt-indent 1.28 or newer with a minimum of
five relevant lines.  It will not carry a local inference algorithm or a
dtrt-indent fork.  Wrong inferences and abstention reasons will continue to be
recorded by the corpus runner.

This decision should be revisited only if the accumulated corpus shows a
material class of wrong inferences or parser-caused abstentions that:

1. can be fixed without reducing precision;
2. produces a meaningful language-local improvement; and
3. cannot reasonably be accepted upstream.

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

Recorded on 2026-07-31 with Emacs 30.2 and dtrt-indent 1.26 at commit
`8402da6bcc288709366e0b589fa79e744e877788`.  The commit is recorded only to
make this baseline reproducible; the package dependency accepts dtrt-indent
1.26 and all newer versions.

The corpus contains 2,401 files:

- ZMK C and headers, four spaces, commit
  `35fe566dbce13e11734e9f1fbe058b582af0b1f0`;
- ZMK documentation JavaScript and TypeScript, two spaces, the same commit;
- ComfyUI Python, four spaces, commit
  `f19735759e8973bd2ead76f08d9cc45abc1f98e4`;
- vibrato Rust, four spaces, commit
  `4b19da33c0a6f4bcf1c8185c1a4eec794a7b126b`; and
- the first 1,000 Go source files from the Go 1.26.5 standard library, tabs.

| Minimum relevant lines | Correct widths | Wrong widths | Coverage | Precision | Average time |
|---:|---:|---:|---:|---:|---:|
| 5 | 1,697 | 0 | 70.7% | 100.0% | 5.65 ms |
| 10 | 1,616 | 0 | 67.3% | 100.0% | 5.62 ms |
| 20 | 1,447 | 0 | 60.3% | 100.0% | 5.62 ms |

Tabs/spaces precision was 100% whenever dtrt-indent returned that property.
It abstained from the tabs/spaces property for one Go file at each threshold,
while still correctly inferring width 8.

Abstention reasons were:

| Minimum relevant lines | Insufficient lines | No best guess | Below quality |
|---:|---:|---:|---:|
| 5 | 513 | 170 | 21 |
| 10 | 647 | 117 | 21 |
| 20 | 866 | 71 | 17 |

The five-line threshold increases coverage by 10.4 percentage points over
twenty lines without an observed precision or runtime regression.  It is
therefore the current style-policy default.  This is still more conservative
than dtrt-indent's own default of two relevant lines.

The baseline does not prove correctness for all languages or deliberately
mixed-style files.  Future evaluations should extend the manifest before
lowering quality requirements or changing dtrt-indent's candidate analysis.

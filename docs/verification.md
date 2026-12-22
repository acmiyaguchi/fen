# Formal-core verification

This page is the release procedure for the formal-core checks (#708).
It maps each check target to the obligations it discharges, records tool versions, bounds, seeds and sample counts, and gives one command that reruns everything from a clean checkout.
The contracts themselves and their scope are defined in [the formal core](formal-core.md) and the [spec guide](../spec/README.md); the formal-core-v1 boundary and its discrepancy register are in the [discrepancy register](formal-core-v1.md).

## Release command

Prerequisites: Nix with flakes enabled, a Git checkout of the candidate revision, about 16 GB of memory for the Apalache servers, and a few hours of machine time for the full sequence.
Nothing else needs to be installed; every tool comes from `nix develop` and `flake.lock`.

```sh
git clone https://github.com/acmiyaguchi/fen fen-release
cd fen-release
git checkout <tag-or-commit>
make verify-formal-core-fast   # quick feedback, minutes; never a release result
FEN_RELEASE_OUT="$(mktemp -d)" make verify-formal-core   # preserve logs outside the dev shell
```

Both targets run `scripts/spec/release.fnl` inside `nix develop`.
Inside an existing dev shell, run `fennel scripts/spec/release.fnl [--fast]` directly.

Each step is a `make` target whose output is streamed and saved to a log directory (`FEN_RELEASE_OUT`, default under `TMPDIR`).
The summary at the end is also written to `summary.txt` in that directory.
It prints the revision and whether the tree is clean, tool versions, the pinned `nixpkgs` inputs, bounds and seeds, and then the evidence in four separate sections: model proofs, finite exploration, Fennel observations, and static checks.
It ends with one line per step and a verdict.

| Verdict | Meaning | Exit code |
| --- | --- | --- |
| PASS | every step ran and passed (full mode: on a clean tree) | 0 |
| FAIL | some step exited non-zero, printed a `FAIL` line, produced no evidence lines, or exceeded its time budget | 1 |
| INCOMPLETE | no step failed, but a step was skipped (`FEN_RELEASE_SKIP`) or the full run was on a dirty tree | 2 |

The exit codes above are for the Fennel runner.
Make may return 2 for either nonzero result, so use the verdict in `summary.txt` to distinguish them.

For diagnostics, use `FEN_RELEASE_SKIP` (space-separated step names, reported as NOT RUN), `FEN_RELEASE_STEP_TIMEOUT` (seconds per step, default 14400), `FEN_RELEASE_QUIET=1` (log only), `FEN_RELEASE_TOOLS=0` (skip version probes) or `FEN_RELEASE_ALLOW_DIRTY=1` (allow a dirty working tree to pass for local testing).
Leave these overrides unset for a release.
`SPEC_SEED`, `SPEC_STEPS` and `FEN_PROP_SEED` pass through to every step.

### Full release sequence

The first three steps are `make check` without `make check-machines`.
Each selected spec directory has one simulation step and one proof step where applicable.
Some targets combine both steps.

| Step | Command | Spec dirs | Evidence |
| --- | --- | --- | --- |
| `static` | `make check-static` | — | architecture and effect containment, Fennel compile, strict lint, formatting, graph freshness, doc and link checks |
| `test-all` | `make test-all` | every `*_test.fnl` | Busted suite including `#slow`; `#spec` conformance replays at their default trace counts |
| `check-reload-spec` | `make check-reload-spec` | `spec/core/reload` | simulation at 20000, witnesses, mutants, conformance, Apalache proofs |
| `check-refinement` | `make check-refinement` | `spec/core/composition`, `.../proofs/progress` | as above, with 1000 composition replay traces |
| `core-spec` | `make check-spec-full SPECS=...` | the core list below | simulation at 20000, witnesses, mutants, conformance |
| `holder-spec` | `make check-spec-full SPECS=spec/core/tasks/proofs/holder SPEC_SAMPLES=50000` | holder | as above, mutants at 50000 samples |
| `core-verify` | `make verify-spec-deep SPECS=...` | the core list and holder | Apalache `verify.tsv` and `verify-deep.tsv` obligations |
| `check-liveness` | `make check-liveness` | `spec/core/tasks/proofs/liveness` | TLC temporal properties and temporal mutants |
| `check-reload-proof` | `make check-reload-proof` | `spec/core/reload/proofs/loader` | simulation, witnesses, mutants, 100 traces per action plus four named scenarios, 72 inductive obligations (about 45 minutes on three Apalache slots) |

The core list is computed at run time: every `spec/core/*` and `spec/core/*/proofs/*` directory with a `model.qnt` and `checks.tsv`, plus `spec/agent-loop/proofs/loop`, `spec/wire` and `spec/wire/proofs/*`, minus the directories that have their own step.
Today that is batch, context, contrib, job, ledger, policy, replay, runs, store, tasks, turn, the tasks fence, lease and line proofs, the agent-loop proof, the wire model and the wire acks and refs proofs.
When #709 narrows or widens the v1 boundary, change `core-dirs` and `OWN-TARGET` in `scripts/spec/release.fnl`.

### Fast feedback

`make verify-formal-core-fast` runs `make check-static`, `make test` (no `#slow` tests, so no conformance replays) and `make check-spec` over the core list plus reload, composition and holder.
It omits the loader model, all Apalache and TLC proofs and all mutants.
Its verdict line says it is not a release result.

## What each target discharges

"In `check`" means `make check` runs it; CI runs `make check-reload` on pull requests and the Nix `checks.tests` derivation runs the Busted suite.

| Target | Spec dirs | Model proofs | Finite exploration | Fennel observations | In `check` |
| --- | --- | --- | --- | --- | --- |
| `check-static` | — | — | — | — (static source checks) | yes |
| `check-machines` | — | — | every state of the [turn and batch machines](executable-machines.md) in their domains, plus freshness of the generated modules | — | yes |
| `test` | — | — | — | Busted suite without `#slow` | no |
| `test-all` | all `#spec` harnesses | — | — | full Busted suite, conformance at default trace counts | yes |
| `check-spec` | given, or all | — | simulation at 10000 (2000 for proof and `fix<issue>` instances), witnesses, coverage | `conform.sh` and `conform.sh --negative` | no |
| `check-spec-full` | given, or all | — | as `check-spec` at 20000 (or `SPEC_SAMPLES`), plus mutants and every `violated` row simulated | as `check-spec` | reload only |
| `verify-spec` | given, or all | `inductive` rows of `verify.tsv` | `bounded` rows of `verify.tsv` | — | reload only |
| `verify-spec-deep` | given, or all | also `verify-deep.tsv` (tasks `requestsSpec` refinement, serve requests) | as `verify-spec` | — | no |
| `check-reload-spec` | `spec/core/reload` | 2 inductive obligations | simulation, witnesses, mutants | reload conformance and command replay | yes |
| `check-reload` | `spec/core/reload` | as `check-reload-spec` | as `check-reload-spec` | plus the focused reload, tasks and session tests | covered: `check-lint` and the tests are already in `check` |
| `check-refinement` | composition, composition progress | composition and progress induction | simulation, witnesses, mutants | composition replay at 1000 traces, policy, edges, reverse, variable, exits and failure tests | no |
| `check-reload-proof` | `spec/core/reload/proofs/loader` | 72 per-transition inductive obligations | simulation, witnesses, mutants | loader replay, 100 traces each for `step` and `quietStep` plus four named scenarios | no |
| `check-liveness` | `spec/core/tasks/proofs/liveness` | 6 temporal properties by TLC over the finite instance | 3 temporal mutants | — | no |

Known duplication: `make check` runs the reload conformance tests twice, once in `test-all` and once through `spec/core/reload/conform.sh` with the same trace counts, and `test-all` also runs the other `#spec` harnesses that `check-spec` runs again through `conform.sh`, sometimes with more traces.
The release sequence inherits this from `make check` and adds no other repeats; `check-refinement` repeats only `check-architecture`, which takes seconds.

## Evidence classes

The release summary sorts every `ok` or `FAIL` line by what it shows.
Read each class with its own scope; none of them is a proof about arbitrary Lua executions.

| Class | Lines | Scope |
| --- | --- | --- |
| Model proofs | Apalache `[inductive]` obligations; TLC liveness properties and mutants | every reachable state of the model at any depth, over the model's finite constants (TLC: the finite liveness instance under its stated fairness) |
| Finite exploration | Apalache `[bounded]` obligations; simulated `checks.tsv` rows; witnesses; model mutants; coverage | bounded: every execution up to the stated steps; simulation: the sampled traces only, with the printed samples, steps and seed |
| Fennel observations | `conformance` lines and `run-tests:` summaries | the replayed traces or enumerated tables through the real code, plus the Busted suites |
| Static checks | typecheck and spec-dir lines, `check-static` | source-level rules |

## Tool versions

Pinned by `flake.lock` (`nixpkgs` nixos-25.11 at `b77b3de8`, `nixpkgs-unstable` at `64c08a7c`) and `nix/apalache.nix`.

| Tool | Version | Source |
| --- | --- | --- |
| quint | 0.32.0 | `nixpkgs-unstable` overlay in `flake.nix` (25.11 ships 0.25.1) |
| Apalache | 0.56.1 | `nix/apalache.nix`, upstream release with its sha256 |
| JRE for Apalache | 21.0.8 (`jre_headless`) | `nixpkgs` |
| TLC | tlaplus 1.7.4 | `nixpkgs` through `nix shell --inputs-from .` in `scripts/spec/liveness.sh` |
| JDK for TLC | 21.0.8 | same |
| Lua | 5.4.7 | `nixpkgs` |
| Fennel | 1.6.0 | `nixpkgs` |
| Busted | 2.3.0 | `nixpkgs-unstable` overlay |
| lua-cjson | 2.1.0.10 | `nixpkgs` |
| Graphviz | 12.2.1 | `nixpkgs` |

The release summary prints the versions it actually ran.

## Bounds, seeds and sample counts

| Setting | Value | Where |
| --- | --- | --- |
| Simulation seed | `SPEC_SEED`, default `0x5eed`; sharded `fixed`/`proposed*` groups use `0x5eed` and `0x5eee` | `scripts/spec/check.fnl` |
| Simulation steps | `SPEC_STEPS`, default 20 | same |
| `holds` group samples | 10000 in `check-spec`, 20000 in `check-spec-full` (`SPEC_SAMPLES`) | same |
| Proof-model and `fix<issue>` `holds` samples | 2000 (`SPEC_PROOF_SAMPLES`, `SPEC_FIX_SAMPLES`); their claims are carried by the proofs | same |
| Mutants and simulated `violated` rows | `SPEC_SAMPLES` | same |
| Holder mutants in the release | 50000 | `holder-spec` step |
| Replay traces | tasks 1000, wire 300, wire refs 300, network 200 (+100 `stepNoCancel`), loader 100 per action (20 per action for `--negative`), composition 100 (1000 in `check-refinement`); `SPEC_REPLAY_TRACES` overrides | each `conform.sh` and test |
| Replay seed | `SPEC_SEED`, default `0x5eed` | `fen.testing.quint-traces` |
| Property-test seed | `FEN_PROP_SEED`, default 24301 | `fen.testing.prop` |
| Apalache budgets | the `seconds` column of each `verify.tsv`, enforced with `timeout` | `scripts/spec/verify.fnl` |
| Apalache bounds | the `steps` column of each `bounded` row | same |

`check.fnl` prints a `spec settings:` line with the effective values, every simulated row and mutant prints `[samples N, seed S]`, and `verify.fnl` prints a `verify settings:` line and each obligation's mode.

### Holder mutants and take-by-mode

The eighteen holder mutants in `spec/core/tasks/proofs/holder/mutants.tsv` are checked by simulation only: the holder's Apalache obligations run on the unmutated model.
The holder's own `holds` rows are simulated with 2000 samples because the dir is a proof model; `inductiveInv`, `refinesLeaseInv` and `refinesInv` prove them.

Before #708, `make check-spec-full SPEC_SAMPLES=50000` silently ran 20000 samples, because the recipe set `SPEC_SAMPLES=20000` itself.
The recipe now defaults to 20000 only when `SPEC_SAMPLES` is unset.
The effective value is visible in the log:

```text
spec settings: samples=50000 steps=20 seed=0x5eed proof-samples=2000 ...
ok   spec/core/tasks/proofs/holder mutant caught by holderSpec.takeByModeInv: take! :steer drains everything regardless of the mode [samples 50000, seed 0x5eed]
```

Simulation stops at the first counterexample, so the budget is an upper bound.
At seed `0x5eed` the take-by-mode mutant is found after about 5,400 traces, and the trace is the same on every run.
Across seeds it is less reliable at smaller budgets: with seeds `0x5eed` and 1–5 it was caught by one of six at 1000 and 5000 samples and three of six at 10000; at 20000 it was caught for all 26 seeds `0x5eed` and 1–25, and at 50000 for all 20 seeds 6–25.
The release keeps the 50000 budget for the holder.

## Negative controls

A check that cannot fail is not evidence.
`spec/runners_test.fnl` runs the real runners against stub `quint`, `apalache-mc` and `make` executables and requires each of these to be reported as a failure.

| Failure | Report | Before #708 |
| --- | --- | --- |
| a `violated` row's issue has no `w<issue>...Test` witness | `FAIL ... coverage: no witness for #N` | a commented-out witness counted as coverage and as confirmation of the row |
| a witness file with no `run ...Test` | `FAIL ... witnesses` | passed with "0 passed" |
| a mutant the invariant does not catch | `FAIL ... mutant survived` | same |
| a mutant edit that changes nothing | `FAIL ... the edit did not change` | same |
| a replay that diverges | `FAIL ... conformance` | same |
| a harness that accepts the wrong model | `FAIL ... conformance --negative passed` | same |
| a proof past its time budget | `FAIL ... -> timeout (Ns)` | same when `timeout` was on `PATH`; without it, unbudgeted |
| an unknown `verify.tsv` mode | `FAIL ... -> bad mode` | ran as a bounded check and could pass |
| a named dir that is not a spec dir | `FAIL ...: not a spec dir` (check), exit 2 (verify) | passed as zero checks |
| named dirs with no obligations | exit 1 | passed |
| a non-numeric sample count | exit 2 | crashed |
| a release step that exits 0 but prints `FAIL` | step FAIL, verdict FAIL | — |
| a release step with no evidence lines | step FAIL | — |
| a release step past its budget | step TIMEOUT, verdict FAIL | — |
| a skipped release step | NOT RUN, verdict INCOMPLETE | — |

`scripts/spec/liveness.sh` now also fails when its property or mutant table yields no checks.
Each conformance harness separately proves it can fail through `conform.sh --negative`, and each model's mutants prove its invariants are not vacuous.

## Historical JSON baseline

At `0a9d9366` two JSON tests failed on aarch64-darwin, with the default property seed and with `FEN_PROP_SEED=24301` alike:
the generated `encode agrees` property (seed 24301, case 15) and corpus entry #41 in `json_pure_test.fnl`.
Both encode a table whose integer key is 2147483648.
lua-cjson 2.1.0.10 stores array keys in a C `int`, so a key above `INT_MAX` is undefined behaviour: x86 wraps it and encodes an object, arm64 saturates it and raises "excessively sparse array", while the pure backend encodes an object.

Classification: a platform-dependent test-baseline failure in the cjson differential, not a model divergence and not a defect in fen's encoder.
`d7e987c3` removed those keys from the cjson differential and pinned the pure backend's object encoding in a standalone test.
On the current revision `packages/util/tests/json_*_test.fnl` pass with the default seed and with `FEN_PROP_SEED=24301` (60 successes, 0 failures, 0 errors on aarch64-darwin).

## Replaying a failure

- Simulation: the failing line names the main, invariant, samples and seed; rerun one dir with `make check-spec SPECS=<dir>` (add `SPEC_MUTANTS=1` for mutants), or quint directly with the seed it prints (`quint run --seed=<seed> --backend=rust ...`).
- Proofs: `make verify-spec SPECS=<dir>`; `SPEC_VERIFY_JOBS=1` serialises the Apalache servers.
- Conformance: `make test TESTS=<harness>` with the same `SPEC_SEED` and `SPEC_REPLAY_TRACES`; `FEN_SPEC_ITF_INDEX` replays saved ITF traces.
- Property tests: the failure message names the seed; rerun with `FEN_PROP_SEED=<seed>`.
- Liveness: `make check-liveness`.

## Release run record

The clean checkout run of `f45071930cc67f6ac829b483a16f5871bf798304` started on 2026-12-20.
Static checks passed.
The Fennel suite failed in `usage_ui_test.fnl` when the live clock crossed a second boundary between setup and paint (1h54m instead of 1h55m).
The integration branch fixes the test clock and passes the ten focused quota tests.
The original release run remains failed regardless of subsequent proof and simulation results.

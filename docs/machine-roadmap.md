# Executable machines roadmap

Can a contributor change one sequential decision, see why it failed and check the result without maintaining two implementations by hand?
The [turn pilot](executable-machines.md) showed that generation works.
The generated machine and its generated model also agreed on a wrong steering rule.
Keep the handwritten production policy and independent expectations while we test whether a second use justifies the extra machinery.

## V2 — make decisions independently testable

The [v2 milestone](https://github.com/acmiyaguchi/fen/milestone/16) tracks delivery.
This page records the order of work and the reasons to continue or stop.
The [theory note](machine-theory.md) defines the comparisons.

| Start | Work | Evidence needed |
| --- | --- | --- |
| Now | [#726 · Packaged reload](https://github.com/acmiyaguchi/fen/issues/726) | Compare a fresh start, the isolated worker and the in-process fallback after a macro edit, a mid-compile edit and a failed expansion followed by repair. Result: fixed and verified on the development overlay in [#737](https://github.com/acmiyaguchi/fen/pull/737); the embedded archive still has no macro searcher. |
| Now | [#729 · Language reference and tutorial](https://github.com/acmiyaguchi/fen/issues/729), now [the language reference](machine-language.md) | A contributor can run a small example, predict its enabled actions and understand a rejected form without reading the compiler. Result: done in [#736](https://github.com/acmiyaguchi/fen/pull/736), which also documented seven library gaps. |
| Now | [#721 · Web row feasibility](https://github.com/acmiyaguchi/fen/issues/721) | Identify exactly which decisions are duplicated and estimate the cost of adapting retry and cancellation events. Result: the [scoping study](machine-web-rows-scoping.md) in [#735](https://github.com/acmiyaguchi/fen/pull/735) recommends deferring. |
| Alongside the reference | [#730 · Independent fixtures](https://github.com/acmiyaguchi/fen/issues/730), now [the fixture corpus](machine-language.md#fixtures) | Handwritten examples distinguish disabled inputs, overlapping guards, optional values and snapshot updates. A deliberately wrong expectation fails. Result: 91 cases in [#740](https://github.com/acmiyaguchi/fen/pull/740); the corrupted expectation and the steering mutant both fail. |
| Once the fixture format is stable | [#731 · Reference interpreter](https://github.com/acmiyaguchi/fen/issues/731), now [the reference interpreter](machine-language.md#reference-interpreter) | Interpret the checked IR directly and compare it with compiled execution. Reproduce a first mismatch without a solver. Result: done in [#739](https://github.com/acmiyaguchi/fen/pull/739); an emitter mutation is reported at its source line in about 1 s. |
| After those results | [#732 · Adoption review](https://github.com/acmiyaguchi/fen/issues/732) | Record the costs, outstanding risks and one justified next experiment, or stop. Result: [defer and stop](#v2-results-and-decision). |

Keep the interpreter in development tooling.
The production path remains ordinary Fennel compiled to Lua.
Reload freshness is verified on the development overlay; the remaining build gap is that the embedded archive has no macro searcher, so shipped modules cannot use the macro.
Production adoption requires evidence that a dependency edit cannot silently leave stale behavior installed.

### What the second use must demonstrate

Start with a failed provider attempt that has already streamed text.
After retry, only the new attempt should contribute text to the final row.
Then try cancellation followed by a step with no user-message barrier.
Compare the actual [web presenter](../extensions/adapters/presenters/web/ingest.fnl) with its [independent model](../spec/presenters/proofs/web-rows/model.qnt).

Count decisions that could move into a machine, adapter code that would remain, and expectations that must stay independent.
If the proposed machine merely mirrors the UI's mutable row store, retain the handwritten version.
If the projection is small and reusable, open a bounded implementation pilot after the review.
The feasibility ticket does not commit us to a rewrite.

## V2 results and decision

This section answers [#732](https://github.com/acmiyaguchi/fen/issues/732).
It was measured on the v2 stack of [#739](https://github.com/acmiyaguchi/fen/pull/739) on top of [#740](https://github.com/acmiyaguchi/fen/pull/740), based on main with [#735](https://github.com/acmiyaguchi/fen/pull/735), [#736](https://github.com/acmiyaguchi/fen/pull/736) and [#737](https://github.com/acmiyaguchi/fen/pull/737).
The environment was the pinned `nix develop` shell with Fennel 1.6.0, Lua 5.4.7, Quint 0.32.0 and Apalache 0.56.1 on arm64 macOS.

**Decision: defer adoption, and stop investing in the machine language after v2.**

- Turn policy: keep the handwritten [turn machine](../packages/core/src/fen/core/turn/machine.fnl) and [Quint policy](../spec/core/turn/policy.qnt).
  The v1 tooling blocker on the development overlay is fixed, but the machine still costs more than the pair it would replace, and shipped modules still cannot import the macro.
- A second consumer: none qualifies.
  Web rows were deferred by [#721](https://github.com/acmiyaguchi/fen/issues/721), and the TUI and stdio presenters implement the same rules differently.
- Keep the v2 tooling as it is, development-only under `spec/` and in `make check-machines`.
  It runs in about one second with no solver and catches emitter defects that the corpus or the bounded exploration exercises, so it is a cheap baseline if the question is reopened.
- Choose no next experiment.
  No row of the "After v2" table below has the evidence that triggers it; see [why stop](#why-stop).

### Evidence by item

| Item | Revision | Reproduce | Negative controls | Unresolved gaps |
| --- | --- | --- | --- | --- |
| [#726](https://github.com/acmiyaguchi/fen/issues/726) packaged reload | [#737](https://github.com/acmiyaguchi/fen/pull/737), `e80cb627` | `FEN_BIN=<nix fen> make test TESTS="packages/core/tests/extensions/loader/macro_reload_test.fnl packages/core/tests/extensions/loader/entry_macro_reload_test.fnl"`; `nix build .#checks.aarch64-darwin.fenOverlaySmoke --no-link` | Stubbing out the fingerprint fold, the cache eviction or the worker's macro check each reproduces a stale expansion; the binary from before the fix fails 12 of 15 worker tests and the `dev-path-macros` smoke fixture | After `switch-worktree!` the compiler worker keeps the old `FEN_DEV_PATH` and resolves macros from the old checkout; the embedded archive has no macro searcher; an interactive TUI `/reload` and ARMv7 were not exercised; per-importer macro re-evaluation on the in-process path is unmeasured on ARMv7 |
| [#729](https://github.com/acmiyaguchi/fen/issues/729) reference and tutorial | [#736](https://github.com/acmiyaguchi/fen/pull/736) | `make test TESTS=spec/machines/tutorial`; `nix develop -c make check-machines MACHINES=spec/machines/tutorial` | Three tutorial source mutants each violate the obligation they name; four rejected forms assert exact diagnostics | Seven library gaps, listed [below](#library-and-tooling-gaps) |
| [#730](https://github.com/acmiyaguchi/fen/issues/730) independent fixtures | [#740](https://github.com/acmiyaguchi/fen/pull/740) | `make check-machine-fixtures` | A corrupted expectation fails at `post.a`; the steering mutant fails exactly three steering cases; a backend that mutates caller data and one that shifts diagnostic lines are caught | The `:quint-domain?` flag is maintained by hand and never executed against Quint; `:init` arguments are not checked for mutation; `check-machines` runs the corpus twice; the script's steering control requires one catch while the Busted test pins three |
| [#731](https://github.com/acmiyaguchi/fen/issues/731) interpreter and differential | [#739](https://github.com/acmiyaguchi/fen/pull/739) | `fennel scripts/machines/fixtures.fnl`; one case with `--backend interpreter spec/machines/fixtures/negative/corrupted.fnl` | An emitter that writes `<=` as `<` is reported at `spec/machines/turn/machine.fnl:73 (action refuse-cap)`; the steering mutant is silent in the differential and caught by the fixtures; a stub that errors on any emitter access leaves the corpus passing | The selected action name is not compared; Lua's own errors are compared only as "both raised"; update fields are evaluated in different orders; a `<` to `<=` mutation escapes the turn exploration and is caught only by the corpus |
| [#721](https://github.com/acmiyaguchi/fen/issues/721) web rows | [#735](https://github.com/acmiyaguchi/fen/pull/735), `58cb8f5f`; [study](https://github.com/acmiyaguchi/fen/blob/main/docs/machine-web-rows-scoping.md) | `make test TESTS=extensions/adapters/presenters/web/tests`; `fennel scripts/spec/check.fnl spec/presenters/proofs/web-rows` | In the scratch sketch, removing the #631 retry fix violates `inv_single_attempt`; the barrier mutant survives without a step input and is caught by the step variant | Deferred; a thinking row cleared by a retry stays as an empty closed `Thinking: ` row; the step property needs the environment's close-before-step assumption; the sketch was not checked in |

The review comments on [#740](https://github.com/acmiyaguchi/fen/pull/740) and [#739](https://github.com/acmiyaguchi/fen/pull/739) were MERGE with non-blocking findings, which the table includes.
[#737](https://github.com/acmiyaguchi/fen/pull/737) deferred the `switch-worktree!` worker path to a follow-up.

### Library and tooling gaps

- `(init [] ...)` generates a zero-argument `initOk()` that Quint rejects with `QNT000`.
- A machine with one state field generates a one-element tuple pattern that Quint rejects with `QNT000`.
- A `defn` can call only helpers declared above it.
- Inputs and states are not validated at run time: a missing field raises a Lua error, and a float is stored in an `int` field.
- Lua integers wrap while Quint integers are unbounded, and nothing enforces the domain at run time.
- Diagnostics point at the innermost list or the enclosing statement, never at a literal.
- Some rejections, such as untranslatable names and unsupported string characters, happen only at model generation.
- `type` is reserved in state fields with an input-tag message, and a state string field takes its domain from stored literals.
- The web presenter leaves an empty `Thinking: ` row after a retry.
- After `switch-worktree!` the reload compiler worker resolves macros through the old `FEN_DEV_PATH`.

The first two break the model workflow for legal machines and were found while writing the reference and the web-rows sketch, not by a library test.

### Measured costs

Code lines are non-blank lines that are not comments.

| Item | Lines | Code lines |
| --- | --- | --- |
| Library, `packages/util/src/fen/util/machine/*.fnl` | 1161 | 1016 |
| Library change in v2 | 2 comment lines | 0 |
| Reload support, `fen.util.macro_deps` | 109 | 77 |
| v1 scripts: `check.fnl`, `gen.fnl`, `bench.fnl` | 251 | 190 |
| v2 tooling: interpreter, differential, fixture runner, `scripts/machines/fixtures.fnl` | 1037 | 846 |
| v2 tooling tests: `interpreter_test.fnl`, `fixtures_test.fnl` | 333 | 302 |
| Fixture data: 91 cases, 3 machines, 2 negative files | 819 | 746 |
| Tutorial machine, domain, mutants and test | 232 | 192 |
| [#737](https://github.com/acmiyaguchi/fen/pull/737) reload fix | 723 inserted, 52 deleted in 17 files, 472 of them in two new tests | — |
| Turn machine source, `spec/machines/turn/machine.fnl` | 100 | 85 |
| Handwritten turn machine plus `policy.qnt` | 43 + 22 | 35 + 16 |
| Turn pilot tests: conformance, reload, input space | 462 | 394 |

| Command | Result |
| --- | --- |
| `fennel scripts/machines/fixtures.fnl`, three runs | 0.95–0.96 s wall; 91 of 91 on each backend; 341 corpus and 5547 exploration transitions agree; every negative control behaves as expected |
| `nix develop -c make check-machines`, warm shell | 90.5 s wall, 34.9 s user, exit 0; 43 Busted tests, the slowest file 43.6 s; turn induction 12 s and 12-step bounded check 9 s; tutorial 4 s each; all nine source mutants behave as expected |

Apart from the production reload fix in #737, which benefits every macro user, the v2 work changed no library or production code.
The language work added about 2,400 lines of development tooling, tests and fixtures, and 502 lines of reference documentation.

### Estimated costs

These are judgments from the work above, not measurements.

- **Authoring.**
  For the turn policy, the machine is 85 code lines against 51 for the handwritten pair, before the domain and mutants.
  A new machine also needs a domain file, mutants and handwritten fixtures, and must avoid the two `QNT000` shapes.
  The tutorial took 29 code lines for 4 actions, so a small machine is cheap to write once the rules are known.
- **Debugging.**
  A behavioral mismatch is now cheap: the fixtures and the differential print the first differing path, the deciding action's `file:line`, the pre-state and the input in about one second.
  That holds for mismatches between backends or against a fixture; a policy defect shared by every backend shows up only through a handwritten fixture or the independent model.
  A model-only failure, such as an invariant, determinism or induction failure, still needs the 90-second run and reading Quint or Apalache output against a temporary generated model; v2 did not shorten that path.
- **Maintenance.**
  A language change now touches the elaborator, the Fennel emitter, the Quint adapter, the interpreter, the reference and the fixtures.
  For the handwritten pair, a policy change touches two short files and their existing conformance test.

### What the solver-free checks cannot catch

The interpreter and the differential compare two executions of one elaborated IR.

- Elaboration defects in the shared [`ir.fnl`](../packages/util/src/fen/util/machine/ir.fnl), such as a wrong type or a misread form, reach both backends identically.
  Only the handwritten fixtures and the `ir_test.fnl` rejections catch them.
- Policy defects in legal source, such as the steering mutant, are shared by every backend.
  Only an independent statement of intent catches them: the steering fixtures, the handwritten machine or `policy.qnt`.
- The Quint adapter, [`quint.fnl`](../packages/util/src/fen/util/machine/quint.fnl), is outside the differential.
  Its translation is checked only by `check-machines`, against the compiled step's claims.
- A truncated domain, integer wraparound and malformed inputs lie outside both the differential and the Quint domain.

These proofs and checks still require external tools:

- Quint simulation of each invariant, determinism, witness coverage and source mutants on the generated model.
- Quint checking of compiled-Fennel claims against the generated model and against `policy.qnt`.
- Apalache induction over every typed state in the domain, and the bounded check from every initial choice.

### Why stop

| After-v2 row | Evidence from v2 | Triggered? |
| --- | --- | --- |
| A second policy with enough duplicated rules | Web rows would move about 9 decision lines and add about 60 adapter lines; TUI and stdio diverge | No |
| Solvers make everyday debugging difficult | Behavioral failures are now localized in about one second without a solver; the only solver pain observed was the two `QNT000` generator defects, which are bugs to fix, not a reason for a new checker | No |
| A kernel decision can be removed | The [ownership audit](https://github.com/acmiyaguchi/fen/issues/712) is still open | No |
| A scheduler or reload interaction cannot be expressed sequentially | The #737 worker races were fixed against the existing loader model's `staleDetected` law without composition | No |

Native exploration is not chosen.
Its domain, state equality and oracle would be the turn domain, full structural state equality and the handwritten turn machine, whose reachable states the differential already enumerates breadth-first for limits 1, 2, 3 and 7.
It would add shortest invariant counterexamples but cannot replace induction, and it would serve only a pilot that production does not use.

Reopen the question only when one of these appears:

- the presenters agree on one slot rule, or the event stream gains attempt and step boundaries, which reopens the bounded web-rows comparison in the study;
- the ownership audit names a removable kernel decision;
- a model-only failure costs real debugging time that the fixtures and differential cannot localize.

Until then, fix the generator defects above only if a machine needs them, and keep the handwritten references authoritative.

## After v2 — choose by the missing evidence

| If the review finds… | Next experiment | Stop or reconsider when… |
| --- | --- | --- |
| A second policy with enough duplicated rules | Compare one userspace machine with the existing presenter and model. | Adapter complexity outweighs the removed rules or needs UI-specific language primitives. |
| Solvers make everyday debugging difficult | Explore a finite domain from the reference interpreter and return a shortest failing trace. | State equality, bounds or counterexamples cannot be reconciled with the independent baseline. |
| A kernel decision can be removed | Use the [ownership audit](https://github.com/acmiyaguchi/fen/issues/712) to choose one candidate and preserve existing checks. | A decision simply moves elsewhere or a necessary safety check disappears. |
| A real scheduler or reload interaction cannot be expressed sequentially | Model one pair of communicating machines, with explicit scheduling and cancellation assumptions. | A single transition with explicit environment inputs already explains the behavior. |

Additional solvers need a specific gap.
[Bounded Alloy checks](https://github.com/acmiyaguchi/fen/issues/723) and [multi-backend comparison](https://github.com/acmiyaguchi/fen/issues/724) remain deferred.
Retain Quint and Apalache until a comparison identifies exactly which guarantees a replacement preserves.
A native simulator alone cannot replace inductive evidence.

## Recording a decision

Update this page at the review, keeping the v1 report as a historical baseline.
Record the revision, reproducible commands, domains, independent oracles, first counterexample, measured costs and unmeasured targets.
Separate observations from estimates and link unresolved production risks.
Choose adopt, revise or defer for the specific consumer under consideration.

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
| Now | [#726 · Packaged reload](https://github.com/acmiyaguchi/fen/issues/726) | Compare a fresh start, the isolated worker and the in-process fallback after a macro edit, a mid-compile edit and a failed expansion followed by repair. |
| Now | [#729 · Language reference and tutorial](https://github.com/acmiyaguchi/fen/issues/729), now [the language reference](machine-language.md) | A contributor can run a small example, predict its enabled actions and understand a rejected form without reading the compiler. |
| Now | [#721 · Web row feasibility](https://github.com/acmiyaguchi/fen/issues/721) | Identify exactly which decisions are duplicated and estimate the cost of adapting retry and cancellation events. Result: the [scoping study](machine-web-rows-scoping.md) recommends deferring. |
| Alongside the reference | [#730 · Independent fixtures](https://github.com/acmiyaguchi/fen/issues/730), now [the fixture corpus](machine-language.md#fixtures) | Handwritten examples distinguish disabled inputs, overlapping guards, optional values and snapshot updates. A deliberately wrong expectation fails. |
| Once the fixture format is stable | [#731 · Reference interpreter](https://github.com/acmiyaguchi/fen/issues/731), now [the reference interpreter](machine-language.md#reference-interpreter) | Interpret the checked IR directly and compare it with compiled execution. Reproduce a first mismatch without a solver. |
| After those results | [#732 · Adoption review](https://github.com/acmiyaguchi/fen/issues/732) | Record the costs, outstanding risks and one justified next experiment, or stop. |

Keep the interpreter in development tooling.
The production path remains ordinary Fennel compiled to Lua.
The reference and fixture work can proceed while packaged reload is unresolved.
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

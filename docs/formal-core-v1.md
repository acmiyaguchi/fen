# formal-core-v1 boundary and discrepancy register

This page records the boundary of the formal-core-v1 milestone and every known disagreement between its contracts, the code and the test suite.
The [scope table](formal-core.md#formal-core-v1-scope) names the authoritative contract for each claim, the exclusions and the trusted dependencies.
The final assurance report for the milestone will build on this page and is tracked in #709.

Claims here use the [evidence kinds](../spec/README.md#kinds-of-evidence) and keep model proofs, finite exploration and observations of Fennel separate.
The register was written against `fcd190c2` on 2026-12-20.

## Dispositions

| Disposition | Meaning |
| --- | --- |
| in-scope | Inside the v1 boundary, and v1 sign-off requires resolving it in the model or the code. |
| excluded | Outside the v1 boundary, and the v1 claims are stated without it. |
| resolved | Closed with recorded evidence, and the release run in #708 must confirm it. |
| open | Not yet classified, and the proposed classification is stated with the issue that settles it. |

## Model divergences

A model divergence is a case where a contract and the code, or two contracts, disagree about observable behavior.

| ID | Discrepancy | Owner | Evidence | Disposition | Impact on v1 |
| --- | --- | --- | --- | --- | --- |
| D1 | #699 group 1 placed unread steering after turn completion in the model. | [Wire model](../spec/wire/model.qnt) and [RPC child](../extensions/adapters/presenters/rpc/init.fnl) | `run1_84` reproduced the order mismatch. The `returnedBeforeTurnComplete` mutant detects a late notice. | resolved | The holder returns unread steering in one info event with refs before `turn-complete`. |
| D2 | #699 group 2 let an interrupted turn drain steering before checking cancellation. | [Agent](../packages/core/src/fen/core/agent.fnl) | `run1_100`, `_102`, `_108` and `_124` reproduced it. [Agent tests](../packages/core/tests/agent_test.fnl) and [RPC tests](../extensions/adapters/presenters/rpc/tests/init_test.fnl) exercise cancellation. | resolved | Cancellation prevents a new take. An earlier injection remains delivered. |
| D3 | #699 group 3 omitted the boundary between starting a request and receiving a tool call. | [Wire model](../spec/wire/model.qnt) and [agent](../packages/core/src/fen/core/agent.fnl) | 13 traces diverged. The model now tracks the open request and the `reachToolCallBeforeSteerTest` witness covers steering received during it. | resolved | A steer queued before the request drains at its boundary. A later steer can wait until after a tool call. |
| D4 | #681 needed a mapping from holder release to wire events. | [Tasks contract](../spec/core/tasks/abstract.qnt) and [holder model](../spec/core/tasks/proofs/holder/model.qnt) | [Holder tests](../packages/core/tests/tasks_test.fnl) exercise late steering, cancellation and stale release after reacquisition. Wire mutants detect lost returns and cross-turn leakage. | resolved | Release implements `absEndTurn` by returning unread steering to its turn and retaining follow-ups. |
| D5 | The older agent-loop model keeps unread queued lines pending across a cancelled, failed, refused or capped step, scales the safety cap to three iterations (two in the bounded `proofs/loop` obligation) and still describes the cap as silent on the bus. | Model: [agent-loop model](../spec/agent-loop/model.qnt) and its [findings](../spec/agent-loop/FINDINGS.md). Code: `SAFETY-CAP` and `close-turn!` in the [agent](../packages/core/src/fen/core/agent.fnl), the cap decision in [`turn.machine`](../packages/core/src/fen/core/turn/machine.fnl) and holder release in [`tasks.machine`](../packages/core/src/fen/core/tasks/machine.fnl). | The findings' audit after #686 calls the pending queue an over-approximation, since the code now hands unread steering back on release. Its open question about steering injected into the next turn predates that change. The model sets `CAP = 3` against `SAFETY-CAP` 1000, and the comment at its `loopTop` action still says the cap emits no `:error` event, although the `fix610` row and `safety_cap_reports_error_test.fnl` record the fix. The model's rows, including `queuedLinesDeliveredOnce`, hold as sampled checks in [checks.tsv](../spec/agent-loop/checks.tsv), and `proofs/loop` is bounded-safe to 12 steps. | open | Proposed: the agent-loop model is not authoritative for v1 cancellation, caps or steering, and its rows count only as integration evidence for call pairing. Cancellation and turn closure rest on the turn contract and the composition model, and the cap on the [exhaustive turn policy check](architecture.md#exhaustive-turn-policy-check). Whether to align the model or retire its queue rows is to be settled in #706. |
| D6 | Reload covers the holder and idle pickers, and no check covers other computations that survive a reload. | Contract: [reload refinement](reload-refinement.md#boundaries). Code: [`fen.core.tasks`](../packages/core/src/fen/core/tasks.fnl) and the [extension loader](../packages/core/src/fen/core/extensions/loader/init.fnl). | [Open research](reload-refinement.md#open-research) states that no check yet covers active computations other than the holder and idle pickers. Closures captured by suspended coroutines, timers and host callbacks keep their old code. The [exit tests](../spec/core/composition/exits_test.fnl) show that a dropped coroutine can still emit an event when another owner resumes it. | excluded | The v1 reload claim covers holder release, idle-picker cancellation and the module-table contract for code reached through module-table lookups. It makes no freshness claim for work that survives a reload. |

The [wire findings](../spec/wire/FINDINGS.md) record the shared #699 and #681 decision and the regression cases.
With seed `0x5eed`, the historical mailbox replay on `1e18d5e5` reproduced 18 divergences in 97 replayable traces out of 150.
The revised model generated a different sample of 300 traces, of which the lifecycle harness replayed 196 with zero divergences.
These are sampled Fennel observations.

## Baseline failures

A baseline failure is a failing test on a reference revision that does not come from a disagreement with a formal contract.
Classify a future failure against this table before attributing it to a regression.

| ID | Failure | Owner | Evidence | Disposition | Impact on v1 |
| --- | --- | --- | --- | --- | --- |
| B1 | The lua-cjson differential tests fail at `0a9d9366` on corpus entry 41 and on generated case 15 at seed 24301. | [`json_pure_test.fnl`](../packages/util/tests/json_pure_test.fnl) and [`json_prop_test.fnl`](../packages/util/tests/json_prop_test.fnl), comparing the pure `fen.util.json` backend with lua-cjson. | [Mailbox refinement](core-refinement.md#reproducing-the-evidence) recorded the failures. Corpus entry 41 is `{2147483648 true}`, and the failing generated value contains the integer key 2147483648. lua-cjson stores the key in a C int, which is undefined behavior: on arm64 it raises "excessively sparse array" and the pure backend encodes an object. The JSON sources under `packages/util/src/fen/util/json` and the property library under `packages/testing/src` are unchanged between `0a9d9366` and `fcd190c2`. Running the `0a9d9366` versions of both test files against `fcd190c2` sources on aarch64-darwin with `FEN_PROP_SEED=24301` reproduced both failures. `d7e987c3` removed positive keys above `INT_MAX` from the differential and pins the pure backend's output in a standalone test. At `fcd190c2` both files pass with `FEN_PROP_SEED=24301` on the same host. | resolved | None on the formal contracts, since JSON encoding is outside the core models. The release run in #708 must confirm the result from a clean checkout. |

## Prerequisites and related tracks

- #705: the loader model is on main as `8600a62a`, so the prerequisite of #705 is satisfied.
  The loader replay in [reload refinement item 11](reload-refinement.md#work-queue) landed in `0a536169`.
  Its negative run replays traces of a model whose failed owner keeps its swapped modules.
  [Item 12](reload-refinement.md#work-queue) adds four named scenarios and catches a stale fingerprint at step 9 and a lost registration at step 12 of the helper edit.
  These observations exercise the Fennel loader. Induction covers the model alone.
- #706 maps the mailbox transitions and settles D5, and #707 maps the release assumptions behind the conditional progress claim.
- #708 owns the clean-checkout release run that confirms B1 and reports every check separately.

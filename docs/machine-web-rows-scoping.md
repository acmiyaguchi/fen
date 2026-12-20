# Web transcript rows as a second machine — scoping

This page answers [#721](https://github.com/acmiyaguchi/fen/issues/721) for the [executable machines roadmap](machine-roadmap.md).
It asks whether the web presenter's streaming-row decisions would lose enough duplication to justify a second machine after the [turn pilot](executable-machines.md).
It is a scoping study: nothing under `extensions/` or `packages/` changed, and no machine was checked in.

**Recommendation: defer.**
Keep the handwritten [web ingest](../extensions/adapters/presenters/web/ingest.fnl) and the independent [web-rows model](../spec/presenters/proofs/web-rows/model.qnt).
The row-ownership decisions are about nine lines of boolean logic wrapped around mutation of a row sequence.
A machine would replace those nine lines, keep the mutation in the host and add an adapter, so the code to maintain would grow, as in the turn pilot.
The current fragment can express a single-slot projection of the rule, and the existing workflow proves its attempt invariant.
A step signal exists only for goal iterations, as an `:info` event that production row handling ignores, so a step invariant checks a projection the presenter does not implement.

Every count below is labeled measured or estimated.
"Code lines" means non-blank lines that are not comments; docstrings count as code.

## Reproduce

The numbers were taken on base `ba29206b` (the PR #733 docs branch) with Fennel 1.6.0, Lua 5.4, Quint 0.32.0 and Apalache 0.56.1 on arm64 macOS.

```sh
make test TESTS=extensions/adapters/presenters/web/tests   # 10 successes
fennel scripts/spec/check.fnl spec/presenters/proofs/web-rows   # 8 checks, 0 failed
```

Two scratch artifacts were used and not checked in.
A probe fed bus events directly to `ingest.append-event` with a stubbed `fen.extensions.web.state` and printed the rows after every event.
A sketch machine, shown under [what the fragment can already express](#what-the-fragment-can-already-express), was run through `fennel scripts/machines/check.fnl <dir>`, the script behind `make check-machines`.

## 1. Repeated decisions

The model abstracts one streaming row as scalars.
The code keeps an ordered transcript of row tables and finds the open row by scanning backwards.

| Decision | `ingest.fnl` | `model.qnt` | Pure or entangled |
| --- | --- | --- | --- |
| Which open row a delta joins: same row type and content index, still streaming | 51–52 in `find-streaming-row` | 58 (`join = open and reach`) | Pure predicate, evaluated while walking the mutable transcript |
| Barrier: a closed assistant, tool or `:user` row after the open row stops the join | 54–57 | 49 (only a typed step's `:user` row), 104 (tool rows, folded into the close) | Pure predicate over row types, entangled with the scan |
| Join or open a new row | 63 | 59, 62–64 (`first`) | Pure choice; `ingest.fnl` 64–71 then inserts the row and appends text in place |
| Retry cleanup: drop the superseded attempt's text | 79–85 (`drop-superseded-attempt!`), called at 156 | 77–80 (`drop`, under fix `"631"`) | Selector (84) is pure; the update clears `row.text` on every open row |
| Close the open row at a stream end | 73–77, called at 149 with the event's `final?` | 92 (`endStop`), 104 (`endToolUse`) | Selector (75) is pure; the update flips `streaming?` and `final?` on every open row |
| Close the open row on `:error` or `:cancelled`, before any next step | 130, 160 | 117–122 (`endFailed`, fix `"631"`) | Same helper as above |
| Attempt attribution | none: the code never records an attempt | 29–32, 43, 62–67 (ghost `rowStep`, `rowCall`, `rowAtt`, `rowPure`) | Specification only |
| Violation flags | none | 33–35, 65–67, 90 (`mixedAttempt`, `mixedStep`, `badOk`) | Specification only |
| Environment protocol: when steps, calls, retries and ends may happen | none: ingest accepts any order | 45–47, 56, 74–76, 88–91, 102–108, 114–116 | Assumptions about the agent and goal, not presenter decisions |

Attempt attribution is not a duplicated decision.
Production never knows which attempt produced a row's text.
It discards the text on `:provider-retry`, and the model checks that discarding by recording the attempt in ghost variables.

Closing a row before the next step has two halves.
The presenter closes on stream end, `:error` and `:cancelled`.
The model's `startStep` guard `typed or lastOk` (46) adds the environment half: a goal iteration, which inserts no `:user` row, only follows a successful step.
`stepInv` relies on that assumption, so it cannot move into a presenter-side machine.

The same three rules also appear in the [TUI ingest](../extensions/adapters/presenters/tui/ingest.fnl) (15–88, retry at 206–208, cancel at 250) and in [stdio](../extensions/adapters/presenters/stdio/init.fnl) (`finish-stream!` at 83–88, triggers at 115–120).
Each presenter uses a different representation.
The TUI keeps a map keyed by `row-type:content-index` with no barrier scan and sets `final?` on the last closed row only.
On retry both presenters keep the open row: the TUI's `:provider-retry` branch (206–214) calls only `drop-superseded-attempt!` and updates retry status, without `finish-streaming-assistant!`.
Stdio keeps one current stream kind.
Sharing a machine across them would first require aligning that behavior.

### Size (measured)

| Artifact | Lines | Code lines | Of which |
| --- | --- | --- | --- |
| `ingest.fnl` | 173 | 152 | 34 in the row helpers (46–85); status and formatting are separate |
| Row decision predicates in `ingest.fnl` | — | about 9 | 51–52, 54–57, 63, 75, 84 |
| Row dispatch calls in `ingest.fnl` | — | 6 | 130, 144, 146, 149, 156, 160 |
| Row mutation in `ingest.fnl` | — | about 25 | row creation and append (64–71), close and clear (76–77, 85), row inserts in dispatch |
| `model.qnt` | 177 | 133 | 16 state variables, 73 in actions, 4 properties, 25 inductive strengthenings |
| Presenter decisions inside the `model.qnt` actions | — | about 14 | 49, 58–61, 77–80, 92, 104, 117–122 |
| Ghost attribution in the actions | — | about 8 | 43, 62–67, 90 |
| Environment protocol in the actions | — | about 15 | listed in the table above |
| Frame conditions (`x' = x`) in the actions | — | about 17 | a generated model would emit these |
| `witnesses.qnt` | 33 | — | five runs |
| `retry_drops_superseded_attempt_test.fnl` | 61 | — | three cases: retry, cancel, error |

The handwritten decision content is small on both sides.
Most of `model.qnt` is environment, attribution and frame conditions.
Most of the row code in `ingest.fnl` mutates rows.

## 2. Traces

Both traces are the existing regression cases, replayed through the probe.
The projected state is one stream slot, `(row-type, content-index)`, here the text slot `(:assistant-text, 1)`.
State is written as `open? reach? text? current?`, where `current?` means the slot's text belongs to the current attempt.

### Retry after partial output

| # | Bus event | Projected input | Machine action | Slot state after | Host UI mutation | Rows after (probe) |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | `:user` | `barrier` (all slots) | `barrier` | F F F F | append a `:user` row | `user` |
| 2 | `:llm-start` | none | — | F F F F | `thinking?` set | `user` |
| 3 | text delta `Hello wor` | `delta` | `open` | T T T T | insert a streaming row, append text | `user`, text `Hello wor` open |
| 4 | `:provider-retry` | `retry` (all slots) | `retry` | T T F F | clear the text of every open row, append a `provider-retry` row | `user`, text `""` open, `provider-retry` |
| 5 | text delta `Hello world.` | `delta` | `join` | T T T T | append to the row found behind the non-barrier `provider-retry` row | `user`, text `Hello world.` open, `provider-retry` |
| 6 | `:llm-end` | none | — | T T T T | usage and status | unchanged |
| 7 | `:assistant-stream-end` `final? true` | `close` (all slots) | `close` | F F F F | mark every open row closed with `final? true`, clear status | `user`, text `Hello world.` closed final, `provider-retry` |

The pure decisions are the action selected at steps 3–5 and the fact that step 5 counts as the first text of the new attempt.
The row's position, the reset of its text field and the `provider-retry` row are UI mutation.
The reused row stays above the `provider-retry` row.

The probe also streamed a thinking delta before the retry.
Its row was cleared at step 4 and never refilled, so step 7 closed an empty `assistant-thinking` row with `final? true`.
The [web layout](../extensions/adapters/presenters/web/layout.fnl) renders that row as `Thinking: ` (76–77).
The single-row model cannot see this residue, and no test covers it.
A slot machine would show it as `close` taken from `open? true, text? false`.

### Cancellation, then a step without a `:user` row

| # | Bus event | Projected input | Machine action | Slot state after | Host UI mutation | Rows after (probe) |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | `:user` | `barrier` | `barrier` | F F F F | append a `:user` row | `user` |
| 2 | text delta `Partial ans` | `delta` | `open` | T T T T | insert a streaming row | `user`, text `Partial ans` open |
| 3 | `:cancelled` | `close` (all slots) | `close` | F F F F | mark open rows closed with `final? false`, append a `cancelled` row (not a barrier), reset status | `user`, text `Partial ans` closed, `cancelled` |
| 4 | text delta `Fresh` | `delta` | `open` | T T T T | insert a new streaming row | …, `cancelled`, text `Fresh` open |
| 5 | `:assistant-stream-end` `final? true` | `close` | `close` | F F F F | close with `final? true` | …, text `Fresh` closed final |

Without the close at line 130, step 4 would join the cancelled row and show `Partial ansFresh`.
In production [the agent](../packages/core/src/fen/core/agent.fnl) calls `finish-stream-display` with `final? false` before emitting `:cancelled` (686–691).
That function emits `:assistant-stream-end` only when the attempt streamed a non-empty delta and the stream is not already closed (568–571), so whenever an open row exists the close arrives first and line 130 is defense in depth.
`:cancelled` also arrives directly from the session command (`extensions/behaviors/actions/sessions/commands/session.fnl:511`).
The probe gave the same rows with and without that stream end.
Step 4 without a barrier is excluded in production by the goal rule that the model encodes at 46, so the case is reachable only through the regression test and the model's second mutant.

A step signal does exist, but only for goal iterations.
The [goal companion](../extensions/behaviors/companions/goal/init.fnl) emits `{:type :info :source :goal :decision ... :iteration N}` from `emit-decision!` (112–121).
It does so at `:start` (418), at `:resume` (457, after the iteration count advances) and at `:continue` (`continue-now!`, 586–598, after the count advances and before `submit-iteration!`).
A typed prompt is marked by its `:user` row.
The web ingest stores the goal event as an ordinary `:info` row, which does not stop a join, and no production row decision reads it.
A probe confirmed both sides: `:user`, a delta `Done.`, the goal `:info`, then a delta `Next` gives one open row `Done.Next`, and with `:assistant-stream-end` before the `:info` the second delta opens a new row.
Production separates goal steps by that close, which the agent emits before the turn completes, not by the step signal.

A projection can map the goal `:info` to a `step` input and track a ghost flag for text from an earlier step.
The [step variant](#what-the-fragment-can-already-express) below does this.
If `step` only marks the ghost, as ingest behaves today, the step invariant fails over arbitrary event orders, and it holds only under the environment assumption that a close precedes every step.
If `step` also clears `reach?`, which would change production by treating the goal `:info` as a barrier, the invariant is inductive and catches the barrier mutant.
So `webRowsSingleStep` can be stated in a slot machine, but a faithful machine still needs `model.qnt`'s ordering assumption to discharge it.

### Projection

| Bus event | Slot input |
| --- | --- |
| `:assistant-text-delta`, `:assistant-thinking-delta` | `delta` to the slot keyed by row type and content index |
| `:provider-retry` | `retry` to every slot; the host appends a non-barrier row |
| `:assistant-stream-end`, `:error`, `:cancelled` | `close` to every slot; `final?` stays host data |
| `:user`, `:tool-call`, `:tool-result`, non-streaming `:assistant-text` or `:assistant-thinking` | `barrier` to every slot (with `step? true` for `:user` in the step variant); the host appends the row |
| `:info` with `:source :goal` and `:decision` `:start`, `:resume` or `:continue` | `step` to every slot in the step variant; not a barrier today, and the host appends an `:info` row |
| Everything else, including status-only events | none |

Slots are independent in `ingest.fnl`.
`find-streaming-row` skips open rows of other slots, and every interaction between slots is one of the broadcasts above.
That justifies checking one slot and keeping a table of slot states in the host.

### Operations missing from the fragment

| Needed by the code or model | In the current fragment | How a projection avoids it | Remaining cost |
| --- | --- | --- | --- |
| An ordered row sequence, scanned backwards to a barrier (46–60) | No sequences | Track only the newest reachable row per slot, with `reach?` cleared by a barrier | The host keeps the scan or a slot-to-row index |
| A map keyed by `(row-type, content-index)` | No maps | One machine state per slot, held in a host table | About 15 host lines, plus the independence argument |
| Update every open row (75–77, 84–85) | No quantifiers or collections | Broadcast loop in the host | As above |
| Row text concatenation (71) | `str` supports only equality | Abstract text to `text?` | Text stays in the host |
| Which row to create, extend, clear or close | `step` returns only state; outputs are future work in the [theory note](machine-theory.md#the-semantic-contract) | Dispatch on the action name from `enabled`, or diff states | An interpreter of about 25 lines |
| Spec-only ghost state (`model.qnt` 29–35) | Invariants are spec-only, but every field is compiled into `step` | Keep two booleans (`current?`, `mixed?`), or four with the step variant, at run time, or wrap them in the test only | Small |
| Environment assumptions (`model.qnt` 46, 56, 89, 105) | Guards disable inputs, but a presenter must accept every event | Leave them in `model.qnt` and keep every guard total | None in the machine |
| Totality, every input enabled in every state | The Quint adapter checks determinism only | Use `true` guards or complementary pairs, checked by a test | Test lines |
| A machine with no init parameters | `(init [] ...)` generates `pure def initOk(): bool`, called as `initOk()`, and Quint rejects it (QNT000) | Add a dummy parameter | One line; a real fix belongs in `packages/util/src/fen/util/machine/quint.fnl` |
| Step identity | Only goal iterations carry it, as `:info` with `:source :goal`; typed steps are marked by the `:user` row | Map both to a `step` input with a ghost flag | The invariant needs `model.qnt`'s close-before-step assumption, or a production change that makes the goal `:info` a barrier |

The zero-parameter failure is a measured adapter defect.
The `counter` example in [executable-machines.md](executable-machines.md#writing-a-machine) uses `(init [] ...)` and would hit it under `make check-machines`.

### What the fragment can already express

This 21-code-line sketch elaborates and runs unchanged through the existing workflow, apart from the dummy `slot` parameter.

```fennel
(defmachine web-row-slot
  (state {:open? bool :reach? bool :text? bool :current? bool :mixed? bool})
  (input :delta {})
  (input :barrier {})
  (input :retry {})
  (input :close {})
  (init [slot int] {:open? false :reach? false :text? false :current? false
                    :mixed? false})
  (action open :delta (not (and state.open? state.reach?))
          {:open? true :reach? true :text? true :current? true})
  (action join :delta (and state.open? state.reach?)
          {:text? true
           :current? (if state.text? state.current? true)
           :mixed? (or state.mixed? (and state.text? (not state.current?)))})
  (action retry :retry true {:text? false :current? false})
  (action barrier :barrier true {:reach? false})
  (action close :close true {:open? false :reach? false :text? false})
  (invariant single-attempt (not state.mixed?))
  (invariant text-is-current (or (not state.text?) state.current?))
  (invariant text-needs-open (or (not state.text?) state.open?)))
```

| Check (domain `{:params {:slot [1]} :steps 8}`) | Kind | Result |
| --- | --- | --- |
| Determinism and three invariants | Simulation of the generated model | hold |
| The invariants as one inductive invariant | Apalache proof | inductive in 5 s |
| All invariants from the initial state | Apalache bounded check | safe to 8 steps in 4 s |
| Retry keeps the superseded text (#631's fix removed) | Source mutant | `inv_single_attempt` violated |
| `join` ignores the barrier | Source mutant | `deterministic` violated (overlaps `open`) |
| A `:user` or tool row is not a barrier | Source mutant | survives: this sketch has no step input |

These are model results for the generated model, not observations of `ingest.fnl`.
The attempt invariant holds for every event order, which is stronger than `model.qnt`'s result under its environment protocol.
The surviving barrier mutant is the step property again.

A step variant (30 code lines) adds a `step` input for the goal `:info`, a `step?` field on `barrier`, and ghost fields `prior?` (the row holds text from an earlier step) and `mixed-step?`.
It was run through the same script with the same domain.

| Step variant | Kind | Result |
| --- | --- | --- |
| `step` marks the ghost only, as ingest behaves today | Simulation and Apalache | `inv_single_step` violated; the probe shows the real join |
| `step` also clears `reach?` (goal `:info` as a barrier) | Simulation of the generated model | all six invariants and determinism hold |
| The same, as one inductive invariant | Apalache proof | inductive in 6 s, after adding `prior? → not reach?` |
| The same, from the initial state | Apalache bounded check | safe to 8 steps in 5 s |
| Retry keeps the superseded text | Source mutant | `inv_single_attempt` violated |
| A `:user` or tool row is not a barrier | Source mutant | `inv_single_step` violated |

The first row is the honest result for today's presenter: without an environment assumption a step join is reachable through the event interface, and the presenter avoids it only because the agent closes the stream first.
The fragment cannot state that assumption, so it stays in `model.qnt`.

## 3. Cost and recommendation

| Item | Kind | Amount |
| --- | --- | --- |
| Handwritten decision logic a machine would replace | measured | about 9 predicate lines and 6 dispatch lines in `ingest.fnl` |
| Row mutation that stays in the host | measured | about 25 lines, moved into an action interpreter, not removed |
| Machine source | measured on the sketch | 21 code lines (30 with the step variant), a 1-line domain and 2–3 mutants |
| Adapter: event projection | estimate | about 20 lines |
| Adapter: per-slot table and broadcasts | estimate | about 15 lines |
| Adapter: interpreting action names as row mutations | estimate | about 25 lines |
| Conformance test against the real ingest | estimate | 100–150 lines; the turn pilot's `conform_test.fnl` is 281 (measured) |
| Production use | dependency | the packaged-reload work in [#726](https://github.com/acmiyaguchi/fen/issues/726) |
| Net production code | estimate | about 60–70 more lines than today |

Independent expectations that must stay:

- `spec/presenters/proofs/web-rows/model.qnt` with `witnesses.qnt`, `checks.tsv`, `mutants.tsv` and `verify.tsv`, because the environment protocol, including close before step, `webOkReplyShown` and the step property under that protocol cannot be stated in a slot machine.
- `extensions/adapters/presenters/web/tests/retry_drops_superseded_attempt_test.fnl`, whose three cases are the traces above and the only behavioral statement of row placement.
- The #631 entries in `spec/presenters/FINDINGS.md`, `spec/presenters/model.qnt` and `spec/presenters/witnesses.qnt`, which cover web and stdio together.

### Why defer

1. The duplication is too small to repay a machine.
   About nine lines of decision logic would move, while roughly 25 lines of mutation and about 60 lines of adapter code would remain or be added.
   The roadmap's stop rule applies: the machine would mirror the UI's mutable row store.
2. The step property needs an assumption the fragment cannot state.
   A step signal exists only for goal iterations, only as an `:info` event, and production row handling ignores it.
   A slot machine can map it to a `step` input and catch the barrier mutant, but against today's presenter the step invariant holds only if a close precedes every step, which is `model.qnt`'s environment protocol.
   Making it hold in the machine alone would change production by treating the goal `:info` as a barrier.
3. A natural encoding needs four things the fragment lacks: collections, outputs, spec-only state and a totality check.
   Each workaround adds host code instead of removing it.
4. Production use is blocked on [#726](https://github.com/acmiyaguchi/fen/issues/726) in any case.

The scratch run did produce evidence: the fragment expresses the slot rule, and the workflow proves the attempt invariant for every event order.
It also found two gaps worth a parent decision: the empty `Thinking: ` row after a retry, and the zero-parameter Quint failure.

Revisit if one of these changes:

- The web, TUI and stdio presenters agree to share one slot rule, which would make one machine replace three handwritten copies.
- The event stream gains explicit attempt and stream-close boundaries, as the [spec overview](../spec/README.md) proposes for an event stream that presenters fold, and a step boundary for every step rather than only goal `:info` events, which presenters act on.
- The fragment gains explicit outputs, so the interpreter shrinks to applying emitted commands.

### If the parent chooses revise: one bounded comparison

Add the step variant, with `step` marking the ghost only, as a test-only `spec/machines/web-rows/` directory with `machine.fnl`, `domain.fnl`, `mutants.tsv` and a `conform_test.fnl`, and run it through `make check-machines`.
The test drives the real `ingest.append-event` and the compiled machine over every event sequence of length up to 5.
The alphabet is a text delta at index 1, a thinking delta at index 0, `:provider-retry`, `:assistant-stream-end` with `final?` true and false, `:error`, `:cancelled`, `:user`, `:tool-call`, `:tool-result` and `:info`, including the goal `:info`: 11 events and about 177,000 sequences.
After every event, project the transcript to `open? reach? text?` per slot and compare it with the machine's slot states.
Leave `extensions/` and `packages/` unchanged.

Exit with "worth a pilot" only if all of these hold:

- Every prefix agrees, or each disagreement is explained as documented host behavior, such as unreachable open rows.
- The machine's #631 mutant violates `inv_single_attempt`, and a test-local copy of the ingest with `drop-superseded-attempt!` removed is caught by the comparison.
- The barrier mutant violates `inv_single_step`, and the step-join counterexample is reproduced as a real `Done.Next` join in the ingest, confirming that the remaining guarantee is the close-before-step assumption.
- `make check-machines` passes without timeouts, and the new files total under about 200 lines.
- The empty-row residue is recorded as intended behavior or as a finding.

Stop and keep deferring if the projection needs a UI-specific primitive or a second workaround for coupling between slots, or if the adapter is more than twice the size of the machine.

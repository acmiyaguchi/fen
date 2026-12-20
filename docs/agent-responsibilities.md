# Agent responsibilities

At `f6ff56f0`, [the agent](../packages/core/src/fen/core/agent.fnl) interprets two machines and owns one mutable transcript.
The target for #758 is to keep that division and remove duplicate decisions wherever the existing owners can serve both callers.
The [kernel review](kernel-simplification.md) records the implementation choices and verification scope.

## Before and after

| Responsibility | Baseline | Target and reason |
| --- | --- | --- |
| Start a request | `make-agent`, `build-options`, `visible-tools`, `build-context`, `complete-messages` adapt host and provider inputs. | Retain per-request projection and the explicit cache-key override. Moving the session fallback to construction would freeze the session id. |
| Interpret a turn | `step` and `step-loop` supply observations to [turn.step](../packages/core/src/fen/core/turn/machine.fnl). | Keep cap, refusal, failure and continuation decisions in the machine. The interpreter executes the returned command and supplies the actual poll or settlement result. |
| Deliver input | `user-message`, `inject-user-lines!`, `take-lines`, `inject-after-natural-stop!` and `request-reply!` use host callbacks. | Keep queue ordering at the request and natural-stop boundaries. The holder owns unread lines. A turn observes whether anything was appended, since taking an empty line can append nothing. |
| Plan calls | Agent and tools each searched the registry. The agent indexed paths after building a distinct list per edit. | [Tools](../packages/core/src/fen/core/tools.fnl) now owns the lookup. Keep the one reply-wide conflict index in the interpreter. [Batch planning](../packages/core/src/fen/core/batch/plan.fnl) still decides grouping. |
| Execute and commit | `run-tool-calls` flushes runs, `run-serial-tool-call` executes one, `run-parallel-tool-batch` drives coroutines. | Keep actual tasks, exceptions and output in the runtime. [Batch](../packages/core/src/fen/core/batch/machine.fnl) decides launch, resume, cancel, commit prefix and settlement. `append-tool-output!`, failure and synthetic paths write ordered results. |
| Close the turn | `make-yield` propagates cancellation. `open-tool-calls` and `close-turn!` repair the transcript and record the outcome. | Retain a local ordered block filter for mixed versions. Count answers by call id within the latest exchange and close only the outstanding calls. Holder release belongs to the caller. |
| Emit observations | `complete-once`, stream handler and display helpers report deltas, whole blocks and stream closure. | Share delta forwarding and derive display success from the last visible block. Keep one event sequence for all presenters. |

## Execution traces and safety checks

- **Two successful tools.** A reply with calls A and B produces an execute command.
  With a cooperative parent and compatible parallel metadata, the planner extends one run.
  The interpreter emits call starts in launch order, resumes live tasks and reports observations to the machine.
  Even if B finishes first, commit appends A then B, including their result events.
  The turn consumes one settlement and requests again.
  An ordinary text reply with no queued input ends the turn and the caller releases the holder.
- **Failed child.** If B throws while A succeeds, the batch settles B as a failure and preserves A's result.
  An exception outside child execution can instead escape the batch.
  The close boundary then reads the actual transcript, pairs missing calls with synthetic errors and rethrows the original failure.
  Removing this pass leaves the next provider request invalid when context creation fails before the first launch.
- **Partial settlement.** Suppose B completes, A remains live and C has yet to launch.
  On parent cancellation the batch cancels live children and commits through B in call order, including a synthetic result for cancelled A.
  Unwinding to the turn boundary pairs C without repeating A or B.
  A late release for this holder must leave a newly acquired holder and its input untouched.
- **Before a request.** A pre-armed cancel suppresses the drain, preserves `llm-start` and the cooperative yield, then aborts before dispatch.
  After injection the line stays delivered even if cancellation arrives at that yield.
  At natural stop a cancel before a drain unwinds immediately because another yield is not guaranteed.
  In either case the abort marker stays in history, provider projection omits it, and release returns unread steering before RPC `turn-complete`.
  Follow-ups remain queued.
  See [steering traces](../spec/wire/FINDINGS.md) and [holder regressions](../packages/core/tests/tasks_test.fnl).

For #712, the only shared decision selected for removal is the duplicate registry lookup (#750).
The batch knows a prefix of one run, the turn machine knows whether a reply has calls, and the transcript can contain earlier runs and calls never launched.
Replacing the final scan with either machine's counters would require transporting per-call identities and actual append progress through exceptions.
The [unwind tests](../packages/core/tests/step_unwind_pairs_open_calls_test.fnl) and [agent tests](../packages/core/tests/agent_test.fnl) discriminate these cases.
Progress still assumes a driver that resumes work and provider activity that eventually stops, as specified in the [formal boundary](formal-core.md).

## Ranked changes and retained policy

1. **Share lookup (#750).** Remove the second search and use the current tools table at planning and dispatch.
   A missing planner export after partial reload falls back to serial execution.
   Reversing duplicate registrations exposes stale or last-match selection in the agent tests.
2. **Simplify preflight (#751).** Keep one index for single paths and file lists, including overlaps across forms.
   The last index for a path suppresses repeats in one call.
   Paths compare as strings, and the retry text lists a call's conflicting paths in sorted order rather than hash order.
   A per-call guard permits a partial write and a new whole-reply hook adds plumbing for one tool.
   The [mock loop](../extensions/adapters/providers/mock/tests/agent_loop_test.fnl) checks which tools reached execution, unaffected calls, result order and retry advice.
   Only nonempty string or numeric edit paths are indexed, so other tools and malformed edit arguments reach ordinary validation and execution.
   The mock regression repeats a table, a boolean and an empty path across two edit calls each, plus another tool's path, and fails if any one of the edit-name, type or empty-path guards is removed.
3. **Share display mechanics (#754).** One delta mapping and one last-visible index remove duplicate branches and a redundant flag.
   Keep visibility and closure centralized as described below.
4. **Shorten extraction (#752).** Replace the accumulator loop with ordered collection.
   Keep the private accessor for compatibility, avoiding a new conditional and a second extraction path.
5. **Retain request-time lookup (#710).** Interactive agents survive session rotation.
   Print and JSON step the host agent directly, and an RPC subagent runs in its own process with its own active backend.
   The backend supplies the current id only when the caller omitted a key.
   A host callback could remove one import but adds a construction option and requires every host to keep the callback current.
   The process-wide backend cannot distinguish two simultaneous hosts by itself.
   Independent keys need explicit overrides in that case.
   The agent tests cover changing ids, replacing the backend function, no active session and explicit overrides.
   A construction-time capture would send the previous session's key after a switch.

## Mixed-version access (#752)

[Core reload](../packages/core/src/fen/core/extensions/loader/reload.fnl) replaces table contents in place on success, restores a failed module and records failures per module.
A successful agent reload therefore does not imply a successful [types](../packages/core/src/fen/core/types.fnl) reload.
Both baseline and revised agents can dispatch and pair calls with either the current types table or one missing only `assistant-tool-calls`.
Other constructors and accessors used by the agent must still exist.
The mock provider and shared streaming finalizer directly require the public accessor, so this local guarantee cannot establish compatibility for those providers.

The unwind fixture removes that export from the live table, returns two calls separated by text, throws during context creation, restores the export and checks the original exception and ordered pairing.
Replacing both agent reads with direct module calls in a disposable copy failed the new fixture.
A bare call-time lookup observes the missing export at precisely the point when cleanup must still work.

## Presentation boundary (#754)

On a successful unstreamed reply, emit nonempty text and thinking blocks in order.
Only the last visible block of a natural stop gets the final flag.
The thinking spacer hint is presentation policy shared by consumers.
A final reply without visible blocks still emits a text fallback.
Visible streaming suppresses whole-block replay, and `finish-stream-display` closes an open stream once, including on unwind.
The returned assistant message enters history once regardless of delta count.

[TUI](../extensions/adapters/presenters/tui/ingest.fnl) and [web](../extensions/adapters/presenters/web/ingest.fnl) assemble rows and clear superseded attempts on retry.
The empty thinking row in #745 arises when web clears a row and the next attempt supplies no thinking.
Removal of that row belongs in web ingestion.
[RPC](../extensions/adapters/presenters/rpc/init.fnl) forwards recognized display events through the [wire schema](../packages/util/src/fen/util/wire/init.fnl).
[Print](../extensions/adapters/presenters/print/init.fnl) and [JSON](../extensions/adapters/presenters/json/init.fnl) use the result and outcome, with [progress](../packages/util/src/fen/util/turn/progress.fnl) on stderr.
Moving stream suppression to the presenters would duplicate the visible and closed flags across consumers and change the events seen by extensions.
A repeated final block after a delta or a second stream end on cancellation would violate the agent event fixtures.

## Focused evidence

Use `make test TESTS="packages/core/tests/agent_test.fnl packages/core/tests/tools_test.fnl packages/core/tests/step_unwind_pairs_open_calls_test.fnl extensions/adapters/providers/mock/tests/agent_loop_test.fnl"` for runtime regressions.
Use `make check-spec SPECS="spec/core/turn spec/core/batch spec/network spec/wire"` for sampled model checks and conformance, including negative controls where provided.
Use `make check-refinement` for composition and progress checks.
These commands answer distinct questions.
The composition model cannot detect an omitted display event or an absent Fennel export.

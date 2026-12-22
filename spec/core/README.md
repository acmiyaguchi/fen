# Core primitives

The domain models under `spec/` describe today's code, one subsystem at a time.
Their findings converge on a small core (see "The small core" in [`../README.md`](../README.md)).
Each directory models one primitive.
See [the formal core](../../docs/formal-core.md) for notation, derivations and the [contract template](../../docs/formal-core.md#adding-a-primitive).

## How a primitive is used

| File | Purpose |
| --- | --- |
| `abstract.qnt` | The contract as an abstract state and a step relation (`absNext`), pure definitions only, so concrete models can import it. |
| `model.qnt` | The abstract machine or projection laws. See `verify.tsv` for the specific inductive or bounded obligations. |
| `<name>.qnt` | Pure helper functions a domain may share (e.g. `turn.qnt`'s replay rule). |
| `witnesses.qnt`, `mutants.tsv` | Reachability of the interesting cases, and broken variants the invariants must catch, so the proof is not vacuous. |

A domain refines a primitive with a **refinement mapping** from its own state to the abstract state, and a **monitor**: a ghost copy of the previous abstract state, and the invariant `absNext(prevAbs, absOf(state))`, which says every concrete step is an abstract step or a stutter.
The mapping reads what the concrete state actually holds (for close-turn, the calls the history leaves open); it must not repair in-flight state first, or it would hide the very bugs the monitor is for.
When the monitor holds, the abstract invariants hold for the domain too; when it fails, the counterexample is a concrete step that no correct owner could take.

Sharing pure functions between domains (as sessions shares `turn.qnt`'s replay rule) is reuse, not refinement: a wrong shared rule would pass everywhere.
That is why the replay rule also has its own laws (`replay/`), checked independently of any domain.

## Primitives

| Primitive | Issue | Status | Refined or used by |
| --- | --- | --- | --- |
| [composition](composition/model.qnt) — mailbox ownership across turns and parallel runs | — | inductive over two turns, one exclusive request and repeated two-call batches | [Agent replay](composition/conform_test.fnl) at coroutine yields |
| [context](context/model.qnt) — provider-visible history | — | three laws bounded through length four and every split | [Fennel conformance](context/conform_test.fnl) for visibility, token eligibility and the agent request path |
| [batch](batch/model.qnt) — tool calls grouped into runs, and one parallel run executed | — | planner: five laws bounded through four calls and every cut (~45 s); machine: ten laws in every reachable state of one to three tasks (~20 s, no solver) | Fennel conformance for every planner step, a shipped machine generated from the checked one, and agent execution of 340 call lists |
| [turn](turn/abstract.qnt): close-turn | #668 | abstract spec proved inductively (~10 s) and to 10 steps | agent-loop: `currentRefines`/`fixedRefines` monitors on the integration model (sampled), and `proofs/loop` (bounded-safe to 12 steps) |
| [replay](replay/model.qnt): replay of a log cut anywhere | #668 | six laws bounded-safe over every log of up to 5 entries (2–13 s each) | sessions (`fixed` replay, provider check, doctor; `proofs/replay` checks the sessions projection against the same laws) |
| [store](store/abstract.qnt): kernel lock plus atomic replace | #669 | abstract spec proved inductively (~5 s) and to 10 steps | sessions (`proofs/lock`, `proofs/persistence`), auth (`proofs/rotation`), tools (`proofs/file-commit`) |
| [job](job/abstract.qnt): process group and output capture | #670 | abstract spec proved inductively (~8 s) and to 10 steps | tools (`proofs/process-group`, `proofs/popen-cancel`, `proofs/output-envelope`), subagents (`proofs/lifecycle`) |
| [tasks](tasks/abstract.qnt): one task table with turn-keyed ownership, async request table, and countdown budgets | #671 | `tasksSpec` proved inductively (~16 s) and to 10 steps; `requestsSpec` proved inductively (~70 s), including the turn mailbox (`steeringConservedInv`, `followUpsConservedInv`, `followUpOrderInv`, `queueLenConsistentInv`); the implemented mailbox is `proofs/holder`, and `conform_test.fnl` replays `holderSpec` traces through `fen.core.tasks.step` | scheduler (`proofs/cancel-arm`, `proofs/pump`), tui-turns (`proofs/ctrl-c`, `proofs/side-ownership`), serve (`issueRefines`/`proposedRefines`/`proposedTuiRefines`, `proofs/requests`) |
| [ledger](ledger/abstract.qnt): usage as a fold over one log | #672 | abstract spec proved inductively (~11 s) and to 10 steps | context (`proofs/ledger`), presenters (`proofs/outcome`) |
| [contrib](contrib/abstract.qnt): per-owner extension contribution map | #673 | abstract spec proved inductively (~6 s) and to 10 steps | extensions (`proofs/contrib`, `proofs/turn-identity`), context |
| [runs](runs/abstract.qnt): subagent run table and mailbox | #674 | abstract spec proved inductively (~2 s) and to 10 steps | subagents (`proofs/lifecycle`), wire (`proofs/acks`) |
| [policy](policy/abstract.qnt): child policy derived from the parent | #675 | abstract spec proved inductively (~9 s) and to 10 steps | subagents (`proofs/inheritance`), auth (`proofs/pinning`), extensions (`proofs/validation`) |
| [reload](reload/model.qnt): /reload phases atomic under cancel and failure | — | `fixed` proved inductively (~5 s) and to 14 steps; `before` (cancel at `:after-core`/`:after-extensions`, cancel after `recover!`) is witnessed violating `cancelLeavesOld`/`registriesNotLost`/`mixTracked` | uses tasks (`proofs/holder`, holder release) and contrib (per-owner rollback); code: `sessions/commands/session.fnl` `CANCEL-POINTS`. [Conformance](reload/conform_test.fnl) replays the core pass through `reload-core!` without cancellation. The [command replay](reload/command_test.fnl) drives one trace for each named [scenario](reload/command.qnt), including cancels, recovery and the extension pass, through the real `/reload` with added probe yields. The [loader model](reload/proofs/loader/model.qnt) refines the phase model with fingerprints, failure records, helpers, several owners, rollback, recovery, the compiler batch and edits during a reload, proved inductively per transition for three instances (`make check-reload-proof`); its [replay](reload/proofs/loader/conform_test.fnl) drives random traces and four named scenarios through the real `/reload` and checks that a stale fingerprint and a lost registration each fail at the first divergent step. The [reload refinement](../../docs/reload-refinement.md) records its scope |

## context

**Domain and owner.** The agent selects an ordered subsequence of canonical history before host conversion.
The separate [context integration model](../context/model.qnt) covers prompt caching and usage across a session.

**Definition.** [Projection](context/model.qnt) retains all non-assistants, ordinary assistant messages and nonempty aborted replies.
Position identifies an occurrence independently of its payload.

**Laws.** [Exact subsequence, idempotence and concatenation](../../docs/formal-core.md#laws-and-derivations) hold for fixed visibility.

**Implementation mapping.** [The monitor](context/conform_test.fnl) maps messages to role, stop class and emptiness.
It captures the agent request with identity conversion, checks and removes the probe prompt, and compares the remaining objects by identity in order.

**Evidence.** [Bounds](context/verify.tsv), [witnesses](context/witnesses.qnt) and [mutants](context/mutants.tsv) cover the projection independently of provider serialization.
See the [ledger](../../docs/formal-core.md#verification-ledger) for the distinct model and implementation domains.

## Composition

**Domain and owner.** The main mailbox grants a turn exclusive use of the session until its coroutine exits.
The [composition model](composition/model.qnt) allows two turns, one queued exclusive job and any number of replies per turn.
Every tool reply contains two parallel calls with a cap of two.
Both tools suspend twice, so the parent reaches a cancellation checkpoint with both children live.

**Definition.** Each joint transition must project to a [lease step](tasks/proofs/lease/model.qnt) and an [abstract turn step](turn/abstract.qnt), including stutters.
The model records the holder ID at turn start and batch launch separately.
The [batch machine](batch/machine.fnl) supplies the states at the parent yield, successful commit and cancellation commit.
The [batch machine test](../../packages/core/tests/batch/machine_test.fnl) drives the shipped machine to those three states and checks the fields used by the induction.

**Laws.** An open turn owns the current lease, and a live batch belongs to that turn.
An exclusive job cannot preempt either.
A stale cancel and release leave a newer holder intact.
Cancellation at the yield after the tool reply prevents launch.
Cancellation at the batch yield unwinds the children and close answers the outstanding calls before release.
The model distinguishes closing the agent from returning its coroutine.

Once the provider stops issuing calls, the following rank decreases on every change to the turn, batch or running body.

| Rank | Remaining work |
| --- | --- |
| 5 | Calls ready to launch |
| 4 | Batch suspended |
| 3 | Awaiting a reply |
| 2 | Final reply received |
| 1 | Body must return |
| 0 | Lease released |

Eventual release assumes the driver keeps advancing the body, including resuming suspended work, and the provider eventually stops issuing calls.
The rank permits stuttering on stale inputs and job requests.
It gives no wall-clock deadline or fairness guarantee.

**Exit progress.** The [exit model](composition/proofs/progress/model.qnt) reuses this rank with a budget of two tool-bearing replies per turn, at most two turns, three acquisitions and one retained abandoned body at a time.
While held, its measure is `11 × remaining replies + 2 × rank − cancel bit`.
Each budget unit outweighs the largest doubled rank, and the cancel bit distinguishes a newly accepted cancellation.
The measure is zero when idle.
Induction checks that each held state has an enabled orderly transition and changes to the held computation strictly lower the measure.
This allows request and stale-callback stutters and still requires the driver to advance the computation.
A failed spawn consumes a holder ID before release.
A parent exception closes the turn with an error.
Forced abandonment ends the lease without requiring the dropped agent to complete its turn contract.
The model tracks a late event separately from stale cancellation and release.
The [six witnesses](composition/proofs/progress/witnesses.qnt) and [mutants](composition/proofs/progress/mutants.tsv) exercise the exits and check that a lost release path or a missing reply budget decrement is detected.

**Implementation mapping.** [Trace replay](composition/conform_test.fnl) drives the real scheduler, mailbox submission, agent and parallel interpreter with a scripted provider and yielding tools.
A wrapper yields after the agent returns so the test can inspect the outcome before release.
The test compares holder IDs, queued requests, cancellation, batch ownership, open call counts and outcomes at each step.
It checks result IDs in transcript order against the actual assistant calls, including synthetic cancellation results.
The negative run hides the active batch from the observation.
The [effect monitor](composition/effects.fnl) records scheduler outputs and child steps without changing their return values.
Every action has an ordered effect list, including empty lists for silent steps.
Replay also checks the registered coroutine and the index and identity of each appended message.
Four additional negative runs corrupt a successful commit by dropping, duplicating, swapping or misattributing results.

**Reverse direction.** [Seeded walks](composition/reverse_test.fnl) drive the mailbox with 160 sequences of 40 stimuli independently of Quint.
They keep at most one waiting job and one pending offer and target holder IDs zero through five.
The driver classifies each step from the source projection and stimulus before consulting its outputs.
It submits 466 distinct ground claims to an [independent relation](composition/allowed.qnt), including busy starts, negative cancellation acknowledgements, silent resumes and releases.
The driver reads holder IDs from assistant messages, tool executions, results and release outputs.
Quint must reject 57 additional claims that attribute these effects to a previous ID.
The projection retains pending call count and ordered result IDs, hides internal resume rounds and clears the awaiting flag outside open turns.
For every distinct commit, Quint must reject the same observation with its results swapped.
These walks sample the integrated runtime, while the [scheduler search](composition/edges_test.fnl) exhausts a finite domain of the scheduler alone.

**Evidence.** [Induction](composition/verify.tsv) covers the finite model at arbitrary depth.
[Witnesses](composition/witnesses.qnt) reach both cancellation points and a second turn after exclusive work.
[Mutants](composition/mutants.tsv) exercise early release, preemption, launch after cancellation, wrong ownership, stale release, live children at close and loss of progress.
Replay samples 100 traces of 20 steps by default.
Separate [variable-batch tests](composition/variable_test.fnl) cover 117 concrete schedules, including cancellation between launch rounds.
[Failure tests](composition/failure_test.fnl) check delivery across tool and parent failures.
[Exit tests](composition/exits_test.fnl) show that dropping a suspended holder releases its lease while a retained coroutine can still emit events.
Those examples extend runtime coverage beyond the induction.
Provider failures, arbitrary tool behavior, side sessions and the internals of reload remain outside this composition.

## batch

The primitive has two parts.
The planner groups one reply's tool calls into serial calls and capped parallel runs.
The machine executes one parallel run and decides which results the transcript receives.
Both are pure decisions in the `decisions` group; the agent owns coroutines, the task table and the transcript.

### Planner

**Domain and owner.** The agent plans the tool calls of one assistant reply before executing any of them.
Each call contributes whether its tool opted in to concurrency, whether it conflicts with another same-file edit, and the tool's raw cap.
Whether the caller can yield applies to the whole reply.
Detecting conflicts stays in the runtime.

**Definition.** [The projection](batch/plan.qnt) maps an ordered call list to a list of runs.
A call is eligible when the caller can yield, its tool is parallel-safe and it has no edit conflict.
Every ineligible call is a serial run of one, and consecutive eligible calls form one parallel run.
A raw cap normalizes to its floor, a positive fraction to one, and anything else to the default of four.
A parallel run's cap is the smallest normalized cap among its calls.
`plan` is the left fold of the decision step `extend`, exactly as the runtime performs it.

**Laws.** Each law is stated with independent oracles, so a wrong planner rule cannot weaken its own check.

| Law | Statement | Violated by |
| --- | --- | --- |
| `cover` | Joining the runs gives every position exactly once, in order | Dropping or reordering a call |
| `shape` | A serial run is one ineligible call; a parallel run holds only eligible calls | An edit conflict joining a run, or a fractional cap rounding to zero |
| `maximal` | Two parallel runs are never adjacent | Starting a new run for every parallel call |
| `minimum` | A parallel run's cap is at least one and equals the smallest normalized cap of its members | Using the largest cap |
| `barrier` | When either side of a cut is a serial call or an end, planning each side and joining equals planning the whole | Losing positions after a barrier |

The barrier law is what lets serial tools act as scheduling barriers: execution on one side of a barrier cannot change the plan on the other.

**Implementation mapping.** [`fen.core.batch.plan`](../../packages/core/src/fen/core/batch/plan.fnl) exports `extend : Run? × bool × Call → Run?`, where nil corresponds to the model's cap 0.
The agent folds it over each reply's calls and flushes the open run before each serial call and at the end.
[The step conformance test](batch/plan_conform_test.fnl) maps each concrete raw cap to its model class (positive or not, and its floor).
It observes `extend` for 13 concrete caps on every combination of open run, cooperation, safety and conflict, and checks the 240 distinct claims against Quint.
[The execution conformance test](batch/agent_conform_test.fnl) observes the fold.
It runs the real agent on all 340 call lists of one to four calls over four tools (serial, and parallel-safe with caps 1, 2 and 8).
Each call yields at least once, so a run's observed width is the smaller of its cap and its length.
A call joins the open run until a result is committed, which recovers the runs from the trace.
α maps a plan to `widths`: positions and width, forgetting whether a one-call run was parallel, which execution cannot observe.

### Machine

**Domain and owner.** The machine decides one parallel run over counters only: tasks launched, live, completed, the last task that finished on its own, and the first reason the run unwound.
The runtime performs each command named by `phase` and reports what happened as the next input.
It launches a task, resumes every live child once per round, yields the parent, cancels live children, and finally commits results 1..last in call order before returning or re-raising.
Calls after `last` stay open for the close-turn boundary, as in the [turn contract](#turn).

**Definition.** [The machine](batch/machine.fnl) and `settle`, which chooses one task's result from its own ending and the unwind reason.
`make machines` generates the shipped [`fen.core.batch.machine`](../../packages/core/src/fen/core/batch/machine.fnl) from it, as described in [executable machines](../../docs/executable-machines.md).

**Laws.** The `checking` block of [the machine](batch/machine.fnl) adds an adversarial runtime, and the shipped module leaves it out.
Children finish in any order with any outcome, the parent may unwind at any yield, and a cancelled child may finish, fail or yield again.
It records what really happened to each task, so the laws never trust the machine's counters.

| Law | Statement | Violated by |
| --- | --- | --- |
| `cap-respected` | At most cap children are live | Launching one past the cap |
| `counters-match` | Live and completed counters agree with the recorded tasks | — |
| `launch-order` | Tasks launch in call order | — |
| `unwind-first` | The run reports the first reason it unwound | A cancelled child overwriting an earlier error |
| `no-yield-unwound` | The parent never yields after an unwind | A round ignoring an unwind |
| `no-launch-unwound` | No task launches after an unwind | A launch ignoring its own cancellation |
| `fills-cap` | A round starts only with the cap full or every task launched | Never launching again after a yield |
| `prefix-ends-finished` | The committed prefix ends on a task that finished on its own | Letting a cancelled task extend the prefix |
| `answers-a-prefix` | Exactly tasks 1..last are answered at commit; later calls stay open for close-turn | — |
| `answer-is-its-own-ending` | Each result depends only on its own task's ending and the unwind reason | Labelling interrupted calls as cancelled |
| `keeps-finished` | A task that finished on its own always has its result committed | Letting the latest finisher set the prefix |
| `all-on-success` | Without an unwind every call is answered | — |
| `children-settled` | No child is running when the run ends | Returning without cancelling live children |

The [properties](batch/properties.fnl) add that a run stops only once it has committed, that a finished run never yields, and that a cancelled run finishes when its children do.
Answering a prefix is the abstract `answer` step of the [turn contract](turn/abstract.qnt).
Because each result is a function of its own task's ending, the committed sequence does not depend on finishing order.

**Implementation mapping.** The laws and the shipped module come from one declaration, checked in all 5,014 reachable states for one to three tasks and caps one to three.
The block's `assume` forms are what the agent promises: it reports running children once per round, in call order, and ends a round only after the last one.
Exploration does not test that the agent keeps those promises; the execution conformance test above covers them only for the call lists it runs.
The [machine test](../../packages/core/tests/batch/machine_test.fnl) checks what the laws cannot see: the shipped `settle` and inputs a phase must refuse.
The execution conformance test above also checks the machine's observable behavior: under forward and reverse finish orders, every call is answered once, in call order, and both transcripts are identical.

**Evidence.** [Bounds](batch/verify.tsv), [witnesses](batch/witnesses.qnt) and [mutants](batch/mutants.tsv) for the planner, and `make check-machines` for the machine.
The negative conformance run reports a fractional cap as zero and reports results in finish order; each file fails on its own.
The fractional cap is the bug this extraction fixed: the agent previously rounded a cap of 0.5 down to 0 and never launched the run.
Unverified: cancellation and crash paths through the real agent are covered by example tests in [agent_test.fnl](../../packages/core/tests/agent_test.fnl), not enumerated.
Edit-conflict detection is observed only through `extend` and example tests.
The [agent-loop integration model](../agent-loop/model.qnt) still answers a whole batch on cancel and ignores the cap; this primitive now describes the code.

## turn

Abstract state: the open calls (in order), whether a turn is open, whether the model is owed a reply, the outcome, whether an `:error` was announced, and the parity of the model's replies (so a reply nobody owed is a visible step, not a stutter).

| Abstract step | Allowed when |
| --- | --- |
| user input | nothing is open |
| reply (with any calls) | the turn is open, the model is owed a reply, nothing is open |
| answer (the next k calls, in order) | calls are open |
| signal error | the turn is open |
| close (pairs everything open, one outcome) | the turn is open; `ok` only if the model's reply is the newest thing in context; `error` only if announced |

Inherited invariants: a closed turn has nothing open, an outcome exists exactly when the turn is closed, an error outcome was announced, and the model is never owed a reply while a call is open.

Today's agent loop fails refinement in five ways, one per bug: a `:length` reply closes the turn with its call open (#606), a crash does too (#607), the model is asked for a reply nobody owed (#608), and a refused (#609) or capped (#610) turn closes `ok` while the model is still owed a reply.
The fixed loop refines the spec.

## replay

Laws, each checked on one log chosen in `init` (one Apalache step, every log of up to 5 entries over call ids {0, 1}, including orphan, duplicate, and reordered results):
`replayValid`, `replayKeepsValid`, `doctorCleanIffValid`, `closeTurnValid`, `closeTurnIdempotent`, `replayEqualsClose` (a log cut at any point replays to what close-turn gives in memory).
`replayIdempotent` follows from `replayValid` and `replayKeepsValid`; it stays a sampled check, because replaying a replay is what makes Apalache time out.

## tasks

### Session scheduling

`fen.core.tasks` exposes the public API.
[`tasks.plan`](../../packages/core/src/fen/core/tasks/plan.fnl) routes offers and selects the next holder after admission.
[`tasks.machine`](../../packages/core/src/fen/core/tasks/machine.fnl) applies that decision to a copy of the session and returns ordered outputs.
[`tasks.runtime`](../../packages/core/src/fen/core/tasks/runtime.fnl) commits the session before registering coroutines and emitting events.
Spawn failures return as inputs fenced by holder ID.

**Finite decisions.** The mailbox machine projects each input after admission and before selecting work.
Two states with the same projected facts must give the same planner result.
The [Quint relation](composition/policy.qnt) defines which results are permitted for each input.
The [policy test](composition/policy_test.fnl) checks all 216 input and result pairs, including the denied alternatives.

| Decision | Facts observed | Inputs | Results |
| --- | --- | ---: | --- |
| Choose work | Occupied, pending turn, waiting jobs, one of four triggers below | 32 | Turn, exclusive, none |
| Route a line | Holder kind, target class, explicit follow-up flag | 24 | Start, steering, follow-up, busy, stale |

The target classes are local, idle-only, current turn and another turn.
An explicit follow-up ignores the target.
The test includes every combination, even a current target without a running turn.
The decision to start a turn leaves the machine responsible for choosing the exact line and emitting exact counts.
Queues of lengths one and 10,000 exercise that distinction.

For an idle session, a turn is pending exactly when the start flag is set and the follow-up queue is nonempty.
The columns below describe the state after inserting the offered line or requested job.
An occupied session never starts another holder.

| Input | Turn pending | Only jobs ready |
| --- | --- | --- |
| `next-job` | Start the requesting line | Start the oldest job |
| `offer-start` | Start the requesting line | Wait |
| Immediate `request-job` | Wait | Start the oldest job |
| Deferred `request-job` | Wait | Wait |

[`turnPriorityInv`](tasks/proofs/holder/model.qnt) checks the previous and current holder across each transition.
An idle session with a pending turn cannot transition directly to an exclusive holder.
The [witness](tasks/proofs/holder/witnesses.qnt) runs a waiting reload after that turn exits.
The [mutant](tasks/proofs/holder/mutants.tsv) removes the exclusive start guard.
The model represents waiting jobs with a Boolean, so [concrete tests](../../packages/core/tests/tasks_test.fnl) also check which job ID actually spawns.

[Scheduler exploration](composition/edges_test.fnl) starts at the Fennel initial state and tries all 48 input representatives at each of 1,756 reachable projections.
The bounds are two issued lines, two issued jobs and three acquisitions.
The checker also compares the destination and ordered outputs of transitions leaving the bounds, without expanding those destinations.
It observes line sequence numbers, job IDs and keys, queue order, modes, holder identity and cancellation.
It ignores line contents, tags, callbacks, error text and job reasons.
The 84,288 attempts yield 16,100 distinct state-changing source/destination pairs, 10,676 silent steps and 23,396 refusals.
These counts measure different properties and do not partition the attempts.
Mutants remove the cancellation and release fences.

### Task slots and requests

`tasks/abstract.qnt` defines two pure abstract contracts for `#671`:
- `tasksAbstract` (`tasksSpec`): cooperative task slots (`t1Status`, `t2Status`), owner turns (`t1Owner`, `t2Owner`), cancel requests and arms (`t1Cancel`, `t1Armed`), active poll cadence (`anyRunnable == pollActive`), and `xpcall` fault isolation (`faultCaught`).
- `requestsAbstract` (`requestsSpec`): the session holder of `proofs/holder` (`ses`, a `holderAbstract::Session`: holder `kind` none | turn | exclusive, turn number `n`, holder id `hid`, the steer and follow-up queues, start and exclusive requests, cancel, drain modes, and every line's disposition `why`/`whyN`), which request the running turn is parked on (`parkedOn`), the `/reload` generation (`gen`), whether any resolver is attached (`hasResolver`), and the pending-request table (`rScope`, `rGen`, `rVer`, `rStatus`, `rRes`, `rRem`). Every session move is one of `holderAbstract`'s pure steps, or a composition of them; nothing of the mailbox is restated here.

| Abstract step (`requestsAbstract`) | Allowed when |
| --- | --- |
| start turn (`sesStartTurn`) | `canStartTurn`: idle with a requested start; `startTurn` (turn `n+1`, fresh `hid`, the asked-for line `started`) |
| prompt turn (`sesPromptTurn`) | idle, no start pending; `startTurn(offer(q, :turn 0))` in one step, for models that fuse the offer and the idle tick. `q` is a fresh seq, or `UNTRACKED_LINE` (outside `SEQS`, so no disposition is recorded) for a model with no mailbox (`serve/proofs/requests`) |
| end/cancel turn (`absEndTurn`) | a turn holds; `release` (unread steer lines `released` to that turn) and every pending request with `rScope == n` resolves `"ended"`, in one step |
| offer (`sesOffer`) | a fresh seq; `offer` with `:turn` -1, 0, `n`, or another turn, follow-up or not |
| take steer / follow-up (`sesTakeSteer`, `sesTakeFollowUp`) | a turn holds and is not parked; follow-ups only once the turn's steer lines are drained |
| cancel, set mode, clear (`cancelHolder`, `setMode`, `clearSteer`, `clearFollowUp`) | any time |
| exclusive job (`requestExclusive`, `sesStartExclusive`, `sesEndExclusive`) | request any time; start when idle, requested, and no turn start pending (turns first); release when the job's body exits |
| reload (`absReload`) | inside an exclusive job (`kind == "exclusive"`); increments `gen` and cancels pending idle pickers (`rScope == 0`) |
| whole reload job (`absReloadJob`) | `startExclusive`; reload; `release`, in one step, for models that do not split the holder (serve) |
| open request `i` (`absOpenReq`, `bgt >= 1`) | `scope == n` (a turn holds, unparked) or `scope == 0` (no turn holds, no other idle picker open); if `hasResolver`, enters `"pending"` with countdown `rRem = bgt`; otherwise resolves immediately to `"timeout"` (`rRes = 1`, `rRem = 0`) without parking |
| update choices (`absUpdateChoices`) | pending idle picker (`rScope == 0`); increments `rVer` |
| answer request `i` (`absAnswer`) | pending and `hasResolver`; resumes the turn if `rScope == n`, applies if `rScope == 0` and no turn holds, or aborts (`"aborted"`) if a turn started underneath (#638) |
| tick / timeout (`absTickOrTimeout`) | pending; either decrements `rRem > 1` or resolves to `"timeout"` (an upper-bound step relation allowing early or deadline timeout) and unparks |
| set resolver (`absSetResolver`) | remote connects or disconnects; if `not(hasRes)`, pending requests either keep their countdown or resolve immediately to `"timeout"` |

**`/reload` is an exclusive job**, as in the code: `/reload` and an agent's reload request go through `tasks.run-exclusive!`/`request-job!` (`extensions/behaviors/actions/sessions/commands/session.fnl` `start-reload!`, `fen.core.reload_request`), so it runs only when no turn holds and after any pending turn start. Its effect (`absReload`) happens inside the job, so a turn-scoped request can never straddle it; only idle pickers can, and they are cancelled.

Inherited invariants (`absInv` and `reqAbsInv`): cancel arms and requests are isolated to their owning task (`ownershipIsolated`, `cancelRequiresRegistered`), poll cadence matches runnable work (`cadenceMatchesRunnable`), the holder's own invariant (`sessionInv`: steer lines only while a turn holds, queued lines undisposed, ...), every request resolves at most once (`resolvedOnce`), no request outlives its turn (`noOrphanTurnReq`), `parkedOn` and pending turn-scoped requests agree (`parkConsistent`), no pending request belongs to a prior reload generation (`pendingCurrentGen`), and every pending request has a strictly positive remaining tick budget (`pendingBoundedBudget`, `boundedWaitTicksInv`). `requestsSpec` also checks the composed mailbox: no line lost (`eachSeqOnceInv`), steering before follow-ups (`followUpOrderInv`), and no refused input behind `/reload` (`localOfferNeverRefusedInv`).

### proofs/holder

`tasks/proofs/holder/model.qnt` models the session **holder** and its mailbox in the vocabulary of the `fen.core.tasks` API, revised after design review (gpt-6.1-sol, Fable); the code implements it.
Code-facing differences: drain modes are spelled `:one-at-a-time`/`:all`; queue kinds in `take!`/`clear!` are `:steering`/`:follow-up`. `with-holder` is realized by the scheduler: `next-job!` is `startTurn` or `startExclusive` (turns first), `request-job!` is `requestExclusive` (plus an immediate `next-job` when idle with no start pending), and `offer-start!` is an offer followed by `startTurn` in one dispatch; `exReq` is "the job queue is non-empty" (the code queues several jobs, coalesced by key). The holder is a tagged union (no `n` on an exclusive holder); every `hid` is registered with its coroutine in the job table, and bodies run under `xpcall`. `cancel!`/`cancel-requested?` take the hid (`cancelHolder`), with `cancel-current!` for Ctrl-C. Lines may carry an opaque body (`:line-turn`) beside the tag.

| Term | Meaning |
| --- | --- |
| holder | who has the session: nobody, `{kind: turn, n}`, or `{kind: exclusive}` (`/reload`, `/handoff`) |
| n | the current (or last) turn's number; only turns consume one, so wire `turn` numbers stay consecutive |
| steer / follow-up | a line for the running turn / for a natural stop or a later turn |
| seq | the mailbox's own admission number: FIFO order and identity |
| tag | the caller's opaque id (a wire `seq`): carried through, never used for order or lookup, may repeat |
| offer / take | queue input (never starts a turn) / the agent drains lines at a boundary |
| returned | a line leaving unread, with its reason (`started`, `released`, `refused`, `cleared`) and the turn it was for |

API: `(spawn-holder kind f)` is the only way to hold the session; every acquire takes a fresh holder id `hid`; it releases on every exit (return, error, cancel) under `xpcall`, so a holder can never leak and is never replaced.
`(next-start!)` is the single start path: the driver's idle tick takes the head follow-up an idle offer asked for and runs `(with-holder :turn ...)` with it.
`(offer! text {:tag :turn :follow-up?})` routes: no `:turn` steers the running turn, waits behind an exclusive holder, or asks for a start when idle; `:turn 0` means start only if idle; `:turn t` steers only turn `t`.
`(cancel! hid)` is fenced on the holder id, for turns and exclusive jobs alike: Ctrl-C reads the holder id at the keypress, so a late press cannot cancel the next holder.
Dispositions (`why`, `whyN` per seq) are part of the abstract `Session`, so a refinement (serve) must preserve exactly-once, correctly attributed returns.

| Invariant | Meaning |
| --- | --- |
| `holderHasBodyInv` | a holder exists exactly while its body runs: no crash or cancel path can wedge the session |
| `eachSeqOnceInv` | every admitted line is queued or has exactly one disposition (keyed by seq, not tag or text) |
| `steerForHolderInv` | queued steer lines belong to the turn they were offered for; taken and returned ones are attributed to it |
| `startedOpensItsTurnInv` | a started line opened a real turn number |
| `localOfferNeverRefusedInv` | an offer without `:turn` is never refused (it waits behind an exclusive holder) |
| `followUpOrderInv` | follow-ups are taken only after the turn's steer lines |
| `cancelFencedInv` | a cancel never arms a holder other than its target (turn or exclusive) |

**Drain modes.** `set-mode!` sets `:one` or `:all` per queue; `take!` drains exactly what the mode says (`takeByModeInv`), and modes persist across turns, releases, and clears until changed (`modesPersistInv`).

**Liveness, bounded and encoded as safety.** Unbounded temporal checking needs TLC (Apalache does not handle fairness); `quint verify --backend tlc` works (`yes | nix shell nixpkgs#tlaplus nixpkgs#jdk --command quint verify --backend tlc ...`) and catches a leaked holder in about a minute, but only on a model with bounded counters and few nondets: the full holder model is too large. So the fairness assumptions are explicit in the step relation: every `with-holder` body exits within `MAX_BODY` steps, and the driver's idle tick runs at least every `MAX_IDLE` steps. The forced steps are total: the deadline tick is `if (startGuard) doStartTurn else doStarved`, with every start condition in `startGuard`, so a guard bug is recorded as starvation instead of deadlocking the forced step. A pending turn start has priority over an exclusive holder (otherwise alternating exclusive holds starve it forever under weak fairness, and the bounded check, which resets on each hold, would miss it). `releasedInTimeInv` and `startedInTimeInv` are then ordinary inductive invariants. Release is stated on the holder `kind`, not on `body`: a crashed exit can clear `body` and still leak the holder.

**Liveness, temporal, under TLC (`make check-liveness`).** `proofs/liveness/model.qnt` mirrors the L0 lease step relation with `n` and `hid` dropped (they feed only cancel fencing and turn numbering, safety properties proved on `proofs/lease`; no start or release guard reads them), so the state space is finite (about 20 states) and TLC explores it exhaustively. There are no forced steps: fairness is a temporal hypothesis in each property, and a ghost `last` (the last action taken) states "withdrawn" and "finitely many offers". `scripts/spec/liveness.sh` checks each row of `temporal.tsv` and each mutant in `temporal-mutants.tsv` (never starting an exclusive job, consuming a start request without a turn, leaking the holder on exit; each must be violated) in about 25 seconds. It is not part of `make check` or `check-spec` (it needs TLC and a JDK via nix).

| Property | Fairness assumed | Result |
| --- | --- | --- |
| `turnStartLive`: a requested start leads to a turn or a withdrawal | WF(body exit), WF(start turn), WF(start exclusive) | holds |
| `releaseLive`: every holder is released | WF(body exit) | holds |
| `exclusiveLiveWeak`: a requested exclusive job eventually runs | the same WF | **violated**: offer and withdraw forever, or offer, turn, release, offer, ... (`exclusiveLiveWeakNoDrop`) |
| `exclusiveLiveFiniteOffers` | WF + finitely many new offers | holds |
| `exclusiveLiveStrong` | WF + SF(start exclusive) | holds |

So exclusive jobs can be starved by turns, as designed (a pending turn start beats a requested exclusive job): the exclusive start is enabled only between a release and the next offer, which weak fairness does not cover. The job runs if new offers stop eventually, or if the scheduler is strongly fair to it (every release leaves a moment with no pending start, so it is enabled infinitely often).

**One scheduler.** Exclusive jobs (`/reload`, `/handoff`, compaction) do not acquire on their own: they raise an exclusive request (`exReq`) and the scheduler (`next-job!`) starts them only when no turn start is pending, so every holder (turn or exclusive) is started from one place. A plain local offer behind an exclusive job raises the start request, so it starts when the job ends (`behindExclusiveStartsInv`); an explicit follow-up (`>`) still waits for a natural stop. Failures while starting a holder's body are body exits, so they release like any other.

**Refinement layers.**

| layer | dir | what | proof |
|---|---|---|---|
| L0 lease | `proofs/lease` | holder kind, turn number, holder id, body, cancel fenced on the holder id, start request | inductive, ~3 s |
| L1 line | `proofs/line` | one representative line against the lease; other lines abstracted to steerAhead / otherSteer / followAhead | inductive over the generator (~80 s) and over every step `lineNext` allows (`lineSpec@stepRel`, ~20 s) |
| L2 holder | `proofs/holder` | the full mailbox | `inductiveInv` (~25 s); refines L0 (`refinesLeaseInv`, ~25 s) and L1 for every seq (`refinesInv`, ~40 s) |
| L3 code | `fen.core.tasks` | the pure `step` | trace replay of `holderSpec` (`conform_test.fnl`: state, dispositions, forbidden-transition probes) |

`proofs/fence` carries the L0 cancel fence to the holders outside the session lease (side chat turns, headless states, the turn owning a blocking subagent run): per-owner id spaces, a cancel carrying (owner, id) captured earlier, and two invariants, `cancelFencedInv` (never arms a later or another owner's holder) and `cancelNotLostInv` (a cancel for the current holder stays armed until release); inductive, ~3 s. Its mutants are the flag designs it replaced: a per-run flag reset at start, a sticky run-state flag, a reset at body start, and an id without its owner. Code: `fen.core.tasks.fence`.

Refinement is a state predicate over a copy of the previous state (`p*` variables), not a ghost updated in the step: putting `lineNext` in the step relation made every holder proof time out. The L1 proof covers the whole `lineNext` relation, so invariants L2 inherits through `refinesLine` hold for every step the monitor accepts. `verify.sh` takes `main@action` to pick the step action.

Quint 0.32 flattener notes: qualified imports (`import M as X`) lose imported helpers, and selective imports flatten helpers unqualified, so the L0/L1 helpers have unique names (`leaseStartTurn`, `lineDone`, ...) and L2 imports single names.

Fifteen holder mutants are each caught (leaked holder on crash, as a wedge and as a liveness violation; starvation of a requested start; an extra start condition, recorded as starvation; unfenced offer and cancel; refused offer behind an exclusive holder; dropped, misattributed, or leaked returns; follow-up ahead of steering; unreported start or refusal; take ignoring the mode; release resetting the mode). They are caught by simulation; the take-by-mode mutant needs a long trace and is caught reliably only at `SPEC_SAMPLES=50000`.

`holderAbstract` is the session half of `requestsAbstract` (see above): serve's models refine it, composing request cleanup with `release` (`absEndTurn`) and `/reload` with an exclusive job (`absReloadJob`).

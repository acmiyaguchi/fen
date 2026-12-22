# The formal core of fen

See the [mailbox execution refinement plan](core-refinement.md) for open obligations and evidence.
See the [formal-core-v1 scope](#formal-core-v1-scope) and its [discrepancy register](formal-core-v1.md) for the milestone boundary.

A cancelled turn leaves an empty assistant marker in the session.
The next provider request must omit it, and the token ledger must charge it zero.
That is one rule about a sequence, with consequences for three parts of the program.

This page defines the vocabulary for stating such rules, the evidence we have for them, and a format for adding new ones.
See the [architecture guide](architecture.md) for code ownership and the [spec guide](../spec/README.md) for verification commands and evidence levels.

## Three kinds of computation

Write `X*` for finite sequences of elements of X, `[]` for the empty sequence, and `++` for concatenation.
Each primitive has its own state S, input I, effect requests E and views V.
Use the smallest state that lets a reader predict the next decision.

| Kind | Signature | Example |
| --- | --- | --- |
| Transition | δ ∶ S × I → S × E* | A tool reply selects execution or refusal |
| Projection | π ∶ S → V | Select replayable messages from history |
| Interpretation | (W, E) ↝ (W′, I*) | Execute tools and report settlement |

A transition is defined on legal state and input pairs.
Given the same data it produces the same next state and ordered commands.
A projection reads the state without changing it.
State which fields matter so a reviewer can check that changes elsewhere leave the view unchanged.

W includes the external world, pending work and runtime-owned data.
Interpretation is a relation because identical requests can time out, fail or return different results.
An interpreter may suspend and later resume.
Specify which effects may run concurrently, which results must be committed in order, and who reconciles interruptions.
The [batch primitive](../spec/core/README.md#batch) is a worked example: a pure machine decides a parallel run, and the agent interprets its commands with coroutines.

### Example 1 — A turn transition

The [turn machine](../packages/core/src/fen/core/turn/machine.fnl) stores the request budget, tool restriction and refusal count.
Its phase encodes the next command in the returned state.
The [agent](../packages/core/src/fen/core/agent.fnl) owns the transcript.
A transition to `:execute` requests one batch, and a transition to `:done` has no further work.

Consider a reply that requests tools A and B, followed by cancellation after A completes.

| Observation | Open calls in history | Owner |
| --- | --- | --- |
| Reply appended | [A, B] | Agent |
| Result A appended | [B] | Batch executor |
| Cancellation unwinds the loop | [B] | Runtime |
| Synthetic result B appended | [] | Close-turn boundary |
| Cancelled outcome recorded | [] | Close-turn boundary |

The normal input `:settled` is legal only once every result has been committed.
Cancellation can bypass that input altogether.
The policy machine alone therefore cannot establish that closing pairs all calls.

## Invariants and refinement

A safety invariant P holds for every reachable state if both obligations hold.

```text
Initial(s)                       ⇒ P(s)
P(s) ∧ Legal(s,i) ∧ δ(s,i)=(t,e) ⇒ P(t)
```

For example, the [abstract turn contract](../spec/core/turn/abstract.qnt) requires a closed turn to have no unanswered calls.
Proving an invariant may require strengthening P with facts about intermediate phases.
This argument establishes safety.
Proving eventual closure would require progress assumptions about scheduling, callbacks and external operations.

To transfer a contract to an implementation, define a mapping α from concrete states C to abstract states A.
Choose observation boundaries first.
For a one-step simulation with stuttering, check initial correspondence and step preservation.

```text
InitialC(c) ⇒ InitialA(α(c))
c →C d      ⇒ α(c) = α(d)  or  α(c) →A α(d)
```

A stutter is a step invisible to the contract.
When a contract also specifies commands or results, compare those observations as well.
For example, a provider reply flips a parity bit in the turn model so a second plain reply cannot disappear as a stutter.

The [turn monitor](../spec/core/turn/conform_test.fnl) reads outstanding IDs from the actual transcript in order.
It must never repair the transcript before applying α.
Otherwise the omitted result B in the example would become invisible to the check.
The monitor observes the caller receiving a rethrown crash as the error signal and assumes normal cleanup callbacks.

## Example 2 — Projecting provider history

**Domain.** H is a finite sequence of canonical messages before host conversion or provider serialization.
The [context predicate](../packages/core/src/fen/core/context.fnl) uses only role, stop reason and content emptiness.
An empty abort marker has absent or zero-length content.
The predicate also applies to partial histories, including cuts between a call and its result.
Checking protocol validity is a separate [replay contract](../spec/core/replay/model.qnt).

**Definition.** Give each message occurrence its original position, even when two messages have equal content.

```text
hidden(m) = assistant(m) ∧ (error(m) ∨ (aborted(m) ∧ empty(m)))
keep(m)   = [] if hidden(m), otherwise [m]

π([])       = []
π(H ++ [m]) = π(H) ++ keep(m)
```

For a user message u, failed reply f, empty abort a and nonempty aborted fragment p,
`π([u, f, a, p, u]) = [u, p, u]`.
Both occurrences of u survive.
Changing usage counters alone cannot change membership, though retained records still carry those counters.

### Laws and derivations

| Law | Statement | Engineering consequence |
| --- | --- | --- |
| Exact subsequence | The retained positions are precisely the visible positions in increasing order | No dropped, duplicated or reordered occurrences |
| Idempotence | π(π(H)) = π(H) | Filtering an already projected history leaves it unchanged |
| Concatenation | π(H ++ K) = π(H) ++ π(K) | An append-only update can project just the new suffix |

**Exact subsequence.** Induct on the length of H.
The empty history retains no positions.
Appending m keeps all earlier positions unchanged and appends the last position exactly when m is visible.
This also rules out a filter that always returns the empty sequence, which would satisfy the other two laws.

**Idempotence.** Every retained occurrence is visible and unchanged.
Applying the exact subsequence law again retains every one of those occurrences in order.

**Concatenation.** Induct on K.
The empty case follows from the identity of `[]`.
For the induction step, write `K = L ++ [m]` and use associativity.

```text
π(H ++ L ++ [m])
  = π(H ++ L) ++ keep(m)
  = π(H) ++ π(L) ++ keep(m)
  = π(H) ++ π(L ++ [m])
```

These are arguments about the definition for arbitrary finite histories.
The executable checks below cover specific models and implementations.

### What follows for token accounting

For a fixed per-message estimate w, the message contribution is
`T(H) = Σ w(m)` over the occurrences in π(H).
Concatenation gives `T(H ++ K) = T(H) + T(K)`.
The [token ledger](../packages/core/src/fen/core/tokens.fnl) may therefore keep an entry per history position and charge hidden messages zero.

This reasoning assumes unchanged prior messages and a fixed estimator.
After compaction, a retained usage report may describe the old history.
The [usage ledger](../packages/core/src/fen/core/usage/ledger.fnl) checks the selected report against the rewrite epoch.
System prompts, tool activation, host transformations and provider tokenization need separate arguments.
In particular, concatenating two independently sorted tool lists need not produce the sorted union.

## Verification ledger

Read each row with its stated boundary.
The [evidence definitions](../spec/README.md#kinds-of-evidence) distinguish model proofs, simulation and observations of running code.

| Claim | Evidence and scope |
| --- | --- |
| Scheduler selection and routing depend on finite inputs | The [planner](../packages/core/src/fen/core/tasks/plan.fnl) accepts only flags and classes. [Conformance](../spec/core/composition/policy_test.fnl) checks all 32 selection and 24 routing inputs against [Quint](../spec/core/composition/policy.qnt). Queue mutation and effect interpretation remain outside this finite check. |
| Held computations have a decreasing measure across exits | [Exit induction](../spec/core/composition/proofs/progress/model.qnt) assumes two tool-bearing replies per turn. Eventual release needs driver progress. An abandoned body may emit external effects. |
| The concrete mailbox follows the scheduling and joint contracts in the tested domains | [Finite scheduler exploration](../spec/core/composition/edges_test.fnl) checks 84,288 attempts. [Implementation-driven walks](../spec/core/composition/reverse_test.fnl) check 466 distinct claims from 6,400 sampled steps. [Variable batches](../spec/core/composition/variable_test.fnl) cover 117 schedules. |
| A mailbox batch runs and delivers results under its turn's lease | [Composition](../spec/core/README.md#composition) combines lease and turn refinement with checked batch summaries. Induction covers two turns, one exclusive job and repeated pairs of yielding calls. [Agent replay](../spec/core/composition/conform_test.fnl) samples the implementation. |
| Provider history satisfies all three laws | [Quint model](../spec/core/context/model.qnt) and [bounded check](../spec/core/context/verify.tsv) over every history through length four from 18 classes and every split. All choices occur in initialization, so the step bound is zero. |
| Fennel agrees on visibility | [Conformance test](../spec/core/context/conform_test.fnl) compares all 18 singleton classes with Quint, token eligibility and an agent request using identity conversion. |
| The agent preserves order, identity and both algebraic laws | The same test enumerates 1,555 histories of length zero through four from six representative messages and checks every split with a fake provider. |
| Turn decisions satisfy their invariants and the steering rule | [Finite exploration](architecture.md#exhaustive-turn-policy-check) of the shipped policy from request limits one to three, over the listed inputs and both tool policies. |
| A closed turn has no unanswered calls | [Inductive model invariant](../spec/core/turn/verify.tsv), [bounded loop refinement](../spec/agent-loop/proofs/loop/verify.tsv) and [observed runtime traces](../spec/core/turn/conform_test.fnl). |
| Tool calls group into serial calls and capped parallel runs | [Quint model](../spec/core/batch/plan.qnt) and [bounded check](../spec/core/batch/verify.tsv) of five laws over every list of up to four calls from 20 classes, both cooperation modes and every cut. [Step conformance](../spec/core/batch/plan_conform_test.fnl) compares all 240 distinct planner steps; [execution conformance](../spec/core/batch/agent_conform_test.fnl) runs the agent on 340 call lists and matches the observed runs and widths. |
| A parallel run commits results in call order, independently of completion order, and refines the turn contract's answer step | [Bounded check](../spec/core/batch/verify.tsv) of thirteen laws for ten runtime commands over one to three tasks, caps one to three, every resume outcome and unwind. [Machine conformance](../spec/core/batch/machine_conform_test.fnl) checks every reachable transition from 4,078 states; execution conformance shows identical transcripts under opposite finish orders. Agent cancellation paths are example-tested only. |
| A pending turn takes priority over an exclusive job | [Holder invariant](../spec/core/tasks/proofs/holder/model.qnt) and [mutant](../spec/core/tasks/proofs/holder/mutants.tsv) for the exclusive start guard. [Trace replay](../spec/core/tasks/conform_test.fnl) checks the machine. [Concrete tests](../packages/core/tests/tasks_test.fnl) cover four triggers across six session setups. |
| `/reload` leaves all old code, all new code or a recorded mix, and releases the holder | [Phase induction](../spec/core/reload/model.qnt) over two core modules and one extension owner. [Conformance](../spec/core/reload/conform_test.fnl) replays success, failure and compile-error traces of the core pass through the real loader, without cancellation or the extension pass. The [command replay](../spec/core/reload/command_test.fnl) drives one trace for each named [scenario](../spec/core/reload/command.qnt), including cancels, recovery and the extension pass, through the real `/reload` with added probe yields. The [loader model](../spec/core/reload/proofs/loader/model.qnt) adds fingerprints, failure records, helpers, several owners, rollback, recovery and the compiler batch, with edits at any time, and is proved inductively for three instances, with its refinement of the phase model, convergence of any later clean reload and no edit going unseen. Its [replay](../spec/core/reload/proofs/loader/conform_test.fnl) drives 200 random traces and four named scenarios of one instance through the real `/reload` and compares every loader record at each pause, and seeded stale-fingerprint and lost-registration faults fail at the step they corrupt; this is sampled observation, and the induction covers the model only. The [reload refinement](reload-refinement.md) records the scheduler, equivalence, capture and owner rollback checks with their scope and the remaining open work. Owner rollback is shallow and a reload is not atomic across owners. |
| Decision modules use restricted operations | [Source check](architecture.md#effect-containment) under the documented assumptions about plain data, builtins and compilation. |

The 18 classes combine three roles (user, assistant, tool result), three stop reasons (ordinary stop, error, abort) and two content shapes (empty, nonempty).
The six representatives are a user, a tool result, a normal assistant, a failed assistant and both shapes of aborted assistant.
No row claims a proof of arbitrary Lua executions.

### Reproduce the checks

Run from the repository root inside `nix develop`.

```sh
make check-architecture
make test TESTS="spec/core/context/conform_test.fnl spec/core/turn/conform_test.fnl"
make check-spec-full SPECS="spec/core/context spec/core/turn"
make verify-spec SPECS="spec/core/context spec/core/turn spec/agent-loop/proofs/loop"
make check-reload
```

The [context mutants](../spec/core/context/mutants.tsv) exercise a leaked failed reply, a duplicated projection suffix and lost singleton segments.
The negative conformance run deliberately reports an empty abort as visible.
Both checks guard against a test that accepts every result.

## formal-core-v1 scope

The formal-core-v1 milestone claims the contracts below and no others.
Each row names the one contract that is authoritative for the claim and the Fennel modules that own the behavior.
The [discrepancy register](formal-core-v1.md) records every known disagreement with these contracts and its disposition.

| Contract | Authoritative spec | Fennel owner | Boundary notes |
| --- | --- | --- | --- |
| Mailbox ownership | [Holder model](../spec/core/tasks/proofs/holder/model.qnt), refining the [lease](../spec/core/tasks/proofs/lease/model.qnt) and exposed as `holderAbstract` inside `requestsAbstract` in the [tasks contract](../spec/core/tasks/abstract.qnt). | [`fen.core.tasks`](../packages/core/src/fen/core/tasks.fnl) with [`tasks.plan`](../packages/core/src/fen/core/tasks/plan.fnl), [`tasks.machine`](../packages/core/src/fen/core/tasks/machine.fnl), [`tasks.runtime`](../packages/core/src/fen/core/tasks/runtime.fnl) and the persistent [`tasks.state`](../packages/core/src/fen/core/tasks/state.fnl). | Admission, holder acquisition and release, cancel fencing and reacquisition. The joint behavior with turns and batches is the [composition model](../spec/core/composition/model.qnt). Holders outside the session lease use [`tasks.fence`](../packages/core/src/fen/core/tasks/fence.fnl) and the [fence model](../spec/core/tasks/proofs/fence/model.qnt). |
| Turns | [Abstract turn contract](../spec/core/turn/abstract.qnt). | [`fen.core.turn.machine`](../packages/core/src/fen/core/turn/machine.fnl) for decisions and `close-turn!` in [`fen.core.agent`](../packages/core/src/fen/core/agent.fnl) for the transcript. | A closed turn has no unanswered calls, however the step ends. The [agent-loop model](../spec/agent-loop/model.qnt) is proposed as integration evidence only, not the authority (register D5). |
| Batch settlement | [Batch machine](../spec/core/batch/machine.qnt) with laws in the [batch model](../spec/core/batch/model.qnt), and the [planner](../spec/core/batch/plan.qnt). | [`fen.core.batch.machine`](../packages/core/src/fen/core/batch/machine.fnl) and [`fen.core.batch.plan`](../packages/core/src/fen/core/batch/plan.fnl), interpreted by [`fen.core.agent`](../packages/core/src/fen/core/agent.fnl). | Results commit in call order for one parallel run. Calls after the committed prefix stay open for the close-turn boundary. |
| Steering | Queue, take and release in the [holder model](../spec/core/tasks/proofs/holder/model.qnt). The [wire model](../spec/wire/model.qnt) is the contract for wire observations. Which contract fixes event order and delivery around an aborted turn is undecided (register D1, D2 and D4). | [`tasks.machine`](../packages/core/src/fen/core/tasks/machine.fnl) for the queues and release, [`tasks.runtime`](../packages/core/src/fen/core/tasks/runtime.fnl) for `:steering-returned`, `inject-user-lines!` in [`fen.core.agent`](../packages/core/src/fen/core/agent.fnl) for injection, and the [rpc child](../extensions/adapters/presenters/rpc/init.fnl) with [`fen.util.wire.session`](../packages/util/src/fen/util/wire/session.fnl) for acknowledgements and drop notices. | The composition model omits steering, and the wire lifecycle replay skips steering injection (register D3). |
| Conditional release and progress | The release rank of the [composition model](../spec/core/composition/model.qnt) and the [exit model](../spec/core/composition/proofs/progress/model.qnt). The temporal [lease liveness model](../spec/core/tasks/proofs/liveness/model.qnt) is checked by `make check-liveness`. | `release!` and `resume-current!` in [`fen.core.tasks`](../packages/core/src/fen/core/tasks.fnl) and [`tasks.runtime`](../packages/core/src/fen/core/tasks/runtime.fnl), driven by the idle tick in [`fen.interactive`](../packages/fen/src/fen/interactive/init.fnl). | Release is conditional: the driver keeps advancing the body and the provider eventually stops issuing calls. #707 maps these assumptions to production mechanisms or environmental obligations. No wall-clock deadline is claimed. |
| Reload | [Phase model](../spec/core/reload/model.qnt), refined by the [loader model](../spec/core/reload/proofs/loader/model.qnt). | `start-reload!` in the [sessions command](../extensions/behaviors/actions/sessions/commands/session.fnl), [`fen.core.reload_request`](../packages/core/src/fen/core/reload_request.fnl), [`fen.core.runtime_recovery`](../packages/core/src/fen/core/runtime_recovery.fnl), the [extension loader](../packages/core/src/fen/core/extensions/loader/init.fnl) and [`fen.core.extensions.contrib`](../packages/core/src/fen/core/extensions/contrib.fnl). | Old code, new code or a recorded mix, with the holder released. Owner rollback is shallow and no reload is atomic across owners. Active computations other than the holder and idle pickers are excluded (register D6). See the [reload refinement](reload-refinement.md#boundaries). |

**Exclusions.** The v1 claims say nothing about the following.

- The Lua VM and coroutine implementation.
- Host I/O, including files, processes, sockets and terminal input.
- Provider implementations, retries and provider errors.
- Tool implementations and the external effects of an abandoned body.
- Arbitrary extension code, including the internal behavior of exclusive jobs other than `/reload`.
- Side sessions and the parent side of the subagent wire.
- The observation harness: monitors, probe yields, scripted providers and replay drivers.

**Trusted dependencies.** The evidence assumes the following are correct.

- The Lua 5.4 VM, coroutine scheduling and `xpcall`.
- The Fennel compiler, Lua `require` semantics and file-system reads of the source tree during reload.
- Quint 0.32, Apalache and TLC as proof and exploration tools, with versions to be recorded in #708.
- Busted and the observation harness, whose monitors must read state before cleanup as the [mailbox observation contract](core-refinement.md#observation-contract) requires.
- The driver resuming runnable work, and provider calls and child resumes that return or yield.

## Adding a primitive

Use the following headings in the primitive's section of [the core spec index](../spec/core/README.md).
Keep the executable rules beside their witnesses and checks.

1. **Domain and owner.** Name the state, legal inputs, observations and runtime responsibilities.
2. **Definition.** Give the transition or projection and state what counts as equal output.
3. **Laws.** Write each property, its assumptions and a small example that would violate it.
4. **Implementation mapping.** Link the code, identify the observation boundaries and explain what α forgets.
5. **Evidence.** Link the checks, bounds, witnesses and a deliberately broken variant.
   Record which claims remain unverified.

A useful test for a proposed refactor is to name the law that permits it.
For instance, the concatenation law justifies processing an appended suffix.
It gives no permission to reorder messages or reuse estimates after rewriting earlier entries.

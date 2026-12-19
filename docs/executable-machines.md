# Executable machines for Fennel

This is a design proposal for [executable-machines-v1](https://github.com/acmiyaguchi/fen/milestone/15).
The examples describe proposed semantics.
The [formal core](formal-core.md) and [specification guide](../spec/README.md) describe the evidence available today.

## One question, three interpretations

Suppose a worker releases a resource, acquires it again, then receives a delayed release from its first acquisition.
Checking the worker's name would allow the stale release to free a live resource.
A fresh acquisition token lets the machine distinguish the two requests.

We want to describe this rule once in Fennel and ask three questions.

| Interpretation | Question |
| --- | --- |
| Lua 5.4 | Given this request and token, what changes and what does the caller observe? |
| TLA+ and TLC | Can an interleaving from an initial state let a stale release succeed? |
| Alloy | Is there any well-formed pair of states within scope where a stale release changes ownership? |

The first version targets explicitly labeled state machines in both the kernel and ordinary extensions.
PlusCal-style processes are a surface language.
The common intermediate representation (IR) describes guarded transitions.
It has no built-in concept of a session, provider, presenter or Lua coroutine.

## The semantic contract

A machine declares a state space S, an initial predicate Init and a family of actions.
Write a step as a relation over a pre-state s, action a, input i, explicit choice c, successor t and finite ordered output sequence o.

```text
R(s, a, i, c, t, o) =
    enabled(s, a, i, c)
    and t = update(s, a, i, c)
    and o = emit(s, a, i, c)
```

For the executable fragment, fixing the state, action, input and legal choices determines one result or a disabled action.
The abstract next-state relation ranges over permitted actions, inputs and choices.
An executable initial state likewise needs a constructive initializer or explicit witness satisfying Init.

1. **Transition.** Evaluate the guard and all right-hand sides against one snapshot.
   Commit the whole update together and preserve every unmentioned field.
   A disabled action has no transition.
   A refusal is an enabled transition with an observable output.
   Define error outcomes explicitly and never publish a partially evaluated update.
2. **Projection.** Derive views from authoritative state.
   Record the observations that distinguish an accepted request, a refusal and a silent step.
3. **Composition.** Combine component states with explicit channel state and any declared shared resources.
   One global step selects an enabled action and updates only its declared footprint.
   Specify ordering, capacity, backpressure and ownership for each channel.
   A composition exposes the same transition interface as a primitive.
4. **Refinement.** Give a state projection and an output mapping.
   Each concrete step must match an allowed abstract path with the same projected observations.
   An internal step can stutter only when it preserves the projection and emits nothing visible.
   State progress assumptions separately so infinite internal activity cannot silently discharge a delivery obligation.

### Worked action

Here is a normalized action sketch for one resource.
The state contains an optional owner and a generation that advances on each acquisition.
The environment retains the token it received.

```text
release(worker, token)
  guard   owner = Some(worker) and token = generation
  update  owner := None
  emit    Released(worker, token)

rejectRelease(worker, token)
  guard   owner != Some(worker) or token != generation
  update  unchanged
  emit    Refused(worker, token)
```

After two acquisitions by A with tokens 1 and 2, releasing token 1 must leave A holding token 2 and emit exactly one refusal.
Removing the generation comparison from both guards gives a negative control.
A state-only trace would miss a lost refusal.
Include the initial acquisition, valid release and reacquisition in the reachable trace.
For bounded checks, prohibit generation rollover or model it explicitly.
A proof for a non-wrapping counter does not cover reuse of a machine integer.

## Values and language boundaries

Use opaque identities, booleans, explicitly bounded integers, options, records and finite collections with structural equality.
Derive maps as functional relations and sequences as ordered, indexed values where useful.
Specify index origins, absence, overflow and iteration order before selecting representations.
Reject an unsupported configuration instead of silently inheriting a backend's arithmetic or table semantics.

The executable fragment contains pure, terminating expressions and explicit choices.
An update exchanging x and y reads both old values.
If the surface language permits sequential writes, resolve them through temporaries before lowering.
Keep source locations for diagnostics.
Validate unexpanded machine forms against a closed set of operations.
Reader behavior, the compiler and trusted host code remain outside that restriction.

The property language can quantify over a model domain, relate two states or express temporal obligations.
Properties carry no production cost unless explicitly compiled into monitors.
Add a primitive only when a worked example cannot be expressed safely and clearly by lowering existing constructs.

## Concurrency and cost

Lower a process to its identity, a program counter and locals that survive suspension.
A label selects an atomic action and an await expression contributes a guard.
I/O leaves the machine as an ordered request.
A later input reports completion, including enough identity to handle cancellation and late replies.
Only the host interpreter performs the effect.

A coroutine may drive many steps.
Suspend only between committed actions and preserve every scheduling opportunity required by the contract.
A dispatch loop can avoid a resume per label, but batching across a yield point can change cancellation latency or starve another worker.
Specify what wakes a blocked worker and which continuously enabled actions the driver must eventually schedule.
Distinguish a successful terminal state from deadlock and an unfair infinite execution.

Start with direct Lua dispatch and owned mutable storage.
Allow in-place writes only when aliases, failure paths and observers cannot distinguish them from the snapshot semantics.
Keep the IR, solver dependencies, source maps and debug traces out of the release hot path.
Compare equivalent handwritten Lua, generated dispatch and coroutine-driven execution on scheduling-heavy and state-heavy workloads.
Agree on an overhead budget before measuring.
Report time per committed step, allocations, peak memory, resume counts, blocked work and cancellation latency with tracing disabled.
Record the Lua version, hardware, workload and variation across runs.

## What the backends establish

- **TLA+.** Generate Init and a disjunction of actions with explicit frame conditions.
  Represent output occurrences so repeated identical outputs remain distinguishable from stuttering.
  State the finite instance, environmental choices and fairness conditions.
  Replay a TLC counterexample using the same choices and compare every projected step.
- **Alloy.** Start with bounded structural and single-step checks.
  Search separately for an initial violation and for a pair satisfying I(s), R(s,a,i,c,t,o) and not I(t).
  Include well-formedness and frame conditions, and check that the premises have witnesses.
  A failing pair may start from an unreachable state.
  Try to reach it from Init before classifying it as a runtime bug.
  Record atom scopes, integer bit width and overflow handling.
- **Independent checks.** Compare with handwritten expectations and the existing Quint contracts.
  Two backends can agree on the same front-end error.
  Test the frontend with deliberately wrong examples and corrupt one backend at a time to test the comparison harness.
  Report finite exploration, model proofs and observed Lua behavior separately.

## Adoption criteria

Use the mutex fixture, [turn policy](../spec/core/turn/policy.qnt) and [web transcript rows](../spec/presenters/proofs/web-rows/model.qnt) to evaluate the same IR.
The last two pilots retain their handwritten implementations as independent references.
Document unsupported constructs, adapter costs and trusted assumptions for each pilot.
Recommend adoption separately for each.
Production migration, general coroutine translation, temporal Alloy generation and translator proofs remain later decisions.

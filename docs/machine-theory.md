# Executable machine theory

The [turn pilot](executable-machines.md) implements a sequential language, documented in the [language reference](machine-language.md).
The [roadmap](machine-roadmap.md) proposes a second way to execute that language.
This note separates the behavior we can check today from possible extensions.

## Sequential semantics today

Fix a valid parameter tuple and an initial state satisfying the initializer requirements.
For state s and well-formed input i, let E(s,i) be the ordered list of actions whose input tag matches and whose guard holds.
For an enabled action a, U(a,s,i) constructs a fresh successor.
For each declared field, evaluate its update against the same pre-state or copy its old value when omitted.

| Number of matches | Generated behavior | What to check |
| --- | --- | --- |
| Zero | `enabled` returns an empty list and `step` raises. | An unavailable input leaves the caller's state untouched. |
| One | `step` returns that action's successor. | Compare the action name, successor and original arguments. |
| More than one | `enabled` reports every match and `step` takes the first in declaration order. | Report overlap even if both successors coincide. |

The [Fennel emitter](../packages/util/src/fen/util/machine/fennel.fnl) fixes a dispatch order.
The [Quint adapter](../packages/util/src/fen/util/machine/quint.fnl) checks the stronger condition that at most one action is enabled per state and input in the checked domain.
That condition permits zero matches.
It proves neither totality nor progress.

For example, two guards `n >= 0` and `n <= 0` on the same input both accept zero.
If both actions set the same field to the same value, comparing only successors misses the error.
A useful fixture checks both names and asserts that the determinism check catches the overlap.

A refused tool request in the turn policy is a successful transition into the refusal phase.
It differs from an unavailable input and from an internal step with no observable change.
The host interprets the phase and owns I/O.
The current machine returns state, while the more general relation below also permits explicit outputs.

## Independent evidence

The proposed reference interpreter reads the checked IR without generating or compiling Fennel expressions.
Compare initialization, enabled names, rejection and successor fields before projecting away any internal differences.
Record the first differing pre-state and input so the failure can be replayed without the original search.

| Defect | Useful independent check |
| --- | --- |
| Generated code reads a newly written field during a swap | Direct interpretation and a handwritten expected swap |
| The elaborator drops a guard before either execution path sees it | A fixture that specifies the enabled names independently of the IR |
| The author states the wrong steering rule in valid syntax | A separate statement of intent such as the handwritten turn policy |
| A model truncates the input domain | Compare the enumerated inputs and excluded values before comparing results |

For example, consider a request with tools disabled, two requests remaining and one previous refusal.
A steered stop reply with no calls must reach the poll phase with one remaining request and zero refusals.
The [v1 mutation](../spec/machines/turn/mutants.tsv) leaves one refusal.
A faithful interpreter of that mutated definition should reproduce the wrong result.
Only the independent expectation tells us that the rule itself is wrong.

## Possible native exploration

For a finite domain D, define Post(X) as the successors of states in X under all legal inputs in D.
Begin with the declared initial states and iterate `R_next = R ∪ Post(R)` until the set stops growing.
A breadth-first queue with one parent edge per first visit gives a shortest witness by transition count.
For the sequential fragment, report guard overlap before first-match dispatch can hide it.

State equality must preserve future decisions.
Two states with the same displayed phase but different remaining budgets may behave differently on the next reply.
Keep full state until a coarser equivalence is justified.
Record domain escapes, resource limits and incomplete searches explicitly.
A terminal state with no enabled work differs from a blocked machine awaiting external input.
Classifying deadlock requires a contract for the environment.

Reaching a fixed point establishes coverage only for the stated finite system.
Compare the same initial states, input set, projection and exclusion rules before comparing counts with Quint.
Induction instead checks initialization and preservation for every state satisfying the proposed invariant within the proof domain.
A failed preservation check can begin in an unreachable state.
Retain the existing proof workflow until an alternative provides comparable evidence.

## Proposed extensions

The remaining sections sketch future requirements.
They are outside the sequential v2 acceptance criteria.

## Future example — one question, three interpretations

Suppose a worker releases a resource, acquires it again, then receives a delayed release from its first acquisition.
Checking the worker's name would allow the stale release to free a live resource.
A fresh acquisition token lets the machine distinguish the two requests.

We want to describe this rule once in Fennel and ask three questions.

| Interpretation | Question |
| --- | --- |
| Lua 5.4 | Given this request and token, what changes and what does the caller observe? |
| TLA+ and TLC | Can an interleaving from an initial state let a stale release succeed? |
| Alloy | Is there any well-formed pair of states within scope where a stale release changes ownership? |

The longer-term design targets explicitly labeled state machines in both the kernel and ordinary extensions.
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

## Future process layer and cost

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

## Possible additional verification backends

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

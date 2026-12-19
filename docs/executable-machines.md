# Executable machines for Fennel

This is a design proposal for [executable-machines-v1](https://github.com/acmiyaguchi/fen/milestone/15).
The examples describe proposed semantics.
The [formal core](formal-core.md) and [specification guide](../spec/README.md) describe the evidence available today.

## First experiment — the turn policy

Does one restricted Fennel definition beat maintaining the [turn machine](../packages/core/src/fen/core/turn/machine.fnl) and [Quint policy](../spec/core/turn/policy.qnt) separately?
Start with this sequential decision and keep both handwritten references unchanged.

1. Validate the unexpanded machine forms and lower them to a small, backend-independent transition representation.
2. Have the macro return ordinary Fennel forms for the initializer and step function.
   The existing Fennel compiler emits Lua, so the experiment needs no separate Lua code generator.
3. Translate the same transitions into Quint for the existing exploration, mutant and Apalache workflows.
   Compare enabled inputs, successor states and ordered outputs with the independent handwritten references over a declared finite domain.
   Require a known policy mutation to fail.
4. Compare authoring effort, diagnostics, generated runtime cost and maintenance surface.
   Exercise a machine-source edit and a macro-only edit through /reload.
   Check that dependents recompile or report a restart requirement, and that failed expansion preserves the last working behavior.
   Document library placement and dependency rules before introducing a runtime import.

The Fennel definitions own the transition semantics.
Quint is the first verification adapter, so a future checker can replace it without changing machine authors' code.
Keep independently written properties and negative controls even if generated specifications eventually replace handwritten transitions.

Use the results of the formal-core release checks and the duplicate-decision audit to select a stable baseline before adopting the pilot.
The following examples describe possible extensions.
Require a concrete use case before adding another solver, a process scheduler or a userspace pilot.

## Turn-policy pilot results

The pilot works end to end on the turn policy.
Production still runs the handwritten machine, and both handwritten references are unchanged.

| Piece | Where |
| --- | --- |
| Elaborator: closed-fragment validation, types, lowering to the IR | `packages/util/src/fen/util/machine/ir.fnl` |
| Fennel emitter and the `defmachine` / `machine-ir` macros | `packages/util/src/fen/util/machine/fennel.fnl`, `macros.fnl` |
| Quint adapter: model, `checks.tsv`, `verify.tsv`, observation literals | `packages/util/src/fen/util/machine/quint.fnl` |
| The policy, written once, with its check domain and source mutants | `spec/machines/turn/machine.fnl`, `domain.fnl`, `mutants.tsv` |
| Generate, simulate, prove and run mutants | `make check-machines` (`scripts/machines/check.fnl`) |
| Runtime cost | `fennel scripts/machines/bench.fnl` |

### Writing a machine

A machine declares typed state and inputs, an initializer and guarded actions.
An update names only the fields it changes, and every right-hand side reads the pre-state.
Invariants are specification only: they reach the model, never the compiled step.

```fennel
(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine counter
  (state {:n int :done? bool})
  (input :tick {:by int})
  (init [] {:n 0 :done? false})
  (action tick :tick (and (not state.done?) (> input.by 0))
    {:n (+ state.n input.by)})
  (action stop :tick (= input.by 0) {:done? true})
  (invariant nonnegative (>= state.n 0)))
```

The module evaluates to `{: name : initial : step : enabled : actions}`.
`step` returns a fresh table or raises when no action accepts the input, and `enabled` lists the accepting actions.
The compiled module requires nothing at run time.
Expressions are limited to literals, `state.f`, `input.f`, parameters, `and`, `or`, `not`, `=`, `not=`, integer comparison, `+`, `-`, `if` with a final else, `default` and `some?` on options, and calls to `defn` helpers.
Types are `int`, `bool`, `str`, `(enum ...)` and `(option T)`.
Anything else is rejected with its file and line before expansion, so a nested macro never runs.
A check domain (`domain.fnl`) bounds parameters, integer fields and free strings for the generated model.

### Evidence

Each row says what kind of evidence it is.
Model results hold for the generated Quint model within the stated domain, Fennel observations hold for the compiled code on the inputs run, and neither proves the generators correct.

| Check | Kind | Result |
| --- | --- | --- |
| Macro and standalone parser produce the same IR | Fennel observation | identical normalized IR |
| Generated step against `fen.core.turn.machine` | Fennel observation, exhaustive over reachable states | same outcome for every input of every kind, in every state reachable at budgets 1, 2, 3, 7 and 1000 and four tool choices; disabled inputs rejected by both; never mutates its argument; at most one action enabled |
| Generated step against `spec/core/turn/policy.qnt` | Fennel observation checked by Quint | accepted at the production limit, with the handwritten counts (8997 states, 68977 transitions) |
| Compiled Fennel against the generated Quint model | Fennel observation checked by Quint | over 1000 claims agree: initial states, successors, action names and rejections at budgets up to 3 |
| Seven invariants plus determinism | Simulation of the generated model | hold |
| The same, as one inductive invariant over every typed state in the domain | Apalache proof | inductive in 11 s |
| The same, from every initial choice | Apalache bounded check | safe to 12 steps in 8 s |
| Five source mutants | Simulation | each violates the invariant it names |
| Steering no longer resets refusals | Simulation, then Fennel observation | every generated invariant still holds and the two backends agree; the handwritten machine and `policy.qnt` both reject it, first at a steered poll reply |
| Edited machine source through `/reload` | Fennel observation through the real core reload pass | applied in place to the same module table |
| Failed expansion through `/reload` | same | reported with its location; the last working machine keeps running; the next clean reload applies |
| Macro-library edit through `/reload` | same | the importer's fingerprint changes and it recompiles with the edited macro; an edit to a module the macro requires is seen too |

### Findings

- **Independent references stay necessary.**
  The steering mutant satisfies every invariant the machine states, and both generated backends agree on it.
  Only the separately written machine and `policy.qnt` catch it.
  Generating the model removes the drift between code and model, not the need for a separately written statement of intent.
- **`/reload` now sees macro-only edits.**
  Reload fingerprints each loaded module's own source, and macro modules are not loaded modules, so an edit to the machine library used to go unseen; Fennel's `fennel.macro-loaded` cache also kept the old expansion on a forced reload.
  [`fen.util.macro_deps`](../packages/util/src/fen/util/macro_deps.fnl) now folds every imported macro module, and every module it requires at compile time, into the importer's fingerprint, and reload drops those macro modules from the cache before recompiling.
  `spec/machines/turn/reload_test.fnl` checks both an edit to the macro module and one to a module it requires.
- **The test compile cache can store a stale expansion.**
  `scripts/test/fennel_compile_cache.lua` keys generated Lua on macro sources but compiles a miss with whatever `fennel.macro-loaded` holds.
  It only matters when a macro module changes inside one test process and something compiles before the macro cache is dropped; reload now drops it first.
- **Shipping `defmachine` in production needs build support.**
  The build and `fennel-check` now skip `machine/macros.fnl` like the testing macros, and the rock installs it as source.
  A production module using the macro would also need the macro path in the Nix build and in the reload compiler worker.
- **Runtime cost is small.**
  On the development Mac (Lua 5.4, 300 turns of 1000 steps, three runs) the generated step takes about 330 ns and 320 bytes per step, against about 290 ns and 312 bytes for the handwritten one.
  It keeps every field on every state.
  ARMv7 is not measured.
- **Authoring cost is higher for this machine.**
  The policy is 85 lines of machine source with 12 actions and 7 invariants, against 55 lines for the handwritten machine and Quint policy together.
  The library is about 1200 lines and the scripts about 240.
  For one 43-line machine that already had an exhaustive Fennel–Quint cross-check, the gain is new evidence (inductive invariants and determinism on the executable definition itself, and source-level mutants), not less code.

### Recommendation

Revise before adopting for the turn policy.
The approach works technically, and nothing in the pilot argues against it, but the production turn machine should stay handwritten until the build carries macro modules into the Nix package and the reload compiler worker.
The next useful measurement is a machine with more duplication, such as [web transcript rows](../spec/presenters/proofs/web-rows/model.qnt), to see whether the library cost pays off across machines.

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

## Adoption criteria

Adopt, revise or defer the turn experiment on its own evidence.
Record the domain checked, remaining trusted assumptions and the cost of keeping the generated and handwritten versions in agreement during evaluation.
A passing generated model alone cannot establish correctness of either generator.

If the approach works, try [web transcript rows](../spec/presenters/proofs/web-rows/model.qnt) to test portability beyond the kernel.
Use a real scheduler or reload workflow to justify concurrency features.
Add TLC or Alloy only for a specific question the existing workflow handles poorly, such as counterexample presentation or relational fixture generation.

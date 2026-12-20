# Mailbox execution refinement

The goal is to show that each observable step of the main mailbox agent is permitted by its scheduler, turn and batch contracts.
Work from concrete executions as well as from the model.
A model that omits a production transition cannot generate a replay that exposes that omission.

## Starting evidence

- [x] Separate scheduler decisions, transitions and effects in `9e761b1f`.
- [x] Prove [joint safety and a conditional release rank](../spec/core/README.md#composition) in `6697b84c`.
  The induction covers two turns, one exclusive request and repeated two-call batches with two yielding children.
  The [replay](../spec/core/composition/conform_test.fnl) samples executions chosen by Quint.

## Work queue

Each item needs a reproducible positive check and a failing example for the bug it rules out.
Record evidence here when closing it, including the exact domain and residual assumptions.

- [x] **1. Observe the implementation.** The [effect monitor](../spec/core/composition/effects.fnl) records scheduler outputs, launches, child resumes, settlement and message delivery for the two-child model.
  [Replay](../spec/core/composition/conform_test.fnl) checks registered jobs and transcript append identities, reuses call IDs across replies and distinguishes successful results by reply number.
  Four corrupted traces must fail at the commit that loses, duplicates, reorders or misattributes a result.
- [x] **2. Check the reverse direction.** [Scheduler exploration](../spec/core/composition/edges_test.fnl) covers 1,756 projected states, 84,288 attempts and 16,100 distinct state-changing pairs.
  [Implementation-driven walks](../spec/core/composition/reverse_test.fnl) check a separate [Quint relation](../spec/core/composition/allowed.qnt) over 6,400 sampled steps and 466 distinct claims, including rejections and stutters.
  A swapped result pair must fail.
- [x] **3. Compose variable batches.** [Mailbox tests](../spec/core/composition/variable_test.fnl) run 117 schedules with one to three calls and caps one to three, including partial completion and inverted finish order.
  Each cancellation point is a parent yield in the corresponding uninterrupted execution.
  The observed prefix through the last finished call must match batch settlement and the remaining calls must be paired by close.
  A deliberately shortened cutoff fails the check.
  This extends concrete coverage beyond the two-child induction.
- [x] **4. Exercise exits.** [Failure tests](../spec/core/composition/failure_test.fnl) inject a child failure and a parent exception while children are suspended.
  [Exit tests](../spec/core/composition/exits_test.fnl) cover failed adoption, pre-launch cancellation, interruption and resuming a dropped holder after reacquisition.
  A dropped coroutine can still emit an event if another owner of the coroutine resumes it.
  Holder IDs fence cancellation and release, with no general protection for external I/O or event emission.
- [x] **5. Check progress and containment.** [Exit induction](../spec/core/composition/proofs/progress/model.qnt) covers failed spawning, cancellation, crashes, dropping a body and late callbacks.
  See [progress assumptions](../spec/core/README.md#composition) for the budget and fairness limits.
  The [architecture checker](../scripts/architecture/check.fnl) rejects direct access to the mailbox interpreter from the agent, service imports by the session API and runtime imports by the machine.
  The scheduler interpreter registers or forgets coroutines and publishes events, while the agent interprets provider, batch and transcript commands.
  The driver must resume runnable work, and provider calls and child resumes must return or yield.
- [x] **6. Make the evidence repeatable.** Run the commands below after changing any contract, projection or interpreter.
  The focused gate checks architecture, 1,000 model traces, independent walks, scheduler exploration, batch and exit scenarios, negative examples, ten mutants and both induction obligations.

## Research agenda

- [ ] **Hot reload.** Show that `/reload` preserves identity, freshness, registration ownership, idempotence, recoverability and fresh-start equivalence, and state its boundary with active computations.
  The [reload refinement](reload-refinement.md) defines each property and tracks its work queue and open obligations.
  The phase model is proved inductively for two core modules and one extension owner.
  Loader conformance for the core pass, scheduler composition with a seeded `dispatch!` capture, module-table equivalence and a capture lint are recorded there with their scope.
  Registration equivalence for extension owners and an end-to-end `/reload` test through the real scheduler, recovery and loader are recorded there too.
  A command replay drives the real `/reload` through named scenarios of the unmodified phase model, including cancels, recovery and the extension pass, with probe yields added as instrumentation.
  A failed owner reload rolls back that owner's contributions, manifest modules and fingerprints, shallowly and without making the whole reload atomic.
  A loader-level model with fingerprints, failure records, helpers, several owners, rollback, recovery, the compiler batch and edits during a reload is proved inductively for three instances, including its refinement of the phase model and recovery by any later clean reload.
  Random traces of it replay through the real `/reload`, and the model and the replay found three fingerprint races now fixed in the loader.
  Larger instances, a proof rather than a sampled test of conformance, shallow rollback and other active computations remain open.

## Reproducing the evidence

```sh
nix develop -c make check-refinement
nix develop -c make check
```

The first command checks the composition and exit models and their implementation evidence.
The second runs static checks, the full repository suite and the reload model checks.
The JSON comparison tests also fail on local main at `0a9d9366` for corpus entry 41 and generated case 15 at seed 24301.
Compare the failing inputs before attributing a future regression to this baseline.
The [discrepancy register](formal-core-v1.md#baseline-failures) classifies these failures and records their resolution in `d7e987c3`.

The finite search bounds apply to the projected mailbox state.
The joint walks and batch schedules exercise concrete examples and do not establish a universal simulation theorem for Lua.
The two induction proofs concern the state machines described in the [specification](../spec/core/README.md#composition).

## Observation contract

At a boundary let α(c) be the projection of concrete state c and π(e) the ordered visible effects of one step.
For every attempted concrete input i in the declared domain, require the following implication.

```text
step(c, i) = (d, e)
    => allowed(α(c), inputClass(i), α(d), π(e))
```

A silent step preserves the projection and emits no visible effect.
An unchanged holder with a refusal or cancellation acknowledgement still has observable output.

| Boundary | Observations to retain |
| --- | --- |
| Admission and acquisition | Holder kind, holder ID, turn number, request flags, job identity, start and spawn order |
| Provider reply | Owning holder, reply occurrence, ordered call IDs and outstanding calls |
| Child execution | Batch owner, call position, launch, suspension, settlement and unwind reason |
| Delivery and close | Result identity, ordering, synthetic status, residual calls, terminal outcome |
| Release and reacquisition | Released ID, registered coroutine, returned steering and subsequent holder |

Use occurrence identities even when two replies reuse a provider call ID.
Read the transcript and task state before cleanup.
Keep expected values independent of the code that emits them.
A failing trace should identify the first divergent edge.

## Working agreement

Take one unchecked item at a time and keep local commits independently reviewable.
Give any delegated worker one question, a file scope, an expected counterexample and a check command.
The coordinator owns integration, reruns the checks and updates this ledger.
Keep scripts in Fennel or Lua, with POSIX shell only for launchers.

The trusted boundary includes the Lua VM, coroutine scheduling, host I/O, provider and tool implementations, and the observation harness.
Side sessions and the internal behavior of exclusive jobs are outside this mailbox contract.
Record proof, finite exploration and sampled runtime evidence separately in the [verification ledger](formal-core.md#verification-ledger).

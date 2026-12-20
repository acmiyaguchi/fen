# Kernel simplification review

The baseline for [#503](https://github.com/acmiyaguchi/fen/issues/503) is `f6ff56f0`.
The question for each change is which decision, state owner or dependency a maintainer can stop tracking.

The [kernel contract](kernel-contract.md) maps the 66 core modules and records decisions on session identity, packaging, scheduler ownership and delivery (#710–711, #713–715, #753, #757).
The [agent review](agent-responsibilities.md) traces settlement, cleanup and display ownership (#712, #758).
The [measurement guide](kernel-baseline.md) includes the source inventory, headless fixture and PR comparison (#749, #759).

## Implementation decisions

| Candidate | Decision and owner | What changes | Evidence that would reverse the decision |
| --- | --- | --- | --- |
| #750 registry lookup | Adopt in `313544b2` and `2856c4c5`. [Tools](../packages/core/src/fen/core/tools.fnl) owns first-match lookup. | Removes the agent's second search implementation. Adds one module function, `plan-call`, which returns only parallel eligibility, cap and the caller's conflict flag. Raw tool records stay private. | A different first match, stale registry entry, changed descriptor, or a new dependency from the pure planner to the registry. |
| #751 edit policy | Retain the preflight in [agent](../packages/core/src/fen/core/agent.fnl), simplify its index in `62379155`. | For each nonempty string or numeric path, store the call index once. Calls arrive in order, so only the last index can be a duplicate. Removes the intermediate path list and seen table per call, including for non-edit tools. | A conflicting call reaches execution, a repeated path in one call blocks that call, or malformed arguments bypass ordinary tool validation. |
| #752 call extraction | Retain an ordered local filter in `4329a86d`. | Removes the manual accumulator. An agent can still pair unanswered calls while a partial reload leaves the types accessor unavailable. | The new partial-reload test fails if dispatch and cleanup depend on the missing accessor. |
| #754 assistant events | Adopt in `476a2777` and `34d64b2b`. The agent still owns canonical events. | Text and thinking share the same empty-delta filter and delivery path. The last visible block already tells us whether there was output. No presenter API changed. | Lost thinking, duplicate final text, changed content indices or a second stream end during unwind. |
| #755 duplicate loop proof | Adopt in `a9516b72`. Keep one instantiation of the [bounded loop model](../spec/agent-loop/proofs/loop/model.qnt). | Removes one simulation group and one bounded job. All mutants run against the retained instance. No runtime change. | Divergent fixes, bounds or observations between the instances, or a surviving mutant. |

Planning and dispatch each consult the current registry when they run.
They agree for the same ordered registry, including names compared through `tostring`.
They do not share a cached tool across a yield.
Replacing the registry between requests changes both the observed concurrency and which tool runs.
The [cooperative tests](../packages/core/tests/agent_test.fnl) use duplicate names with opposite concurrency settings and reverse their order on the same agent.
The [tools tests](../packages/core/tests/tools_test.fnl) also cover missing tools and the provider projection.
A successful reload replaces behavior on the existing tools table.
If a partial reload leaves the baseline executor in place, the agent runs calls serially until recovery restores `plan-call`.
The test removes and restores this export on the same table and checks the observed scheduling order.

The edit check sees the entire reply before dispatch.
A per-call hook can discover the second edit only after the first might have written.
Requiring a new whole-reply hook would add a second policy surface for one consumer.
The [mock-provider tests](../extensions/adapters/providers/mock/tests/agent_loop_test.fnl) check ordered results, the retry instruction and exactly which calls reached a simulated write.
Changing lookup to last-match and allowing up to three same-path calls in a disposable checkout failed the lookup regression and both edit regressions.

## Which checks overlap?

Take the claim that cancellation leaves no open tool calls.
Each retained check observes a different part of that claim.

| Check | Scope and independent evidence |
| --- | --- |
| [Turn](../spec/core/turn/verify.tsv) | Induction over the abstract transition invariant and a ten-step bounded check. The open-call mutant breaks `closedPairedInv`. The Fennel replay corrupts a result to test the observation boundary. |
| [Loop refinement](../spec/agent-loop/proofs/loop/verify.tsv) | One prompt, two iterations, up to two calls per reply, one queued line, twelve steps. The monitor compares concrete control decisions to abstract turn steps. Mutants remove pairing on cancellation or crash and misreport an error. |
| [Integration loop](../spec/agent-loop/checks.tsv) | Sampled histories over up to two prompts, two queued lines and three iterations. Transcript and request validity can fail even when the control state is correct. Keep this separate from the smaller monitor. See [known differences](formal-core-v1.md) for limits on queue and cap claims. |
| [Batch](../spec/core/batch/verify.tsv) | Ten commands for runs of one to three children, caps one to three. Mutants skip cancellation or commit in finish order. The Fennel harness compares 340 call lists under opposite completion orders. |
| [Holder](../spec/core/tasks/proofs/holder/verify.tsv) and [composition](../spec/core/composition/verify.tsv) | Holder induction covers stale cancellation and line ownership. Composition checks two turns and one exclusive job. Neither an abstract paired turn nor a settled batch establishes correct holder release. |

At the baseline, both proof-only aliases imported `loopProof` with the same five fixes and used the same seed, sampling budget, invariants, 12-step bound and 90-second timeout.
The runner uses the same shard count for both because this directory has a `verify.tsv`.
The duplicate provided no independent oracle.
The transcript model has a different sampling policy and its own historical witnesses.
The [PR workflow](../.github/workflows/pr.yml) runs package tests and focused reload checks.
The [release sequence](verification.md) includes the bounded loop job.
The full simulation and mutant checks below are separate from the default test suite.

## Reproduction

Run in the pinned development shell from the repository root.

```sh
make test TESTS="packages/core/tests/agent_test.fnl packages/core/tests/tools_test.fnl packages/core/tests/step_unwind_pairs_open_calls_test.fnl extensions/adapters/providers/mock/tests/agent_loop_test.fnl"
make check-spec-full SPECS="spec/core/batch spec/agent-loop/proofs/loop spec/core/turn"
SPEC_VERIFY_JOBS=1 make verify-spec SPECS="spec/agent-loop/proofs/loop spec/core/batch"
make check
```

The [session options test](../packages/core/tests/agent_test.fnl) in `5293f622` rotates the active ID on a single agent and replaces the backend lookup on the module table.
This exercises request-time resolution without driving the interactive commands.
Other cases cover an explicit override and no active session.

## Candidate assessment (#760)

The production and regression candidate is `34d64b2b`.
Reporting scripts and documentation follow that commit.
Compared with `f6ff56f0`, core and all production Fennel each changed by **+61 / −94 lines**, a net reduction of 33.
The agent lost 40 lines and the tools module gained seven.
Tests changed by +153 / −14 and specs including notes by +11 / −12.
The three audit scripts add 183 lines of development tooling outside the runtime.
Run `lua scripts/architecture/kernel-diff.lua f6ff56f0` for the review branch totals including documentation.

The [inventory](kernel-baseline.md) found 66 core modules, 224 outgoing core edges and 828 production edges at both revisions.
There are still 69 outbound and 129 inbound kernel edges.
One internal function export replaced a second lookup implementation.
No supported extension API, hook, event type, registration kind or persistent state owner was added.
A narrower execution path was not demonstrated.
The headless fixture loaded the same 34 modules and both runs rejected the injected filesystem dependency.

The focused runtime suite passed 95 tests.
Full batch checks passed 34 checks and the loop refinement and abstract turn passed 20, including seeded mutants.
Apalache found no violation in the 12-step loop refinement, the initial-state enumeration of planner inputs or the ten-command batch bound.
These results apply to the models.
The runtime tests separately exercise event ordering, mixed-version behavior and cancellation.
The development machine was arm64 macOS. No Raspberry Pi timing comparison was made, so no latency improvement is claimed.

**The milestone remains open.** The changes and measurements are on the review branch.
After integration, pin the resulting main revision and repeat the inventory and checks above before closing the milestone.
Retain the explicit compatibility cases in the [agent review](agent-responsibilities.md).
Revisit packaging when a second bundled-data consumer appears and multi-host scheduling when a host needs independent ownership in one VM.

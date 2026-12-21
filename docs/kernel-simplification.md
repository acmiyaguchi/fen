# Kernel simplification report

This is the closeout for [#503](https://github.com/acmiyaguchi/fen/issues/503) (#760).
The baseline is `f6ff56f0` and the final revision is main at `1ea18e45`, after #761, #762 and #763.
The question for each change is which decision, state owner or dependency a maintainer can stop tracking.

The [kernel contract](kernel-contract.md) maps the 66 core modules and records decisions on session identity, packaging, scheduler ownership and delivery (#710–711, #713–715, #753, #757).
The [agent review](agent-responsibilities.md) traces settlement, cleanup and display ownership (#712, #758).
The [measurement guide](kernel-baseline.md) defines the inventory, headless fixture and PR comparison (#749, #759).

## Before and after

Both revisions were measured with the same scripts from `1ea18e45`, run in `git archive` trees with Lua 5.4.7 and Fennel 1.6.0.
The scanner and counting rules did not change between the two runs.

| Measure | `f6ff56f0` | `1ea18e45` |
| --- | ---: | ---: |
| Core module lines | 8872 | 8840 |
| All production module lines | 51601 | 51569 |
| Core / production modules | 66 / 273 | 66 / 273 |
| Core / production outgoing edges | 224 / 828 | 224 / 828 |
| Kernel boundary pairs, outbound / inbound | 69 / 129 | 69 / 129 |
| Function exports, core / production | 311 / 1095 | 312 / 1096 |
| Literal emit names / registration kinds | 40 / 13 | 40 / 13 |
| Headless static closure / loads at boot / added during turn | 40 / 34 / 0 | 40 / 34 / 0 |
| Static closure from `fen.main` | 126 | 126 |

`lua scripts/architecture/kernel-diff.lua f6ff56f0` at `1ea18e45` reports these line changes.

| Group | Added | Deleted | Net |
| --- | ---: | ---: | ---: |
| Core | 62 | 94 | −32 |
| All production | 62 | 94 | −32 |
| Tests | 458 | 14 | +444 |
| Specs | 11 | 12 | −1 |
| Docs | 664 | 0 | +664 |
| Generated graphs | 5 | 1 | +4 |
| Other (reporting scripts) | 183 | 0 | +183 |

Only two production files changed, both in core: `agent.fnl` went from 772 to 733 lines and `tools.fnl` from 160 to 167.
No production file outside core changed, so no code moved outside core.
The −32 is the sum of #750 (−4), #751 (−18, then +1 for sorted retry text), #752 (−4) and #754 (−7).
The one added export is the internal tool lookup projection `plan-call`, which replaced the agent's private second lookup.
No supported extension API field, hook, event type, registration kind or persistent state owner was added or removed.
One duplicate decision owner disappeared: planning and dispatch now consult one first-match lookup in `tools`.
The production module graph and the headless closure are unchanged, and the observed loads are identical line for line.
Both negative controls fail with `filesystem dependency fen.core.storage.backends.default`.
A narrower execution path was not demonstrated, and the accidental interactive edges remain (see [headless closure](kernel-baseline.md#headless-closure)).

Test growth is characterization and regression evidence for the decisions below, mostly in the mock agent loop (+130) and the new #710 and #753 fixtures.
Documentation growth is the contract, agent review, baseline and this report.
The 183 lines of reporting scripts run on the host and are not part of the runtime.
The generated graph lines come from `a536f742`, which adds the `scripts/architecture/headless.lua` script node and its edge to `fen.testing.minimal_host` in both module graphs and bumps the subsystem graph's "other" count from 29 to 30.
That is development tooling, not a production edge.
The spec change is #755: the duplicate `fixed` proof instance and its two simulation rows and bounded job were removed, with mutants retargeted and findings updated.
Extension manifests are unchanged at 267 lines.

## Decisions

Commits are on main.
Squashed PRs list the issues they carry.

| Candidate | Decision | Evidence and landed change | What disappeared, or what would justify revisiting |
| --- | --- | --- | --- |
| #710 session key lookup | Retain | [Contract, #710](kernel-contract.md#bounded-decisions); tests in `5293f622` and `prompt_cache_key_test.fnl` (#763, `1ea18e45`) | Nothing removed. Revisit when two simultaneous hosts in one VM need independent keys without explicit overrides. |
| #711 skills packaging | Defer | [Contract, #711](kernel-contract.md#bounded-decisions) (#763) | Moving trades one core dependency for a workspace-to-package dependency. Revisit when a second bundled-data consumer appears or the skills package can run its own generator, after implementing the specified local, standalone and Nix fixture comparison. |
| #712 duplicate decisions across agent, turn and batch | Retain, with one deletion | [Execution traces](agent-responsibilities.md#execution-traces-and-safety-checks) (`4438861e`) | The duplicate registry scan, delivered as #750. The close-turn scan stays as a safety check. Revisit if machine state can carry per-call identities through exceptions. |
| #713 scheduler instances | Defer | [Contract, #713](kernel-contract.md#bounded-decisions) (#763) | Nothing removed. Revisit when a host needs independent scheduler ownership in one VM, behind the designed two-instance test. |
| #714 selection policy | Retain | [Contract, #714](kernel-contract.md#bounded-decisions) (#763) | Nothing removed. Revisit if hosts need a different priority order; a callback would need admission revalidation and `turnPriorityInv`. Job starvation by turns has no check. |
| #715 input delivery | Retain | [Contract, #715](kernel-contract.md#bounded-decisions) (#763) | Nothing removed. Revisit if confirmed injection becomes a requirement; no test aborts between take and append. |
| #749 measurable baseline | Adopt | [Measurement guide](kernel-baseline.md), scripts in `6d683dd5`, pure-move demonstration and [PR template](../.github/PULL_REQUEST_TEMPLATE/kernel-simplification.md) in #761 (`7d6ffa51`) | Tooling, not a runtime change. The deletion-claim lint check is scoped only; build it when simplification PRs routinely claim net deletion. |
| #750 registry lookup | Adopt | `313544b2`, `2856c4c5`; [ranked change 1](agent-responsibilities.md#ranked-changes-and-retained-policy) | The agent's `find-tool-record` and local `plan-call`, a second lookup implementation. Net −4. |
| #751 edit conflict policy | Retain, simplify | `62379155`; sorted retry text and guard regressions in #762 (`df2de2c8`) | The intermediate path list and per-call seen table. Net −17. Revisit extraction only if a second tool needs a whole-reply conflict policy. |
| #752 call extraction | Retain, simplify | `4329a86d`; [mixed-version access](agent-responsibilities.md#mixed-version-access-752) | The manual accumulator. Net −4. Revisit if reload guarantees that dependent modules reload together. |
| #753 redundant start bit | Defer removal | [Contract, #753](kernel-contract.md#bounded-decisions); `start_request_test.fnl` in #763 | In the holder model, induction shows `:start?` equals `:first-up` presence in every reachable state. In Fennel, a bounded walk observes the same in every state within six steps of a fresh machine. Removal was deferred to keep this closeout to bounded, separately reviewable changes, and is a ready follow-up: one machine field, four writes, a fallback, a fixture and model conjuncts. |
| #754 assistant events | Adopt | `476a2777`, `34d64b2b`; fixture checks in #762; [presentation boundary](agent-responsibilities.md#presentation-boundary-754) | Duplicate text and thinking delta branches and a redundant visible-output flag. Net −7. The #745 web row fix stays in web ingestion. |
| #755 duplicate loop proof | Adopt | `a9516b72` | The identical `fixed` proof instance, one simulation group and one 12-step Apalache job. Runtime delta 0. Aligning or retiring the integration model's queue rows stays under #706. |
| #757 kernel contract | Adopt | [Kernel contract](kernel-contract.md) (`4438861e`, corrected in #763) | Documentation only. Edit conflict policy, `turn.submit` conventions and executable discovery in `binary` are [relocation candidates](kernel-contract.md#relocation-candidates) with no decision yet; each needs its own follow-up. |
| #758 agent responsibilities | Adopt | [Agent review](agent-responsibilities.md) (`4438861e`, updated in #762) | The map; implementation is #750, #751, #752 and #754. No new interface, callback or hook. |
| #759 headless closure | Adopt | `6d683dd5`, `a536f742`, classification in #761 | Measurement only. Two accidental edges, `fen.script.discovery` to bundled extensions and `fen.session.control` to `fen.interactive`, are deletion candidates for the owners of #175 and #703. |

## Adopted changes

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
The [mock-provider tests](../extensions/adapters/providers/mock/tests/agent_loop_test.fnl) check ordered results, sorted retry text, string comparison of paths and exactly which calls reached a simulated write.
Removing any one of the edit-name, type or empty-path guards fails a regression.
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

## Verification at `1ea18e45`

Results from arm64 macOS with Quint 0.32.0 and Apalache 0.56.1; nothing timed out.

Runtime observations, which sample the Fennel implementation:

- `make check`: architecture, Fennel compile, lint, format, graph, doc and link checks passed.
  The full suite ran 2645 successes, 4 failures, 0 errors and 1 pending (`subagent over a live rpc child`, a `#slow` case pending by design).
  Three failures compare `/var` with `/private/var` temp paths: `dev_overlay_test.fnl`, default-prompt `prefer_test.fnl` and skills `init_test.fnl`.
  All three pass with a realpath `TMPDIR` (53 successes).
  `packages/testing/tests/fennel_compile_cache_test.fnl` fails identically at `f6ff56f0`.
  `make check` stopped at `test-all`, so its `check-reload-spec` step was run separately below.
  The Fast PR checks on Linux passed for #761, #762 and #763.
  The PR workflow on main at `1ea18e45` also passed on x86_64 Linux; it builds the Nix test check and runs `make check-reload`.
  Whether the Nix test check includes the compile-cache test was not confirmed, so its Linux status is unverified.
- Focused regressions: agent, tools, unwind, mock agent loop, `prompt_cache_key_test.fnl` and `tasks/start_request_test.fnl` passed with 104 successes.
- Reload: the partial-reload cases for #750 and #752 are in the focused suite.
- Embedding: the headless fixture completed a tool turn through the minimal host, and its negative control failed as intended.
  It uses an internal path and is not a supported embedding API.
- Fennel conformance harnesses, which replay model traces against the implementation, passed for reload (3 tests), composition (14 tests, 1000 replayed traces), batch (4 tests) and turn (2 tests).
  Each of the four also rejected a deliberately wrong model.

Model results hold for the models within their bounds and not for the Fennel code; the totals include the conformance checks listed above.
Every simulation used 20 steps and seed `0x5eed`; invariant rows that should hold used 2000 samples, and seeded mutants and expected baseline violations used 20000.

- `make check-reload-spec`: 19 checks, 0 failed.
  These are 5 holding invariants, 3 violations found in the pre-fix model, 7 mutants caught, the 2 conformance checks above, one witness check covering 7 witnesses and one issue coverage check.
  Apalache proved `reloadInductive` inductive and `reloadAtomic` bounded-safe to 14 steps.
- `make check-refinement`: 32 checks, 0 failed.
  These are 16 holding invariants across composition and progress, 10 mutants caught, the 2 composition conformance checks above, two witness checks covering 10 witnesses and two coverage checks.
  Apalache proved composition and progress `inductiveInv` inductive.
- `make check-spec-full` for batch, loop proof and turn: 54 checks, 0 failed.
  These are 26 holding invariants, 18 mutants caught, the 4 batch and turn conformance checks above, three witness checks covering 25 witnesses and three coverage checks.
- `SPEC_VERIFY_JOBS=1 make verify-spec` for loop proof, batch and holder: 6 obligations, 0 failed.
  The loop refinement is bounded-safe to 12 steps, batch planning holds over all initial states, and the batch machine is bounded-safe to 10 commands.
  Holder `inductiveInv`, `refinesLeaseInv` and `refinesInv` are inductive.
- The turn model's own Apalache obligations and the release-sequence deep checks were not rerun.

The formal claims keep the #709 scope in the [formal boundary](formal-core.md#formal-core-v1-scope).

## ARM-class timing

No Raspberry Pi or other ARMv7 target was available, and no timing comparison was made.
The development machine was arm64 macOS.
The changed hot paths are tool planning and dispatch in `agent` and `tools`, plus the stream delta handler.
They add no yield point or per-delta allocation, and #751 removes a table per call.
That is a code-reading argument, not a measurement, so no responsiveness improvement or regression is claimed.
To close the gap, run `make bench-tui-latency` and a tool-heavy mock turn on a Pi at `f6ff56f0` and `1ea18e45`.

## Completion verdict

**Complete, with deferred follow-ups.**
Each #760 criterion is addressed on main.

- Actual simplification: production and core fell by 32 lines with no code moved out of core, and one duplicate decision owner disappeared.
  The reduction is small and the production module graph did not shrink.
- Selected changes landed: #750, #751, #752, #754 and #755 are on main, and every other candidate has a recorded retain or defer decision.
  The three #757 relocation candidates and the two accidental #759 edges are deferred to follow-up issues, not decided here.
- Surface growth is justified: the only new interface is the internal `plan-call` export that replaced the second lookup; no supported surface grew.
- Contracts were preserved or explicitly revised: the only revised record is #753, changed from retain to defer removal with new evidence; the focused, reload and model checks above pass.

No item blocks closing the milestone.
The deferred follow-ups, each needing its own issue, are:

- #753: remove the redundant `:start?` from the machine and model.
- #759: remove or justify the accidental `fen.script.discovery` and `fen.session.control` edges, with the owners of #175 and #703.
- #757: decide edit conflict policy, `turn.submit` conventions and `binary` executable discovery as relocation candidates.
- #749: build the deletion-claim lint check.
- Measure ARM-class responsiveness on a Raspberry Pi.

Retain the explicit compatibility cases in the [agent review](agent-responsibilities.md).

## Reproduction

Run in the pinned development shell from the repository root.
The inventory and headless loop over both revisions is in [Repeat the measurement](kernel-baseline.md#repeat-the-measurement).

```sh
lua scripts/architecture/kernel-diff.lua f6ff56f0
make test TESTS="packages/core/tests/agent_test.fnl packages/core/tests/tools_test.fnl packages/core/tests/step_unwind_pairs_open_calls_test.fnl extensions/adapters/providers/mock/tests/agent_loop_test.fnl packages/core/tests/prompt_cache_key_test.fnl packages/core/tests/tasks/start_request_test.fnl"
make check-reload-spec
make check-refinement
make check-spec-full SPECS="spec/core/batch spec/agent-loop/proofs/loop spec/core/turn"
SPEC_VERIFY_JOBS=1 make verify-spec SPECS="spec/agent-loop/proofs/loop spec/core/batch spec/core/tasks/proofs/holder"
make check
```

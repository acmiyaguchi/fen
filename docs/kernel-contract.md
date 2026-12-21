# Minimum kernel contract

This is the [#503](https://github.com/acmiyaguchi/fen/issues/503) decision record for #757 at `f6ff56f0`.
See the [architecture](architecture.md#design-principles) for dependency policy, the [formal boundary](formal-core.md#formal-core-v1-scope) for #709 and the [implementation review](kernel-simplification.md) for subsequent changes.

## What a host can rely on

An embedder can construct an agent with `make-agent` and call `agent.step` repeatedly over its messages.
The host supplies provider configuration, tools, content conversion, event handling and an optional cancellation callback.
For cooperative execution the host resumes the coroutine that calls `agent.step`.
A direct call gives the host responsibility for serialization.
Interactive submission adds one session holder, ordered mailbox delivery, cancellation fenced by holder ID and cleanup on exit.
Side and headless holders can use caller-owned fences.
A host chooses how to persist and display messages, which extensions to trust, when to resume a coroutine and which drain mode to request.
Progress depends on those resumes, returning callbacks and cooperative providers and tools.
Pass yield functions through provider streams, subprocess drains and discovery.
A cancellation request cannot preempt arbitrary Lua.

Keep canonical records, provider visibility, ownership checks, settlement and result classification common across hosts.
Keep mutable execution and callbacks in interpreters.
A third-party extension uses the [registration API](extensions.md) and event bus.
Its owner registrations must be replaceable on reload.
Resolve behavior from module tables at call time.
A reload preserves identity of the state stores and updates reloadable behavior in place, with possible recorded partial failure across owners.
It gives no guarantee that a suspended stack frame changes implementation.

## Owner inventory

Each name below is relative to [fen.core](../packages/core/src/fen/core).
Directory names include their `init.fnl` entry where present.
The 66 production modules are grouped by responsibility.
Mixed rows identify where a policy choice meets an effect or contract.

| Modules | Responsibility and boundary |
| --- | --- |
| `types`, `turn.result`, `usage` | Canonical message and tool records, turn outcomes and usage arithmetic. |
| `context`, `turn.machine` | Pure provider visibility and descriptor projections, then request, dispatch, refusal, poll and stop decisions. |
| `batch.plan`, `batch.machine` | Pure grouping, concurrency limits, resume commands and ordered settlement. |
| `tasks.plan`, `tasks.machine` | Pure routing and selection policy, holder and queue transitions and effect descriptions. |
| `tasks.state`, `extensions.state` | Persistent identity for the machine, jobs and attachment flag, and for extension registries and reload records respectively. |
| `tasks`, `tasks.runtime`, `tasks.fence` | Public scheduler and dispatch, coroutine and notification effects, and cancellation identity on caller-owned tables. |
| `agent`, `tools` | Runtime transcript, streams, batch execution, registry lookup and dispatch. The agent mixes in session cache fallback and edit conflict policy. |
| `turn.submit`, `turn.lifecycle`, `reload_request` | Submission and preambles, completion event projection and publication, and reload request plumbing. Mixed with interactive host conventions. |
| `llm`, `llm.models`, `prompt` | Provider dispatch, model configuration and prompt assembly. Model selection and prompt defaults are host policy. |
| `thinking`, `tokens`, `tool_policy` | Shared thinking levels, token estimates and tool selection rules. Keep canonical shapes distinct from configurable defaults. |
| `usage.ledger`, `diagnostics`, `runtime_recovery` | Accounting effects, diagnostics and recovery of live runtime state. |
| `settings`, `storage`, `storage.backend`, `storage.backends.default` | Host settings, storage facade, backend selection and default implementation. Mixed policy and I/O. |
| `binary`, `extensions.rocks`, `extensions.build`, `extensions.dev_overlay` | Executable discovery, rock installation, compilation and development paths. Deployment policy includes application-specific skills generation. |
| `extensions.contrib`, `extensions.events`, `extensions.logs`, `extensions.util` | Owner contributions and rollback, event delivery, logs and shared extension helpers. |
| `extensions.register`, `extensions.register.introspect` | Registration facade and registry inspection. |
| Under `extensions.register`, `action`, `command`, `control`, `hook`, `input`, `contribution` | Validate and register actions, command handlers, controls, callbacks, input handlers and owner contributions. |
| Under `extensions.register`, `auth_backend`, `provider`, `session_backend`, `tool` | Bind authentication, completion, session and execution contracts to live implementations. |
| Under `extensions.register`, `panel`, `presenter`, `prompt`, `status` | Register host-facing surfaces and prompt contributions. Presentation policy belongs to extensions. |
| `extensions.loader`, `extensions.loader.api`, `extensions.loader.flat`, `extensions.loader.manifest` | Owner pass, extension API construction, flat extension loading and manifest interpretation. |
| Under `extensions.loader`, `discover`, `discover.backend`, `discover.backends.posix` | Discovery facade, backend selection and filesystem scans. POSIX support is a deployment choice. |
| Under `extensions.loader`, `compiler`, `reload`, `reloadable` | Compilation effects, in-place replacement and fingerprint handling, and the pure persistent-module exclusion rule. |

### Two paths through the runtime

1. An idle local submit reaches `tasks.machine.offer-start` via `turn.submit` and `tasks`.
   `tasks.plan` selects a turn and the machine assigns a fresh holder.
   Dispatch commits the transition before `tasks.runtime` registers the coroutine.
   The host resumes it and the agent appends user content, projects context and calls `llm.complete`.
2. For an assistant tool call, the agent appends the reply before the next yield.
   `turn.machine` selects execution, `batch.plan` groups calls and `batch.machine` controls cooperative runs.
   `tools` invokes handlers and the agent commits paired results in call order before reporting settlement.
   On a final ordinary reply the agent polls steering then follow-ups.
   With no injection the turn closes and `turn.lifecycle` projects completion.
   The protected body in `tasks.runtime` dispatches release on every exit, `tasks.machine` accepts it only for the matching holder ID and the runtime forgets the job.
   Session persistence observes the transcript separately.
3. For cancellation already armed at request entry, the agent skips taking steering, emits `llm-start`, yields if supplied and unwinds before calling the provider.
   The agent retains committed messages and closes the cancelled turn.
   Cancellation during an open batch also requires settling outstanding calls.
   Release hands unread steering back through `tasks.runtime` and leaves follow-ups queued.
   A stale release cannot clear a new holder.

### Checks and exceptions

[Architecture rules](../scripts/architecture/rules.fnl) constrain direct imports.
Decision and state groups allow no imports, the mailbox may import decisions, and dispatch reaches the mailbox through the scheduler and interpreter groups.
`make check-architecture` also checks effect containment.
Those checks cannot infer whether a registry lookup is host policy, whether a callback yields, or whether an existing third-party API can be removed.
The runtime group permits registry imports and the loader group permits packaging code.
The foundation group even includes executable discovery.
Review these exceptions in #503 before tightening any group.
The [v1 register](formal-core-v1.md) covers transition and replay discrepancies.
Packaging, policy placement and multi-host isolation need separate review beyond those laws.

### Relocation candidates

Canonical records, pure decisions, persistent identity stores and the scheduler and turn interpreters stay in core.
Embedders, third-party extensions and reload depend on their tables and call-time resolution.
Each mixed row above is a candidate only where a host or package could own the choice without a new hook:

- The session cache fallback in `agent` stays, as recorded under #710.
- Skills generation in `extensions.build` stays until its package can run its own generator, as recorded under #711.
- Same-turn edit conflict policy in `agent` (`same-turn-edit-conflicts`) and interactive conventions in `turn.submit` are host policy with no recorded decision yet.
- POSIX discovery and the default storage backend are deployment choices behind existing backend seams.
  Executable discovery in `binary` has no such seam.
- Model selection, prompt defaults and settings are host policy already supplied through configuration.

Any move needs its own #503 follow-up with a focused check, and none is part of this record.

## Bounded decisions

### #710 — Retain the per-request session lookup

[Interactive construction](../packages/fen/src/fen/interactive/init.fnl) and [session control](../packages/fen/src/fen/session/control.fnl) share `make-agent-from-opts`.
Headless presenters (#175) take the same `interactive.run!` path, where [session lifecycle](../packages/fen/src/fen/session/lifecycle.fnl) sets the active info.
A spawned subagent runs its own `fen --presenter rpc` process with its own session.
A [side chat](../extensions/adapters/presenters/tui/side_chat.fnl) builds a second same-VM agent from the same factory and so reads the active session key.
Session commands own rotation via the active backend.
`agent.build-options` reads `session_backend.info()` on each request unless provider options already specify a key.
An absent session leaves the option absent.
A host can supply an explicit per-agent key today.
Two same-VM callers relying on the fallback share the active backend.

Moving the lookup removes one agent import but adds a host lookup and a callback option to thread through constructors and direct embedders.
Capturing A at construction would incorrectly attribute B after `/new` and A again after `/continue` could hide the bug.
Use `make test TESTS="packages/core/tests/agent_test.fnl packages/core/tests/prompt_cache_key_test.fnl"`.
The agent fixture from `5293f622` simulates rotation and replacement of the info function alongside existing override and absent-session tests.
The [ownership fixture](../packages/core/tests/prompt_cache_key_test.fnl) keeps an explicit key across rotation, alternates two explicitly keyed hosts and shows two unkeyed agents sharing the active id.
It also illustrates the stale-capture bug at agent level rather than testing a host constructor: an id copied at construction reports A after the switch to B and A again once A is restored.
A future change should also replay actual `/new` and `/continue` commands across `/reload`.
The fixtures do not establish same-VM backend isolation.

### #711 — Defer moving skills packaging

[Local builds](../packages/core/src/fen/core/extensions/rocks.fnl) precompile into a fresh `.lrbuild` and leave a marker so the rockspec can skip the workspace compiler.
[The workspace compiler](../scripts/build/fennel-build.fnl) uses the same generator for standalone rock builds with `FEN_WORKSPACE` and for the workspace dist tree.
The skills rockspec installs `fen.extensions.skills.bundled_data` from `.lrbuild/extensions/skills/bundled_data.lua`.
[Nix packaging](../nix/artifacts.nix) invokes [package-lua-tree.sh](../scripts/build/package-lua-tree.sh), which runs the workspace compiler and collects the dist output for embedding.
[The extension](../extensions/behaviors/companions/skills/bundled.fnl) can also read source Markdown in a checkout.
The generator skips an absent bundled root without removing its output.
Local and standalone rock builds delete `.lrbuild` first, but the workspace dist module survives, so a stale output there can mask a missing source.

For [#547](https://github.com/acmiyaguchi/fen/issues/547), the smallest prospective boundary is a skills-owned generator shipped with the rock and called by its build command even after precompilation.
This removes one skills layout dependency from core but leaves the workspace build needing the generator and requires a runnable interpreter in checkout-free installs.
Net, core would drop the skills source root, output paths and generator, but the workspace compiler would gain a dependency on the skills package, so the decision is no-go until that dependency can be met without a new hook.
Compare sorted directory names and exact Markdown bytes in local, standalone and Nix single-file builds outside the checkout.
Test an ordinary rock with no generated module, remove a skill after an initial build and repeat with no bundled root.
Check `nix build .#fen --no-link`, `nix flake check`, source-overlay discovery and `/reload` before moving it.

### #713 — Defer independent scheduler instances

`tasks.state` owns one machine, jobs indexed by holder ID and the interactive attachment flag.
`tasks.runtime` registers coroutines and publishes through shared extension events.
A second machine alone would still share subscriptions, registries, session backend, terminal, source modules and filesystem resources.
For #175 an instance would need a stable host-owned record passed through submission, resume, cancellation and event routing.
Create it before attachment, stop admissions and drop jobs before disposal, and resolve methods on reloadable module tables across reload.
Each host pays for its queues, job table and event routing.

Test A and B each holding ID 1, with B also awaiting work.
Cancel and release A, reload and deliver A's late callback while B remains live.
B must keep its coroutine identity, queue order, cancellation flag, transcript and event recipients.
Route A's callback by bare ID into B as a failing control.
Single-machine fencing can be reused within each instance.
Cross-instance addressing and teardown require new evidence.

### #714 — Retain selection beside ownership

[The pure planner](../packages/core/src/fen/core/tasks/plan.fnl) routes local idle input to a start, local input under an exclusive job to a pending start and local input during a turn to steering.
Target zero requires idle, positive targets require the matching live turn and explicit follow-ups queue without requesting a start.
`next-job` prefers pending turns over exclusive work.
`offer-start` can start only a turn and an immediate request can start only an exclusive job when no turn is pending.
Occupancy, target checks and single acquisition protect safety.
Turn priority is observable default policy and part of the holder contract.
Eventual resumption and a chance for pending jobs to run are progress assumptions.

A host could choose when to tick or enqueue jobs today.
A new selection callback would add a reload-sensitive call and require rechecking holder generation, target, pending start, job identity and trigger on return.
Reject an exclusive selection made idle if an intervening offer requests a turn.
Today that stale selection cannot be expressed, because `plan.choose` runs inside the same pure step as admission.
Under a callback, `turnPriorityInv` in the [holder model](../spec/core/tasks/proofs/holder/model.qnt) would catch an exclusive start past a pending turn.
An endless series of newly pending turns can legally starve a job.
The bounded liveness check `startedInTimeInv` covers requested turn starts under its fairness assumptions, not waiting exclusive jobs, so no existing check detects that starvation.
In [task tests](../packages/core/tests/tasks_test.fnl), `request-job! starts now when idle, else waits behind running work and a pending turn` and `starts only the eligible holder and preserves FIFO job identity` pin the default order.
Use those, `make check-spec SPECS=spec/core/tasks/proofs/holder` and the [formal scope](formal-core-v1.md) for #706 and #707.
Safety checks alone cannot detect an unfair host that stops ticking.

### #715 — Retain typed queues and the existing take boundary

Local and RPC input reach `tasks.machine` with text, target, follow-up flag and optional attribution tag and turn builder.
The machine rejects empty or non-string text, assigns sequence numbers and routes by live turn.
Its modes select one or all and steering takes priority.
`tasks.take!` returns texts and tagged items.
The agent converts and appends user content and emits the injection event.
Its `inject-user-lines!` also skips nil or empty text, so text validation already has two owners.
The scheduler observes dequeue only.
The [wire contract](wire.md) and presenter behavior distinguish that from injection.
At release unread steering becomes `steering-returned` for TUI draft restoration or RPC notification.
Follow-ups remain available across turns.

An opaque payload would still require sequence, queue kind, turn target, attribution and a start builder where applicable.
It would move one validation predicate into adapters.
Confirming injection would further require in-flight state, an acknowledgement and new model dispositions.
Use [wire replay](../spec/wire/lifecycle_test.fnl) and task conformance to compare sequence and turn at admission and take.
Give each test line a distinct tag and text to correlate presenter events, since injection emits text and tag without the internal sequence number.
Refuse a stale target without a take.
Abort after take before append and verify that no injection is inferred from dequeue.
Release unread input exactly once and reacquire with a new turn, preserving only follow-ups.
Duplicate a return or retag it with the new turn as negative controls.
Existing [task tests](../packages/core/tests/tasks_test.fnl) cover the release half: `a cancelled turn's queued steer is returned once; its follow-up waits for the next turn` and `a stale release after reacquisition neither returns nor drops the new turn's steering`.
No existing test aborts between take and append.
An exception between take and append remains a gap for an end-to-end delivery guarantee.

### #753 — Defer removing the redundant start bit

In a fresh [machine](../packages/core/src/fen/core/tasks/machine.fnl) the pair starts false and nil.
A start admission sets the bit and records the first requesting sequence once.
Steering, plain follow-ups, refusals, cancellation and release leave it alone.
A stalled exclusive holder can therefore retain a request.
Starting consumes the selected line and clears both fields.
Clearing follow-ups or detaching clears both.
A start is admitted only when idle or behind an exclusive holder, and acquiring a turn clears it, so no turn holds while a request is pending.
Taking follow-ups during a turn therefore cannot remove the selected line.

As model evidence, `inductiveInv` in the [holder model](../spec/core/tasks/proofs/holder/model.qnt) requires `start == (firstUp >= 0)`, membership of the selected sequence and `start implies kind != "turn"`.
`make verify-spec SPECS=spec/core/tasks/proofs/holder` proves it inductive over the bounded state at `a536f742`, and the holder `witnesses.qnt` reaches refusals and a start requested behind an exclusive job.
As a Fennel observation, the [reachable-state fixture](../packages/core/tests/tasks/start_request_test.fnl) walks every distinct state within six steps of a fresh machine.
The walk covers refusals, stale releases, cancellation, clears, detach and a stalled exclusive holder, and finds the same three facts.
In every state it visits, a pending start derived from `:first-up` alone agrees with `start-pending?`.
Removing the clear in `pop-start-line!` or the first-up record makes it fail.

Only true with nil distinguishes the fields.
The [task fixture](../packages/core/tests/tasks_test.fnl) builds that table by hand and starts the oldest line.
No supported persistent table can hold it.
Both fields arrived together in `13318683`, whose pre-holder migration set `:first-up` whenever it set `:start?`.
Then `5db3b588` removed that migration and requires a restart for pre-holder sessions.
The earlier rationale for retaining the bit rested on that fixture.
The sequence itself is not redundant.
With an explicit follow-up A then local B the requested start must consume B ahead of A, so always taking the head is wrong.

Defer removal to a separate implementation step, since `:first-up` alone gives equivalent traces in every state within the bounded holder model and the explored Fennel walk.
That step removes one machine field, the set in `admit!` and the clears in `pop-start-line!`, `clear` and `detach`, the oldest-line fallback and its fixture, and the model's `start` variable and invariant conjuncts.
A reload over a live table would leave a consistent `:start?` key that new code ignores.
The step must update the [conformance projections](../spec/core/tasks/conform_test.fnl) and the state signature in `tasks.state`.
Keep the distinct admission output `:start?`, which reports whether that offer raised a request.
Verify it with `make test TESTS="packages/core/tests/tasks_test.fnl packages/core/tests/tasks/start_request_test.fnl"`, `make check-spec SPECS="spec/core/tasks spec/core/tasks/proofs/holder"` and `make verify-spec SPECS=spec/core/tasks/proofs/holder`.

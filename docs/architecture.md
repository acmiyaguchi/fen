# Architecture notes

The stable contracts, module layout, and design principles behind fen's core.
For the day-to-day workflow and the full hot-reload model see
[`development.md`](development.md); the auto-generated API and contract reference
is indexed by the [generated sitemap](sitemap.html).

For the mathematical contracts, their derivations and the scope of the checks, see [The formal core of fen](formal-core.md).

## Module map

```
packages/util/src/fen/util/                 Generic libraries (json/, text/, http/, file_mutex/) and host seams
packages/util/src/fen/util/command/         Slash-command argument parsing and subcommand tables
packages/util/src/fen/util/{wire,turn,panel}/ Shared fen-specific helpers: wire protocol, headless progress, panel chrome
packages/core/src/fen/core/types.fnl        Canonical Message/Tool/StopReason shapes
packages/core/src/fen/core/usage/          Canonical token usage fields and arithmetic, plus the per-session usage ledger
packages/core/src/fen/core/context.fnl     Provider-visible messages, tool eligibility and descriptors
packages/core/src/fen/core/tokens.fnl      Token estimates and context-window info
packages/core/src/fen/core/turn/           Start, queue, and close user turns (:turn-starting, :agent-turn-complete) and completed-turn summaries
packages/core/src/fen/core/tasks/fence.fnl  Holder-id cancel fence for turns outside the task system
packages/core/src/fen/core/llm/             Provider registry, model config, stream accumulator
packages/core/src/fen/core/agent.fnl        Agent loop over canonical messages
packages/core/src/fen/core/tools.fnl        AgentTool executor/helpers
packages/core/src/fen/core/prompt.fnl       System-prompt fragment assembly
packages/core/src/fen/core/extensions/      Extension API, loader, events, persistent state
packages/core/src/fen/core/extensions/register/ api.register kind dispatcher plus per-kind register/unregister/list modules
packages/core/src/fen/core/settings.fnl     User preferences (~/.config/fen/settings.json)
packages/fen/src/fen/main.fnl               CLI entry: arg parse, provider dispatch, extension bootstrap, subcommands
packages/fen/src/fen/cli/                   Flag catalogue, parse records, early help, provider setup help, prompt sources
packages/fen/src/fen/interactive/           Interactive presenter runtime: agent build, turn loop, run state, @path images
packages/fen/src/fen/session/               Session lifecycle (backend, resume, flush, close), exact-ID control, `fen session`
packages/fen/src/fen/script/                `fen run`/`fen eval` script runner and its registry views
packages/fen/src/fen/{update,version}.fnl   Self-update and build version stamp
extensions/adapters/providers/              OpenAI family (Chat/Responses/Codex), Anthropic Messages, shared provider transport skeleton (retry/backoff/streaming)
extensions/adapters/presenters/tui/         Full-screen termbox2 presenter (design: docs/tui.md)
extensions/adapters/session-backends/jsonl/ Append-only JSONL session backend
extensions/behaviors/kernel/                builtin-tools, default-prompt, essentials (/help, /model), docs (/docs), steering queues, decide (experimental, opt-in Jev decisions)
extensions/behaviors/actions/sessions/      /new, /reload, /sessions, /resume
extensions/behaviors/inspectors/            status, queue, prompt, extensions panels
extensions/behaviors/companions/            skills, mem, agent-state, compact, todo, handoff, plan, simplify, subagent
scripts/dev/fen-dev                         Source-checkout dev wrapper for the single-file runtime
```

`fen.util.json` is the single JSON seam (encode/decode plus the `null`,
`empty_array`, and `array_mt` sentinels).
lua-cjson is optional: hosts without it get the built-in pure fallback, and the
contract any backend must meet is documented at the top of
`packages/util/src/fen/util/json/init.fnl`.

`fen.util.log` is the logging seam.
Its threshold defaults from `FEN_LOG` (read through the `fen.util.path` VFS `getenv`), and `fen.util.log.set-level!` overrides it at runtime so an embedded host needs no environment variable.
The non-reloadable `fen.util.log.sink` holds the threshold, the open log file handle, and a `fallback` writer (default `io.stderr`, replaced with `sink.set-fallback!`), so all three survive `/reload`.

`fen.util.http` and `fen.util.path` are injectable backend seams built the same
way: an `init` dispatches to a backend resolved via `require`, a `backend`
module selects the default, and hosts inject by pre-populating
`package.loaded` before first require. `fen.util.http` defaults to the
`fen_http.so` native transport; `fen.util.path` defaults to a POSIX backend
(`fen.util.path.backends.posix`) whose surface is `getenv`/`stat`/`list-dir`/
`pwd-physical` and keeps the lfs-preferred/`test`/`ls`/`pwd -P` behavior. The
public path helpers (home, XDG dirs, cwd, realpath, file/dir probes) derive
from that one backend, so an embedded host without a POSIX shell swaps the
backend rather than the API. Path grammar stays `/`-separated; a non-POSIX
separator is not a probe and would be a future backend concern.
`fen.util.http.request` owns the timeout policy, including the `FEN_HTTP_IDLE_TIMEOUT_MS` operator override, which it reads through the `fen.util.path` VFS `getenv` so injected transports and env-less hosts see it too.

`fen.util.clock`, `fen.util.process`, and `fen.util.random` follow the same
seam. `fen.util.clock` isolates the clock primitives (`monotonic-ms`, `now-ms`,
`sleep-ms`) that sit on the `agent.step` hot path, so `fen.core.agent` measures
latency, `fen.core.tools` measures tool durations, and `fen.core.types` stamps
message timestamps through the clock alone, never through `os.time` or the
subprocess module; the default backend (`fen.util.clock.backends.native`) wraps
`fen_process` for the monotonic clock and sleep, and LuaSocket's `socket.core`
for the epoch-millisecond wall clock.
`fen.util.time` is the pure calendar arithmetic over those epoch seconds (no
`os`), so log and wire timestamps, uuidv7 ids, extension stale marks, and
HTTP-date `Retry-After` delays come from the clock seam rather than
`os.date`/`os.time`; the provider retry gate `AGENT_FENNEL_RETRY` is read
through the `fen.util.path` VFS `getenv` like the other operator overrides.
`fen.util.process` keeps its cooperative drain/timeout state machine but routes
the subprocess surface (`fileno`/`set_nonblock`/`read`/`close_fd`,
`spawn`/`spawn_shell`/`wait_pid`/`kill_process_group`, `setenv`, and the
EAGAIN/EWOULDBLOCK/SIGTERM/SIGKILL constants) through
`fen.util.process.backends.posix`. `fen.util.random` routes `bytes` through
`fen.util.random.backends.native` (the `fen_random.so` CSPRNG). An embedded or
WASM host injects any of these backends via `package.loaded` before first
require, so default CLI behavior is unchanged.

`fen.util.protect` is the protected-call seam: core and util code call `protect.call` instead of the `xpcall` global, including the `agent.step` turn boundary.
The default backend (`fen.util.protect.backends.native`) is the host `xpcall`; a host whose Lua lacks it injects a backend the same way as the other seams.
The backend contract (yield transparency, the `(handler err ?failed-co)` call, logical coroutine identity via `protect.running`, and the Fennel compiler's own need for a global `xpcall`) is in the header of `packages/util/src/fen/util/protect/init.fnl`.

`fen.util.checksum` follows the same seam for the reload path's change
detection. Its default backend (`fen.util.checksum.backends.default`) resolves
a module to its on-disk source via `package.searchpath` + `io.open`; modules
loaded through a custom `package.searchers` entry (a host's in-VM compiler) are
invisible to `searchpath`, so `module-fingerprint` returns nil and the reload
loader is forced to reload-all every time. A host with such a loader swaps the
backend to supply a per-module version/etag, restoring incremental reload.
The reload loader itself covers fen's own flat first-party extensions, which load through `fen.core.extensions.loader.flat`'s searcher: when the backend finds no source, it fingerprints the path `flat.source-path` resolves.
Relatedly, the reload loader's dev-overlay gate
(`fen.core.extensions.loader.reload`) reads `FEN_DEV_PATH` through the injectable
`fen.util.path` VFS `getenv` rather than `os.getenv` directly: a host without OS
env vars enables overlay candidate discovery by swapping the path backend,
reusing the existing env seam instead of adding a second one.

Extension discovery follows the same seam for enumerating the manifest list.
`fen.core.extensions.loader.discover` owns only the backend-independent policy
(priority ordering and name dedupe with shadowed-version annotations) and routes
the raw enumeration through an injectable backend
(`fen.core.extensions.loader.discover.backend`). The default backend
(`fen.core.extensions.loader.discover.backends.posix`) keeps the exact current
POSIX enumeration — explicit paths, `$FEN_FIRST_PARTY_EXTENSIONS_PATH`,
`.fen/extensions` cwd ancestry, `$FEN_EXTENSIONS_PATH` / XDG user roots, and
embedded first-party manifests — walked with POSIX `find` via `io.popen` and
`fen.util.path` probes. Its surface is a single `enumerate` entry point
(`(enumerate explicit-paths ?yield-fn) -> [spec]`). An embedded host with no
`find`, no cwd ancestry, and no filesystem injects its own backend before first
require to supply the discovered-manifest list directly, so it need not swap the
discover or loader modules. Discovery reruns on `/reload`; the discover module,
selector, and default backend are all core-reloadable, so a swapped backend
table stays in effect the same way the other seams do.

Config storage follows the same seam for persisting user preferences and
reading provider config.
`fen.core.storage` owns the single storage surface — reading a config document
and atomically writing one, keyed by a resolved path — and dispatches it
through an injectable backend (`fen.core.storage.backend`).
`fen.core.settings` (settings.json) and `fen.core.llm.models` (models.json)
resolve the XDG document location through `fen.util.path` and then read and
write bytes only through this seam, so JSON parsing, normalization, and
unknown-key preservation stay in the callers.
The default backend (`fen.core.storage.backends.default`) keeps the exact
prior XDG-file behavior: `io.open` reads that return nil for a missing file,
and a `mkdir -p` + temp-file + `os.rename` atomic write with `os.remove`
cleanup on failure.
Its surface is `read`/`write!`.
An embedded host that backs config with its own persistence injects its own
backend before first require, so it need not swap the settings or models
modules.
API-key credentials keep the existing precedence — the `auth-backend` registry
first, then the models.json `api-key-var` environment variable read through the
`fen.util.path` VFS `getenv` rather than `os.getenv` — reusing the env seam
rather than adding a second one.
The storage module, selector, and default backend are all core-reloadable, so a
swapped backend table stays in effect the same way the other seams do (note
`fen.core.settings` may be required early in bootstrap, so hosts inject the
backend before that first require).

The embedding seam contracts live in `packages/core/tests/contract/`.
They are intentionally host-facing rather than implementation-facing: each test
preloads backend tables through `package.loaded`, and the headless boot case
poisons direct environment and `io.popen` access while it registers a provider,
a tool, and a session backend and runs one `agent.step` turn.
A second boot case injects no HTTP backend and makes `fen_http` unloadable, pinning that boot never touches the native transport.
A reload case force-reloads the seam frontends through `reload-core!` and checks they still dispatch to the injected backends.
Run them with `make test TESTS=packages/core/tests/contract` when changing a
seam or embedding bootstrap path.

The minimal embedded-host contract, the Lua surface fen may use on a host such as Picotron, is defined by `fen.testing.minimal_host`, which runs fen's modules from a fresh cache under that restricted environment.
The minimal-host cases in `packages/core/tests/contract/headless_boot_test.fnl` drive boot, tool-using turns, and the Anthropic adapter's streaming and retry path through it, so a change that quietly needs more from the host fails there rather than in an embedding.

The repo tree is authoritative if it ever disagrees with this summary.
Dependency graphs (per-module, per-extension, subsystem) are generated under
`docs/generated/graphs/`; the [graph summary](generated/graphs/summary.md) lists
cycles and fan-in/fan-out hot spots (regenerate with `make graphs`).
Compiled `.lua` for Nix builds lands in gitignored package `dist/` trees — don't
check those in or hand-edit them.

## Reloadable microkernel

fen is a tiny core (agent loop, canonical types, provider dispatch, extension
registry) with providers, the TUI, session storage, and the built-in tools all
shipped as first-party extensions. `/reload` re-runs module bodies in place, so
most code lives in reloadable modules.

The contract that keeps reload safe: persistent identity lives in a few
non-reloadable state modules — `fen.extensions.tui.state` (termbox lifecycle,
transcript, scroll), `fen.core.extensions.state` (event bus, registries, prompt
fragments), and `fen.main` — and their reloadable siblings read and write through
them. The full rules (what reloads, cooperative yielding, idempotent
registration) live in
[`development.md`](development.md#hot-reload-is-the-development-loop).

## Canonical types and pi-mono divergence

All agent-side code operates on canonical message/tool shapes defined in
`packages/core/src/fen/core/types.fnl`; the field-level reference is generated
from source rather than restated here. Providers convert to and from wire shape
at the boundary, so the agent loop never sees provider-specific JSON — the
wire-shape differences are documented in [`providers.md`](providers.md).

Field naming is kebab-case in Fennel (`:tool-call-id`, `:stop-reason`,
`:is-error?`), semantically identical to pi-mono's camelCase; wire shapes stay
snake_case for JSON over HTTP.

ImageContent (`types.image-block`) is kept for user prompts (`@path` references) and tool results (`read` on an image file); it carries base64 inline, and display, compaction, and wire events show a `[image: <mime> <size>]` label instead.

Deliberately skipped vs pi-mono (added back only when a feature needs them):
`response-id` / `textSignature` / `thoughtSignature`, `usage.cost`,
`executionMode` / `signal` / `onUpdate` on tools, and `prepareArguments` / TypeBox
schema validation. ThinkingContent is kept — both Anthropic extended thinking and
OpenAI reasoning models surface it.

### One step, one close

`agent.step` ends through one close-turn boundary, whatever the exit: a natural stop, an error reply, a second `:tool-choice :none` refusal, the safety cap, a cancel, or a crash.
The boundary answers every tool call the newest assistant left open (matched by call id) with a synthetic error result, so history stays provider-valid; on cancel it also appends one empty `:aborted` assistant and emits `:cancelled`.
The loop dispatches on content, as pi-mono does: a reply that is not an error and carries tool calls runs them, whatever its stop label (`:length` included).
Every error exit emits `:error`, and the step returns its text plus one `Outcome` (`types.outcome`: `{:status :ok|:error|:cancelled :text :error}`), also kept in `agent.outcome` until `turn_lifecycle` reports it.
The tool paths do not pair calls themselves; they stop and unwind.
After a natural stop the loop continues only when a queued steering or follow-up line was actually appended.
Queued input and the session holder live in core `fen.core.tasks` (see [extensions.md](extensions.md#steering-queue-service)): a turn or an exclusive job (`/reload`, `/handoff`, compaction) holds the session only when the one scheduler (`next-job!`, turns first) starts it, with its coroutine registered in the job table and a body that releases on every exit; cancel is fenced on the holder id; steer lines exist only while their turn holds and are handed back as `:steering-returned` when it releases; the agent itself only drains the `get-steering`/`get-follow-up` callbacks.

## Executable dependency contract

Run `make check-architecture` to check the current sources against
[`scripts/architecture/rules.fnl`](../scripts/architecture/rules.fnl).
The check also runs under `make check`.
Every core module belongs to exactly one group.
When adding a module, choose the narrowest group that provides the dependencies it needs.
A new dependency changes what every caller can reach, so review changes to the allowed groups separately from changes to membership.

| Group | Responsibility |
| --- | --- |
| util | Shared libraries that cannot import core or the application |
| foundation | Core records, accounting rules and small independent helpers |
| decisions | Turn, provider context, tool batch and scheduler decisions checked for effect containment |
| state | Persistent task and extension identities |
| services | Storage, settings, diagnostics, contribution storage and events |
| mailbox | Session transitions and ordered outputs, with imports restricted to decisions |
| interpreter | Mailbox state commits, coroutine execution and event publication |
| scheduler | Session API and access to the mailbox interpreter |
| registry | Registration, validation and lookup |
| runtime | Agent, model, tool and turn orchestration |
| loader | Discovery, bootstrap and reload |

The rules list allowed **direct** dependencies, including dependencies within a group.
Permissions between distinct groups must themselves form an acyclic graph, even before the code uses those permissions.
The existing `layer/deps` lint rule separately checks dependencies between rocks.
For example, the scheduler delegates event publication to the mailbox interpreter.
Only the scheduler and the interpreter itself can import that interpreter from core.
The session API and interpreter consume mailbox transitions and cannot import scheduling policy directly.
The mailbox machine passes [finite facts](../spec/core/README.md#session-scheduling) to the planner and retains the queues, IDs and callbacks.
A core import of an application or extension implementation also fails.
The checker reads the same literal imports as the [module diagrams](graphs/modules.dot).
It checks boundaries for late and optional imports too, but only ordinary load-time imports and macro imports participate in cycle detection.
A late lookup of the scheduler from a long-lived callback can therefore pick up reloaded behavior.

### Effect containment

A machine decides what should happen and returns that decision as data.
The runtime performs the effect and supplies the next input.
For example, `turn.machine` returns `:execute` and the agent calls the tools.
Only the runtime can suspend, observe cancellation or append a result.

`make check-architecture` runs the [effect checker](../scripts/architecture/effects.fnl) on every module assigned to `decisions`.
It parses the Fennel source without evaluating the module.
It checks module initialization and every named function, including unused helpers and branches the tests never reach.

- Arguments and immutable `let` bindings supply data.
  Functions may read fields, construct tables, use literal `case` patterns, branch, compare, concatenate and do arithmetic.
  They may also call `tonumber` and `math.floor` on that data.
  Field lookup, length and string conversion assume plain data.
  The standard `assert` and `error` functions may signal invalid inputs.
- A direct call to a previously checked local function is allowed.
  Checking helpers in definition order makes the call graph acyclic and prevents hiding effects in a helper.
  Bindings cannot shadow approved call targets.
- Other calls and forms fail the check, including imports, global reads, callbacks, computed calls, mutation, coroutine operations and inline Lua.
  Some harmless programs also fall outside this small subset.
  To support another form, review its binding and evaluation rules and add acceptance and rejection cases to the checker.

For example, passing a timestamp as `input.now` keeps clock access in the runtime.
Calling `(os.time)` or `(input.now)` from the machine fails the check.
The guarantee assumes plain data without effectful metatables, standard builtins and trusted Fennel compilation.
This source check provides no sandbox for hostile Lua values and makes no claim about termination or the correctness of the returned command.

### What can we verify?

Dependency checks establish properties of the scanned graph.
Computed imports, globals, callbacks and table mutation can bypass that graph.
Even a foundation module can read a clock.
Group membership alone establishes neither purity nor correct behavior.

For behavior, start with a small transition system and state its safety properties in [Quint](../spec/core/README.md).
For example, [close-turn](../spec/core/turn/abstract.qnt) tracks open call IDs and the outcome.
Project real history into that state at observable boundaries, without first repairing the history.
A parallel batch may answer a prefix of the open calls, and closing must leave none unanswered.
A useful negative test drops one result on cancellation and checks that the monitor rejects the trace.
An internal step may leave the projection unchanged, so this safety check alone cannot establish eventual completion.

Keep three claims separate in reviews.

- The architecture check constrains literal dependencies in this checkout.
- Model checking or induction establishes the stated property for the model within the [reported bounds](../spec/README.md).
- Replaying traces against Fennel checks those executions.
  Proving the implementation for all inputs would additionally require a semantics for the code under review and a refinement proof covering every step, including errors and yields.

Keep the trusted boundary explicit for each proof.
For example, the scheduler can decide which holder may release a job while relying on the runtime to report spawn failures and resume suspended work.
Extract a decision into a standalone machine when doing so makes that boundary smaller or a property easier to check.

### Provider context and token estimates

[Context rules](../packages/core/src/fen/core/context.fnl) define what enters a canonical provider request before any host message conversion.
Errored assistant messages and empty abort markers remain in history but contribute zero tokens and cannot establish a provider usage baseline.
An aborted reply with content remains visible.
The ledger keeps one entry per history message, including zeroes, so incremental append indices still match.

The agent preserves registry order for always-visible tools and appends activated search tools in stable name order.
It sorts a fresh list, leaving the registry intact.
Token estimation uses the same visibility predicate and descriptor projection without sorting the tools for each estimate.
Only the name, description and parameter schema enter a descriptor.
The schema is shared as JSON data, and a missing schema stays absent.
Execution functions and scheduling metadata remain on the registry records.

### Checking agent turns

[The turn machine](../packages/core/src/fen/core/turn/machine.fnl) owns the remaining request budget and the retry allowance under `:tool-choice :none`.
Its phase tells [the agent](../packages/core/src/fen/core/agent.fnl) which effect to perform next.

| Phase | What the runtime reports | Next phase |
| --- | --- | --- |
| `:request` | `:reply` with stop reason, presence of tool calls and whether steering was injected | `:execute`, `:refuse`, `:poll` or `:failed` |
| `:execute` or `:refuse` | `:settled` after every result is in the transcript | `:request` or `:failed` |
| `:poll` | `:polled` with whether a user line was actually appended | `:request`, `:done` or `:failed` |

The last permitted response can finish normally.
Only a request for another iteration exhausts the budget.
An injected user line resets the refusal allowance.
The runtime owns the transcript, so cancellation or a thrown error can bypass the next machine input.
The protected loop then exits through `close-turn!`, which pairs outstanding calls from actual history.

Run `make test TESTS=spec/core/turn/conform_test.fnl` inside `nix develop`.
The [monitor](../spec/core/turn/conform_test.fnl) observes the real agent with scripted providers and tools.
It checks each result ID against the next outstanding call, toggles reply parity for context-visible model replies, and ignores provider errors and empty abort markers when determining the last context role.
Ordinary errors require an error event.
For crashes the test acts as the caller and treats the rethrown exception as its error signal.
This checks the agent and caller boundary together and assumes the caller reports the exception.
The monitor sends distinct pairs of successive observations to Quint for `absNext` and `absInv` checks.
It replays each scenario with cancellation at each observed yield.
Run `make check-spec SPECS=spec/core/turn` to also check that hiding a cancelled tool result breaks conformance.

### Exhaustive turn policy check

The same conformance test compares the [Fennel machine](../packages/core/src/fen/core/turn/machine.fnl) with an independent [Quint decision function](../spec/core/turn/policy.qnt).
The [explorer](../spec/core/turn/policy.fnl) starts at the production cap under both tool policies and follows every reachable nonterminal state.
It checks that omitting the tool choice gives the same initial state as `:auto`.
A request has 20 inputs from five stop reasons (`:stop`, `:length`, `:tool-use`, `:aborted`, `:error`), presence or absence of tool calls, and whether steering was injected.
A poll has two possible answers and each batch has one settlement input.
The explorer uses a fixed provider error message.
The [short exchange tests](../packages/core/tests/turn/machine_test.fnl) also cover missing error text and invalid phase transitions.

At a cap of 1,000 requests this covers **8,997 nonterminal states and 68,977 transitions**.
The worklist keeps the exact remaining budget, phase, tool policy and refusal count.
For each transition Quint checks the next command, tool policy, refusal count and exact budget change, or the terminal reason.
Quint needs only the zero-budget guard to decide whether another request is legal.
The harness deduplicates identical assertions including the observed output, yielding 78 checks.
A wrong decrement at a single budget creates a distinct failing assertion.
Each assertion records a concrete source state as `phase/remaining/disabled/refusals` for reproduction.

Exhaustiveness here applies to this finite input set and deterministic machine.
It assumes that decisions depend only on the projected state and input.
The separate transcript checks sample runtime interleavings and assume callbacks return normally during cleanup.
The induction proof for the abstract model does not prove all Fennel executions.

## Design principles

These shape the core API and what the generated docs cover. They are values, not
signatures, so they don't drift with the code the way restated facts do.

- **Strong, concise contracts.** While the design is small and local, prefer one
  clear public entry point over aliases, shims, legacy slots, or "just in case"
  wrappers; delete compatibility shims when call sites move.
- **Prune dead and legacy code.** Code with no remaining callers, branches for
  retired behavior, and mechanisms superseded by a better one are deleted, not
  kept "in case".
  A change that obsoletes code removes it in the same PR unless the removal
  exceeds that PR's scope; deferred pruning is filed as an issue and linked
  from the PR body as `Refs #<n>`, so the debt is named and checkable, never
  silently carried.
  This extends "Strong, concise contracts" (which covers deleting shims when
  call sites move) from contract surface to all code.
- **One mechanism per job.** Reuse the events bus and existing register kinds
  before adding a new hook point, kind, queue, or reload path.
  Two overlapping mechanisms for one job is the failure mode this guards
  against (duplicated reload, hook-vs-events).
- **The core is the kernel only.** Agent loop, canonical types, provider
  dispatch, prompt assembly, tool execution, and the extension
  loader/registry/events belong in `packages/core`.
  Doc data, provider transport policy, and presenter logic live with their
  consumers.
- **Promote on second use.** A helper needed by two extensions is shared
  rather than copied; copy-paste is how the extension tree sprawls.
  Canonical shapes and contracts (usage, turn results, task fencing) go to
  `fen.core.*` as part of the kernel's canonical types; other helpers go to
  `fen.util.*`, with fen-specific ones under a sub-namespace.
- **One spelling per command/API.** If `/prompt rendered` is the contract, don't
  also carry `/prompt full`, `--full`, or a `/prompt-fragments` alias.
- **Structured introspection.** Public metadata is named fields on records (a
  prompt fragment's `:id` / `:title` / `:description`), not text parsed back out
  of rendered output.
- **Narrow extension-facing surface.** Expose the smallest useful shape, and drop
  legacy concepts (prompt slots, per-slot render helpers) once a better
  abstraction lands.
- **Generated docs describe the supported surface, not every boundary-crossing
  helper.** Add `;; @doc` blocks for stable public contracts — canonical types,
  event shapes, register kinds, extension API helpers, provider/session/auth
  interfaces. Keep one-file helpers local; treat undocumented data/state exports
  as internal. Coverage is a signal, not the goal.

# Kernel baseline and headless turn

Use `f6ff56f0` for the [kernel review](kernel-simplification.md) (#503, #749, #759).
The kernel here means `packages/core/src`.
Keep the whole production tree visible so moving an implementation into an adapter cannot look like deleting it.

## Repeat the measurement

Run from the project root with the reporting scripts from the candidate.
The scripts are host-side Lua and work with Lua 5.4.7 and Fennel 1.6.0 in `nix develop`.
The initial comparison used Lua 5.5.1 and Fennel 1.6.1.
Use an archive for each revision to exclude untracked sources and local edits.

```sh
nix develop
set -eu
root=$PWD
out=$(mktemp -d)
for rev in f6ff56f0 34d64b2b; do
  mkdir "$out/$rev"
  git archive "$rev" > "$out/$rev.tar"
  tar -xf "$out/$rev.tar" -C "$out/$rev"
  (
    cd "$out/$rev"
    lua "$root/scripts/architecture/inventory.lua" > ../"$rev.tsv"
    lua "$root/scripts/architecture/headless.lua" > ../"$rev.loads"
    if lua "$root/scripts/architecture/headless.lua" --negative > ../"$rev.control" 2>&1; then exit 1; fi
    grep -F 'filesystem dependency fen.core.storage.backends.default' ../"$rev.control"
    find extensions -name manifest.fnl -exec wc -l {} + | tail -1
  )
done
diff -u "$out/f6ff56f0.loads" "$out/34d64b2b.loads"
diff -u "$out/f6ff56f0.tsv" "$out/34d64b2b.tsv" || test $? = 1
make check-architecture
```

The [inventory](../scripts/architecture/inventory.lua) reuses the [architecture scanner](../scripts/docs/scanner.fnl).
It counts physical lines including comments and blanks, with a final unterminated line counted once.
It covers production package and extension sources, excluding testing helpers, tests, vendor, dist and build trees.
Count the 38 extension manifests separately as 267 additional production lines of configuration.
Exclude scripts, native code and specs from the Fennel totals.

| Computed metric | Core baseline | All baseline | Core at 34d64b2b | All at 34d64b2b |
| --- | ---: | ---: | ---: | ---: |
| Module lines | 8872 | 51601 | 8839 | 51568 |
| Lines including manifests | 8872 | 51868 | 8839 | 51835 |
| Files with module IDs | 66 | 273 | 66 | 273 |
| Distinct modules | 66 | 273 | 66 | 273 |
| Outgoing edges | 224 | 828 | 224 | 828 |
| Function exports detected | 311 | 1095 | 312 | 1096 |

Each `edge` is a unique directed pair of production module IDs, including late, optional and macro imports recognized by the scanner.
Use `import` for the individual classifications and `grep '^boundary' "$out/f6ff56f0.tsv"` for all 69 outbound and 129 inbound pairs.
External libraries and computed module names are outside this graph.
Each `function` row represents one recognized export, including private module interfaces and separately named aliases.
Dynamic assignments and re-exports may escape detection.
The extra export is the internal tool lookup projection `plan-call`.

## Manual contract review

- Count each documented extension API path once, grouping aliases for the same supported operation and listing additional spellings separately.
  Audit the [factory](../packages/core/src/fen/core/extensions/loader/api.fnl) against the [extension contract](extensions.md).
  The 16 ordinary top-level fields are register, on, emit, log, prompt, list, introspect, commands, turn, enqueue, auth, session, diagnostics, settings, models and ui.
  Count privileged actions separately and review nested methods on changes.
- Count one kind per [registry dispatch entry](../packages/core/src/fen/core/extensions/register/init.fnl), regardless of dynamic contributions or list names.
  There are nine public kinds and four restricted kinds (provider, presenter, auth-backend and session-backend).
  The 13 observed literal registration kinds are corroboration only.
  The [hook registry](../packages/core/src/fen/core/extensions/register/hook.fnl) accepts one hook, before-tool.
- Count event types by distinct wire name, including computed names verified at the producer.
  Both revisions have 40 literal emit names, including the two streaming delta events in [agent](../packages/core/src/fen/core/agent.fnl).
  Provider passthrough and dynamically registered extension events keep this inventory open-ended.
- The [reload exclusions](../packages/core/src/fen/core/extensions/loader/reloadable.fnl) preserve seven identities across the app, core and utilities.
  The two core owners are extension registries and task state.
  The others are main, log sink, file mutex, protection and JSON state.
  Backend selectors retain injected identities separately.
  Manifest-managed state such as the TUI is outside this list.
  Count a mutable owner once per independent lifetime, including each agent's transcript and usage ledger as runtime state, without counting every writer as an owner.
- Count independent policy implementations by who can change the answer.
  At baseline [agent planning](../packages/core/src/fen/core/agent.fnl) and [tool dispatch](../packages/core/src/fen/core/tools.fnl) each selected the first named tool.
  They now consult one implementation twice.
  A shared helper counts as one implementation however many callers it has, and each caller that can override its answer counts as another.
  A safety check counts separately only when it rejects a condition no other check rejects.
  The [batch planner](../packages/core/src/fen/core/batch/plan.fnl) still owns grouping.
  Whole-reply edit conflict detection and per-tool validation protect different conditions and remain separate.
  These are manually reviewed decisions for this change, not a complete census of runtime branches.

## Headless closure

The [fixture](../scripts/architecture/headless.lua) uses the existing [minimal host](../packages/testing/src/fen/testing/minimal_host.fnl) with an isolated module cache.
It registers one deterministic provider through the internal provider registry and injects one echo tool directly into the agent.
The provider checks the initial user message, then verifies the paired tool result and its content before returning the final reply.
This exercises an internal path without creating a new embedding API.

| Measurement | Both revisions |
| --- | ---: |
| Static closure from agent, types and provider registry | 40 |
| Loaded by agent construction | 34 |
| Additional modules during the complete turn | 0 |
| Static closure from fen.main | 126 |

The 34 loads include 18 core and 16 utility modules.
The six static-only modules are the clock, path and protection backend selectors and their respective native, POSIX and native implementations.
The fixture preloads three replacements, using fixed clocks, a virtual working directory and host xpcall.
Lua libraries come from the minimal host allowlist.
The Fennel compiler and source reader run outside the restricted environment.
The optional cjson probe misses and pure JSON loads.
No application native library loads inside the fixture.
The turn observes one serial tool call on the success path.
Provider errors, cancellation, parallel batches, streaming deltas and hooks are not exercised, so a late import reached only on those paths would appear in the static closure alone.

The [agent](../packages/core/src/fen/core/agent.fnl) needs session registry metadata for prompt caching even without a session backend.
[Tool execution](../packages/core/src/fen/core/tools.fnl) requests a working directory for context.
Retain both while these contracts hold.
The general extension API pulls in the presenter registry and model catalog, which brings storage through [models](../packages/core/src/fen/core/llm/models.fnl).
Those edges are optional for this turn.
Avoiding the general factory demonstrates that separation, without proving it safe to remove either dependency from the public factory.
The control explicitly requires storage and must reject the default filesystem backend even if no file is opened.

[Main](../packages/fen/src/fen/main.fnl) also reaches interactive startup, session CLI, settings, extension discovery and unrelated subcommands through late imports.
Its static total includes unexecuted branches and omits dynamically discovered bundles.
It is not an observed interactive startup count.
The 86 modules reachable only from main are mostly extension loading and reload (26), task fencing (6), CLI and session modules, network and process utilities, and seven bundled extension modules.
List them with `comm -13` over the sorted `headless` and `interactive` inventory rows.
These are manual classifications of the edges that cross a layer or reach outside the headless turn, with the importing module as the caller.

| Edge | Caller | Class | Reason |
| --- | --- | --- | --- |
| Session registry metadata | `fen.core.agent` | Required | Prompt caching reads backend metadata without a backend. |
| Working directory | `fen.core.tools` | Required | Tool context carries `cwd`. |
| Clock, path and protection backends | Their selectors | Required | Replaced by fixture backends, so static only. |
| `fen.core.storage` | `fen.core.llm.models`, `fen.core.settings` | Optional | The model catalog and settings are not needed for one turn. |
| `fen.core.tasks` | Loader API, command registry, reload request, `fen.core.turn.submit` | Optional | Task fencing serves queued and command turns. |
| `fen.extensions.tui.state` | `fen.interactive` | Optional | A guarded terminal teardown fallback after presenter loss. |
| `fen.extensions.skills`, `fen.extensions.subagent.discover` | `fen.script.discovery` | Accidental | Application code names bundled extension modules instead of a registry, so removing a bundle breaks discovery. |
| `fen.interactive` | `fen.session.control` | Accidental | The session CLI needs agent construction but imports the whole interactive host. |

The accidental edges are deletion candidates for #503.
The required and optional edges are retained, and #503 records that decision.
Changing them belongs to the owners of embedding and host capabilities (#175, #703).
Compare the sorted inventories and observed loads again for any proposed deletion, especially after changing the provider registry or tool context.

## PR evidence and deletion claims

Run `lua scripts/architecture/kernel-diff.lua origin/main` on the committed candidate.
The [report](../scripts/architecture/kernel-diff.lua) uses the merge base and disables rename detection so the old and new paths are classified independently.
Core is a subset of production.
Specs include their fixtures and notes, tests include testing helpers, generated covers dist and documentation graphs, and other includes reporting tools.
Review binary and other files manually for shifts into native or generated code.

Against `f6ff56f0`, commit `34d64b2b` adds 61 and deletes 94 lines in both core and production, net −33.
Tests add 153 and delete 14, specs add 11 and delete 12.
That is a real deletion because production outside core does not grow.

A pure move looks different.
In a disposable clone of `a536f742`, `git mv packages/core/src/fen/core/tokens.fnl extensions/demo/tokens.fnl` reports core 0/286, net −286, and production 286/286, net zero.
Appending a two-line adapter to the moved file leaves core at −286 and makes production 288/286, net +2.
Git's default rename detection would show only the two added lines, which is why the report disables it.
A smaller core can thus add a layer, an owner or a boundary edge elsewhere.

```sh
git clone -q --shared . "$out/move" && cd "$out/move"
git switch -q -c demo a536f742
mkdir -p extensions/demo
git mv packages/core/src/fen/core/tokens.fnl extensions/demo/tokens.fnl
git commit -qm move && lua "$root/scripts/architecture/kernel-diff.lua" a536f742
```

A future lint check should run only on PRs explicitly claiming net production deletion.
Require negative production net for that claim.
Fail closed on missing history, fetch the base and rerun before making a claim.
Flag new edges independently by comparing the sorted edge rows at both revisions.
Exercise the check with an unchanged rename, a cross-boundary move, growth outside core, an absent base and a true deletion.
No general line quota follows from this report.

Open simplification PRs with the [kernel simplification template](../.github/PULL_REQUEST_TEMPLATE/kernel-simplification.md) by adding `?template=kernel-simplification.md` to the compare URL.
It asks for the removed behavior, owner or dependency, the report groups, added and removed interfaces, owners and boundary edges, closure changes and the checks that preserve the contract.
It requires an explanation for any growth even where lines fell.

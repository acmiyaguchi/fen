# AGENTS.md

Project instructions for coding agents in this repo.
See `README.md` for user docs and `docs/` for maintainer/reference material.

## Project

`fen` is a small Fennel→Lua coding-agent CLI for Lua 5.4 on ARMv7/Raspberry-Pi-class hardware.
This checkout is the active project; sibling checkouts such as `pi-mono/` and `dirac/` are reference-only unless the user asks to edit them.

## Workflow

Develop against a Nix-built single-file `fen` binary plus source overlays.
Do not regenerate or edit package `dist/` trees for normal `.fnl` source work.

```sh
make dev-nix                        # nix build .#fen, then scripts/dev/fen-dev
make dev                            # if FEN_BIN is set or fen is on PATH
# edit .fnl, then /reload in the running TUI
```

Fast checks (run `make install-hooks` once so pre-commit checks formatting):

```sh
fennel scripts/test/fennel-check.fnl
make test                           # fast suite (excludes Busted #slow tests)
make test-all                       # full suite, including #slow tests
make test TESTS=path/to/test.fnl
make fmt                            # format .fnl files changed since origin/main
make check-architecture             # dependency groups and effect containment
make graphs                         # regenerate docs/graphs/*.dot when module imports change
make check                          # static checks plus the full suite
```

A validation command killed by a timeout does not count as passing.

Reproducible/binary checks:

```sh
nix build .#fen --no-link
nix flake check
```

`nix build` without `--no-link` may leave disposable `result*` symlinks; remove them with `rm -f result result-*`.
## Change integration

- Default to a branch and PR for behavioral, architectural, or higher-risk changes.
- Small docs, test-only, or mechanical changes may go directly to `main` with explicit user approval.
- Never infer permission to push to `main` from permission to edit or commit.
- Run checks appropriate to the change: `make check` for source/build changes; docs/prompt-only changes need diff review and relevant doc checks.
- Independent review is encouraged for higher-risk changes; optional bot/AI review is not a universal gate.
- Keep commits focused and easy to revert; see `docs/development.md#contributing-changes` for integration details.

## Hot reload invariants

`/reload` is the main iteration loop.
`scripts/dev/fen-dev` sets `FEN_DEV_PATH` and `FEN_EXTENSION_ROOT`, so changed `.fnl` source loads from the checkout.

- Default to reloadable modules.
  Core/util `fen.*` modules reload automatically; extension modules list themselves in `reload-modules`.
- Keep persistent state in small non-reloadable state modules; keep behavior/rendering reloadable.
- Resolve cross-module behavior at call time (`module.fn`) instead of capturing function locals in long-lived state.
- Pass yield callbacks through network, subprocess/file drains, reload/discovery, and large scans.
- Make registration side effects idempotent or rely on loader owner cleanup.

Persistent identity modules include `fen.extensions.tui.state`, `fen.core.extensions.state`, and `fen.main`.
Do not add stateful modules outside reload without a clear reason.

## Core parsimony

Keep the architectural core small; `docs/architecture.md#design-principles` is the full list.

- Prefer the events bus and existing register kinds over new hooks, kinds, or queues.
- Keep `main.fnl` to CLI entry code: args, provider resolution, registration bootstrap, subcommands.
- Put canonical shapes and contracts in `fen.core.*` (types, usage, turn results, task fencing), even when only extensions use them.
- Put other helpers used by two or more extensions in `fen.util.*`: generic libraries at the top level, fen-specific helpers under a sub-namespace (`fen.util.wire.*`, `fen.util.panel.*`).
- Build new streaming providers on the shared provider skeleton.
- Keep doc data and provider transport policy out of `packages/core`.

## Formal core

For core behavior changes, read `docs/formal-core.md` and the relevant contract in `spec/core/README.md`.
Identify the decision (transition), derived view (projection) or runtime effect and the law the change must preserve.
Keep I/O, callbacks and mutable ownership in the runtime.
Classify new core modules in `scripts/architecture/rules.fnl` and run `make check-architecture`.
For modeled changes, follow `spec/README.md` for focused conformance, mutant and proof checks beyond `make check`.
Report the scope of each result, distinguishing model proofs from Fennel observations.

## Gotchas

- Markdown docs prefer one sentence per line.
- Do not check in generated `.lua`, package `dist/`, or `result*` symlinks.
- Tests run under Busted with Fennel loading; extend `fennel.path`, not `package.path`.
- Mock modules in tests via `package.loaded` before requiring the module under test.
- All HTTP goes through `fen.util.http.request` and `fen_http.so`; do not reintroduce `lua-curl`.
- The TUI uses termbox2; do not reintroduce `lcurses`.
- Prefer Lua or Fennel for all checked-in scripts, including development, build, test, and documentation tooling.
- Keep launcher scripts in POSIX `sh` and avoid bashisms.
- Built-in tools stay POSIX-oriented; `edit` is exact-byte match, and `grep`/`find` shell out.
- Extension state/registries live in `fen.core.extensions.state`; behavior lives in reloadable `fen.core.extensions.*` modules.

## Docs map

- `docs/development.md` — workflow, reload, checks, contribution flow.
- `docs/tui.md` — TUI design guide: spatial model, affordances, recovery, testing direction.
- `docs/architecture.md` — module map, canonical types, design principles.
- `docs/formal-core.md` — transition and projection laws, verification evidence, adding a primitive.
- `docs/extensions.md` — extension discovery, API, reload, packaging, and skills.
- `docs/providers.md` — provider interface and model config.
- `docs/tools.md` — built-in tool contracts.
- `docs/sessions.md` — JSONL session format.
- `docs/scripts.md` — portable Lua/Fennel script runner.
- `docs/distribution.md` — Nix artifacts and releases.

Prefer updating the relevant `docs/` page for stable reference material; keep this file short.

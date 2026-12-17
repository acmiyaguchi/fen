---
name: fen-maintainer
description: Route general fen repo maintenance to the right docs and checks. Use when editing fen's Fennel source, extensions, docs, build/Nix plumbing, or tests and no narrower skill fits; for a numbered GitHub issue use issue-implementation, for architectural/model-driven refactoring use refactoring, for user-visible TUI/CLI tests use ux-testing, for releases use release.
user-invocable: true
---

# Fen Maintainer

`AGENTS.md` is already in context and holds the workflow, hot-reload invariants, and gotchas.
This skill adds where to look next and the checks people forget.

## Read before changing

| Change | Read |
|---|---|
| Structure, new modules, cross-extension helpers | `docs/architecture.md#design-principles`, then the `refactoring` skill for seam cleanup |
| Core decisions, projections, effects | `docs/formal-core.md` and `docs/architecture.md#effect-containment` |
| Quint models, conformance harnesses, `spec/` | `spec/README.md` and the primitive in `spec/core/README.md`. Use `refactoring` for structural changes. |
| Test runner flags, smoke, graphs, profiling, reload rules | `docs/development.md` |
| Extensions, manifests, register kinds, reload lists | `docs/extensions.md` |
| Built-in tools | `docs/tools.md` |
| Providers and model config | `docs/providers.md` |
| TUI behavior or layout | `docs/tui.md`, then the `ux-testing` skill for tests |
| Nix artifacts and releases | `docs/distribution.md` |

## Validation ladder

Follow `docs/development.md#contributing-changes` for integration and validation policy.
Do not require a PR or full source suite for every edit.
For source/build changes, run the smallest useful check while iterating and `make check` before integration:

```sh
fennel scripts/test/fennel-check.fnl
make test TESTS=path/to/focused_test.fnl
make fmt
make check
```

For docs/prompt-only changes, review the diff and run `git diff --check` plus relevant doc checks.
For test-only changes, run affected tests; broaden checks for shared harness changes.
A command killed by a timeout has not passed; rerun it or say so.

For a core module change, check membership in `scripts/architecture/rules.fnl` and installation in `packages/core/fen-core-1-1.rockspec`.
Run `make check-architecture` early.
The `decisions` group checks every function, including local helpers.
If a rule needs the current time, have the runtime supply the reading as input.

For changes to a modeled contract, find its `checks.tsv`, `verify.tsv` and conformance tests.
`make check` runs implementation tests but leaves Quint simulation and Apalache proof jobs separate.
Use the commands in `docs/formal-core.md#reproduce-the-checks` with the affected directories.
A change to `spec/core/observations.fnl` affects both context and turn conformance.

Checks people forget:

- Added, moved, or removed a module: run `make graphs` and commit the regenerated `docs/graphs/` output, or `make check` fails.
- Added a first-party extension or module: update its manifest and `reload-modules` list.
- Changed a Make target: keep it usable without Nix unless its name says `nix`.
- Touched packaging or the binary path: `nix build .#fen --no-link`, then `rm -f result result-*` if you built with a link.

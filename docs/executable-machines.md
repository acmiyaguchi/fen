# Executable machines (archived)

fen experimented with `defmachine`, a Fennel DSL that compiles one transition-system source to Lua and to a generated Quint model.
The [v2 review](https://github.com/acmiyaguchi/fen/blob/f178cbff62e47bb05a7081be3b78a2abf03700eb/docs/machine-roadmap.md#v2-results-and-decision) deferred adoption and stopped language work ([#732](https://github.com/acmiyaguchi/fen/issues/732)).
No production module used the DSL, so it was removed from `main` ([#747](https://github.com/acmiyaguchi/fen/issues/747)).
Production uses the handwritten [turn machine](../packages/core/src/fen/core/turn/machine.fnl), checked against the independent contract in [`spec/core/turn/`](../spec/core/turn/policy.qnt).

## Where it lives

The experiment is preserved on the branch [`research/executable-machines-v2`](https://github.com/acmiyaguchi/fen/tree/research/executable-machines-v2), at commit [`f178cbff`](https://github.com/acmiyaguchi/fen/tree/f178cbff62e47bb05a7081be3b78a2abf03700eb).
That revision holds the compiler, the reference interpreter, the fixture corpus, the test-only turn pilot, the tutorial, the theory note, the web-rows scoping study and the adoption review.
Start with its `docs/executable-machines.md` and `docs/machine-language.md`.

## Reproducing the evidence

```sh
git clone --branch research/executable-machines-v2 https://github.com/acmiyaguchi/fen.git fen-machines
cd fen-machines
nix develop -c make check-machines
```

`make check-machine-fixtures` runs the fixtures, interpreter and differential without a solver.

## Extraction boundary

The library, `packages/util/src/fen/util/machine/`, requires only `fennel`, so it could become a standalone Fennel library.
Its tests and tooling depend on fen:

- the library and fixture tests run under fen's Busted harness (`fen.testing`, `scripts/test/run-tests.fnl`);
- the turn pilot compares against `fen.core.turn.machine`, `spec/core/turn/policy.qnt` and `spec.core.observations`;
- the reload test uses `fen.core.extensions.loader.reload` and `fen.core.extensions.state`;
- `scripts/machines/check.fnl` uses fen's `lib.proc` and the `quint` and Apalache tools from fen's Nix shell;
- the packaged build excludes `macros.fnl` from compilation and installs it as Fennel source.

Creating a separate repository, or depending on one from fen, would be a new decision.

## Open research issues

Machine-language follow-ups ([#723](https://github.com/acmiyaguchi/fen/issues/723), [#724](https://github.com/acmiyaguchi/fen/issues/724), [#742](https://github.com/acmiyaguchi/fen/issues/742)–[#744](https://github.com/acmiyaguchi/fen/issues/744)) apply to the archived branch, not to `main`.
The general macro reload and packaging fixes from [#737](https://github.com/acmiyaguchi/fen/pull/737) remain in fen.

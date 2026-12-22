# Executable machines

The turn and batch policies are declared once, checked exhaustively, and shipped as ordinary Fennel.
fen uses [lemma-machines](https://github.com/acmiyaguchi/lemma-machines) for this, pinned in `flake.nix` as a development tool ([#782](https://github.com/acmiyaguchi/fen/issues/782)).

| File | Role |
| --- | --- |
| [`spec/core/turn/machine.fnl`](../spec/core/turn/machine.fnl) | The declaration. Edit this one. |
| [`spec/core/turn/domain.fnl`](../spec/core/turn/domain.fnl) | The finite ranges to explore |
| [`spec/core/turn/properties.fnl`](../spec/core/turn/properties.fnl) | Rules stated apart from the machine |
| [`packages/core/src/fen/core/turn/machine.fnl`](../packages/core/src/fen/core/turn/machine.fnl) | The shipped module, generated and committed |

[`spec/core/batch/`](../spec/core/batch/machine.fnl) has the same files.
Its laws need to know what happened to each task, and the shipped machine keeps only counters.
A `checking` block in the declaration holds that record, the runtime's promises and the laws, and the generated module leaves it out.
The block needs [lemma-machines#69](https://github.com/acmiyaguchi/lemma-machines/pull/69), so the flake pins a commit after v0.1.0.

```sh
nix develop -c make machines        # after an edit; then /reload as usual
nix develop -c make check-machines  # explores every state, about 35 seconds, no solver
```

The generated module is committed so that the Nix and portable builds, `--dev-path` and `/reload` never need lemma-machines.
`make check-machines` fails if it is stale, and `make check` includes it.

## Limits

A pass covers the ranges in the domain file.
Generated code and the checked model share one source, so they also share its mistakes: a machine that forgets the steering reset satisfies every invariant.
State important rules separately, in the properties file or in a handwritten test.
An `assume` in a checking block is a promise that nothing here tests; `make check-machines` prints how many calls each one excludes.
The machine does not cover the runtime around it, so [`spec/core/turn/abstract.qnt`](../spec/core/turn/abstract.qnt) and its replay of the real agent remain.

## History

fen first built `defmachine` in-tree, [deferred it](https://github.com/acmiyaguchi/fen/blob/f178cbff62e47bb05a7081be3b78a2abf03700eb/docs/machine-roadmap.md#v2-results-and-decision) ([#732](https://github.com/acmiyaguchi/fen/issues/732)) and removed it ([#747](https://github.com/acmiyaguchi/fen/issues/747)).
That work is preserved on [`research/executable-machines-v2`](https://github.com/acmiyaguchi/fen/tree/research/executable-machines-v2) and continues in the lemma-machines repository.

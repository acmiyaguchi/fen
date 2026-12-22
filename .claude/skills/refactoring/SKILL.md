---
name: refactoring
description: Simplify fen core and extension boundaries using transitions, projections, effect containment and Quint refinement. Use for architectural refactors, duplicated decisions, new core primitives, or changes to formal contracts and their Fennel conformance checks.
user-invocable: true
---

# Model-Driven Refactoring

Simplify architecture by collapsing duplicated seams into single boundary mechanisms, keeping the Fennel code and Quint formal models (`spec/`) in lockstep.
Use this when refactoring core/extension seams, applying `spec/*/FINDINGS.md` ("Smaller design" / "Would delete"), or running a core-parsimony pass (`docs/architecture.md#design-principles`); for local post-diff polish on already-written changes, use `/simplify` instead.

## Workflow

1. **Audit seams & formal models** — inspect the code, issues, and `spec/`.
2. **Present Before/After ASCII diagram (gate)** — show the structural collapse and wait for user approval before editing.
3. **Delegate implementation to a fast subagent** — hand the concrete file/line plan to `flash` (Antigravity) or `implementer` (`fen`).
4. **Verify code & formal specs in lockstep** — run Fennel checks, unit/conformance tests, Quint checks/mutants, and graph regeneration.
5. **Commit atomically** — keep refactoring, model updates, and skill/doc changes in clean, focused commits.

## 1. Audit seams & formal models

Read `docs/architecture.md#design-principles` and `spec/README.md`, then check:

- `spec/<domain>/FINDINGS.md` ("Smaller design" and "Would delete" sections) and `spec/core/<primitive>/`.
- `gh issue list --search "milestone:modeling"` or open parsimony issues (e.g. `#503`).
- Duplicated boundary logic across modules:
  - Per-exit cleanup vs. a single `xpcall` / `close-turn!` boundary.
  - Consumers re-deriving state or status by sniffing messages instead of reading one canonical `Outcome` or lifecycle event.
  - Multiple modules carrying private copies of the same helper or state transition.

Identify both what **changes** and what **gets deleted**.

### State the contract before moving code

Use `docs/formal-core.md#adding-a-primitive` for the contract format.
For an existing primitive, reuse its vocabulary and identify the law that permits the change.

| Question | Example to inspect |
| --- | --- |
| Which input selects the next state and command? | `spec/core/turn/machine.fnl`, which generates `packages/core/src/fen/core/turn/machine.fnl` |
| Which state fields determine a view? | `packages/core/src/fen/core/context.fnl` and `spec/core/context/model.qnt` |
| Who interprets commands and reconciles interrupted effects? | `packages/core/src/fen/core/agent.fnl` and `spec/core/turn/abstract.qnt` |

Keep deterministic decisions in the effect-checked `decisions` group when they fit its restricted forms.
Keep yielding, callbacks and I/O in the runtime.
For a behavior-preserving extraction, exercise the existing implementation first and repeat the same observations afterward.
For a correction, capture the failing case and explain the intended change.

Define the mapping from concrete observations to the contract.
Read the actual state before repair, preserve occurrence identity where order matters, and name any assumptions about the runtime.
Use an independent expected result or counterexample to catch a shared mistake.
For example, an always-empty projection passes idempotence and concatenation but fails exact subsequence selection.

## 2. Present Before/After ASCII diagram (Approval Gate)

Before making or delegating code edits, present a concise proposal to the user:

1. **Before vs. After ASCII diagram** showing the data/control-flow collapse and which duplicated paths disappear.
2. **What gets deleted / simplified** — exact functions, branches, and files.
3. **Formal model impact** — the law, observation boundary, counterexample and which `spec/<domain>/model.qnt`, `proofs/`, `witnesses.qnt`, `mutants.tsv`, `conform.sh`, and `FINDINGS.md` files will be updated.

Stop and wait for user confirmation on the diagram before implementing.

## 3. Delegate implementation to a fast subagent

Once the user approves the design, do not burn orchestrator context on mechanical edits.
Prepare a self-contained implementation prompt with:

- Exact file paths, function names, and line ranges for each seam.
- Edge cases discovered during audit (e.g., stubbed tests in `package.loaded`, FIFO ordering invariants in `spec/core/turn/turn.qnt`, mutant survival in `mutants.tsv`, or negative conformance in `conform.sh --negative`).
- The exact Quint model, proof, witness, and `FINDINGS.md` updates required.
- The validation commands to run before reporting back.

### Drivers

- **Antigravity (`invoke_subagent`):** invoke `TypeName: "self"` with `Model: "flash"` and a descriptive `Role`.
- **fen (`subagent` tool):** invoke the `implementer` agent in `.fen/agents/implementer.md` on a fast worker model with an explicit `cwd` and bounded tool/time budgets.

While the subagent works, the parent waits for completion rather than polling.

## 4. Verify code & formal specs in lockstep

Run focused checks inside `nix develop`.
For example, these commands exercise the shared observation harness and both current decision modules.

```sh
make check-architecture
make check-machines
make test TESTS="spec/core/context/conform_test.fnl spec/core/turn/conform_test.fnl"
make check-spec SPECS="spec/core/context spec/core/turn"
make check-spec-full SPECS="spec/core/context spec/core/turn"
make verify-spec SPECS="spec/core/context spec/core/turn spec/agent-loop/proofs/loop"
```

Select directories with the relevant `checks.tsv` and `verify.tsv` for other contracts.
See `spec/README.md` for the full pre-merge checks.
Reuse `spec/core/observations.fnl` when checking concrete observations against a self-contained Quint module.
For new primitives, document the contract and its evidence in `spec/core/README.md`.
Keep `docs/formal-core.md#verification-ledger` accurate when claims change.
Report simulation, bounded verification, induction and concrete Fennel checks separately, with bounds or input domains.
For source and build changes, run `make fmt` and `make check` before integration.

Checklist before committing:

- Did the domain's conformance tests pass, and did `check-spec` report that `conform.sh --negative` detects the wrong model?
- Do all mutants in `mutants.tsv` still get caught (`SPEC_MUTANTS=1`)?
- Were `FINDINGS.md` "Would delete" / status notes updated to match the code?
- Were `docs/graphs/*.dot` regenerated if any `require` edge changed?
- Are hot-reload invariants (`AGENTS.md`) and one-sentence-per-line Markdown preserved?

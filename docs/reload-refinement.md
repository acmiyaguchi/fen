# Hot reload refinement

The goal is to state what `/reload` guarantees and to check each guarantee against the loader, the scheduler and the extension registries.
This page is a research agenda for the [mailbox refinement](core-refinement.md) and follows the [formal core](formal-core.md) vocabulary.
[Development](development.md#hot-reload-is-the-development-loop) describes the mechanism and the rules for new code.

## Starting evidence

- [x] The [phase model](../spec/core/reload/model.qnt) proves inductively that cancel or failure leaves all old code, all new code or a mix recorded as `dirty`, and that the holder is released on every exit.
  Its [mutants](../spec/core/reload/mutants.tsv) cover partial swaps, stale registrations, a wedged holder, lost buckets and false success.
- [x] `/reload` runs as an exclusive job of the one scheduler, as recorded in [task slots and requests](../spec/core/README.md#task-slots-and-requests).
- [x] Per-owner registration rollback is modeled in [contrib](../spec/core/contrib/model.qnt).
- [x] The [reloadable predicate](../packages/core/src/fen/core/extensions/loader/reloadable.fnl) is a pure module, so the loader and static tools can share one definition.

## Properties

Let S be the source tree, P the persistent-identity state and R the derived runtime state, meaning module exports, registries, subscribers and prompt fragments.
Write `reload(S′, (P, R))` for a reload to S′ and `boot(S′, P)` for a fresh start on S′ that adopts P.

| Property | Statement | Violating example |
| --- | --- | --- |
| Identity | Each reloadable module table and each persistent-identity module stays the same Lua object across a reload. | A reload replaces `package.loaded[m]`, so a `(local m (require ...))` capture keeps the old table. |
| Freshness | After a successful reload, every call through a module-table lookup `m.f` runs the definition from S′. | A long-lived table stores `(local f m.f)` and keeps calling the old function. |
| Registration ownership | Every registry entry, subscriber and fragment has exactly one live owner, and a reload replaces an owner's entries as one unit. | A failed re-register keeps the new module with the old owner's entries. |
| Idempotence | Reloading unchanged sources leaves R equivalent to its prior value. | Each reload appends another bus subscriber. |
| Recoverability | Cancel or failure leaves all old code, all new code or a recorded mix that the next reload retries, and releases the holder. | A cancel after `recover!` leaves the buckets cleared. |
| Fresh-start equivalence | `α(reload(S′, (P, R))) = α(boot(S′, P))`, where α keeps exports, registries and subscribers and forgets P and timing. | A removed command survives reload but is absent after restart. |
| Active computations | Reload starts only while no turn holds, and work that survives it either runs on refreshed behavior through persistent state or is explicitly cancelled. | A suspended coroutine resumes a closure from before the reload and emits an event against new registries. |

Identity and freshness together are the module-table contract.
Freshness is a property of call sites, so it needs a static check as well as runtime observation.
Fresh-start equivalence subsumes idempotence when S′ equals S, and it fails exactly where state leaks across reload outside P.

## Boundaries

- Persistent-identity modules are the predicate's `NON-RELOADABLE` set and `fen.extensions.tui.state`.
  Their shapes are contracts, and a reload never re-runs their bodies.
- Closures already captured by suspended coroutines, timers or host callbacks keep their old code.
  Reload guarantees only that the scheduler cancels idle pickers and that no turn spans the reload.
- External effects of an abandoned body are outside the model, as in the [mailbox boundary](core-refinement.md#working-agreement).
- Compiler behavior, Lua `require` semantics and file-system reads of S′ are trusted.

## Work queue

Each item needs a reproducible positive check and a failing example for the bug it rules out.
A closed item records its check and the exact domain that check covers.

- [x] **1. Focused gate.** `make check-reload` runs strict lint, the focused loader, holder, tasks and session tests listed as `RELOAD_TESTS` in the [Makefile](../Makefile) and `check-reload-spec`.
  `check-reload-spec` runs `check-spec-full` and `verify-spec` on the reload model, which cover its [checks](../spec/core/reload/checks.tsv), [witnesses](../spec/core/reload/witnesses.qnt), mutants, conformance with its negative run and the [Apalache obligations](../spec/core/reload/verify.tsv).
  `make check` includes `check-reload-spec`, and the pull request workflow runs `make check-reload` inside `nix develop`.
- [x] **2. Drive the loader from the model.** [Conformance](../spec/core/reload/conform_test.fnl) replays one [replay](../spec/core/reload/replay.qnt) trace for each action, namely success, failure in either module, failure in both and a compile error.
  Each trace drives the real `reload-core!` over two temporary modules at the core pass's yields.
  At every step it compares module versions, committed fingerprints, the failure record and the holder with the trace.
  A retry without edits must then reload both modules exactly when the trace recorded a failure.
  [`conform.sh --negative`](../spec/core/reload/conform.sh) corrupts the expected first-module version and must fail.
  The domain excludes cancellation, recovery and the extension pass, since every replayed state has no cancel request and no recovery.
- [x] **3. Compose with the scheduler.** The [holder test](../packages/core/tests/reload_holder_test.fnl) runs the real `clear-reload-modules!` on `fen.core.tasks.runtime` and `fen.core.tasks` inside an exclusive job.
  It checks that both module tables and the persistent task state keep their identity, that the job stays exclusive with a job and a turn queued before the refresh, and that release dispatches through the refreshed runtime before the pending turn starts.
  The domain is one forced refresh of two modules with one queued job and one queued turn, and no seeded failing variant exists yet.
- [x] **4. Fresh-start equivalence for module tables.** The [equivalence test](../packages/core/tests/extensions/loader/reload_equivalence_test.fnl) reloads temporary dependency, consumer and state modules through `clear-reload-modules!` and compares the result with a fresh boot of the new sources on the preserved state.
  It covers added, changed and removed exports, dependency-only and consumer-only edits, and an unchanged reload that re-runs nothing and keeps function identity.
  Two negative controls, a stored function capture and a re-run state module, must make the comparison fail.
  Here α keeps module exports, sample call results and state contents, and does not compare commands, registries or bus subscribers.
- [x] **5. Capture lint.** The [reload capture rule](../scripts/lint/rules/reload_capture.fnl) reports a module-level alias of a `fen.*` export that a reloadable module stores into another `fen.*` module's table through `set`, `tset` or `table.insert`, directly or inside a table literal.
  The lint self-test requires five findings in the [seeded fixture](../scripts/lint/fixtures/reload_capture/bad.fnl) and none in the [clean fixture](../scripts/lint/fixtures/reload_capture/good.fnl).
  The rule shares [AST helpers](../scripts/lint/ast.fnl) with the [reload state rule](../scripts/lint/rules/reload_state.fnl).
- [x] **6. One reloadable predicate.** The [graph generator](../scripts/docs/gen-graphs.fnl) colours core nodes with the loader's `core-reloadable?` instead of parsing a list from `main.fnl`.
  A change to the predicate changes the tracked graphs, so `make check-graphs` fails until they are regenerated.
  Extension modules are coloured as outside core reload because they reload through manifest lists.

## Open research

- Registration equivalence is unchecked.
  A test should compare commands, registries, subscribers and prompt fragments after reload with a fresh boot, including removed contributions.
- Loader conformance does not yet replay cancel points, `recover!` or the extension pass, which the phase model covers.
- Freshness is checked only for syntactic stores of load-time aliases.
  Calls through aliases, method calls, closures, stores through a second alias of the target, non-`fen` modules and data built at runtime remain unchecked.
- The phase model has one extension owner and two core modules, and larger module sets rely on the per-owner contrib argument.
- Fresh-start equivalence depends on the chosen α, and any state outside α, such as caches in reloadable modules, needs its own argument.
- No check yet covers active computations other than the holder and idle pickers.
- The holder composition test lacks a variant that captures `dispatch!` and must fail.
- Extension manifests' `reload-modules` lists are checked by `make lint`, not by any model.

Record proof, finite exploration and sampled runtime evidence separately in the [verification ledger](formal-core.md#verification-ledger).

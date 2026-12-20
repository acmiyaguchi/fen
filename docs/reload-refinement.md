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
  A recording wrapper marks a release that actually released a holder, and the positive test requires that release to run through the refreshed `dispatch!`.
  A negative control seeds a frame-local `dispatch!` capture taken before the refresh.
  The release through that capture runs the pre-refresh `dispatch!`, so the same oracle rejects it, while the frame's next module-table lookup is fresh.
  After release the old frame's stale cancel and release are fenced by holder ID while the next turn holds, and the queued job and turn still run.
  The domain is one forced refresh of two modules with one queued job and one queued turn.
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
- [x] **7. Registration equivalence for extension owners.** The [registration test](../packages/core/tests/extensions/loader/reload_registration_test.fnl) loads two or three temporary user extensions through the real loader with real file fingerprints.
  Its oracle is a fresh start of the target sources, projected by value with every registered callable invoked.
  The projection covers commands, tools, status, panels, controls, hooks, input handlers, introspectors, actions, prompt fragments, bus subscribers and owner fold order.
  A control requires fresh A and fresh B to differ in every projected view except owner order.
  An unchanged pass, A to B and back to A, and a single-owner `reload-extension!` each equal a fresh start, including removed and shadowed contributions.
  A register failure after partial staging restores the owner's A set exactly, and a fixed retry equals fresh B.
  A helper compile failure stages nothing and serves A until fixed.
  An entry compile failure after its helper reloaded must also serve exactly fresh A, because owner rollback restores the helper as described below.
  A reload-excluded helper must make the comparison fail.
  `events.list` omits an event whose live bucket is empty after its last subscriber is removed.
  The loader ranks every discovered owner in discovery order before loading, so an owner first loaded by a later enable or an `only-names` pass folds in its discovery slot.
  A repeated register failure keeps the first `:stale-since`, because the loader captures it before `make-api` replaces the owner record.
  Each of these three behaviors has a dedicated case.
  The domain is user extensions with fixed discovery specs, stubbed settings and one helper module per owner.
- [x] **8. End-to-end `/reload`.** The [integration test](../extensions/behaviors/actions/sessions/tests/reload_integration_test.fnl) dispatches the `/reload` command registered from the real sessions manifest.
  It runs through the scheduler's exclusive job, runtime recovery, `reload-core!` restricted to one temporary core module and the real extension loader with a temporary two-module extension.
  A cancel before recovery leaves old code, registries and messages, and the next `/reload` applies both edits.
  A cancel after recovery began finishes the reload with fresh registries, kept messages and a released holder.
  In that case the forced extension pass re-runs the edited helper although recovery cleared its fingerprint, yields after it before the entry re-registers, and ends with the helper at v1.
  The agent constructor, providers, settings, discovery enumeration and loop tick are fakes.
- [x] **9. Replay `/reload` scenarios from the phase model.** [command.qnt](../spec/core/reload/command.qnt) imports the unmodified phase model and names deterministic scenarios.
  Each scenario fixes whether the reload recovers registries, the phase at which a Ctrl-C arrives and the error injected at each phase.
  Quint generates one trace per scenario from the instance with the `early` and `atomic` fixes, which is the one the code is meant to refine.
  The [command replay](../spec/core/reload/command_test.fnl) replays each trace once with any injected extension error raised in the extension's module body.
  Only the four scenarios that inject an extension error, `failExt`, `failExtRecover`, `cancelCore1Compile` and `cancelExtFailExt`, are replayed a second time with the error raised in its register function after the first of its two registrations.
  Each run dispatches `/reload` and goes through the scheduler's exclusive job, `cancel-current!`, the real `recover!`, `reload-core!` over two temporary core modules and the real loader over one temporary extension.
  The `/reload` command comes from a fixture owner named `sessions`, whose entry calls the real sessions command module's `register`.
  Discovery lists that fixture beside the temporary extension, so the real loader re-registers `/reload` after recovery and the follow-up `/reload` can dispatch it.
  The fixture is a second loader owner outside the model, whose single extension owner is the temporary extension, and its registrations are not compared with model state.
  After every step it compares the job's phase, the holder and its ID, the cancel request, the outcome, module identities and versions, committed fingerprints, the extension module version and the version its handler serves, both-or-none registration, the liveness of the modeled extension's registrations and the dirty record with the model state.
  At the end it checks the recovery count, the late-cancel notice and the raised error.
  A follow-up `/reload` without injected failures must then end with every module and registration at v1.
  It reloads the extension again exactly when the model left it old, and reloads both core modules when the model left either old and none otherwise, because any outstanding core change makes the core pass reload the whole core set.
  Both extension failure shapes are checked against the model without exceptions.
  A failed register leaves the extension module at its old version under its old registrations, as the model's `regMatchesModule` requires.
  After recovery a failed register leaves the extension's registrations cleared with the failure recorded, and pre-recovery registrations do not return as a stale previous version.
  Wrappers around `recover!`, the compiler batch, the run state's `reload-modules` and `load-extensions` hooks and the agent factory add probe yields so the test regains control at each model phase.
  These probes are instrumentation, not production yields.
  The ordinary yields are the command's own `reload-start`, `after-core` and `after-extensions` yields, the per-module yield of `reload-core!`, the extension pass's yields and the rebuild's yields.
  The wrappers only label ordinary yields, and an unlabelled one fails the replay.
  A Ctrl-C before the first resume, at `reload-start`, at the core pass's yield after the first module and before the second, at `after-core` or at `after-extensions` therefore arrives where production can deliver one.
  A Ctrl-C during recovery, at the start of the core pass, at the compiler batch, at the start of the extension pass, at the rebuild or at the agent factory is set at a probe.
  Those cases show how later phases treat a pending cancel rather than when production can deliver it.
  Negative controls in the same test replay three traces of the model without fixes, `cancelPreRecover`, `cancelAfterCore` and `cancelAfterExt`, which must fail because the code does not honor those cancels.
  A `failFirst` trace with the first module marked new at the second module's phase must fail at the `c1` comparison.
  These negative controls run whether or not the corruption variable is set.
  `FEN_SPEC_CONFORM_CORRUPT=1`, which `conform.sh --negative` sets, makes the main case replay traces of the model without fixes, which must fail.
  The test is tagged `#slow #spec`, so `make test` skips it and `make test-all` runs it.
  [conform.sh](../spec/core/reload/conform.sh) runs it beside the core-pass replay, so `make check-reload-spec` and `make check` also run it in both modes, while `RELOAD_TESTS` does not list it.
  The modeled domain is one trace per named scenario, two core modules and one extension whose entry is its only module, plus the unmodeled `sessions` fixture owner.
  Discovery, `core-reloadable?` and module fingerprints are narrowed to the temporary files, and providers and the agent factory are stand-ins.

- [x] **10. Prove the loader refines the phase model.** The [loader model](../spec/core/reload/proofs/loader/model.qnt) keeps the phase machine and adds what the loader does inside each phase.
  It models fingerprints with the cleared and sentinel values, failure records, the core pass's skip, compile-failure and per-module paths, and owners whose helpers precede the entry.
  In the core pass the compiler batch reads every core source before any module runs, and each module then runs either that text, as a compiled overlay does, or its source at its own step, as `require` does.
  It also models the owner snapshot and rollback, the staged registration set, recovery and the forced passes, the first-party raise after the extension pass, any set of first-party owners and source edits at any time, including while a reload runs.
  Its laws are holder release, cancel leaving every loader record unchanged, success without a concurrent edit leaving a fresh start of the sources, registrations matching the running module versions between reloads, no missing fingerprint without a failure record and no edit going unseen.
  The last law says that between reloads every module whose table does not run its source shows a changed fingerprint or a failure record.
  Its recoverability law says that a reload without an injected failure ends `ok`, whatever failures, cancels, recoveries or raises came before it.
  With the success law, any later clean reload therefore converges to a fresh start.
  Every step of a reload in which every module is stale and every owner is registered at the request, with no edit since, projects to a step of the phase model or a stutter, through a history variable.
  The projection hides the extension pass's internal steps, as the phase model's single `EXT` step does, and maps the core modules after the first onto the phase model's second module, whose step is the last of them.
  Writing the projection found a production transition the phase model lacked, the raise after a failed first-party owner, which the phase model now has.
  Allowing edits during a reload found two races in the loader, and the replay in item 11 found a third.
  A pass observes a module's fingerprint before running it and committed that observation afterwards, so a module that ran a newer source kept the older fingerprint, and a later edit back to the older source went unseen.
  A reloaded module now commits the observation only when the source it ran is the source on disk and still has the observed fingerprint, and the retry sentinel otherwise, in [reload.fnl](../packages/core/src/fen/core/extensions/loader/reload.fnl).
  A compiled core module ran the text the compiler worker read, possibly several yields before it ran, so a re-read after the run could match the observation while the module ran an intermediate edit.
  The [worker](../packages/core/src/fen/core/extensions/loader/compiler.fnl) now returns the source text it compiled, and the commit compares that text with the file.
  [reload_test.fnl](../packages/core/tests/extensions/loader/reload_test.fnl) has a test for each pass and for the compiled path, and each fails without its fix.
  Apalache proves one inductive invariant, which contains every law and the refinement, with one obligation for each of the 24 transitions and each of three instances.
  The instances are two core modules with one owner of two modules, two core modules with two owners of two modules, and three core modules with three owners of three modules, each with every set of first-party owners.
  Eight [witnesses](../spec/core/reload/proofs/loader/witnesses.qnt) reach the refined path, a register failure after recovery, the sentinel retry, a compile failure after recovery, an edit during a reload, an edit around the compiler batch, a cancel and a failure of an owner that is not first party.
  Seven [mutants](../spec/core/reload/proofs/loader/mutants.tsv) remove the module restore, the sentinel, the compile-failure records, the forced owner pass after recovery, the early cancel point, the fingerprint re-check and the compiled-text comparison, and each breaks a law.
  `make check-reload-proof` runs these checks, which take about 45 minutes and are not part of `make check`.
  The domain is the listed instances with two source versions per module.
  A module run through `require` reads its source and re-checks its fingerprint in one step of the model, so an edit and an edit back inside that window, which has no yield, are outside it.
  Owner enable and disable, `reload-exclude`, path-shaped extensions, a dropped entry and owner fold order are outside the model and covered by the loader and registration tests.

- [x] **11. Replay loader-model traces through the real `/reload`.** [conform_test.fnl](../spec/core/reload/proofs/loader/conform_test.fnl) replays random traces of the loader model's `main` instance through the real `/reload` command, scheduler job, `recover!`, `reload-core!` and extension loader.
  The instance has two core modules and two owners of a helper and an entry, with random initial versions, a random set of first-party owners and edits at any time.
  After every step at which the code pauses it compares each module's version, each fingerprint as a version, missing or the retry sentinel, the core failure records, each owner module's registration, each owner's status, the holder, the cancel request and the outcome with the model.
  After each trace it finishes the job and requires a clean `/reload` to leave a fresh start of the sources.
  Half the traces come from the model's `step` and half from [conform.qnt](../spec/core/reload/proofs/loader/conform.qnt)'s `quietStep`, a subset without injected failures or cancels and with edits only between reloads, so that many reloads finish.
  The test fails unless the traces exercise 19 named cases, among them compiled and required module runs, a compiled module whose source changed around the compiler batch, failures in every pass, a first-party raise, recovery, a cancel, both outcomes and edits during a reload.
  Probe yields added around recovery, the compiler batch, both passes, each owner's observation and the agent factory are instrumentation.
  A compiler stub reads and compiles the sources in-process, as the worker does, and gives a compiled output to the modules the trace runs compiled.
  The code does not pause between some model steps, an owner's fast path and its register fn, and none of those steps reads a source, so the replay runs the code ahead to its next pause with the trace's later injections and applies the trace's edits in between.
  The replay found the third race: after an owner's register fn succeeded, the loader committed the pass's observations again and replaced a reloaded module's retry sentinel.
  Only a first load commits its observations on success now, in [init.fnl](../packages/core/src/fen/core/extensions/loader/init.fnl), with a [registration test](../packages/core/tests/extensions/loader/reload_registration_test.fnl) that fails without the fix.
  [conform.sh](../spec/core/reload/proofs/loader/conform.sh) replays 100 traces of each kind, and `--negative` replays traces of a model whose failed owner keeps its swapped modules, which must fail.
  The domain is the sampled traces of one instance, with the unmodeled `sessions` fixture owner, stand-in providers and agent factory, and fingerprints narrowed to the temporary files.

- [x] **12. Replay named loader scenarios and reject seeded loader faults.** The prerequisite loader model and its proof target landed on main in 8600a62a ("spec(core): prove the loader model with edits during a reload and the general phase mapping").
  The same [conform_test.fnl](../spec/core/reload/proofs/loader/conform_test.fnl) replays one trace for each named scenario of the `scenarios` module in [conform.qnt](../spec/core/reload/proofs/loader/conform.qnt).
  A scenario flips sources to their other version, requests `/reload` and otherwise takes the one enabled reload step without an injected failure, so every scenario step is a step of the model's `step`.
  The scenarios are `helperEdit`, an edit to owner 0's helper, and `mixedOwners`, where owner 0's entry raises after its edited helper reloaded while owner 1's edited helper commits.
  `cleanRetry` runs `mixedOwners` and then a `/reload` without edits or failures, and `editDuringReload` edits owner 1's helper back after owner 1's pass observed it and then retries.
  Beyond the comparison at every pause, each scenario checks what it is for, so it cannot go vacuous if the model changes.
  `mixedOwners` must end `failed` with owner 0 `stale` on its old helper, fingerprints and registrations and owner 1 `loaded` on its new helper, a recorded mix rather than a global rollback.
  Its rollback must be shallow: owner 0's helper keeps its table identity and its old top-level fields, while a counter that the module body bumps outside its table shows the failed attempt ran.
  `cleanRetry` must end `ok` with a fresh start, and `editDuringReload` must commit the retry sentinel for the edited helper and its fingerprint on the retry.
  Every check now also compares the table identity of each owner module with the one loaded at the start of the trace.
  Two seeded loader faults must each fail the `helperEdit` replay at the step they corrupt, and the test computes that step from the trace.
  A stale fingerprint puts back owner 0's helper fingerprint from before the request right after the loader commits it, and must fail at `helperEdit step 9 stepMod fp 2`.
  A lost registration drops owner 0's helper command after its register fn, and must fail at `helperEdit step 12 stepRegister regs 2`.
  The seeds act at the extension pass's yield right after the faulty commit, so no earlier comparison can see them.
  `FEN_SPEC_LOADER_SEED=stale-fingerprint` or `FEN_SPEC_LOADER_SEED=lost-registration` with `fennel scripts/test/run-tests.fnl spec/core/reload/proofs/loader/conform_test.fnl` reproduces either failure unguarded; the trace is deterministic for the default seed `0x5eed`.
  Under `conform.sh --negative` the `mixedOwners` replay also fails, at `mixedOwners step 11 stepMod loaded 2`, its first divergent step.
  `make check-spec SPECS=spec/core/reload/proofs/loader` runs the test through [conform.sh](../spec/core/reload/proofs/loader/conform.sh) in both modes, and `make test-all` and `make check` run it with 40 random traces of each kind.
  Busted keeps only the last `finally` of a test, so the test now stacks its cleanups, and the fixture no longer leaks across tests.

  The replay maps the model onto the loader as follows.

  | Model | Loader input or observation |
  | --- | --- |
  | `disk`, `edit(m, v)` | the temporary module's source file, written with version v |
  | `loaded` | the `version` field of the module's `package.loaded` table, whose identity must not change |
  | `fp` | `state.reload-fingerprints["module:<name>"]`: a version's source fingerprint, missing for `NONE`, `RETRY-FINGERPRINT` for `SENT` |
  | `coreFail` | an entry in `state.reload-core-failures` |
  | `regs` | the `version` of the owner module's command in `state.commands-extra`, `NONE` when absent |
  | `ostat` | `state.extensions[<owner>].status` |
  | `holder`, `cancelReq` | the scheduler's exclusive holder and `tasks.cancel-requested?` |
  | `outcome` | the `/reload` summary text, a `cancelled` event or the error the job raised |
  | `first` | discovery's `:first-party` source for the owner |
  | `request`, `cancel` | dispatching `/reload [--all] [--recover registries]`, `tasks.cancel-current!` |
  | `stepPre`, `stepCancelled` | the `:reload-start` yield |
  | `stepRecover` | a probe before `recover!` |
  | `stepStart`, `stepCoreSkip`, `stepAfterCore` | probes on entry to and exit from `reload-core!` |
  | `stepCompile`, `stepCompileFail` | the compiler stub, which compiles in-process or fails |
  | `stepCoreOk`, `stepCoreFail` | the core pass's yield after module `ci`, with `v` choosing the compiled overlay or `require` and a failure raised in the module body |
  | `stepPlan` | a probe after `clear-reload-modules!` observes the owner's modules |
  | `stepMod` | the `:extension-module` yield after a module reloads in place, with a failure raised in the module body |
  | `stepRegister`, a failed owner | the loader's `:extension` yield after the owner, with a failure raised in the register fn after its registrations |
  | `stepPassEnd`, `stepAfterExt`, `stepRebuild`, `stepDone` | the exit of the extension pass, the `only-names` pass, the agent factory stub and the job's end |

  Some model state and steps are not observable.
  The observation `obs`, the compiler batch's `src` and `srcRead`, the owner snapshot and `hadOld`, the failure flags and the ghosts are internal, and the replay sees them only through the fingerprints, versions, registrations and outcome they lead to.
  The control variables `ci`, `oi`, `mi`, `osub` and `reloadAll` map to the position the code pauses at rather than to a record.
  The code does not pause at `stepModsDone`, inside an owner's fast path, or between a successful register fn and the next owner, so the replay runs ahead over those steps as in item 11.
  Recovery empties the owner records, and the model keeps the old status until the owner records again.
  This is sampled Fennel observation of one instance, four named traces and two seeded faults, not a proof.
  The loader induction in item 10 covers the model only, and nothing here extends it to the code.
  The domain excludes the same features as item 11, plus first-party raises, cancels and recovery in the named scenarios, which only the random traces reach.

## Owner rollback and global recovery

Owner rollback is the failure path of an extension pass.
`contrib.rollback!` restores the failing owner's previous contribution set, the loader marks the owner `:stale` and the pass continues with later owners.
A repeated failure keeps the owner's first `:stale-since`.
Before a module-shaped owner's module pass, the loader snapshots the `package.loaded` value and a raw copy of the top-level fields of each manifest reload module that is not reload-excluded, and of the entry when the load will drop it.
It also records the prior fingerprint of every manifest reload module, excluded ones too, since the module pass commits those as well.
A failed module pass, entry require or register call puts back those values and top-level fields and those fingerprints, so the restored registrations resolve the old module tables in place.
Where recovery had cleared a fingerprint, a sentinel takes its place so the next reload re-runs the restored module.
An unchanged reload takes a single fingerprint probe and makes no snapshot.

The rollback is shallow and per owner.
Nested tables and metatables are not copied, so a re-run body that mutated them in place leaves that mutation.
Modules that the failed attempt newly required stay loaded, and other side effects of re-run module bodies stay in effect.
Core modules and owners that committed earlier in the pass are not rolled back, so a reload as a whole is not atomic and a partial result is left recorded for the next reload to retry.

Global recovery runs only when a reload requests the `registries` scope, as `/reload --recover registries` does.
`runtime_recovery.recover!` resets the per-owner contribution store and clears every registry bucket for all owners, including actions and reload fingerprints, and keeps the session and UI table identities.
The reload then forces the core pass, and every owner re-registers from an empty store with ranks reserved again in discovery order.
A failed owner after recovery therefore has no previous version to restore and stays unregistered with its error recorded.
The loader forwards the reload's `force?` flag and `yield` callback to each owner's load, so a recovering reload re-runs every extension reload module although recovery cleared their fingerprints, and paces the pass module by module.
When the compiler batch fails, the core pass records every withheld module as failed, so the next reload retries them even if no fingerprint changed, as after a forced reload or a recovery.
The core pass drops failure records for modules no longer loaded, since only reloading a module clears its record.

## Open research

- The loader model is proved for three fixed instances, and larger module and owner sets rely on the per-module and per-owner symmetry of its steps, which is not mechanized.
  A finite-state checker cannot cover every size, and a parametric proof needs a proof assistant or a cutoff theorem for this model.
- The loader model is a proof about a model of the loader.
  The code's conformance to it is tested on sampled traces and four named scenarios of one instance, not proved, and the replay's run-ahead segments rest on the argument that the steps they skip read no source.
- Owner rollback is shallow, so state that a re-run module body mutates below its table's top level, or outside its own table, is not restored.
  The loader model represents a module by its version and cannot express such state.
  The mixed-owner replay in item 12 checks one external counter.
  Mutations of nested tables remain outside that check.
- No reload is globally atomic across the core pass and extension owners, and the phase model admits that only as a recorded mix.
- The command replay covers cancel points, `recover!` and the extension pass only for its named scenarios, one trace each.
  It has no helper module and no second owner, and its cancels during recovery, the compiler batch, pass starts, the rebuild and the agent factory arrive at probe yields.
- Freshness is checked only for syntactic stores of load-time aliases.
  Calls through aliases, method calls, closures, stores through a second alias of the target, non-`fen` modules and data built at runtime remain unchecked.
- Fresh-start equivalence depends on the chosen α, and any state outside α, such as caches in reloadable modules, needs its own argument.
- No check yet covers active computations other than the holder and idle pickers.
- Extension manifests' `reload-modules` lists are checked by `make lint`, not by any model.

Record proof, finite exploration and sampled runtime evidence separately in the [verification ledger](formal-core.md#verification-ledger).

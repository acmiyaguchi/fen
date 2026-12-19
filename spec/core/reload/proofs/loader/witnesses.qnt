// Deterministic witnesses for the loader refinement (model.qnt): each run
// reaches a case the laws speak about, so none of them holds vacuously.
// The initial versions are chosen nondeterministically; `flip` edits a
// module to the other version, whatever it was.
module witnesses {
  import loader(NC = 2, NO = 1, NM = 2) as S from "./model"
  import loader(NC = 2, NO = 2, NM = 2) as M from "./model"

  action flip(m: int): bool = S::edit(m, 1 - S::loaded.get(m))

  // Every module edited, then a clean reload: the phase model describes it,
  // every step refines it, and it ends on a fresh start.
  run reachRefinedCleanReloadTest =
    S::initWith(Set(0)).then(flip(0)).then(flip(1)).then(flip(2)).then(flip(3))
      .then(S::request(false, false)).then(S::stepPre).then(S::stepRecover)
      .then(S::stepStart).then(S::stepCompile).then(S::stepCoreOk).then(S::stepCoreOk)
      .then(S::stepAfterCore).then(S::stepPlan).then(S::stepModOk)
      .then(S::stepModOk).then(S::stepModsDone).then(S::stepRegisterOk)
      .then(S::stepPassEnd).then(S::stepAfterExt).then(S::stepRebuildOk)
      .then(S::stepDone)
      .expect(S::refOK and S::outcome == "ok" and S::allFresh and S::inductive)

  // /reload --recover registries, the helper edited and the register fn
  // raising: no previous version survives recovery, so the owner is left
  // unregistered with an error, its fingerprints hold the rollback sentinel,
  // and the first-party failure raises after the pass.
  run reachRecoverRegisterFailureTest =
    S::initWith(Set(0)).then(flip(2)).then(S::request(true, false)).then(S::stepPre)
      .then(S::stepRecover).then(S::stepStart).then(S::stepCompile).then(S::stepCoreOk)
      .then(S::stepCoreOk).then(S::stepAfterCore).then(S::stepPlan)
      .then(S::stepModOk).then(S::stepModOk).then(S::stepModsDone)
      .then(S::stepRegisterFail).then(S::stepPassEnd)
      .expect(S::outcome == "raised" and S::ostat.get(0) == "error"
              and S::ownerUnregistered(0) and S::fp.get(2) == S::SENT
              and not(S::fresh(2)) and S::inductive)

  // The next reload without failures re-runs the restored owner because of
  // the sentinel and ends on a fresh start.
  run reachSentinelRetryConvergesTest =
    S::initWith(Set(0)).then(flip(2)).then(S::request(true, false)).then(S::stepPre)
      .then(S::stepRecover).then(S::stepStart).then(S::stepCompile).then(S::stepCoreOk)
      .then(S::stepCoreOk).then(S::stepAfterCore).then(S::stepPlan)
      .then(S::stepModOk).then(S::stepModOk).then(S::stepModsDone)
      .then(S::stepRegisterFail).then(S::stepPassEnd)
      .then(S::request(false, false)).then(S::stepPre).then(S::stepRecover)
      .then(S::stepStart).then(S::stepCoreSkip)
      .then(S::stepAfterCore).then(S::stepPlan).then(S::stepModOk)
      .then(S::stepModOk).then(S::stepModsDone).then(S::stepRegisterOk)
      .then(S::stepPassEnd).then(S::stepAfterExt).then(S::stepRebuildOk)
      .then(S::stepDone)
      .expect(S::clean and S::outcome == "ok" and S::allFresh and S::inductive)

  // A failed compiler batch after recovery leaves the core fingerprints
  // cleared but every core module recorded, so the next clean reload still
  // re-runs the core.
  run reachCompileFailureAfterRecoveryConvergesTest =
    S::initWith(Set(0)).then(flip(0)).then(S::request(true, false)).then(S::stepPre)
      .then(S::stepRecover).then(S::stepStart).then(S::stepCompileFail)
      .then(S::stepAfterCore).then(S::stepPlan).then(S::stepModOk)
      .then(S::stepModOk).then(S::stepModsDone).then(S::stepRegisterOk)
      .then(S::stepPassEnd).then(S::stepAfterExt).then(S::stepRebuildOk)
      .then(S::stepDone)
      .then(S::request(false, false)).then(S::stepPre).then(S::stepRecover)
      .then(S::stepStart).then(S::stepCompile).then(S::stepCoreOk).then(S::stepCoreOk)
      .then(S::stepAfterCore).then(S::stepPlan).then(S::stepModsDone)
      .then(S::stepRegisterOk).then(S::stepPassEnd).then(S::stepAfterExt)
      .then(S::stepRebuildOk).then(S::stepDone)
      .expect(S::outcome == "ok" and S::allFresh and S::inductive)

  action toggle(m: int): bool = S::edit(m, 1 - S::disk.get(m))

  // A source edited back while its module runs: the module runs the second
  // version, commits the retry sentinel instead of the observed version,
  // and a later edit back to the observed version is still seen.
  run reachEditDuringReloadRetriedTest =
    S::initWith(Set(0)).then(toggle(0)).then(S::request(false, false))
      .then(S::stepPre).then(S::stepRecover).then(S::stepStart).then(toggle(0))
      .then(S::stepCompile).then(S::stepCoreOk).then(S::stepCoreOk).then(S::stepAfterCore)
      .then(S::stepPlan).then(S::stepModsDone).then(S::stepRegisterOk)
      .then(S::stepPassEnd).then(S::stepAfterExt).then(S::stepRebuildOk)
      .then(S::stepDone).then(toggle(0))
      .expect(S::outcome == "ok" and S::fp.get(0) == S::SENT
              and not(S::fresh(0)) and S::changed(0) and S::staleDetected
              and S::inductive)

  // A source edited before the compiler batch reads it and edited back
  // before its compiled module runs: the module runs the intermediate text,
  // so it commits the retry sentinel although the source on disk is again
  // the observed version.
  run reachCompiledEditRetriedTest =
    S::initWith(Set(0)).then(toggle(0)).then(S::request(false, false))
      .then(S::stepPre).then(S::stepRecover).then(S::stepStart).then(toggle(0))
      .then(S::stepCompile).then(toggle(0)).then(S::stepCore(false, true))
      .expect(S::disk.get(0) == S::obs.get(0) and not(S::fresh(0))
              and S::fp.get(0) == S::SENT and S::inductive)

  // A Ctrl-C at :reload-start: nothing changed.
  run reachCancelAtStartTest =
    S::initWith(Set(0)).then(flip(0)).then(S::request(true, true)).then(S::cancel)
      .then(S::stepCancelled)
      .expect(S::outcome == "cancelled" and S::loaded == S::loaded0
              and S::regs == S::regs0 and S::fp == S::fp0 and S::inductive)

  // A second owner that is not first party fails at register: it is rolled
  // back to stale, the first owner's reload stands, and the reload reports
  // a failure instead of raising.
  run reachThirdPartyFailureTest =
    M::initWith(Set(0)).then(M::edit(4, 1 - M::loaded.get(4)))
      .then(M::request(false, false)).then(M::stepPre).then(M::stepRecover)
      .then(M::stepStart).then(M::stepCoreSkip)
      .then(M::stepAfterCore).then(M::stepPlan).then(M::stepModsDone)
      .then(M::stepRegisterOk).then(M::stepPlan).then(M::stepModOk)
      .then(M::stepModOk).then(M::stepModsDone).then(M::stepRegisterFail)
      .then(M::stepPassEnd).then(M::stepAfterExt).then(M::stepRebuildOk)
      .then(M::stepDone)
      .expect(M::outcome == "failed" and M::ostat.get(1) == "stale"
              and M::ownerConsistent(1) and not(M::fresh(4))
              and M::ownerFresh(0) and M::inductive)
}

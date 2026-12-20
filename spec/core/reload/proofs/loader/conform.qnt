// Trace generation for conform_test.fnl; the `scenarios` module below names
// deterministic ones. Random runs of the loader model's `step` interrupt
// almost every reload with an edit, a cancel or a failure, so few reloads
// finish. `quietStep` is a subset of `step` without
// injected failures and cancels and with edits only between reloads; every
// trace of it is a trace of `step`.
module conform {
  import reloadAbs.* from "../../model"
  import loader(NC = 2, NO = 2, NM = 2).* from "./model"

  action quietStep = any {
    all { pc == IDLE, nondet m = ALL.oneOf() nondet v = VERS.oneOf() edit(m, v) },
    nondet rec = Bool.oneOf()
    nondet all_ = Bool.oneOf()
    request(rec, all_),
    stepPre, stepRecover, stepStart, stepCoreSkip, stepCompile, stepCoreOk,
    stepAfterCore, stepPassEnd, stepPlan, stepModsDone, stepMod(false),
    stepRegister(false), stepAfterExt, stepRebuild(false), stepDone,
  }
}

// Named scenarios for conform_test.fnl, one trace each through
// `quint run --mbt --init=start --step=<name>`. A scenario edits sources by
// flipping their version, requests /reload and otherwise takes the one
// enabled reload step without an injected failure (`advance`), except where
// it injects one; once its last reload ends no action is enabled and the
// trace stops. Every step is a step of the model's `step`.
module scenarios {
  import reloadAbs.* from "../../model"
  import loader(NC = 2, NO = 2, NM = 2).* from "./model"

  var k: int     // scenario steps taken
  var reqs: int  // /reload requests made

  // No first-party owner, so a failed owner is recorded, not raised.
  action start = all { initWith(Set()), k' = 0, reqs' = 0 }

  action tick(a: bool): bool = all { k' = k + 1, reqs' = reqs, a }

  action req = all { k' = k + 1, reqs' = reqs + 1, request(false, false) }

  // Edit module x to its other version.
  action flip(x: int): bool = all {
    nondet m = Set(x).oneOf()
    nondet v = Set(1 - disk.get(x)).oneOf()
    edit(m, v)
  }

  // Every reload step that injects nothing; the guards are disjoint.
  action advance = any {
    stepPre, stepRecover, stepStart, stepCoreSkip, stepCompile, stepCoreOk,
    stepAfterCore, stepPassEnd, stepPlan, stepModsDone, stepMod(false),
    stepRegister(false), stepAfterExt, stepRebuild(false), stepDone,
  }

  pure val H0 = omod(0, 0)  // owner 0's helper
  pure val H1 = omod(1, 0)  // owner 1's helper

  // Owner 0's helper changes: owner 0 reloads from its helper onward and
  // re-registers; owner 1 takes the fast path; the core pass skips.
  action helperEdit = any {
    all { reqs == 0, k == 0, tick(flip(H0)) },
    all { reqs == 0, k == 1, req },
    all { reqs == 1, pc != IDLE, tick(advance) },
  }

  // Owner 0's entry raises after its edited helper reloaded; owner 1's edited
  // helper reloads after it. Owner 0 rolls back to its old helper, entry,
  // fingerprints and registrations and is recorded stale; owner 1 commits
  // its new version. The reload ends failed with that mix recorded.
  def failsEntry0: bool = pc == EXT and oi == 0 and osub == MODS and mi == NM - 1

  action mixedOwners = any {
    all { reqs == 0, k == 0, tick(flip(H0)) },
    all { reqs == 0, k == 1, tick(flip(H1)) },
    all { reqs == 0, k == 2, req },
    all { reqs == 1, failsEntry0, tick(stepMod(true)) },
    all { reqs == 1, pc != IDLE, not(failsEntry0), tick(advance) },
  }

  // mixedOwners, then a /reload without edits or failures: it retries owner
  // 0 from its restored fingerprint and ends ok with a fresh start.
  action cleanRetry = any {
    all { reqs == 0, k == 0, tick(flip(H0)) },
    all { reqs == 0, k == 1, tick(flip(H1)) },
    all { reqs == 0, k == 2, req },
    all { reqs == 1, failsEntry0, tick(stepMod(true)) },
    all { reqs == 1, pc != IDLE, not(failsEntry0), tick(advance) },
    all { reqs == 1, pc == IDLE, req },
    all { reqs == 2, pc != IDLE, tick(advance) },
  }

  // Owner 1's helper changes, and changes back after owner 1's pass observed
  // it and before the helper runs. The helper runs the source on disk, which
  // is no longer the observed version, so it commits the retry sentinel; the
  // next /reload re-runs it and commits its fingerprint.
  def editsDuring: bool =
    pc == EXT and oi == 1 and osub == MODS and mi == 0 and not(edited)

  action editDuringReload = any {
    all { reqs == 0, k == 0, tick(flip(H1)) },
    all { reqs == 0, k == 1, req },
    all { reqs == 1, editsDuring, tick(flip(H1)) },
    all { reqs == 1, pc != IDLE, not(editsDuring), tick(advance) },
    all { reqs == 1, pc == IDLE, req },
    all { reqs == 2, pc != IDLE, tick(advance) },
  }
}

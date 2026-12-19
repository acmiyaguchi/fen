// Loader-level refinement of the /reload phase model (../../model.qnt).
//
// The phase model has two core modules, one extension owner whose modules
// and registrations move together, and one `dirty` flag for every recorded
// failure. This model keeps the phase machine and adds what the loader does
// inside each phase, over NC core modules and NO owners of NM modules each
// (helpers first, entry last):
//
//   fingerprints   reload.fnl `module:<name>` keys: the source version a
//                  module last committed, NONE once recovery cleared it, or
//                  SENT, the loader's retry sentinel (never a version).
//   observation    a pass observes each module's source version before it
//                  runs anything; a reloaded module commits that observation
//                  only if its source is still the observed version, and
//                  SENT otherwise, so an edit during the reload is retried.
//   core pass      reload-core!: reload every core module when forced, when
//                  a failure record exists or when any fingerprint changed;
//                  the compiler batch reads every core source first, and a
//                  module then runs either that text (a compiled overlay) or
//                  its source at its own step (require); it commits the
//                  observation only when the text it ran is the source on
//                  disk and still the observed version. A failed compiler
//                  batch runs nothing and records every module; a module
//                  that raises keeps its old table and is recorded.
//   owner pass     load-module-spec!: contrib.begin! hides the owner's old
//                  registrations behind an empty staged set; the module pass
//                  reloads from the first changed module onward (every
//                  module when forced); register re-runs on every reload.
//                  A failure restores the snapshot of the owner's modules
//                  and fingerprints (SENT where recovery had cleared one)
//                  and contrib.rollback! restores its old registrations.
//   recovery       recover!: clears every registration, owner record and
//                  fingerprint; the reload then forces both passes.
//   first party    load-extensions raises after the pass when a first-party
//                  owner failed, skipping the rebuild.
//   cancel         a Ctrl-C is honored only at the :reload-start yield.
//
// A source edit (`edit`) may happen at any time, also while a reload runs; a
// version is 0 or 1. A module body is a function of its source version: it
// sets its table's fields and keeps other state in persistent modules, as the
// hot reload rules require.
// Owner enable/disable, reload-exclude, path-shaped extensions, a dropped
// entry and the order owners fold in are outside this model: the loader and
// registration tests cover them.
module loader {
  import reloadAbs.* from "../../model"

  const NC: int          // core modules 0 .. NC-1, in reload order
  const NO: int          // owners 0 .. NO-1, in discovery order
  const NM: int          // modules per owner, manifest order, entry last

  pure val NONE = -1
  pure val SENT = 2
  pure val VERS = Set(0, 1)
  pure val FPS = Set(NONE, 0, 1, SENT)
  pure val STATS = Set("loaded", "stale", "error")
  pure val OUTCOMES = Set("", "ok", "failed", "cancelled", "raised")

  // Owner sub-phases while pc == EXT.
  pure val PLAN = 0
  pure val MODS = 1
  pure val REG = 2

  pure val CORE = 0.to(NC - 1)
  pure val OWNERS = 0.to(NO - 1)
  pure val IDX = 0.to(NM - 1)
  pure def omod(o: int, i: int): int = NC + o * NM + i
  pure def ownerMods(o: int): Set[int] = IDX.map(i => omod(o, i))
  pure val OMODS = OWNERS.map(o => ownerMods(o)).flatten()
  pure val ALL = CORE.union(OMODS)

  var pc: int
  var ci: int            // core module being reloaded
  var oi: int            // owner being loaded; NO once the pass is done
  var mi: int            // owner module being reloaded
  var osub: int          // PLAN | MODS | REG
  var holder: bool
  var recover: bool      // /reload --recover registries
  var force: bool        // /reload --all
  var cancelReq: bool
  var outcome: str
  var disk: int -> int       // source version on disk
  var loaded: int -> int     // version the module table runs
  var fp: int -> int         // committed fingerprint
  var coreFail: int -> bool  // state.reload-core-failures
  var regs: int -> int       // per owner module: version it was registered against, NONE if unregistered
  var ostat: int -> str      // state.extensions status
  var reloadAll: bool        // the core pass's decision
  var obs: int -> int        // source version a pass observed before running
  var src: int -> int        // per core module: source version the compiler batch read
  var srcRead: bool          // the compiler batch of this core pass has read
  var first: Set[int]        // first-party owners, fixed at startup
  // load-module-spec!'s snapshot of the owner in progress (whole maps; only
  // the owner's modules are read back) and contrib.begin!'s token.old.
  var snapTaken: bool
  var snapLoaded: int -> int
  var snapFp: int -> int
  var snapRegs: int -> int
  var hadOld: bool
  var ownerFailed: int -> bool
  var failedCore: bool
  var failedExt: bool
  // Ghosts: no error injected since the request; the state the request saw;
  // whether this reload is one the phase model describes; the projection
  // before the last step.
  var clean: bool
  var edited: bool       // a source changed since the last request
  var loaded0: int -> int
  var fp0: int -> int
  var regs0: int -> int
  var coreFail0: int -> bool
  var ostat0: int -> str
  var refOK: bool
  var prevAbs: R

  // ---- derived views ----

  def fresh(m: int): bool = loaded.get(m) == disk.get(m)
  def changed(m: int): bool = fp.get(m) != NONE and fp.get(m) != disk.get(m)
  def ownerRegistered(o: int): bool = ownerMods(o).forall(m => regs.get(m) != NONE)
  def ownerUnregistered(o: int): bool = ownerMods(o).forall(m => regs.get(m) == NONE)
  def ownerConsistent(o: int): bool = ownerMods(o).forall(m => regs.get(m) == loaded.get(m))
  def ownerFresh(o: int): bool =
    ownerMods(o).forall(m => fresh(m)) and ownerConsistent(o)
  def firstChanged(o: int): int =
    IDX.filter(i => changed(omod(o, i))).fold(NM, (acc, i) => if (i < acc) i else acc)

  // The whole runtime matches a fresh start of the sources on disk.
  def allFresh: bool = and {
    ALL.forall(m => fresh(m)),
    OWNERS.forall(o => ownerConsistent(o) and ostat.get(o) == "loaded"),
    CORE.forall(m => not(coreFail.get(m))),
  }

  // The projection onto the phase model. Inside the extension pass it shows
  // the phase model's state before its single EXT step.
  def alpha: R = {
    pc: if (pc == CORE1 and ci > 0) CORE2 else pc,
    holder: holder,
    recover: recover,
    cancelReq: cancelReq,
    c1: if (fresh(0)) 1 else 0,
    // Core modules 1 .. NC-1 play the phase model's second module: its
    // CORE2 step is the last of them, the others stutter.
    c2: if (pc == CORE1 and ci > 0) 0
        else if (CORE.forall(m => m == 0 or fresh(m))) 1 else 0,
    ext: if (pc != EXT and OWNERS.forall(o => ownerFresh(o))) 1 else 0,
    regv: if (pc != EXT and OWNERS.forall(o => ownerFresh(o))) 1 else 0,
    registries:
      if (pc == EXT) (if (recover) "cleared" else "live")
      else if (OMODS.exists(m => regs.get(m) == NONE)) "cleared"
      else "live",
    dirty: if (pc == EXT) failedCore
           else if (pc == CORE1 and ci > 0) coreFail.get(0)
           else (failedCore or failedExt),
    outcome: outcome,
  }

  // ---- actions ----

  action init = all { nondet f = OWNERS.powerset().oneOf() initWith(f) }

  action initWith(f: Set[int]): bool = all {
    first' = f,
    pc' = IDLE, ci' = 0, oi' = 0, mi' = 0, osub' = PLAN,
    holder' = false, recover' = false, force' = false, cancelReq' = false,
    outcome' = "",
    nondet d = ALL.setOfMaps(VERS).oneOf()
    all {
      disk' = d, loaded' = d, fp' = d, obs' = d,
      src' = CORE.mapBy(m => d.get(m)),
      regs' = OMODS.mapBy(m => d.get(m)),
      snapLoaded' = d, snapFp' = d, loaded0' = d, fp0' = d,
      snapRegs' = OMODS.mapBy(m => d.get(m)),
      regs0' = OMODS.mapBy(m => d.get(m)),
    },
    coreFail' = CORE.mapBy(_ => false),
    coreFail0' = CORE.mapBy(_ => false),
    ostat' = OWNERS.mapBy(_ => "loaded"),
    ostat0' = OWNERS.mapBy(_ => "loaded"),
    reloadAll' = false, snapTaken' = false, hadOld' = false, srcRead' = false,
    ownerFailed' = OWNERS.mapBy(_ => false),
    failedCore' = false, failedExt' = false, clean' = true, edited' = false,
    refOK' = false,
    prevAbs' = rInit,
  }

  action keepControl = all {
    ci' = ci, oi' = oi, mi' = mi, osub' = osub, holder' = holder,
    recover' = recover, force' = force, cancelReq' = cancelReq,
    outcome' = outcome, reloadAll' = reloadAll,
  }

  action keepData = all {
    disk' = disk, loaded' = loaded, fp' = fp, coreFail' = coreFail,
    regs' = regs, ostat' = ostat,
  }

  action keepSnap = all {
    snapTaken' = snapTaken, snapLoaded' = snapLoaded, snapFp' = snapFp,
    snapRegs' = snapRegs, hadOld' = hadOld,
  }

  action keepRun = all {
    ownerFailed' = ownerFailed, failedCore' = failedCore, failedExt' = failedExt,
  }

  action keepGhost = all {
    loaded0' = loaded0, fp0' = fp0, regs0' = regs0, coreFail0' = coreFail0,
    ostat0' = ostat0, refOK' = refOK,
  }

  // A source edit, between reloads or during one.
  action edit(m: int, v: int): bool = all {
    disk' = disk.set(m, v), obs' = obs, first' = first, src' = src, srcRead' = srcRead,
    loaded' = loaded, fp' = fp, coreFail' = coreFail, regs' = regs, ostat' = ostat,
    pc' = pc, keepControl, keepSnap, keepRun,
    clean' = clean, edited' = true,
    loaded0' = loaded0, fp0' = fp0, regs0' = regs0, coreFail0' = coreFail0,
    ostat0' = ostat0,
    refOK' = false,
    prevAbs' = alpha,
  }

  // /reload [--all] [--recover registries] takes the exclusive holder.
  action request(rec: bool, all_: bool): bool = all {
    pc == IDLE,
    pc' = PRE, ci' = 0, oi' = 0, mi' = 0, osub' = PLAN,
    holder' = true, recover' = rec, force' = all_, cancelReq' = false,
    outcome' = "", reloadAll' = false, obs' = obs, first' = first,
    src' = src, srcRead' = srcRead,
    keepData, keepSnap,
    ownerFailed' = OWNERS.mapBy(_ => false),
    failedCore' = false, failedExt' = false,
    clean' = true, edited' = false,
    loaded0' = loaded, fp0' = fp, regs0' = regs, coreFail0' = coreFail,
    ostat0' = ostat,
    refOK' = (ALL.forall(m => not(fresh(m))) and OMODS.forall(m => regs.get(m) != NONE)),
    prevAbs' = alpha,
  }

  // Ctrl-C (tasks.cancel-current!) while the job holds.
  action cancel: bool = all {
    holder, not(cancelReq),
    cancelReq' = true,
    pc' = pc, ci' = ci, oi' = oi, mi' = mi, osub' = osub, holder' = holder,
    recover' = recover, force' = force, outcome' = outcome, reloadAll' = reloadAll,
    keepData, keepSnap, keepRun, keepGhost,
    clean' = clean, edited' = edited, obs' = obs, first' = first,
    src' = src, srcRead' = srcRead,
    prevAbs' = alpha,
  }

  // reload-body exits; with-holder releases on each.
  action endJob(o: str): bool = all {
    pc' = IDLE, ci' = 0, oi' = 0, mi' = 0, osub' = PLAN,
    holder' = false, recover' = recover, force' = force, cancelReq' = false,
    outcome' = o, reloadAll' = reloadAll,
  }

  action moveTo(p: int): bool = all {
    pc' = p, holder' = holder, recover' = recover, force' = force,
    cancelReq' = cancelReq, outcome' = outcome,
  }

  // The owner in progress failed: put back its modules, fingerprints and
  // registrations, then go on with the next owner.
  action failOwner: bool = all {
    val o = oi
    val mine = ownerMods(o)
    all {
      loaded' = ALL.mapBy(m =>
        if (snapTaken and mine.contains(m)) snapLoaded.get(m) else loaded.get(m)),
      fp' = ALL.mapBy(m =>
        if (snapTaken and mine.contains(m))
          (if (snapFp.get(m) == NONE) SENT else snapFp.get(m))
        else fp.get(m)),
      regs' = OMODS.mapBy(m => if (mine.contains(m)) snapRegs.get(m) else regs.get(m)),
      ostat' = ostat.set(o, if (hadOld) "stale" else "error"),
      ownerFailed' = ownerFailed.set(o, true),
      failedExt' = true,
      disk' = disk, coreFail' = coreFail,
      failedCore' = failedCore,
      oi' = oi + 1, osub' = PLAN, mi' = 0,
    }
  }

  // The reload job's steps, one action per branch so the solver checks each
  // transition on its own. Each is enabled in exactly one control state (the
  // guards are disjoint); `inj` marks the steps that inject a failure.
  action observe(inj: bool): bool = all {
    first' = first,
    clean' = (clean and not(inj)), edited' = edited,
    loaded0' = loaded0, fp0' = fp0, regs0' = regs0, coreFail0' = coreFail0,
    ostat0' = ostat0, refOK' = refOK,
    prevAbs' = alpha,
  }

  action job(inj: bool): bool = all {
    observe(inj), obs' = obs, src' = src, srcRead' = srcRead,
  }

  // What a module that ran version `ran` commits: the observation, if it ran
  // the source on disk and that source is still the version observed, and
  // the retry sentinel otherwise.
  def commitRan(m: int, ran: int): int =
    if (ran == disk.get(m) and disk.get(m) == obs.get(m)) obs.get(m) else SENT

  // A module run through require reads its source at its own step.
  def committed(m: int): int = commitRan(m, disk.get(m))

  action keepPos = all { ci' = ci, oi' = oi, mi' = mi, osub' = osub, reloadAll' = reloadAll }

  // :reload-start with a Ctrl-C pending: the only cancel point.
  action stepCancelled = all {
    pc == PRE, cancelReq, job(false),
    endJob("cancelled"), keepData, keepSnap, keepRun,
  }

  action stepPre = all {
    pc == PRE, not(cancelReq), job(false),
    moveTo(REC), keepPos, keepData, keepSnap, keepRun,
  }

  // recover! (when requested) clears registrations and fingerprints;
  // state.extensions is emptied too and every owner re-records below.
  action stepRecover = all {
    pc == REC, job(false),
    moveTo(START), keepPos,
    disk' = disk, loaded' = loaded, coreFail' = coreFail, ostat' = ostat,
    fp' = if (recover) ALL.mapBy(_ => NONE) else fp,
    regs' = if (recover) OMODS.mapBy(_ => NONE) else regs,
    keepSnap, keepRun,
  }

  // reload-core! observes every core module before the compiler batch.
  action stepStart = all {
    pc == START, observe(false),
    obs' = ALL.mapBy(m => if (CORE.contains(m)) disk.get(m) else obs.get(m)),
    src' = src, srcRead' = false,
    moveTo(CORE1), ci' = 0, oi' = oi, mi' = mi, osub' = osub,
    reloadAll' = (force or recover or CORE.exists(m => coreFail.get(m))
                  or CORE.exists(m => changed(m))),
    keepData, keepSnap, keepRun,
  }

  // Nothing to reload: commit the observed fingerprints.
  action stepCoreSkip = all {
    pc == CORE1, not(reloadAll), job(false),
    moveTo(AFTERCORE), keepPos,
    fp' = ALL.mapBy(m => if (CORE.contains(m)) obs.get(m) else fp.get(m)),
    disk' = disk, loaded' = loaded, coreFail' = coreFail, regs' = regs, ostat' = ostat,
    keepSnap, keepRun,
  }

  // The transactional compiler batch fails: no module runs, every module is
  // recorded.
  action stepCompileFail = all {
    pc == CORE1, reloadAll, ci == 0, not(srcRead), job(true),
    moveTo(AFTERCORE), keepPos,
    coreFail' = CORE.mapBy(_ => true),
    disk' = disk, loaded' = loaded, fp' = fp, regs' = regs, ostat' = ostat,
    keepSnap,
    ownerFailed' = ownerFailed, failedCore' = true, failedExt' = failedExt,
  }

  // The compiler batch reads every core source; its worker runs while the
  // job yields, so edits may land before and after it.
  action stepCompile = all {
    pc == CORE1, reloadAll, ci == 0, not(srcRead), observe(false), obs' = obs,
    src' = CORE.mapBy(m => disk.get(m)), srcRead' = true,
    moveTo(CORE1), keepPos, keepData, keepSnap, keepRun,
  }

  // Core module ci runs (ok) or raises and keeps its old table (fail). It
  // runs the text the compiler batch read (viaCompiler) or its source now.
  action stepCore(bad: bool, viaCompiler: bool): bool = all {
    pc == CORE1, reloadAll, srcRead, job(bad),
    val ran = if (viaCompiler) src.get(ci) else disk.get(ci)
    all {
      moveTo(if (ci == NC - 1) AFTERCORE else CORE1),
      ci' = if (ci == NC - 1) 0 else ci + 1,
      oi' = oi, mi' = mi, osub' = osub, reloadAll' = reloadAll,
      loaded' = if (bad) loaded else loaded.set(ci, ran),
      fp' = if (bad) fp else fp.set(ci, commitRan(ci, ran)),
      coreFail' = coreFail.set(ci, bad),
      disk' = disk, regs' = regs, ostat' = ostat,
      keepSnap,
      ownerFailed' = ownerFailed,
      failedCore' = (failedCore or bad),
      failedExt' = failedExt,
    },
  }

  action stepAfterCore = all {
    pc == AFTERCORE, job(false),
    moveTo(EXT), ci' = ci, oi' = 0, mi' = 0, osub' = PLAN, reloadAll' = reloadAll,
    keepData, keepSnap, keepRun,
  }

  // After the last owner: raise when a first-party owner failed.
  action stepPassEnd = all {
    pc == EXT, oi == NO, job(false),
    if (first.exists(o => ownerFailed.get(o))) endJob("raised")
    else all { moveTo(AFTEREXT), keepPos },
    keepData, keepSnap, keepRun,
  }

  // contrib.begin! plus the module pass's plan: snapshot when anything will
  // reload, otherwise commit the probe; commit the unchanged prefix.
  action stepPlan = all {
    pc == EXT, oi < NO, osub == PLAN, observe(false),
    val o = oi
    val mine = ownerMods(o)
    val start = if (recover) 0 else firstChanged(o)
    all {
      moveTo(EXT), ci' = ci, oi' = oi, mi' = start, osub' = MODS,
      reloadAll' = reloadAll,
      snapTaken' = (recover or start < NM), snapLoaded' = loaded, snapFp' = fp,
      snapRegs' = regs, hadOld' = ownerRegistered(o),
      obs' = ALL.mapBy(m => if (mine.contains(m)) disk.get(m) else obs.get(m)),
      src' = src, srcRead' = srcRead,
      fp' = ALL.mapBy(m =>
        if (IDX.exists(i => i < start and m == omod(o, i))) disk.get(m) else fp.get(m)),
      regs' = OMODS.mapBy(m => if (mine.contains(m)) NONE else regs.get(m)),
      disk' = disk, loaded' = loaded, coreFail' = coreFail, ostat' = ostat,
      keepRun,
    }
  }

  action stepModsDone = all {
    pc == EXT, oi < NO, osub == MODS, mi == NM, job(false),
    moveTo(EXT), ci' = ci, oi' = oi, mi' = mi, osub' = REG, reloadAll' = reloadAll,
    keepData, keepSnap, keepRun,
  }

  // Owner module mi reloads in place, or raises and fails the owner.
  action stepMod(bad: bool): bool = all {
    pc == EXT, oi < NO, osub == MODS, mi < NM, job(bad),
    moveTo(EXT), ci' = ci, reloadAll' = reloadAll, keepSnap,
    if (bad) failOwner
    else all {
      val m = omod(oi, mi)
      all {
        oi' = oi, mi' = mi + 1, osub' = MODS,
        loaded' = loaded.set(m, disk.get(m)),
        fp' = fp.set(m, committed(m)),
        disk' = disk, coreFail' = coreFail, regs' = regs, ostat' = ostat,
        keepRun,
      }
    },
  }

  // The register fn runs: success keeps the staged set as the owner's
  // contributions; an error fails the owner.
  action stepRegister(bad: bool): bool = all {
    pc == EXT, oi < NO, osub == REG, job(bad),
    moveTo(EXT), ci' = ci, reloadAll' = reloadAll, keepSnap,
    if (bad) failOwner
    else all {
      val mine = ownerMods(oi)
      all {
        oi' = oi + 1, mi' = 0, osub' = PLAN,
        regs' = OMODS.mapBy(m => if (mine.contains(m)) loaded.get(m) else regs.get(m)),
        ostat' = ostat.set(oi, "loaded"),
        disk' = disk, loaded' = loaded, fp' = fp, coreFail' = coreFail,
        keepRun,
      }
    },
  }

  action stepAfterExt = all {
    pc == AFTEREXT, job(false),
    moveTo(REBUILD), keepPos, keepData, keepSnap, keepRun,
  }

  // TUI, providers, session backend and agent rebuild; may raise.
  action stepRebuild(raise: bool): bool = all {
    pc == REBUILD, job(raise),
    if (raise) endJob("raised") else all { moveTo(DONE), keepPos },
    keepData, keepSnap, keepRun,
  }

  action stepDone = all {
    pc == DONE, job(false),
    endJob(if (failedCore or failedExt) "failed" else "ok"),
    keepData, keepSnap, keepRun,
  }

  // Parameterless transitions, so each can be checked on its own
  // (`quint verify --step=<name>`); `step` is their disjunction.
  action stepEdit = all { nondet m = ALL.oneOf() nondet v = VERS.oneOf() edit(m, v) }
  action stepRequest = all { nondet rec = Bool.oneOf() nondet a = Bool.oneOf() request(rec, a) }
  action stepCoreOk = all { nondet v = Bool.oneOf() stepCore(false, v) }
  action stepCoreFail = all { nondet v = Bool.oneOf() stepCore(true, v) }
  action stepModOk = stepMod(false)
  action stepModFail = stepMod(true)
  action stepRegisterOk = stepRegister(false)
  action stepRegisterFail = stepRegister(true)
  action stepRebuildOk = stepRebuild(false)
  action stepRebuildRaise = stepRebuild(true)

  action step = any {
    nondet m = ALL.oneOf()
    nondet v = VERS.oneOf()
    edit(m, v),
    nondet rec = Bool.oneOf()
    nondet all_ = Bool.oneOf()
    request(rec, all_),
    cancel,
    stepCancelled, stepPre, stepRecover, stepStart, stepCoreSkip,
    stepCompile, stepCompileFail, stepCoreOk, stepCoreFail, stepAfterCore,
    stepPassEnd, stepPlan, stepModsDone, stepMod(false), stepMod(true),
    stepRegister(false), stepRegister(true), stepAfterExt,
    stepRebuild(false), stepRebuild(true), stepDone,
  }

  // ---- laws ----

  // The holder is held exactly while the job runs.
  val holderReleased = holder == (pc != IDLE)

  // A cancelled reload changed nothing the loader owns.
  val cancelLeavesOld = (pc == IDLE and outcome == "cancelled") implies and {
    loaded == loaded0, fp == fp0, regs == regs0, coreFail == coreFail0,
    ostat == ostat0,
  }

  // A reload that reports success left a fresh start of the sources, until
  // the next edit.
  val okFresh = (pc == IDLE and outcome == "ok" and not(edited)) implies allFresh

  // Recoverability: a reload with no injected error ends ok, so with okFresh
  // it leaves a fresh start, whatever failures, cancels, recoveries or raises
  // came before it.
  val cleanReloadConverges =
    (pc == IDLE and clean and outcome != "" and outcome != "cancelled")
      implies outcome == "ok"

  // Between reloads an owner serves registrations made against exactly the
  // module versions it runs, or none, and none only with a recorded error.
  val regMatchesModule = (pc == IDLE) implies OWNERS.forall(o =>
    ownerConsistent(o) or (ownerUnregistered(o) and ostat.get(o) == "error"))

  // Between reloads a fingerprint is missing only for a core module with a
  // failure record, which forces the next core pass.
  val fingerprintsBaselined = (pc == IDLE) implies ALL.forall(m =>
    fp.get(m) == NONE implies (CORE.contains(m) and coreFail.get(m)))

  // Between reloads no edit goes unseen: every module whose table does not
  // run its source shows a changed fingerprint, or is a core module with a
  // failure record, so the next reload re-runs it.
  val staleDetected = (pc == IDLE) implies ALL.forall(m =>
    not(fresh(m)) implies (changed(m) or (CORE.contains(m) and coreFail.get(m))))

  // Every step of a reload the phase model describes (every module stale and
  // every owner registered at the request, no edit since) is a phase-model
  // step or a stutter.
  val refinesPhaseModel =
    (NC >= 2 and refOK) implies absNext(Set("early", "atomic"), prevAbs, alpha)

  val laws = and {
    holderReleased, cancelLeavesOld, okFresh, cleanReloadConverges,
    regMatchesModule, fingerprintsBaselined, staleDetected, refinesPhaseModel,
  }

  // ---- inductive strengthening ----

  pure val PCS = Set(IDLE, PRE, REC, START, CORE1, AFTERCORE, EXT, AFTEREXT, REBUILD, DONE)
  pure val REGV = Set(NONE, 0, 1)
  pure val BEFORE_CORE = Set(PRE, REC, START)
  pure val BEFORE_EXT = Set(PRE, REC, START, CORE1, AFTERCORE)
  pure val AFTER_CORE = Set(AFTERCORE, EXT, AFTEREXT, REBUILD, DONE)
  pure val AFTER_EXT = Set(AFTEREXT, REBUILD, DONE)

  // recover! has run in this reload.
  def recovered: bool = recover and pc != IDLE and pc != PRE and pc != REC
  def unprocessedOwner(o: int): bool =
    BEFORE_EXT.contains(pc) or (pc == EXT and (o > oi or (o == oi and osub == PLAN)))
  def activeOwner(o: int): bool = pc == EXT and o == oi and osub != PLAN
  def processedOwner(o: int): bool = (pc == EXT and o < oi) or AFTER_EXT.contains(pc)
  def unprocessedCore(m: int): bool =
    BEFORE_CORE.contains(pc) or (pc == CORE1 and m >= ci)
  def settled(o: int): bool =
    ownerConsistent(o) or (ownerUnregistered(o) and ostat.get(o) == "error")

  pure val R_STATES: Set[R] =
    tuples(0.to(10), Bool, Bool, Bool, VERS, VERS, VERS, VERS,
           Set("live", "cleared"), Bool, OUTCOMES).map(t => {
      pc: t._1, holder: t._2, recover: t._3, cancelReq: t._4, c1: t._5,
      c2: t._6, ext: t._7, regv: t._8, registries: t._9, dirty: t._10,
      outcome: t._11,
    })

  val typeOK = and {
    PCS.contains(pc), CORE.contains(ci), 0.to(NO).contains(oi),
    0.to(NM).contains(mi), Set(PLAN, MODS, REG).contains(osub),
    holder.in(Bool), recover.in(Bool), force.in(Bool), cancelReq.in(Bool),
    OUTCOMES.contains(outcome), reloadAll.in(Bool), snapTaken.in(Bool),
    hadOld.in(Bool), failedCore.in(Bool), failedExt.in(Bool), clean.in(Bool),
    edited.in(Bool), refOK.in(Bool), first.in(OWNERS.powerset()),
    obs.in(ALL.setOfMaps(VERS)), src.in(CORE.setOfMaps(VERS)), srcRead.in(Bool),
    disk.in(ALL.setOfMaps(VERS)), loaded.in(ALL.setOfMaps(VERS)),
    fp.in(ALL.setOfMaps(FPS)), coreFail.in(CORE.setOfMaps(Bool)),
    regs.in(OMODS.setOfMaps(REGV)), ostat.in(OWNERS.setOfMaps(STATS)),
    snapLoaded.in(ALL.setOfMaps(VERS)), snapFp.in(ALL.setOfMaps(FPS)),
    snapRegs.in(OMODS.setOfMaps(REGV)), ownerFailed.in(OWNERS.setOfMaps(Bool)),
    loaded0.in(ALL.setOfMaps(VERS)), fp0.in(ALL.setOfMaps(FPS)),
    regs0.in(OMODS.setOfMaps(REGV)), coreFail0.in(CORE.setOfMaps(Bool)),
    ostat0.in(OWNERS.setOfMaps(STATS)),
    prevAbs.in(R_STATES),
  }

  val control = and {
    holderReleased,
    pc == IDLE implies (ci == 0 and oi == 0 and mi == 0 and osub == PLAN and not(cancelReq)),
    pc != IDLE implies outcome == "",
    refOK implies not(edited),
    (pc == CORE1 and (force or recover)) implies reloadAll,
    (pc == CORE1 and not(reloadAll)) implies and {
      ci == 0, not(force), not(recover),
      CORE.forall(m => not(coreFail.get(m))
                       and (fp.get(m) == NONE or fp.get(m) == obs.get(m))),
    },
    (pc == CORE1 and ci > 0) implies srcRead,
    (pc == CORE1 and not(reloadAll)) implies not(srcRead),
    (pc == EXT and osub == REG) implies mi == NM,
    (pc == EXT and oi == NO) implies osub == PLAN,
    (pc == EXT and osub == MODS and not(snapTaken)) implies mi == NM,
    (pc == EXT and osub != PLAN and recover) implies snapTaken,
    AFTER_EXT.contains(pc) implies oi == NO,
  }

  // Fingerprints: a committed fingerprint is the running version, the
  // rollback sentinel, or missing only where recovery cleared it and the
  // pass has not reached the module yet (or a core failure is recorded).
  val fingerprints = and {
    CORE.forall(m => or {
      coreFail.get(m),
      fp.get(m) == loaded.get(m),
      fp.get(m) == SENT,
      fp.get(m) == NONE and recovered and unprocessedCore(m),
    }),
    OWNERS.forall(o => IDX.forall(i => val m = omod(o, i) or {
      fp.get(m) == loaded.get(m),
      fp.get(m) == SENT,
      fp.get(m) == NONE and recovered
        and (unprocessedOwner(o) or (activeOwner(o) and i >= mi)),
    })),
    not(recovered) implies fingerprintsBaselined,
    not(recovered) implies OMODS.forall(m => fp.get(m) != NONE),
  }

  // What the request saw is still there until the step that changes it.
  val untouched = and {
    BEFORE_CORE.contains(pc) implies and {
      not(failedCore), not(failedExt),
    },
    (pc == PRE or pc == REC) implies and {
      loaded == loaded0, fp == fp0, regs == regs0, coreFail == coreFail0,
      ostat == ostat0,
    },
    CORE.forall(m => unprocessedCore(m) implies and {
      loaded.get(m) == loaded0.get(m), coreFail.get(m) == coreFail0.get(m),
      fp.get(m) == (if (recovered) NONE else fp0.get(m)),
    }),
    OWNERS.forall(o => unprocessedOwner(o) implies and {
      ownerMods(o).forall(m => loaded.get(m) == loaded0.get(m)),
      ownerMods(o).forall(m => fp.get(m) == (if (recovered) NONE else fp0.get(m))),
      ownerMods(o).forall(m => regs.get(m) == (if (recovered) NONE else regs0.get(m))),
      ostat.get(o) == ostat0.get(o),
      not(ownerFailed.get(o)),
    }),
    (pc != IDLE and not(edited)) implies ALL.forall(m =>
      loaded.get(m) == loaded0.get(m) or loaded.get(m) == disk.get(m)),
  }

  // With no edit since the request, what a pass observed is the source.
  val observations = not(edited) implies and {
    (pc == CORE1 or AFTER_CORE.contains(pc)) implies
      CORE.forall(m => obs.get(m) == disk.get(m)),
    (pc == CORE1 and srcRead) implies CORE.forall(m => src.get(m) == disk.get(m)),
    OWNERS.forall(o => (activeOwner(o) or processedOwner(o)) implies
      ownerMods(o).forall(m => obs.get(m) == disk.get(m))),
  }

  // During a reload, the state the request saw met the between-reloads laws.
  val requestSaw = pc != IDLE implies and {
    OWNERS.forall(o =>
      ownerMods(o).forall(m => regs0.get(m) == loaded0.get(m))
        or (ownerMods(o).forall(m => regs0.get(m) == NONE) and ostat0.get(o) == "error")),
    ALL.forall(m => fp0.get(m) == NONE implies (CORE.contains(m) and coreFail0.get(m))),
    CORE.forall(m => coreFail0.get(m) or fp0.get(m) == loaded0.get(m) or fp0.get(m) == SENT),
    OMODS.forall(m => fp0.get(m) == loaded0.get(m) or fp0.get(m) == SENT),
  }

  val corePass = and {
    CORE.forall(m => (pc == CORE1 and m < ci) implies or {
      not(coreFail.get(m)) and (not(edited) implies (fresh(m) and fp.get(m) == disk.get(m))),
      coreFail.get(m) and failedCore and loaded.get(m) == loaded0.get(m),
    }),
    (AFTER_CORE.contains(pc) and not(failedCore)) implies CORE.forall(m =>
      not(coreFail.get(m)) and (not(edited) implies (fresh(m) and fp.get(m) == disk.get(m)))),
    BEFORE_EXT.contains(pc) implies not(failedExt),
    pc == CORE1 implies (failedCore == CORE.exists(m => m < ci and coreFail.get(m))),
    AFTER_CORE.contains(pc) implies (failedCore == CORE.exists(m => coreFail.get(m))),
  }

  // The owner in progress: its snapshot, staged registrations and the
  // modules the pass has reached.
  val activeOwnerState = OWNERS.forall(o => activeOwner(o) implies and {
    ownerUnregistered(o),
    ostat.get(o) == ostat0.get(o),
    not(ownerFailed.get(o)),
    not(snapTaken) implies and {
      not(recover),
      ownerMods(o).forall(m => loaded.get(m) == snapLoaded.get(m)),
      ownerMods(o).forall(m => snapFp.get(m) == obs.get(m)),
      ownerMods(o).forall(m => fp.get(m) == obs.get(m)),
    },
    hadOld == ownerMods(o).forall(m => snapRegs.get(m) != NONE),
    ownerMods(o).forall(m => snapRegs.get(m) == snapLoaded.get(m))
      or ownerMods(o).forall(m => snapRegs.get(m) == NONE),
    not(hadOld) implies (ostat.get(o) == "error" or recovered),
    ownerMods(o).forall(m => snapLoaded.get(m) == loaded0.get(m)),
    ownerMods(o).forall(m => snapFp.get(m) == (if (recovered) NONE else fp0.get(m))),
    ownerMods(o).forall(m => snapRegs.get(m) == (if (recovered) NONE else regs0.get(m))),
    not(recovered) implies settledAt(o, snapRegs, snapLoaded),
    IDX.forall(i => val m = omod(o, i)
      if (i < mi) (fp.get(m) == loaded.get(m) or fp.get(m) == SENT)
                  and (not(edited) implies (fresh(m) and fp.get(m) == disk.get(m)))
      else loaded.get(m) == snapLoaded.get(m) and fp.get(m) == snapFp.get(m)),
  })

  pure def settledAt(o: int, r: int -> int, l: int -> int): bool =
    ownerMods(o).forall(m => r.get(m) == l.get(m))
      or ownerMods(o).forall(m => r.get(m) == NONE)

  val ownerPass = and {
    OWNERS.forall(o => processedOwner(o) implies and {
      settled(o),
      not(ownerFailed.get(o)) implies and {
        ownerConsistent(o), ostat.get(o) == "loaded",
        not(edited) implies (ownerFresh(o) and ownerMods(o).forall(m => fp.get(m) == disk.get(m))),
      },
      ownerFailed.get(o) implies and {
        failedExt,
        ownerMods(o).forall(m => loaded.get(m) == loaded0.get(m)),
        ownerMods(o).forall(m => regs.get(m) == (if (recovered) NONE else regs0.get(m))),
        ownerMods(o).forall(m => fp.get(m) == (if (recovered) SENT else fp0.get(m))),
        ostat.get(o) == (if (not(recovered) and ownerMods(o).forall(m => regs0.get(m) != NONE))
                           "stale" else "error"),
      },
    }),
    OWNERS.forall(o => (unprocessedOwner(o) and not(recovered)) implies settled(o)),
    OWNERS.forall(o => (unprocessedOwner(o) and recovered) implies ownerUnregistered(o)),
    failedExt == OWNERS.exists(o => ownerFailed.get(o)),
    pc == IDLE implies OWNERS.forall(o => settled(o)),
  }

  val outcomes = and {
    (pc != IDLE and clean) implies (not(failedCore) and not(failedExt)),
    (pc == IDLE and clean) implies Set("", "ok", "cancelled").contains(outcome),
    (AFTER_EXT.contains(pc) and not(failedCore) and not(failedExt) and not(edited)) implies allFresh,
    cancelLeavesOld, okFresh,
  }

  // A reload the phase model describes saw every module stale and every
  // owner registered.
  val refinement = and {
    (NC >= 2 and refOK) implies and {
      ALL.forall(m => loaded0.get(m) != disk.get(m)),
      OMODS.forall(m => regs0.get(m) != NONE),
    },
    refinesPhaseModel,
  }

  val inductive = and {
    typeOK, control, fingerprints, untouched, observations, requestSaw, corePass,
    activeOwnerState, ownerPass, outcomes, staleDetected, refinement,
  }
}

module small { import loader(NC = 2, NO = 1, NM = 2).* }
module main { import loader(NC = 2, NO = 2, NM = 2).* }
module wide { import loader(NC = 3, NO = 3, NM = 3).* }

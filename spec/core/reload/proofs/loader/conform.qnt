// Trace generation for conform_test.fnl. Random runs of the loader model's
// `step` interrupt almost every reload with an edit, a cancel or a failure,
// so few reloads finish. `quietStep` is a subset of `step` without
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

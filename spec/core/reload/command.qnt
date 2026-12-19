// Deterministic /reload command scenarios over the unmodified reload model.
//
// Each named action is one scenario: `quint run --mbt --step=<name>` yields
// one trace of model.qnt's own request/cancel/advance actions (the trace's
// mbt::actionTaken is the scenario name; every state is a model state). The
// harness (command_test.fnl) replays a trace through the real /reload command:
// the command registry, the tasks scheduler's exclusive job, cancel-current!,
// runtime-recovery.recover!, reload-core! over two temporary modules, and the
// extension loader over one temporary extension; it compares the model's
// variables with what the code shows after every step.
//
// A scenario fixes: whether /reload recovers registries; the model pc at
// which a Ctrl-C arrives (NONE: never); the error of the first and second
// core module ("none" | "exec" | "compile", the latter only for the first);
// the extension pass's error ("none" | "exec"); and the rebuild's error
// ("none" | "raise"). After the reload ends no action is enabled, so the
// trace stops there.
module commandDriver {
  const MODEL_FIXES: Set[str]
  import reload(FIXES = MODEL_FIXES).* from "./model"

  pure val NONE = -1

  // model.qnt's init, re-exported for `quint run --init=start`.
  action start = init

  pure def errAt(p: int, e1: str, e2: str, eExt: str, eRebuild: str): str =
    if (p == CORE1) e1
    else if (p == CORE2) e2
    else if (p == EXT) eExt
    else if (p == REBUILD) eRebuild
    else "none"

  action drive(rec: bool, cancelAt: int, e1: str, e2: str, eExt: str, eRebuild: str): bool =
    if (pc == IDLE) all { outcome == "", request(rec) }
    else if (pc == cancelAt and not(cancelReq)) cancel
    else advance(errAt(pc, e1, e2, eExt, eRebuild))

  // Clean reloads, with and without registry recovery.
  action ok = drive(false, NONE, "none", "none", "none", "none")
  action okRecover = drive(true, NONE, "none", "none", "none", "none")

  // Ctrl-C at every phase: before the cancel point (honored), and during or
  // after recovery, the compiler batch, each module swap, the extension pass
  // and the rebuild (each runs the reload to its end).
  action cancelPre = drive(false, PRE, "none", "none", "none", "none")
  action cancelPreRecover = drive(true, PRE, "none", "none", "none", "none")
  action cancelRec = drive(true, REC, "none", "none", "none", "none")
  action cancelStart = drive(true, START, "none", "none", "none", "none")
  action cancelCore1 = drive(false, CORE1, "none", "none", "none", "none")
  action cancelCore2 = drive(false, CORE2, "none", "none", "none", "none")
  action cancelAfterCore = drive(false, AFTERCORE, "none", "none", "none", "none")
  action cancelExt = drive(true, EXT, "none", "none", "none", "none")
  action cancelAfterExt = drive(false, AFTEREXT, "none", "none", "none", "none")
  action cancelRebuild = drive(false, REBUILD, "none", "none", "none", "none")
  action cancelDone = drive(false, DONE, "none", "none", "none", "none")

  // Core failures: a module raises while executing, or the compiler batch fails.
  action failFirst = drive(false, NONE, "exec", "none", "none", "none")
  action failSecond = drive(false, NONE, "none", "exec", "none", "none")
  action failBoth = drive(false, NONE, "exec", "exec", "none", "none")
  action compileError = drive(false, NONE, "compile", "none", "none", "none")
  action compileErrorRecover = drive(true, NONE, "compile", "none", "none", "none")

  // Extension failures: rolled back and recorded; after recovery the cleared
  // buckets stay cleared and the failure is what records it.
  action failExt = drive(false, NONE, "none", "none", "exec", "none")
  action failExtRecover = drive(true, NONE, "none", "none", "exec", "none")

  // An uncaught error in the rebuild leaves the body.
  action raiseRebuild = drive(false, NONE, "none", "none", "none", "raise")
  action raiseRebuildRecover = drive(true, NONE, "none", "none", "none", "raise")

  // Cancels combined with failures.
  action cancelCore2FailSecond = drive(false, CORE2, "exec", "exec", "none", "none")
  action cancelCore1Compile = drive(true, CORE1, "compile", "none", "exec", "none")
  action cancelExtFailExt = drive(false, EXT, "none", "none", "exec", "none")
  action cancelRebuildRaise = drive(true, REBUILD, "none", "exec", "none", "raise")
}

// The replayed instance: the fixes model.qnt's `current` instance enables.
module command { import commandDriver(MODEL_FIXES = Set("early", "atomic")).* }
// The wrong model for the harness's negative controls: model.qnt's `before`
// instance (cancel honored after recovery and after the swaps).
module commandBefore { import commandDriver(MODEL_FIXES = Set()).* }


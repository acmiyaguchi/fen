module witnesses {
  import composition as C from "./model"
  import batchMachine as B from "../batch/machine"
  pure val launched = B::transition(B::transition(B::initial(2, 2),
    B::launched("suspended")), B::launched("suspended"))
  pure def sweep(m: B::M, result: str): B::M =
    B::transition(B::transition(B::transition(m, B::resumed(1, result)),
      B::resumed(2, result)), B::round)
  pure val paused = sweep(launched, "suspended")
  pure def settled(cancel: bool): B::M =
    if (cancel) sweep(B::transition(paused, B::unwound("cancel")), "cancelled")
    else sweep(B::transition(paused, B::yielded), "ok")

  run reachReloadTest =
    C::init.then(C::offer).then(C::start).then(C::calls).then(C::launch)
      .then(C::requestJob).then(C::commit).then(C::finish).then(C::closeTurn)
      .then(C::release).then(C::exclusive)
      .expect(C::lease.kind == "exclusive" and C::safety)
      .then(C::release).then(C::offer).then(C::start).then(C::stale)
      .expect(C::owner == 3 and not(C::lease.cancel) and C::safety)

  run reachAbortTest =
    C::init.then(C::offer).then(C::start).then(C::calls).then(C::launch)
      .then(C::cancel).then(C::abort)
      .expect(C::turn.outcome == "cancelled" and C::runOwner == 0 and C::safety)
      .then(C::release).expect(not(C::lease.body))

  run reachCancelBeforeLaunchTest =
    C::init.then(C::offer).then(C::start).then(C::calls).then(C::cancel)
      .then(C::abort).expect(C::turn.outcome == "cancelled" and C::safety)

  run reachBatchSummariesTest =
    assert(paused == C::paused and settled(true) == C::settled(true) and settled(false) == C::settled(false))
}

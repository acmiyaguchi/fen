module witnesses {
  import composition as C from "./model"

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
}

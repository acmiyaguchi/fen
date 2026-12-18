// Each exit of ./progress reaches release with `safety` (incl. strict rank
// descent) holding at every checked point. Mirrors exits_test.fnl.
module witnesses {
  import progress as P from "./model"

  val measure = P::measure(P::lease, P::turn, P::runOwner, P::budget)

  run reachFailedSpawnTest =
    P::init.then(P::offer).then(P::spawnFail)
      .expect(P::lease.body and not(P::turn.turnOpen) and P::lease.hid == 1 and P::safety)
      .then(P::release).expect(not(P::lease.body) and measure == 0)
      .then(P::offer).then(P::start)
      .expect(P::lease.hid == 2 and P::lease.n == 2 and P::turn.turnOpen and P::safety)

  run reachNormalCloseTest =
    P::init.then(P::offer).then(P::start).then(P::calls).then(P::launch).then(P::commit)
      .then(P::calls).then(P::launch).then(P::commit)
      .expect(P::budget == 0 and P::turn.awaiting and P::safety)
      .then(P::finish).then(P::closeTurn)
      .expect(P::turn.outcome == "ok" and P::safety)
      .then(P::release).expect(measure == 0 and P::safety)

  run reachCancelTest =
    P::init.then(P::offer).then(P::start).then(P::calls).then(P::launch).then(P::cancel)
      .expect(P::lease.cancel and P::runOwner == 1 and P::safety)
      .then(P::abort).expect(P::turn.outcome == "cancelled" and P::runOwner == 0 and P::safety)
      .then(P::release).expect(measure == 0 and P::safety)

  run reachCrashTest =
    P::init.then(P::offer).then(P::start).then(P::calls).then(P::launch)
      .expect(P::runOwner == 1)
      .then(P::crash)
      .expect(P::turn.outcome == "error" and P::turn.errSignalled and P::runOwner == 0 and P::safety)
      .then(P::release).expect(measure == 0 and P::safety)

  // The dropped body resumes under a fresh holder. Its fenced calls change
  // nothing, but its event is still emitted.
  run reachDropFreshHolderTest =
    P::init.then(P::offer).then(P::start).then(P::calls).then(P::launch).then(P::drop)
      .expect(not(P::lease.body) and P::late == 1 and P::lateHid == 1 and measure == 0 and P::safety)
      .then(P::offer).then(P::start)
      .expect(P::lease.hid == 2 and P::turn.turnOpen and P::safety)
      .then(P::lateFenced)
      .expect(P::fenced and P::lease.body and P::lease.hid == 2 and not(P::lease.cancel) and P::safety)
      .then(P::lateFinish)
      .expect(P::emitted and P::lease.body and P::turn.turnOpen and P::late == 0 and P::safety)

  run reachStaleTest =
    P::init.then(P::offer).then(P::start).then(P::finish).then(P::closeTurn).then(P::release)
      .then(P::offer).then(P::start).then(P::stale(1))
      .expect(P::fenced and P::lease.body and P::lease.hid == 2 and not(P::lease.cancel) and P::safety)
}

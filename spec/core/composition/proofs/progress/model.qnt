// Milestone 5 (docs/core-refinement.md): recheck the release rank of
// ./model with the exits of exits_test.fnl and failure_test.fnl.
//
// The holder state is (lease, turn, runOwner) as in ../../model and is ranked by
// C::rank. Two changes extend the rank to calls and cancellation:
// - a reply budget pays for each provider reply that issues calls, so
//   `calls` (rank 3 -> 5) lowers 11*budget + 2*rank;
// - accepting a cancel lowers the measure by one, so it is not a stutter.
// Exits: failed spawn (acquire without a running turn, then release),
// normal close, cancel/abort, non-cancel crash (close "error", children
// unwound), forced drop, and stale or late calls fenced on old holder ids.
// A forced drop releases from outside and abandons the turn contract.
// The abandoned body stays suspended and may resume after a fresh holder
// acquires. Its fenced calls must be no-ops, but its emission is unconstrained.
module progress {
  import leaseAbstract.* from "../../../tasks/proofs/lease/model"
  import turnAbstract.* from "../../../turn/abstract"
  import composition as C from "../../model"

  pure val REPLIES = 2
  var lease: Lease
  var turn: Abs
  var runOwner: int
  var budget: int     // provider replies with calls left in this turn
  var late: int       // 1 while an abandoned body may still resume
  var lateHid: int    // its holder id
  var emitted: bool   // it emitted an unfenced effect
  var valid: bool
  var descends: bool
  var fenced: bool

  pure def measure(l: Lease, t: Abs, r: int, b: int): int =
    if (not(l.body)) 0 else 11 * b + 2 * C::rank(l, t, r) - (if (l.cancel) 1 else 0)
  // What the rank observes. Request flags may change freely.
  pure def held(l: Lease, t: Abs, r: int): (Lease, Abs, int) =
    ({ ...l, startReq: false, exReq: false }, t, r)
  pure def fencedRelease(l: Lease, h: int): Lease = if (h == l.hid) leaseRelease(l) else l

  // Guards of the orderly exits. A held body always has one of them enabled.
  pure def gRelease(l: Lease, t: Abs, r: int): bool = l.body and not(t.turnOpen)
  pure def gAbort(l: Lease, t: Abs, r: int): bool = l.cancel and t.turnOpen
  pure def gFinish(l: Lease, t: Abs, r: int): bool = t.turnOpen and t.awaiting and not(l.cancel)
  pure def gClose(l: Lease, t: Abs, r: int): bool =
    t.turnOpen and not(t.awaiting) and t.open == NONE and not(l.cancel)
  pure def gLaunch(l: Lease, t: Abs, r: int): bool = t.open != NONE and r == 0 and not(l.cancel)
  pure def gCommit(l: Lease, t: Abs, r: int): bool = r != 0 and not(l.cancel)
  pure def orderly(l: Lease, t: Abs, r: int): bool = or {
    gRelease(l, t, r), gAbort(l, t, r), gFinish(l, t, r),
    gClose(l, t, r), gLaunch(l, t, r), gCommit(l, t, r),
  }
  pure def closed(t: Abs, outcome: str): Abs =
    { ...t, open: NONE, turnOpen: false, awaiting: (t.awaiting or t.open != NONE), outcome: outcome,
      errSignalled: (t.errSignalled or outcome == "error") }

  action init = all {
    lease' = leaseInit, turn' = absInit, runOwner' = 0, budget' = 0, late' = 0, lateHid' = 0,
    emitted' = false, valid' = true, descends' = true, fenced' = true,
  }
  action move(l: Lease, t: Abs, r: int, b: int, lt: int, lh: int, em: bool,
              abandon: bool, fe: bool): bool = all {
    lease' = l, turn' = t, runOwner' = r, budget' = b, late' = lt, lateHid' = lh, emitted' = em,
    valid' = (leaseNext(lease, l) and (abandon or absNext(turn, t))),
    descends' = (lease.body implies ((held(l, t, r) == held(lease, turn, runOwner) and b == budget)
                 or measure(l, t, r, b) < measure(lease, turn, runOwner, budget))),
    fenced' = fe,
  }
  action go(l: Lease, t: Abs, r: int, b: int): bool =
    move(l, t, r, b, late, lateHid, emitted, false, true)
  action same(fe: bool): bool = move(lease, turn, runOwner, budget, late, lateHid, emitted, false, fe)

  action offer = all {
    not(lease.body), not(lease.startReq), not(lease.exReq), lease.n < 2,
    go(leaseSetStartReq(lease, true), turn, 0, budget),
  }
  action requestJob = all { not(lease.exReq), go(leaseRequestExclusive(lease), turn, runOwner, budget) }
  action start = all {
    lease.startReq, not(lease.body), lease.n < 2, lease.hid < 3,
    go(leaseStartTurn(lease), { ...absInit, turnOpen: true, awaiting: true, replies: turn.replies }, 0, REPLIES),
  }
  // Adoption fails: the request and holder id are consumed, no turn opens.
  action spawnFail = all {
    lease.startReq, not(lease.body), lease.n < 2, lease.hid < 3, go(leaseStartTurn(lease), turn, 0, 0),
  }
  action exclusive = all {
    lease.exReq, not(lease.body), not(lease.startReq), lease.hid < 3,
    go(leaseStartExclusive(lease), turn, 0, 0),
  }
  action calls = all {
    gFinish(lease, turn, runOwner), budget > 0,
    go(lease, { ...turn, open: [1, 2], awaiting: false, replies: not(turn.replies) }, 0, budget - 1),
  }
  action finish = all {
    gFinish(lease, turn, runOwner),
    go(lease, { ...turn, awaiting: false, replies: not(turn.replies) }, 0, budget),
  }
  action launch = all { gLaunch(lease, turn, runOwner), go(lease, turn, lease.hid, budget) }
  action commit = all {
    gCommit(lease, turn, runOwner), go(lease, { ...turn, open: NONE, awaiting: true }, 0, budget),
  }
  action closeTurn = all {
    gClose(lease, turn, runOwner), go(lease, { ...turn, turnOpen: false, outcome: "ok" }, 0, budget),
  }
  action cancel = all {
    lease.body, not(lease.cancel), go(leaseCancel(lease, lease.hid), turn, runOwner, budget),
  }
  action abort = all { gAbort(lease, turn, runOwner), go(lease, closed(turn, "cancelled"), 0, budget) }
  // A parent exception without cancel unwinds the children.
  action crash = all {
    turn.turnOpen, not(lease.cancel), go(lease, closed(turn, "error"), 0, budget),
  }
  action release = all { gRelease(lease, turn, runOwner), go(leaseRelease(lease), turn, 0, budget) }
  // drop-current!: release from outside. The body stays suspended (A1).
  action drop = all {
    lease.body, late == 0,
    move(leaseRelease(lease), absInit, 0, 0, 1, lease.hid, emitted, true, true),
  }
  action stale(h: int): bool = all {
    h >= 1, h < lease.hid,
    val l = fencedRelease(leaseCancel(lease, h), h)
    move(l, turn, runOwner, budget, late, lateHid, emitted, false, l == lease),
  }
  // The abandoned body resumes and calls cancel!/release! with its own id (A2).
  action lateFenced = all {
    late == 1,
    val l = fencedRelease(leaseCancel(lease, lateHid), lateHid)
    move(l, turn, runOwner, budget, late, lateHid, emitted, false, l == lease),
  }
  // It emits an unfenced event and completes (A3).
  action lateFinish = all {
    late == 1, move(lease, turn, runOwner, budget, 0, lateHid, true, false, true),
  }
  action step = {
    nondet h = 1.to(3).oneOf()
    any {
      offer, requestJob, start, spawnFail, exclusive, calls, finish, launch, commit,
      closeTurn, cancel, abort, crash, release, drop, stale(h), lateFenced, lateFinish,
      all { not(lease.body), same(true) },
    }
  }

  val releaseDescends = descends and (lease.body == (measure(lease, turn, runOwner, budget) > 0))
  val exitEnabled = lease.body implies orderly(lease, turn, runOwner)
  val staleFenced = fenced
  val batchOwned = runOwner != 0 implies
    (runOwner == lease.hid and turn.turnOpen and turn.open != NONE)
  val freshHolder = late == 1 implies
    (lateHid <= lease.hid and (lateHid == lease.hid implies not(lease.body)))
  val refines = valid and leaseInv(lease) and absInv(turn)
  val safety = and { releaseDescends, exitEnabled, staleFenced, batchOwned, freshHolder, refines }

  pure val TURNS = tuples(Set(NONE, [1, 2]), Bool, Bool, Bool, Set("none", "ok", "cancelled", "error"), Bool)
    .map(t => { open: t._1, turnOpen: t._2, awaiting: t._3, replies: t._4, outcome: t._5, errSignalled: t._6 })
  val inductiveInv = and {
    lease.in(C::LEASES), turn.in(TURNS), runOwner.in(0.to(3)), budget.in(0.to(REPLIES)),
    late.in(0.to(1)), lateHid.in(0.to(3)), emitted.in(Bool),
    valid.in(Bool), descends.in(Bool), fenced.in(Bool),
    safety,
    lease.n <= lease.hid,
    not(lease.body) implies not(turn.turnOpen),
    turn.turnOpen implies lease.kind == "turn",
  }
}

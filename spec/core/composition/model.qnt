// A mailbox turn with a two-call parallel reply. Hide child resumes between
// parent yields, but compute their effects with the real batch contract.
module composition {
  import leaseAbstract.* from "../tasks/proofs/lease/model"
  import turnAbstract.* from "../turn/abstract"
  import batchMachine as B from "../batch/machine"

  var lease: Lease
  var turn: Abs
  var owner: int       // captured holder of the open agent step
  var runOwner: int    // captured at launch, zero outside the run
  var queued: bool     // request one exclusive job per scenario
  var valid: bool
  var fenced: bool
  var launchOk: bool
  var deliveryOk: bool
  var descends: bool

  // Once the provider stops issuing new calls, every change to the agent,
  // batch or body lowers this rank. Requests and stale inputs can stutter.
  pure def rank(l: Lease, t: Abs, r: int): int =
    if (not(l.body)) 0
    else if (not(t.turnOpen)) 1
    else if (t.open != NONE) (if (r == 0) 5 else 4)
    else if (t.awaiting) 3 else 2

  // Both tools yield twice. The first launch round leaves both suspended.
  // Cut the child trace at the parent's yield and commit. witnesses.qnt
  // computes all three summaries from B::transition (both cancellation values).
  pure val paused = B::st("yield", 2, 2, 3, 2, 0, 0, "none")
  pure def settled(cancel: bool): B::M =
    if (cancel) B::st("commit", 2, 2, 3, 0, 2, 0, "cancel")
    else B::st("commit", 2, 2, 3, 0, 2, 2, "none")

  action init = all {
    lease' = leaseInit, turn' = absInit, owner' = 0, runOwner' = 0,
    queued' = false, valid' = true, fenced' = true, launchOk' = true, deliveryOk' = true,
    descends' = true,
  }

  action move(l: Lease, t: Abs, o: int, r: int, unchanged: bool): bool = all {
    lease' = l, turn' = t, owner' = o, runOwner' = r,
    queued' = (queued or l.exReq),
    valid' = (leaseNext(lease, l) and absNext(turn, t)),
    fenced' = unchanged,
    descends' = ((lease.body and (lease.body != l.body or turn != t or runOwner != r)
                  and not(turn.awaiting and t.open != NONE)) implies
                 rank(l, t, r) < rank(lease, turn, runOwner)),
    launchOk' = ((runOwner == 0 and r != 0) implies not(lease.cancel)),
    deliveryOk' = ((runOwner != 0 and r == 0) implies
      (runOwner == owner and owner == lease.hid and settled(lease.cancel).phase == "commit"
       and (if (lease.cancel) t.outcome == "cancelled" else settled(false).last == 2 and answer(turn, t)))),
  }

  action schedule(l: Lease): bool = move(l, turn, owner, runOwner, true)
  action offer = all {
    not(lease.body), not(lease.startReq), not(lease.exReq), lease.n < 2,
    schedule(leaseSetStartReq(lease, true)),
  }
  action start = all {
    lease.startReq, not(lease.body),
    move(leaseStartTurn(lease), { ...absInit, turnOpen: true, awaiting: true, replies: turn.replies },
         lease.hid + 1, 0, true),
  }
  action requestJob = all {
    turn.turnOpen, not(queued), schedule(leaseRequestExclusive(lease)),
  }
  action exclusive = all {
    lease.exReq, not(lease.body), not(lease.startReq),
    schedule(leaseStartExclusive(lease)),
  }
  action release = all {
    lease.body, not(turn.turnOpen), schedule(leaseRelease(lease)),
  }
  action stale = all {
    lease.body, lease.hid > 1,
    val old = lease.hid - 1
    val afterCancel = leaseCancel(lease, old)
    val afterRelease = if (old == lease.hid) leaseRelease(afterCancel) else afterCancel
    move(afterRelease, turn, owner, runOwner, afterRelease == lease),
  }
  action cancel = all {
    turn.open != NONE, not(lease.cancel), schedule(leaseCancel(lease, owner)),
  }
  action calls = all {
    turn.turnOpen, turn.awaiting, not(lease.cancel),
    move(lease, { ...turn, open: [1, 2], awaiting: false, replies: not(turn.replies) }, owner, 0, true),
  }
  action launch = all {
    turn.open != NONE, runOwner == 0, not(lease.cancel),
    move(lease, turn, owner, lease.hid, true),
  }
  action commit = all {
    runOwner != 0, not(lease.cancel),
    move(lease, { ...turn, open: NONE, awaiting: true }, owner, 0, true),
  }
  action abort = all {
    lease.cancel, turn.turnOpen,
    move(lease, { ...turn, open: NONE, turnOpen: false, awaiting: true, outcome: "cancelled" }, 0, 0, true),
  }
  action finish = all {
    turn.turnOpen, turn.awaiting, not(lease.cancel),
    move(lease, { ...turn, awaiting: false, replies: not(turn.replies) }, owner, 0, true),
  }
  action closeTurn = all {
    turn.turnOpen, not(turn.awaiting), turn.open == NONE,
    move(lease, { ...turn, turnOpen: false, outcome: "ok" }, 0, 0, true),
  }
  action step = any {
    offer, start, requestJob, exclusive, release, stale, cancel, calls, launch,
    commit, abort, finish, closeTurn,
    all { not(lease.body), lease.n == 2, not(lease.exReq), schedule(lease) },
  }

  val turnRequiresHolder = turn.turnOpen implies (lease.kind == "turn" and owner == lease.hid)
  val batchRequiresTurn = runOwner != 0 implies
    (turn.turnOpen and turn.open == [1, 2] and paused.phase == "yield" and paused.active == 2)
  val exclusiveIsolation = lease.kind == "exclusive" implies (not(turn.turnOpen) and runOwner == 0)
  val ownershipConsistent = (runOwner == 0 or runOwner == owner) and deliveryOk
  val cancelSafe = launchOk and fenced
  val releaseRank = descends and (lease.body == (rank(lease, turn, runOwner) > 0))
  val refinesComponents = valid and leaseInv(lease) and absInv(turn)
  val safety = and { turnRequiresHolder, batchRequiresTurn, exclusiveIsolation,
                     ownershipConsistent, cancelSafe, refinesComponents, releaseRank }

  // A finite strengthening for induction, including arbitrary numbers of
  // replies, stale inputs and batches between acquisition and release.
  pure val LEASES = tuples(LEASE_KINDS, 0.to(2), 0.to(3), Bool, Bool, Bool).map(t =>
    { kind: t._1, n: t._2, hid: t._3, body: t._1 != "none", cancel: t._4, startReq: t._5, exReq: t._6 })
  pure val TURNS = tuples(Set(NONE, [1, 2]), Bool, Bool, Bool, Set("none", "ok", "cancelled")).map(t =>
    { open: t._1, turnOpen: t._2, awaiting: t._3, replies: t._4, outcome: t._5, errSignalled: false })

  val inductiveInv = and {
    lease.in(LEASES), turn.in(TURNS),
    owner.in(0.to(3)), runOwner.in(0.to(3)), queued.in(Bool),
    valid.in(Bool), fenced.in(Bool), launchOk.in(Bool), deliveryOk.in(Bool), descends.in(Bool),
    safety,
    lease.hid == lease.n + (if (queued and not(lease.exReq)) 1 else 0),
    lease.exReq implies queued,
    lease.startReq implies (not(lease.body) and lease.n < 2 and not(lease.exReq)),
    lease.kind == "exclusive" implies (queued and not(lease.exReq)),
    lease.cancel implies (turn.open != NONE or not(turn.turnOpen)),
    not(turn.turnOpen) implies owner == 0,
  }
}

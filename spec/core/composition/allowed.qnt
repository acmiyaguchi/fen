// An independent relation for the visible steps of the two-call joint
// lifecycle in ./model.qnt. allowed(a, i, b, e) holds when a concrete step
// from projection a on input class i may reach projection b while emitting
// the ordered visible effects e. It restates the contract from the
// observation table in docs/core-refinement.md rather than reusing the model
// or the runtime. Pure definitions and no imports, so a driver can check
// ground claims through spec/core/observations.fnl.
module allowed {
  // holder: "none" | "turn" | "exclusive"; hid: last holder id; n: turn number.
  // owner: holder id of the open turn, 0 when closed. calls: outstanding calls
  // of the open reply, 0 or 2. runOwner: holder id captured at launch, 0
  // outside the run. outcome: "none" | "ok" | "cancelled" for the last turn.
  type V = {
    holder: str, hid: int, n: int, cancel: bool, startReq: bool, exReq: bool,
    owner: int, turnOpen: bool, awaiting: bool, calls: int, runOwner: int, outcome: str,
  }
  // kind: an input class. id: the holder identity the input carries, the
  // cancel target or the holder a reply, launch or commit is attributed to.
  // Inputs without an identity pass 0.
  type In = { kind: str, id: int }

  pure def vis(holder: str, hid: int, n: int, cancel: bool, startReq: bool, exReq: bool,
               owner: int, turnOpen: bool, awaiting: bool, calls: int, runOwner: int,
               outcome: str): V =
    { holder: holder, hid: hid, n: n, cancel: cancel, startReq: startReq, exReq: exReq,
      owner: owner, turnOpen: turnOpen, awaiting: awaiting, calls: calls,
      runOwner: runOwner, outcome: outcome }
  pure def inp(kind: str, id: int): In = { kind: kind, id: id }

  pure val HOLDERS = Set("none", "turn", "exclusive")
  pure val OUTCOMES = Set("none", "ok", "cancelled")
  // The single effect each enabled input emits; commit and abort are below.
  pure val EFFECT = Map(
    "offer" -> "offered", "start" -> "started", "request" -> "requested",
    "exclusive" -> "exclusive", "cancel" -> "cancelAck", "reply" -> "calls",
    "answer" -> "answer", "launch" -> "launched", "close" -> "closed",
    "release" -> "released")
  pure val INPUTS = EFFECT.keys().union(Set("commit", "abort", "tick"))

  // A projection the lifecycle can show at a boundary.
  pure def wf(a: V): bool = and {
    HOLDERS.contains(a.holder), OUTCOMES.contains(a.outcome),
    a.n >= 0, a.hid >= a.n, a.calls == 0 or a.calls == 2,
    a.cancel implies a.holder != "none",
    a.startReq implies a.holder == "none",
    a.turnOpen implies (a.holder == "turn" and a.owner == a.hid and a.n >= 1
                        and a.outcome == "none"),
    not(a.turnOpen) implies (a.owner == 0 and a.calls == 0 and not(a.awaiting)),
    a.calls == 2 implies not(a.awaiting),
    a.runOwner == 0 or (a.runOwner == a.owner and a.calls == 2),
  }

  // When each input class must take its edge. Anything else is refused.
  pure def permitted(a: V, i: In): bool =
    if (i.kind == "offer") a.holder == "none" and not(a.startReq) and not(a.exReq)
    else if (i.kind == "start") a.holder == "none" and a.startReq
    else if (i.kind == "request") not(a.exReq)
    else if (i.kind == "exclusive") a.holder == "none" and a.exReq and not(a.startReq)
    else if (i.kind == "cancel") a.holder != "none" and i.id == a.hid
    else if (i.kind == "reply" or i.kind == "answer")
      a.turnOpen and a.awaiting and not(a.cancel) and i.id == a.owner
    else if (i.kind == "launch")
      a.calls == 2 and a.runOwner == 0 and not(a.cancel) and i.id == a.owner
    else if (i.kind == "commit") a.runOwner != 0 and not(a.cancel) and i.id == a.runOwner
    else if (i.kind == "abort") a.cancel and a.turnOpen
    else if (i.kind == "close") a.turnOpen and not(a.awaiting) and a.calls == 0
    else if (i.kind == "release") a.holder != "none" and not(a.turnOpen) and i.id == a.hid
    else false

  pure def post(a: V, k: str): V =
    if (k == "offer") { ...a, startReq: true }
    else if (k == "start")
      { ...a, holder: "turn", n: a.n + 1, hid: a.hid + 1, cancel: false, startReq: false,
        owner: a.hid + 1, turnOpen: true, awaiting: true, calls: 0, runOwner: 0,
        outcome: "none" }
    else if (k == "request") { ...a, exReq: true }
    else if (k == "exclusive") { ...a, holder: "exclusive", hid: a.hid + 1, cancel: false, exReq: false }
    else if (k == "cancel") { ...a, cancel: true }
    else if (k == "reply") { ...a, awaiting: false, calls: 2 }
    else if (k == "answer") { ...a, awaiting: false }
    else if (k == "launch") { ...a, runOwner: a.owner }
    else if (k == "commit") { ...a, calls: 0, runOwner: 0, awaiting: true }
    else if (k == "abort")
      { ...a, turnOpen: false, awaiting: false, calls: 0, runOwner: 0, owner: 0,
        outcome: "cancelled" }
    else if (k == "close") { ...a, turnOpen: false, owner: 0, outcome: "ok" }
    else if (k == "release") { ...a, holder: "none", cancel: false }
    else a

  // Abort settles each outstanding call once, in call order, then reports.
  // A call that never launched cannot have a real result.
  pure def unwound(launched: bool, e: List[str]): bool =
    if (e.length() != 3) false
    else and {
      e[0] == "cancelled:1" or (launched and e[0] == "result:1"),
      e[1] == "cancelled:2" or (launched and e[1] == "result:2"),
      e[2] == "aborted",
    }

  pure def emits(a: V, k: str, e: List[str]): bool =
    if (k == "commit") e == ["result:1", "result:2"]
    else if (k == "abort") (if (a.calls == 0) e == ["aborted"] else unwound(a.runOwner != 0, e))
    else e == [EFFECT.get(k)]

  // A stale cancellation emits a negative acknowledgement. A stale
  // release is silent, as is next-job while another holder owns the lease.
  pure def refused(a: V, i: In, b: V, e: List[str]): bool =
    b == a and (if (i.kind == "cancel") e == ["refused"] else e == [])

  pure def allowed(a: V, i: In, b: V, e: List[str]): bool = and {
    wf(a), wf(b), INPUTS.contains(i.kind),
    if (i.kind == "tick") b == a and e == []
    else if (permitted(a, i)) b == post(a, i.kind) and emits(a, i.kind, e)
    else if (i.kind == "offer") b == a and e == ["refused"]
    else refused(a, i, b, e),
  }

  // ---- Witnesses: one allowed edge and the forbidden neighbours per class ----
  pure val idle = vis("none", 0, 0, false, false, false, 0, false, false, 0, 0, "none")
  pure val offered = { ...idle, startReq: true }
  pure val turn1 = vis("turn", 1, 1, false, false, false, 1, true, true, 0, 0, "none")
  pure val batch = { ...turn1, awaiting: false, calls: 2 }
  pure val running = { ...batch, runOwner: 1 }
  pure val answered = { ...turn1, awaiting: false }
  pure val closed = { ...answered, turnOpen: false, owner: 0, outcome: "ok" }
  pure val killed = { ...running, cancel: true }

  run startTest = assert(and {
    allowed(offered, inp("start", 0), turn1, ["started"]),
    not(allowed(offered, inp("start", 0), offered, ["refused"])),
    not(allowed(offered, inp("start", 0), turn1, [])),
  })
  run busyStartTest = assert(and {
    allowed(turn1, inp("start", 0), turn1, []),
    not(allowed(turn1, inp("start", 0), { ...turn1, n: 2, hid: 2, owner: 2 }, ["started"])),
    not(allowed({ ...idle, holder: "exclusive", hid: 1, startReq: false, exReq: false },
                inp("exclusive", 0), { ...idle, holder: "exclusive", hid: 2 }, ["exclusive"])),
  })
  run cancelTest = assert(and {
    allowed(running, inp("cancel", 1), killed, ["cancelAck"]),
    allowed(killed, inp("cancel", 1), killed, ["cancelAck"]),
    not(allowed(killed, inp("cancel", 1), killed, [])),
    not(allowed({ ...batch, cancel: true }, inp("launch", 1), { ...killed }, ["launched"])),
    not(allowed(killed, inp("commit", 1), { ...turn1, cancel: true }, ["result:1", "result:2"])),
  })
  run staleTest = assert(and {
    allowed(running, inp("cancel", 0), running, ["refused"]),
    not(allowed(running, inp("cancel", 0), running, [])),
    allowed(closed, inp("release", 0), closed, []),
    not(allowed(closed, inp("release", 0), { ...closed, holder: "none" }, ["released"])),
    not(allowed(running, inp("cancel", 0), killed, ["cancelAck"])),
    allowed(closed, inp("reply", 1), closed, []),
    not(allowed(closed, inp("reply", 1), { ...closed, calls: 2 }, ["calls"])),
  })
  run ownershipTest = assert(and {
    allowed(running, inp("commit", 1), turn1, ["result:1", "result:2"]),
    not(allowed(running, inp("commit", 0), turn1, ["result:1", "result:2"])),
    not(allowed(running, inp("commit", 1), turn1, ["result:2", "result:1"])),
    not(allowed(running, inp("commit", 1), turn1, ["result:1", "result:1"])),
    not(allowed(running, inp("commit", 1), turn1, ["result:1"])),
    not(allowed(batch, inp("launch", 0), { ...batch, runOwner: 0 }, ["launched"])),
  })
  run abortTest = assert(and {
    allowed(killed, inp("abort", 0), { ...closed, cancel: true, outcome: "cancelled" },
            ["cancelled:1", "result:2", "aborted"]),
    not(allowed({ ...batch, cancel: true }, inp("abort", 0),
                { ...closed, cancel: true, outcome: "cancelled" }, ["result:1", "cancelled:2", "aborted"])),
    not(allowed(killed, inp("abort", 0), { ...closed, cancel: true, outcome: "cancelled" }, ["aborted"])),
  })
  run closeVsReleaseTest = assert(and {
    allowed(answered, inp("close", 0), closed, ["closed"]),
    allowed(closed, inp("release", 1), { ...closed, holder: "none" }, ["released"]),
    not(allowed(answered, inp("release", 0), { ...answered, holder: "none" }, ["released"])),
    not(allowed(answered, inp("close", 0), { ...closed, holder: "none" }, ["closed", "released"])),
    not(allowed(batch, inp("close", 0), { ...closed }, ["closed"])),
  })
  run silentTest = assert(and {
    allowed(running, inp("tick", 0), running, []),
    not(allowed(running, inp("tick", 0), running, ["refused"])),
    not(allowed(running, inp("tick", 0), turn1, [])),
    not(allowed(batch, inp("launch", 1), running, [])),
    not(allowed(idle, inp("bogus", 0), idle, [])),
  })
}

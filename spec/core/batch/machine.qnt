// The batch machine: decisions for one parallel run, over counters only.
// The runtime owns the coroutines and the task table, performs each command
// named by `phase`, and reports what happened as the next input.
// Pure definitions only, so conformance tests can check claims against this file alone.
//
// Commands: launch task `next`; resume every live child once, reporting each,
// then `round`; yield the parent; cancel every live child, reporting each,
// then `round`; commit results 1..last in call order, then return or re-raise.
// Tasks are numbered from 1 in call order.
module batchMachine {
  // unwind: "none", or "cancel" or "error", whichever happened first.
  type M = { phase: str, n: int, cap: int, next: int, active: int,
             completed: int, last: int, unwind: str }
  // kind: "launched" | "resumed" | "round" | "yielded" | "unwound".
  // outcome of one resume: "suspended" | "ok" | "nil" | "failed" | "cancelled".
  type In = { kind: str, index: int, outcome: str, unwind: str }

  pure def initial(n: int, cap: int): M =
    { phase: "launch", n: n, cap: cap, next: 1, active: 0, completed: 0, last: 0,
      unwind: "none" }

  pure def launched(o: str): In = { kind: "launched", index: 0, outcome: o, unwind: "none" }
  pure def resumed(i: int, o: str): In = { kind: "resumed", index: i, outcome: o, unwind: "none" }
  pure val round: In = { kind: "round", index: 0, outcome: "none", unwind: "none" }
  pure val yielded: In = { kind: "yielded", index: 0, outcome: "none", unwind: "none" }
  pure def unwound(u: str): In = { kind: "unwound", index: 0, outcome: "none", unwind: u }

  // A child that ended leaves the active set. A child that finished on its
  // own (not by cancellation) may extend the committed prefix. A child that
  // raised cancellation unwinds the run, unless something unwound it first.
  pure def finish(m: M, i: int, o: str): M =
    if (o == "suspended") m
    else { ...m, active: m.active - 1, completed: m.completed + 1,
           last: if (o != "cancelled" and i > m.last) i else m.last,
           unwind: if (o == "cancelled" and m.unwind == "none") "cancel" else m.unwind }

  pure def afterLaunch(m: M): str =
    if (m.unwind != "none") "cancel"
    else if (m.active < m.cap and m.next <= m.n) "launch"
    else if (m.completed < m.n) "resume"
    else "commit"

  pure def afterRound(m: M): str =
    if (m.unwind != "none") "cancel"
    else if (m.completed == m.n) "commit"
    else "yield"

  pure def afterYield(m: M): str =
    if (m.active < m.cap and m.next <= m.n) "launch" else "resume"

  // An input the phase does not accept leaves phase "invalid"; Fennel raises.
  pure def transition(m: M, x: In): M =
    if (m.phase == "launch" and x.kind == "launched") {
      val f = finish({ ...m, next: m.next + 1, active: m.active + 1 }, m.next, x.outcome)
      { ...f, phase: afterLaunch(f) }
    }
    else if ((m.phase == "resume" or m.phase == "cancel") and x.kind == "resumed")
      finish(m, x.index, x.outcome)
    else if (m.phase == "resume" and x.kind == "round") { ...m, phase: afterRound(m) }
    else if (m.phase == "cancel" and x.kind == "round") { ...m, phase: "commit" }
    else if (m.phase == "yield" and x.kind == "yielded") { ...m, phase: afterYield(m) }
    else if (m.phase == "yield" and x.kind == "unwound")
      { ...m, unwind: x.unwind, phase: "cancel" }
    else { ...m, phase: "invalid" }

  // The result committed for one task depends only on how that task ended and
  // why the run unwound. "abandoned" is a child that yielded again after being
  // cancelled; "pending" was never launched.
  pure def settle(o: str, unwind: str): str =
    if (o == "ok") "result"
    else if (o == "failed") "failure"
    else if (o == "nil") "nil-failure"
    else if (unwind == "cancel") "cancelled"
    else "interrupted"
}

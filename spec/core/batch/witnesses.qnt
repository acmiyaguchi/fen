module witnesses {
  import batchPlan.* from "./plan"
  import batchMachine.* from "./machine"

  pure def safe(whole: int): Call = { safe: true, conflict: false, raw: { pos: true, whole: whole } }
  pure val serial: Call = { safe: false, conflict: false, raw: { pos: false, whole: 0 } }
  pure val invalid: Call = { safe: true, conflict: false, raw: { pos: false, whole: 0 } }
  pure val conflicting: Call = { ...safe(2), conflict: true }

  run reachMixedCapsTest =
    assert(plan(true, [safe(8), safe(2), safe(8)]) ==
           [{ start: 0, stop: 3, parallel: true, cap: 2 }])

  run reachSerialBarrierTest =
    assert(plan(true, [safe(2), serial, safe(8)]) == [
      { start: 0, stop: 1, parallel: true, cap: 2 },
      { start: 1, stop: 2, parallel: false, cap: 1 },
      { start: 2, stop: 3, parallel: true, cap: 8 },
    ])

  run reachConflictBarrierTest =
    assert(plan(true, [safe(1), conflicting, safe(8)]) == [
      { start: 0, stop: 1, parallel: true, cap: 1 },
      { start: 1, stop: 2, parallel: false, cap: 1 },
      { start: 2, stop: 3, parallel: true, cap: 8 },
    ])

  run reachFractionalCapTest =
    assert(plan(true, [safe(0), safe(2)]) == [{ start: 0, stop: 2, parallel: true, cap: 1 }])

  run reachInvalidCapTest =
    assert(plan(true, [invalid, safe(8)]) == [{ start: 0, stop: 2, parallel: true, cap: DEFAULT }])

  run reachNonCooperativeTest =
    assert(plan(false, [safe(2), safe(2)]) == [
      { start: 0, stop: 1, parallel: false, cap: 1 },
      { start: 1, stop: 2, parallel: false, cap: 1 },
    ])

  // ---- batch machine traces ----

  pure def drive(m: M, xs: List[In]): M = xs.foldl(m, (s, x) => transition(s, x))

  // Task 2 finishes before task 1 and task 3 launches only when a slot frees.
  run reachOutOfOrderTest = {
    val m = drive(initial(3, 2), [
      launched("suspended"), launched("suspended"),
      resumed(1, "suspended"), resumed(2, "ok"), round, yielded,
      launched("ok"), resumed(1, "ok"), round])
    assert(m.phase == "commit" and m.last == 3 and m.unwind == "none" and m.active == 0)
  }

  // A cancel at the parent's yield: task 1 finishes during cancellation and
  // keeps its result; task 2 yields again and is left for close-turn.
  run reachCancelKeepsFinishedTest = {
    val m = drive(initial(2, 2), [
      launched("suspended"), launched("suspended"),
      resumed(1, "suspended"), resumed(2, "suspended"), round,
      unwound("cancel"), resumed(1, "ok"), resumed(2, "suspended"), round])
    assert(all {
      m.phase == "commit", m.last == 1, m.unwind == "cancel",
      settle("ok", m.unwind) == "result", settle("abandoned", m.unwind) == "cancelled",
    })
  }

  // With cap 1 the second task launches only after the first finishes.
  run reachCapOneTest = {
    val m = drive(initial(2, 1), [launched("suspended")])
    assert(m.phase == "resume" and m.next == 2 and
           drive(m, [resumed(1, "ok"), round, yielded]).phase == "launch")
  }

  // A child that raises cancellation itself unwinds the run before others launch.
  run reachSelfCancelTest = {
    val m = drive(initial(2, 2), [launched("cancelled"), round])
    assert(m.phase == "commit" and m.last == 0 and m.unwind == "cancel" and m.next == 2)
  }

  // An error at the parent's yield interrupts the unfinished tasks before last.
  run reachErrorInterruptsTest = {
    val m = drive(initial(2, 2), [
      launched("suspended"), launched("suspended"),
      resumed(1, "suspended"), resumed(2, "failed"), round,
      unwound("error"), resumed(1, "cancelled"), round])
    assert(m.phase == "commit" and m.last == 2 and m.unwind == "error" and
           settle("cancelled", m.unwind) == "interrupted" and
           settle("failed", m.unwind) == "failure")
  }

  // A phase rejects an input it does not expect.
  run reachRejectTest =
    assert(transition(initial(1, 1), round).phase == "invalid")
}

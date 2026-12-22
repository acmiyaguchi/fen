module witnesses {
  import batchPlan.* from "./plan"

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
}

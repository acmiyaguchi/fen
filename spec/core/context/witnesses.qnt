module witnesses {
  import contextLaws.* from "./model"

  pure val user: Msg = { pos: 0, role: "user", stop: "stop", empty: false }
  pure val failed: Msg = { pos: 1, role: "assistant", stop: "error", empty: false }
  pure val marker: Msg = { pos: 2, role: "assistant", stop: "aborted", empty: true }
  pure val fragment: Msg = { ...marker, pos: 3, empty: false }

  run reachCancellationTest =
    assert(project([user, failed, marker, fragment]) == [user, fragment])

  run reachRepeatedTest =
    assert(project([user, marker, user]) == [user, user])
}

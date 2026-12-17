// One normal return from the runtime to the turn machine. The transcript
// contract in abstract.qnt separately covers partial batches and unwinds.
module turnPolicy {
  // Next command, tools disabled, refusal count, requests consumed.
  // Terminal decisions discard the counters and report their reason.
  type Decision = (str, bool, int, int)

  pure def finish(reason: str): Decision = (reason, false, 0, 0)

  pure def decide(phase: str, disabled: bool, refused: int, empty: bool,
                  stop: str, calls: bool, injected: bool): Decision =
    if (phase == "request") {
      val prior = if (injected) 0 else refused
      if (stop == "error") finish("provider")
      else if (stop == "aborted" or not(calls)) ("poll", disabled, prior, 1)
      else if (disabled) ("refuse", true, prior + 1, 1)
      else ("execute", false, 0, 1)
    } else if (phase == "poll" and not(injected)) finish("done")
    else if (phase == "refuse" and refused == 2) finish("repeated")
    else if (empty) finish("cap")
    else ("request", disabled, if (phase == "refuse") 1 else 0, 0)
}

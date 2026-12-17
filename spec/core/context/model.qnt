// Positions distinguish repeated messages with identical content.
// The model checks projection, independent of transcript protocol validity.
module contextLaws {
  type Msg = { pos: int, role: str, stop: str, empty: bool }

  pure def visible(m: Msg): bool =
    m.role != "assistant" or
      (m.stop != "error" and (m.stop != "aborted" or not(m.empty)))

  pure def project(ms: List[Msg]): List[Msg] =
    ms.select(m => visible(m))

  // Independent oracle for the exact ordered subsequence. Include every
  // non-assistant, normal reply and nonempty cancelled reply exactly once.
  pure def expected(ms: List[Msg]): List[Msg] =
    ms.foldl([], (out, m) =>
      if (m.role != "assistant" or m.stop == "stop" or
          (m.stop == "aborted" and not(m.empty))) out.append(m)
      else out)

  pure def at(i: int): Set[Msg] =
    Set("user", "assistant", "tool-result").map(r =>
      Set("stop", "error", "aborted").map(s =>
        Bool.map(e => { pos: i, role: r, stop: s, empty: e })
      ).flatten()
    ).flatten()

  var h: List[Msg]
  var cut: int

  action init = {
    nondet n = 0.to(4).oneOf()
    nondet k = 0.to(n).oneOf()
    nondet a = at(0).oneOf()
    nondet b = at(1).oneOf()
    nondet c = at(2).oneOf()
    nondet d = at(3).oneOf()
    all { h' = [a, b, c, d].slice(0, n), cut' = k }
  }

  action step = all { h' = h, cut' = cut }

  val exactSubsequence = project(h) == expected(h)
  val idempotent = project(project(h)) == project(h)
  val compositional =
    project(h) == project(h.slice(0, cut)).concat(project(h.slice(cut, h.length())))
}

// The batch planner as a projection from an ordered call list to runs.
// plan is the fold the runtime performs with the Fennel step `extend`.
// The laws are stated over the whole list, independently of the fold.
// Pure definitions only, so conformance tests can check claims against this file alone.
module batchPlan {
  pure val DEFAULT = 4

  // pos: the raw cap is a positive number; whole: its floor.
  // Absent, non-numeric, zero, negative and NaN caps all have pos false.
  type Raw = { pos: bool, whole: int }
  type Call = { safe: bool, conflict: bool, raw: Raw }
  // Positions start..stop-1 of the call list, in order.
  type Run = { start: int, stop: int, parallel: bool, cap: int }

  pure def norm(r: Raw): int =
    if (not(r.pos)) DEFAULT else if (r.whole < 1) 1 else r.whole

  pure def eligible(coop: bool, c: Call): bool =
    coop and c.safe and not(c.conflict)

  // The decision step. 0 means no parallel run is open.
  pure def extend(cap: int, coop: bool, c: Call): int =
    if (not(eligible(coop, c))) 0
    else if (cap == 0 or norm(c.raw) < cap) norm(c.raw)
    else cap

  pure def openCap(runs: List[Run]): int =
    if (runs.length() > 0 and runs[runs.length() - 1].parallel)
      runs[runs.length() - 1].cap
    else 0

  // Calls placed so far: runs always cover a prefix that starts at offset.
  pure def placed(runs: List[Run], offset: int): int =
    if (runs.length() == 0) 0 else runs[runs.length() - 1].stop - offset

  pure def place(coop: bool, offset: int, runs: List[Run], i: int, c: Call): List[Run] =
    if (extend(openCap(runs), coop, c) == 0)
      runs.append({ start: offset + i, stop: offset + i + 1, parallel: false, cap: 1 })
    else if (openCap(runs) == 0)
      runs.append({ start: offset + i, stop: offset + i + 1, parallel: true,
                    cap: extend(0, coop, c) })
    else
      runs.replaceAt(runs.length() - 1,
        { ...runs[runs.length() - 1], stop: offset + i + 1,
          cap: extend(openCap(runs), coop, c) })

  pure def planFrom(coop: bool, cs: List[Call], offset: int): List[Run] =
    cs.foldl([], (runs, c) => place(coop, offset, runs, placed(runs, offset), c))

  pure def plan(coop: bool, cs: List[Call]): List[Run] = planFrom(coop, cs, 0)

  // What execution can observe of a run: its positions and how many of its
  // calls run at once when every call yields before finishing. A parallel run
  // of one call looks like a serial call.
  pure def widths(runs: List[Run]): List[(int, int, int)] =
    runs.foldl([], (out, r) => out.append((r.start, r.stop,
      if (not(r.parallel)) 1
      else if (r.cap < r.stop - r.start) r.cap
      else r.stop - r.start)))

  pure val RAWS: Set[Raw] = Set(
    { pos: false, whole: 0 },  // absent or invalid: the default
    { pos: true, whole: 0 },   // a positive fraction below one
    { pos: true, whole: 1 },
    { pos: true, whole: 2 },
    { pos: true, whole: 8 })   // above the default

  pure val CALLS: Set[Call] =
    Bool.map(s => Bool.map(c => RAWS.map(r => { safe: s, conflict: c, raw: r }))
      .flatten()).flatten()

  // Quantifier domains with constant bounds; MAX is the longest list checked.
  pure val MAX = 4
  pure val POS = 0.to(MAX - 1)
  pure def within(r: Run, k: int): bool = r.start <= k and k < r.stop

  // Independent oracles for the laws, so a wrong planner rule cannot weaken them.
  pure def concurrent(y: bool, c: Call): bool = y and c.safe and not(c.conflict)
  pure def limit(r: Raw): int =
    if (r.pos and r.whole >= 1) r.whole else if (r.pos) 1 else DEFAULT

  // Joining the runs gives every position exactly once, in order.
  pure def coverLaw(runs: List[Run], cs: List[Call]): bool =
    if (runs.length() == 0) cs.length() == 0
    else all {
      runs[0].start == 0,
      runs[runs.length() - 1].stop == cs.length(),
      POS.forall(i => i >= runs.length() or
        (runs[i].start < runs[i].stop and
         (i + 1 >= runs.length() or runs[i + 1].start == runs[i].stop))),
    }

  // A serial run is one ineligible call; a parallel run holds only eligible calls.
  pure def shapeLaw(coop: bool, runs: List[Run], cs: List[Call]): bool =
    POS.forall(i => i >= runs.length() or
      (if (runs[i].parallel)
         POS.forall(k => not(within(runs[i], k) and k < cs.length()) or concurrent(coop, cs[k]))
       else runs[i].stop == runs[i].start + 1 and runs[i].start < cs.length() and
         not(concurrent(coop, cs[runs[i].start]))))

  // Parallel runs are maximal: only a serial call separates two of them.
  pure def maximalLaw(runs: List[Run]): bool =
    POS.forall(i => i + 1 >= runs.length() or not(runs[i].parallel and runs[i + 1].parallel))

  // A parallel run uses the smallest normalized cap of its members, never below one.
  pure def minimumLaw(runs: List[Run], cs: List[Call]): bool =
    POS.forall(i => i >= runs.length() or not(runs[i].parallel) or all {
      runs[i].cap >= 1,
      POS.forall(k => not(within(runs[i], k) and k < cs.length()) or
        runs[i].cap <= limit(cs[k].raw)),
      POS.exists(k => within(runs[i], k) and k < cs.length() and
        runs[i].cap == limit(cs[k].raw)),
    })

  // Planning splits at a barrier: either side of the cut is a serial call or an end.
  pure def barrierAt(y: bool, xs: List[Call], k: int): bool =
    k == 0 or k == xs.length() or not(concurrent(y, xs[k - 1])) or not(concurrent(y, xs[k]))

  pure def barrierLaw(coop: bool, cs: List[Call], cut: int): bool =
    not(barrierAt(coop, cs, cut)) or
      plan(coop, cs) == planFrom(coop, cs.slice(0, cut), 0)
                          .concat(planFrom(coop, cs.slice(cut, cs.length()), cut))
}

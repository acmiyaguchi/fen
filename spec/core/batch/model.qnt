// Checked state machines for the batch primitive. The definitions live in
// plan.qnt and machine.qnt; these modules choose inputs and state the laws.

// Every call list of up to four calls, both cooperation modes and every cut.
module batchPlanLaws {
  import batchPlan.* from "./plan"

  var coop: bool
  var cs: List[Call]
  var cut: int

  action init = {
    nondet y = Bool.oneOf()
    nondet n = 0.to(MAX).oneOf()
    nondet k = 0.to(n).oneOf()
    nondet a = CALLS.oneOf()
    nondet b = CALLS.oneOf()
    nondet c = CALLS.oneOf()
    nondet d = CALLS.oneOf()
    all { coop' = y, cs' = [a, b, c, d].slice(0, n), cut' = k }
  }

  action step = all { coop' = coop, cs' = cs, cut' = cut }

  val runs = plan(coop, cs)
  val cover = coverLaw(runs, cs)
  val shape = shapeLaw(coop, runs, cs)
  val maximal = maximalLaw(runs)
  val minimum = minimumLaw(runs, cs)
  val barrier = barrierLaw(coop, cs, cut)
}

// One parallel run driven by an adversarial runtime: children finish in any
// order with any outcome, the parent may unwind at any yield, and a cancelled
// child may finish, fail or yield again. Ghost state records what really
// happened to each task, so the laws do not trust the machine's counters.
module batchMachineLaws {
  import batchMachine.* from "./machine"
  import turnAbstract.answeredPrefix from "../turn/abstract"

  pure val MAXN = 3
  pure val IDS = [1, 2, 3]
  pure val TASKS = 1.to(MAXN)
  pure val OUTS = Set("suspended", "ok", "nil", "failed", "cancelled")

  var m: M
  // "pending" | "running" | "abandoned" | an ended outcome
  var status: int -> str
  // Results appended to the transcript: (task, result kind), in append order.
  var committed: List[(int, str)]
  // The run's calls still unanswered, as the turn contract sees them.
  var open: List[int]
  var prevOpen: List[int]
  var finishOrder: List[int]
  var firstUnwind: str

  type G = { m: M, status: int -> str, finishOrder: List[int], firstUnwind: str }

  pure def observe(g: G, i: int, o: str, cancelling: bool): G =
    { m: transition(g.m, resumed(i, o)),
      status: g.status.set(i,
        if (o != "suspended") o else if (cancelling) "abandoned" else "running"),
      finishOrder: if (o == "suspended") g.finishOrder else g.finishOrder.append(i),
      firstUnwind: if (o == "cancelled" and g.firstUnwind == "none") "cancel" else g.firstUnwind }

  action init = {
    nondet n = 1.to(MAXN).oneOf()
    nondet cap = 1.to(MAXN).oneOf()
    all {
      m' = initial(n, cap),
      status' = TASKS.mapBy(_ => "pending"),
      committed' = [],
      open' = IDS.select(i => i <= n),
      prevOpen' = IDS.select(i => i <= n),
      finishOrder' = [],
      firstUnwind' = "none",
    }
  }

  // The runtime starts task `next` and resumes it once.
  action launch = {
    nondet o = OUTS.oneOf()
    all {
      m.phase == "launch",
      m' = transition(m, launched(o)),
      status' = status.set(m.next, if (o == "suspended") "running" else o),
      finishOrder' = if (o == "suspended") finishOrder else finishOrder.append(m.next),
      firstUnwind' = if (o == "cancelled" and firstUnwind == "none") "cancel" else firstUnwind,
      committed' = committed, open' = open, prevOpen' = open,
    }
  }

  // The runtime resumes every live child once, in call order, then reports the round.
  action runRound = {
    nondet f = TASKS.setOfMaps(OUTS).oneOf()
    val g = IDS.foldl({ m: m, status: status, finishOrder: finishOrder, firstUnwind: firstUnwind },
      (acc, i) =>
        if (i <= m.n and acc.status.get(i) == "running")
          observe(acc, i, f.get(i), m.phase == "cancel")
        else acc)
    all {
      m.phase == "resume" or m.phase == "cancel",
      m' = transition(g.m, round),
      status' = g.status, finishOrder' = g.finishOrder, firstUnwind' = g.firstUnwind,
      committed' = committed, open' = open, prevOpen' = open,
    }
  }

  // The parent yields; resuming it may raise cancellation or another error.
  action yieldParent = {
    nondet r = Set("yielded", "cancel", "error").oneOf()
    all {
      m.phase == "yield",
      m' = if (r == "yielded") transition(m, yielded) else transition(m, unwound(r)),
      firstUnwind' = if (r != "yielded" and firstUnwind == "none") r else firstUnwind,
      status' = status, finishOrder' = finishOrder,
      committed' = committed, open' = open, prevOpen' = open,
    }
  }

  pure def commitIds(last: int): List[int] = IDS.select(i => i <= last)

  // The runtime appends one result per task 1..last, in call order.
  action commit = all {
    m.phase == "commit",
    committed' = commitIds(m.last).foldl([], (out, i) =>
      out.append((i, settle(status.get(i), m.unwind)))),
    open' = open.select(i => i > m.last),
    prevOpen' = open,
    m' = { ...m, phase: "done" },
    status' = status, finishOrder' = finishOrder, firstUnwind' = firstUnwind,
  }

  action finished = all {
    m.phase == "done",
    m' = m, status' = status, committed' = committed, open' = open, prevOpen' = open,
    finishOrder' = finishOrder, firstUnwind' = firstUnwind,
  }

  action step = any { launch, runRound, yieldParent, commit, finished }

  // ---- laws ----

  pure val OWN: str -> str = Map("ok" -> "result", "failed" -> "failure", "nil" -> "nil-failure")
  // Independent oracle: a task's own ending decides its result; otherwise the unwind does.
  pure def expectedKind(o: str, u: str): str =
    if (OWN.keys().contains(o)) OWN.get(o) else if (u == "cancel") "cancelled" else "interrupted"

  pure def countWhere(st: int -> str, n: int, kinds: Set[str]): int =
    TASKS.filter(i => i <= n and kinds.contains(st.get(i))).size()

  val isDone = m.phase == "done"

  // Every input the runtime gives is one the phase accepts.
  val accepted = m.phase != "invalid"
  // At most cap children are live at once.
  val capRespected = m.active <= m.cap
  // The machine's counters agree with what really happened to the tasks.
  val countersMatch =
    m.active == countWhere(status, m.n, Set("running", "abandoned")) and
    m.completed == countWhere(status, m.n, Set("ok", "nil", "failed", "cancelled"))
  // Tasks launch in call order.
  val launchOrder = TASKS.forall(i => i > m.n or ((status.get(i) == "pending") == (i >= m.next)))
  // The run reports the first reason it unwound, and never yields after unwinding.
  val unwindFirst = m.unwind == firstUnwind
  val noYieldUnwound = m.phase == "yield" implies m.unwind == "none"
  // Results are committed for tasks 1..last, in call order, once each.
  val commitOrder = not(isDone) or
    (committed.length() == m.last and TASKS.forall(k => k > m.last or committed[k - 1]._1 == k))
  // Each result depends only on how its own task ended and why the run unwound,
  // never on the order in which children finished.
  val deterministic = not(isDone) or TASKS.forall(k => k > committed.length() or
    committed[k - 1]._2 == expectedKind(status.get(committed[k - 1]._1), m.unwind))
  // A task that finished on its own always has its result committed, even on unwind.
  val keepsFinished = not(isDone) or TASKS.forall(i => i > m.n or
    not(Set("ok", "nil", "failed").contains(status.get(i))) or i <= m.last)
  // Without an unwind, every call is answered.
  val allOnSuccess = not(isDone) or m.unwind != "none" or (m.last == m.n and open == [])
  // No child is still running when the run returns or re-raises.
  val childrenSettled = not(isDone) or TASKS.forall(i => status.get(i) != "running")
  // Calls after last stay open for the close-turn boundary to pair.
  val leftOpen = not(isDone) or open == IDS.select(i => i > m.last and i <= m.n)
  // Refinement: every step leaves the open calls alone or answers a prefix of them.
  val refinesAnswer = prevOpen == open or answeredPrefix(prevOpen, open)

  val machineInv = all {
    accepted, capRespected, countersMatch, launchOrder, unwindFirst, noYieldUnwound,
    commitOrder, deterministic, keepsFinished, allOnSuccess, childrenSettled, leftOpen,
    refinesAnswer,
  }
}

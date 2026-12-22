// The planner's laws; the definitions live in plan.qnt. The machine that
// executes one parallel run is checked in machine.fnl and system.fnl.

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

module schedulerPolicy {
  pure val BOOLS = Set(true, false)
  pure val TRIGGERS = Set("next-job", "offer-start", "immediate", "deferred")
  pure val CHOICES = Set("turn", "exclusive", "none")
  pure val HOLDERS = Set("none", "turn", "exclusive")
  pure val TARGETS = Set("local", "idle", "current", "other")
  pure val ROUTES = Set("start", "steering", "follow-up", "busy", "stale")

  // Define permission for each observable start independently.
  // "none" is the only remaining outcome when neither is permitted.
  pure def chooses(occupied: bool, pending: bool, jobs: bool, trigger: str, result: str): bool = and {
    TRIGGERS.contains(trigger), CHOICES.contains(result),
    (result == "turn") iff
      (not(occupied) and pending and Set("next-job", "offer-start").contains(trigger)),
    (result == "exclusive") iff
      (not(occupied) and not(pending) and jobs and Set("next-job", "immediate").contains(trigger)),
  }

  pure def routes(holder: str, target: str, follow: bool, result: str): bool = and {
    HOLDERS.contains(holder), TARGETS.contains(target), ROUTES.contains(result),
    (result == "follow-up") iff follow,
    (result == "steering") iff
      (not(follow) and holder == "turn" and Set("local", "current").contains(target)),
    (result == "stale") iff
      (not(follow) and (target == "other" or (target == "current" and holder != "turn"))),
    (result == "busy") iff (not(follow) and target == "idle" and holder != "none"),
    (result == "start") iff (not(follow) and
      ((target == "idle" and holder == "none") or (target == "local" and holder != "turn"))),
  }

  run functionalTest = assert(and {
    BOOLS.forall(o => BOOLS.forall(p => BOOLS.forall(j => TRIGGERS.forall(t =>
      CHOICES.filter(r => chooses(o, p, j, t, r)).size() == 1)))),
    HOLDERS.forall(h => TARGETS.forall(t => BOOLS.forall(f =>
      ROUTES.filter(r => routes(h, t, f, r)).size() == 1))),
  })

  run overtakingTest = assert(and {
    chooses(false, true, true, "next-job", "turn"),
    not(chooses(false, true, true, "next-job", "exclusive")),
    chooses(false, true, true, "immediate", "none"),
    not(chooses(false, true, true, "immediate", "exclusive")),
    not(chooses(false, true, true, "immediate", "turn")),
    chooses(true, true, true, "next-job", "none"),
    chooses(false, false, true, "offer-start", "none"),
    chooses(false, false, true, "deferred", "none"),
    chooses(false, false, true, "immediate", "exclusive"),
    chooses(false, false, false, "next-job", "none"),
  })

  run steeringOverrideTest = assert(and {
    routes("turn", "current", false, "steering"),
    routes("turn", "local", false, "steering"),
    routes("turn", "current", true, "follow-up"),
    not(routes("turn", "current", true, "steering")),
    routes("none", "idle", true, "follow-up"),
    not(routes("none", "idle", true, "start")),
    routes("exclusive", "local", false, "start"),
    routes("exclusive", "idle", false, "busy"),
  })

  run staleTargetTest = assert(and {
    routes("turn", "other", false, "stale"),
    not(routes("turn", "other", false, "steering")),
    routes("none", "other", false, "stale"),
    routes("exclusive", "current", false, "stale"),
    routes("none", "current", false, "stale"),
    routes("none", "current", true, "follow-up"),
    not(routes("none", "current", false, "start")),
  })
}

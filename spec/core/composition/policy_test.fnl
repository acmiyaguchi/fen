(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local observations (require :spec.core.observations))
(local plan (require :fen.core.tasks.plan))
(local machine (require :fen.core.tasks.machine))

(local bools [true false])
(local triggers [:next-job :offer-start :immediate :deferred])
(local choices [:turn :exclusive :none])
(local holders [:none :turn :exclusive])
(local targets [:local :idle :current :other])
(local routes [:start :steering :follow-up :busy :stale])

;; Check the whole relation, including denied outcomes, for each input.
(fn check-policy []
  (local checks {})

  (fn check [call results actual]
    (each [_ r (ipairs results)]
      (tset checks (string.format "%s, %q) == %s" call r (= r actual)) actual)))

  (each [_ occupied (ipairs bools)]
    (each [_ pending (ipairs bools)]
      (each [_ jobs (ipairs bools)]
        (each [_ trigger (ipairs triggers)]
          (check (string.format "chooses(%s, %s, %s, %q" occupied pending jobs
                                trigger) choices
                 (plan.choose occupied pending jobs trigger))))))
  (each [_ holder (ipairs holders)]
    (each [_ target (ipairs targets)]
      (each [_ follow (ipairs bools)]
        (check (string.format "routes(%q, %q, %s" holder target follow) routes
               (plan.route holder target follow)))))
  (assert.are.equal (+ (* 32 3) (* 24 5))
                    (accumulate [n 0 _ (pairs checks)] (+ n 1)))
  (observations.verify checks "spec/core/composition/policy.qnt"
                       :schedulerPolicy finally 216))

;; The same decision may consume a different occurrence and report different
;; counts. Observe the actual arguments, including the large-state case.
(fn check-projection []
  (let [choose plan.choose
        route plan.route]
    (finally (fn [] (set plan.choose choose) (set plan.route route)))
    (each [_ size (ipairs [1 10000])]
      (let [m (machine.initial-machine)
            seen []]
        (set m.n size)
        (set m.hid size)
        (set m.next-seq (+ size 1))
        (set m.next-job (+ size 1))
        (set m.start? true)
        (set m.first-up size)
        (for [i 1 size]
          (table.insert m.follow-up {:seq i :text "same"})
          (table.insert m.jobs {:id i :spec {}}))
        (set plan.choose (fn [...] (table.insert seen [...]) (choose ...)))
        (set plan.route (fn [...] (table.insert seen [...]) (route ...)))
        (let [(held outs) (machine.step m {:type :next-job})]
          (assert.are.equal size (. outs 1 :item :seq))
          (assert.are.equal (- size 1) (. outs 3 :info :follow-up-queued))
          (machine.step held {:type :offer :text "current" :turn (+ size 1)})
          (machine.step held {:type :offer :text "old" :turn size})
          (machine.step held {:type :offer :text "idle only" :turn 0})
          (machine.step held {:type :offer :text "later" :follow-up? true})
          (machine.step held {:type :request-job :start-now? true})
          (machine.step m {:type :request-job})
          (machine.step m {:type :offer-start :text "submit"})
          (assert.are.same [[false true true :next-job]
                            [:turn :current false]
                            [:turn :other false]
                            [:turn :idle false]
                            [:turn :local true]
                            [true false true :immediate]
                            [false true true :deferred]
                            [:none :local false]
                            [false true true :offer-start]]
                           seen))))))

(describe "finite scheduler policy #spec"
          (fn []
            (it "agrees with Quint on all 216 input/output pairs" check-policy)
            (it "hides queue sizes and turn IDs from the planner"
                check-projection)))

;; Generated from spec/core/batch/machine.fnl by `make machines`. Do not edit.

(fn max-of-2_6_ [a_7_ b_8_] (if (> a_7_ b_8_) a_7_ b_8_))

(fn reach_9_ [last_10_ task_11_ outcome_12_]
  (if (or (= outcome_12_ "suspended") (= outcome_12_ "cancelled")) last_10_
      (max-of-2_6_ last_10_ task_11_)))

(fn settle_13_ [outcome_14_ unwind_15_]
  (if (= outcome_14_ "ok") "result"
      (= outcome_14_ "failed") "failure"
      (= outcome_14_ "nil") "nil-failure"
      (= unwind_15_ "cancel") "cancelled"
      "interrupted"))

(fn initial_18_ [n_16_ cap_17_]
  (assert (> n_16_ 0) "batch: init requirement 1 failed")
  (assert (> cap_17_ 0) "batch: init requirement 2 failed")
  {:active 0
   :cap cap_17_
   :completed 0
   :last 0
   :n n_16_
   :next 1
   :phase "launch"})

(fn step_19_ [state_1_ input_2_]
  (if (and (= (. input_2_ "type") "launched") (= (. state_1_ "phase") "launch"))
      (let [shared_23_ (not= (. input_2_ "outcome") "suspended")
            shared_24_ (if shared_23_ (. state_1_ "active")
                           (+ (. state_1_ "active") 1))
            shared_25_ (if shared_23_ (+ (. state_1_ "completed") 1)
                           (. state_1_ "completed"))
            shared_26_ (+ (. state_1_ "next") 1)
            shared_27_ (if (and (= (. input_2_ "outcome") "cancelled")
                                (not (not= nil (. state_1_ "unwind"))))
                           "cancel"
                           (. state_1_ "unwind"))]
        (values {:active shared_24_
                 :cap (. state_1_ "cap")
                 :completed shared_25_
                 :last (reach_9_ (. state_1_ "last") (. state_1_ "next")
                                 (. input_2_ "outcome"))
                 :n (. state_1_ "n")
                 :next shared_26_
                 :phase (if (not= nil shared_27_) "cancel"
                            (and (< shared_24_ (. state_1_ "cap"))
                                 (<= shared_26_ (. state_1_ "n"))) "launch"
                            (< shared_25_ (. state_1_ "n")) "resume"
                            "commit")
                 :unwind shared_27_} "launched"))
      (and (= (. input_2_ "type") "resumed")
           (and (or (= (. state_1_ "phase") "resume")
                    (= (. state_1_ "phase") "cancel"))
                (= (. input_2_ "outcome") "suspended")))
      (values {:active (. state_1_ "active")
               :cap (. state_1_ "cap")
               :completed (. state_1_ "completed")
               :last (. state_1_ "last")
               :n (. state_1_ "n")
               :next (. state_1_ "next")
               :phase (. state_1_ "phase")
               :unwind (. state_1_ "unwind")} "resumed-suspended")
      (and (= (. input_2_ "type") "resumed")
           (and (or (= (. state_1_ "phase") "resume")
                    (= (. state_1_ "phase") "cancel"))
                (not= (. input_2_ "outcome") "suspended")))
      (values {:active (- (. state_1_ "active") 1)
               :cap (. state_1_ "cap")
               :completed (+ (. state_1_ "completed") 1)
               :last (reach_9_ (. state_1_ "last") (. input_2_ "index")
                               (. input_2_ "outcome"))
               :n (. state_1_ "n")
               :next (. state_1_ "next")
               :phase (. state_1_ "phase")
               :unwind (if (and (= (. input_2_ "outcome") "cancelled")
                                (not (not= nil (. state_1_ "unwind"))))
                           "cancel"
                           (. state_1_ "unwind"))}
              "resumed-ended")
      (and (= (. input_2_ "type") "round")
           (or (= (. state_1_ "phase") "resume")
               (= (. state_1_ "phase") "cancel")))
      (values {:active (. state_1_ "active")
               :cap (. state_1_ "cap")
               :completed (. state_1_ "completed")
               :last (. state_1_ "last")
               :n (. state_1_ "n")
               :next (. state_1_ "next")
               :phase (if (= (. state_1_ "phase") "cancel") "commit"
                          (not= nil (. state_1_ "unwind")) "cancel"
                          (= (. state_1_ "completed") (. state_1_ "n")) "commit"
                          "yield")
               :unwind (. state_1_ "unwind")} "round")
      (and (= (. input_2_ "type") "yielded") (= (. state_1_ "phase") "yield"))
      (values {:active (. state_1_ "active")
               :cap (. state_1_ "cap")
               :completed (. state_1_ "completed")
               :last (. state_1_ "last")
               :n (. state_1_ "n")
               :next (. state_1_ "next")
               :phase (if (and (< (. state_1_ "active") (. state_1_ "cap"))
                               (<= (. state_1_ "next") (. state_1_ "n")))
                          "launch"
                          "resume")
               :unwind (. state_1_ "unwind")} "yielded")
      (and (= (. input_2_ "type") "unwound") (= (. state_1_ "phase") "yield"))
      (values {:active (. state_1_ "active")
               :cap (. state_1_ "cap")
               :completed (. state_1_ "completed")
               :last (. state_1_ "last")
               :n (. state_1_ "n")
               :next (. state_1_ "next")
               :phase "cancel"
               :unwind (. input_2_ "unwind")} "unwound")
      (error (.. "batch: no action accepts input "
                 (tostring (. input_2_ "type"))))))

(fn step [state_1_ input_2_] (pick-values 1 (step_19_ state_1_ input_2_)))

{:initial initial_18_ : step :settle settle_13_}

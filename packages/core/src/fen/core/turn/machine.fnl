;; Generated from spec/core/turn/machine.fnl by `make machines`. Do not edit.

(fn default_3_ [v d] (if (= v nil) d v))

(fn tools?_6_ [calls?_7_ stop_8_] (and calls?_7_ (not= stop_8_ "aborted")))

(fn carried_9_ [steered?_10_ refusals_11_] (if steered?_10_ 0 refusals_11_))

(fn initial_14_ [limit_12_ tool-choice_13_]
  (assert (> limit_12_ 0) "turn-policy: init requirement 1 failed")
  {:disabled? (= tool-choice_13_ "none")
   :phase "request"
   :refusals 0
   :remaining limit_12_})

(fn step_15_ [state_1_ input_2_]
  (if (and (= (. input_2_ "type") "reply")
           (and (= (. state_1_ "phase") "request")
                (= (. input_2_ "stop") "error")))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (default_3_ (. input_2_ "error") "unknown")
               :phase "failed"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")} "reply-error")
      (and (= (. input_2_ "type") "reply")
           (and (= (. state_1_ "phase") "request")
                (not= (. input_2_ "stop") "error")
                (not (tools?_6_ (. input_2_ "calls?") (. input_2_ "stop")))))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "poll"
               :refusals (carried_9_ (. input_2_ "steered?")
                                     (. state_1_ "refusals"))
               :remaining (- (. state_1_ "remaining") 1)}
              "reply-poll")
      (and (= (. input_2_ "type") "reply")
           (and (= (. state_1_ "phase") "request")
                (not= (. input_2_ "stop") "error")
                (tools?_6_ (. input_2_ "calls?") (. input_2_ "stop"))
                (. state_1_ "disabled?")))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "refuse"
               :refusals (+ (carried_9_ (. input_2_ "steered?")
                                        (. state_1_ "refusals"))
                            1)
               :remaining (- (. state_1_ "remaining") 1)}
              "reply-refuse")
      (and (= (. input_2_ "type") "reply")
           (and (= (. state_1_ "phase") "request")
                (not= (. input_2_ "stop") "error")
                (tools?_6_ (. input_2_ "calls?") (. input_2_ "stop"))
                (not (. state_1_ "disabled?"))))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "execute"
               :refusals (carried_9_ (. input_2_ "steered?")
                                     (. state_1_ "refusals"))
               :remaining (- (. state_1_ "remaining") 1)}
              "reply-execute")
      (and (= (. input_2_ "type") "polled")
           (and (= (. state_1_ "phase") "poll") (not (. input_2_ "injected?"))))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "done"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")} "poll-done")
      (and (= (. input_2_ "type") "polled")
           (and (= (. state_1_ "phase") "poll") (. input_2_ "injected?")
                (> (. state_1_ "remaining") 0)))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "request"
               :refusals 0
               :remaining (. state_1_ "remaining")}
              "poll-continue")
      (and (= (. input_2_ "type") "polled")
           (and (= (. state_1_ "phase") "poll") (. input_2_ "injected?")
                (= (. state_1_ "remaining") 0)))
      (values {:cap? true
               :disabled? (. state_1_ "disabled?")
               :error "tool-call loop exceeded safety cap"
               :phase "failed"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")} "poll-cap")
      (and (= (. input_2_ "type") "settled")
           (and (= (. state_1_ "phase") "refuse") (> (. state_1_ "refusals") 1)))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error "model called tools while tool-choice is none"
               :phase "failed"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")}
              "refuse-repeated")
      (and (= (. input_2_ "type") "settled")
           (and (= (. state_1_ "phase") "refuse")
                (<= (. state_1_ "refusals") 1) (> (. state_1_ "remaining") 0)))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "request"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")}
              "refuse-continue")
      (and (= (. input_2_ "type") "settled")
           (and (= (. state_1_ "phase") "refuse")
                (<= (. state_1_ "refusals") 1) (= (. state_1_ "remaining") 0)))
      (values {:cap? true
               :disabled? (. state_1_ "disabled?")
               :error "tool-call loop exceeded safety cap"
               :phase "failed"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")} "refuse-cap")
      (and (= (. input_2_ "type") "settled")
           (and (= (. state_1_ "phase") "execute")
                (> (. state_1_ "remaining") 0)))
      (values {:cap? (. state_1_ "cap?")
               :disabled? (. state_1_ "disabled?")
               :error (. state_1_ "error")
               :phase "request"
               :refusals 0
               :remaining (. state_1_ "remaining")}
              "execute-continue")
      (and (= (. input_2_ "type") "settled")
           (and (= (. state_1_ "phase") "execute")
                (= (. state_1_ "remaining") 0)))
      (values {:cap? true
               :disabled? (. state_1_ "disabled?")
               :error "tool-call loop exceeded safety cap"
               :phase "failed"
               :refusals (. state_1_ "refusals")
               :remaining (. state_1_ "remaining")} "execute-cap")
      (error (.. "turn-policy: no action accepts input "
                 (tostring (. input_2_ "type"))))))

(fn step [state_1_ input_2_] (pick-values 1 (step_15_ state_1_ input_2_)))

{:initial initial_14_ : step}

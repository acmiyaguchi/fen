;; A phase is the next command for agent.step-loop. The runtime keeps the
;; transcript and reports :settled only after the whole batch is paired.
;; An unwind bypasses this normal path and goes straight to close-turn!.

(fn initial [limit ?tool-choice]
  (assert (> limit 0))
  {:phase :request
   :remaining limit
   :disabled? (= ?tool-choice :none)
   :refusals 0})

(fn continue-turn [state refusals]
  (if (= state.remaining 0)
      {:phase :failed :cap? true :error "tool-call loop exceeded safety cap"}
      {:phase :request
       :remaining state.remaining
       :disabled? state.disabled?
       : refusals}))

(fn step [state input]
  (case [state.phase input.type]
    [:request :reply] (let [refusals (if input.steered? 0 state.refusals)
                            ;; Content determines dispatch even when the provider stopped on length.
                            tools? (and input.calls? (not= input.stop :aborted))]
                        (if (= input.stop :error)
                            {:phase :failed :error (or input.error "unknown")}
                            {:phase (if (not tools?) :poll
                                        state.disabled? :refuse
                                        :execute)
                             :remaining (- state.remaining 1)
                             :disabled? state.disabled?
                             :refusals (if (and tools? state.disabled?)
                                           (+ refusals 1)
                                           refusals)}))
    [:poll :polled] (if input.injected? (continue-turn state 0) {:phase :done})
    [:refuse :settled] (if (> state.refusals 1)
                           {:phase :failed
                            :error "model called tools while tool-choice is none"}
                           (continue-turn state state.refusals))
    [:execute :settled] (continue-turn state 0)
    _ (error (.. "unexpected " input.type " in turn phase " state.phase))))

{: initial : step}

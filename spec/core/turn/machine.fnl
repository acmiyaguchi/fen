;; The turn policy, and the source of packages/core/src/fen/core/turn/machine.fnl.
;; After an edit run `make machines`; `make check-machines` checks this file and
;; that the generated module is current. See docs/executable-machines.md.
;;
;; A phase is the next command for agent.step-loop. The runtime keeps the
;; transcript and reports :settled only after the whole batch is paired.
;; An unwind bypasses this normal path and goes straight to close-turn!.
;; Fields an update omits keep their value. Invariants are checked, not shipped.

(import-macros {: defmachine} :lemma-machines.macros)

(defmachine turn-policy
  (state {:phase (enum :request :poll :refuse :execute :done :failed)
          :remaining int
          :disabled? bool
          :refusals int
          :error (option str)
          :cap? (option bool)})
  (input :reply {:stop (enum :stop :length :tool-use :aborted :error)
                 :calls? bool
                 :steered? bool
                 :error (option str)})
  (input :polled {:injected? bool})
  (input :settled {})
  (init [limit int tool-choice (option str)] (requires (> limit 0))
        {:phase :request
         :remaining limit
         :disabled? (= tool-choice :none)
         :refusals 0})
  ;; Content decides dispatch even when the provider stopped on length.
  (defn tools? [calls? bool stop str] (and calls? (not= stop :aborted)))
  ;; Steering forgives earlier refusals.
  (defn carried [steered? bool refusals int] (if steered? 0 refusals))
  ;; Each branch also requires that every earlier condition is false.
  (on :reply (= state.phase :request)
      (let [left (- state.remaining 1)
            refusals (carried input.steered? state.refusals)]
        (choose (= input.stop :error)
                (action reply-error
                        {:phase :failed :error (default input.error "unknown")})
                (not (tools? input.calls? input.stop))
                (action reply-poll {:phase :poll :remaining left : refusals})
                state.disabled?
                (action reply-refuse
                        {:phase :refuse
                         :remaining left
                         :refusals (+ refusals 1)}) :else
                (action reply-execute
                        {:phase :execute :remaining left : refusals}))))
  ;; Independent guards here, so the determinism check still covers overlap.
  (on :polled (= state.phase :poll)
      (action poll-done (not input.injected?) {:phase :done})
      (action poll-continue (and input.injected? (> state.remaining 0))
              {:phase :request :refusals 0})
      (action poll-cap (and input.injected? (= state.remaining 0))
              {:phase :failed
               :cap? true
               :error "tool-call loop exceeded safety cap"}))
  (on :settled (= state.phase :refuse)
      (action refuse-repeated (> state.refusals 1)
              {:phase :failed
               :error "model called tools while tool-choice is none"})
      (action refuse-continue (and (<= state.refusals 1) (> state.remaining 0))
              {:phase :request})
      (action refuse-cap (and (<= state.refusals 1) (= state.remaining 0))
              {:phase :failed
               :cap? true
               :error "tool-call loop exceeded safety cap"}))
  (on :settled (= state.phase :execute)
      (action execute-continue (> state.remaining 0)
              {:phase :request :refusals 0})
      (action execute-cap (= state.remaining 0)
              {:phase :failed
               :cap? true
               :error "tool-call loop exceeded safety cap"}))
  ;; Together these are inductive: each holds initially and every step
  ;; preserves all of them, at any budget.
  (invariant budget-nonnegative (>= state.remaining 0))
  (invariant request-has-budget
             (or (not= state.phase :request) (>= state.remaining 1)))
  (invariant refusals-bounded (and (>= state.refusals 0) (<= state.refusals 2)))
  (invariant request-under-two-refusals
             (or (not= state.phase :request) (<= state.refusals 1)))
  (invariant refusal-needs-disabled-tools
             (or (not= state.phase :refuse)
                 (and state.disabled? (>= state.refusals 1))))
  (invariant failure-has-reason (= (= state.phase :failed) (some? state.error)))
  (invariant cap-only-on-failure
             (or (not (some? state.cap?)) (= state.phase :failed))))

;; The turn policy of fen.core.turn.machine written once as a guarded
;; transition machine (#716-#720). Test-only pilot: production still runs the
;; handwritten machine, and spec/core/turn/policy.qnt stays an independent
;; reference. The macro expands to {: initial : step : enabled : actions};
;; scripts/machines/gen.fnl emits the same IR as a Quint model.
;;
;; Each action is one guarded transition. Fields an update omits keep their
;; value, and every right-hand side reads the pre-state. Invariants are
;; specification only: they reach Quint, never the compiled step.

(import-macros {: defmachine} :fen.util.machine.macros)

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
  (action reply-error :reply
          (and (= state.phase :request) (= input.stop :error))
          {:phase :failed :error (default input.error "unknown")})
  (action reply-poll :reply
          (and (= state.phase :request) (not= input.stop :error)
               (not (tools? input.calls? input.stop)))
          {:phase :poll
           :remaining (- state.remaining 1)
           :refusals (carried input.steered? state.refusals)})
  (action reply-refuse :reply
          (and (= state.phase :request) (not= input.stop :error)
               (tools? input.calls? input.stop) state.disabled?)
          {:phase :refuse
           :remaining (- state.remaining 1)
           :refusals (+ (carried input.steered? state.refusals) 1)})
  (action reply-execute :reply
          (and (= state.phase :request) (not= input.stop :error)
               (tools? input.calls? input.stop) (not state.disabled?))
          {:phase :execute
           :remaining (- state.remaining 1)
           :refusals (carried input.steered? state.refusals)})
  (action poll-done :polled (and (= state.phase :poll) (not input.injected?))
          {:phase :done})
  (action poll-continue :polled
          (and (= state.phase :poll) input.injected? (> state.remaining 0))
          {:phase :request :refusals 0})
  (action poll-cap :polled
          (and (= state.phase :poll) input.injected? (= state.remaining 0))
          {:phase :failed
           :cap? true
           :error "tool-call loop exceeded safety cap"})
  (action refuse-repeated :settled
          (and (= state.phase :refuse) (> state.refusals 1))
          {:phase :failed
           :error "model called tools while tool-choice is none"})
  (action refuse-continue :settled
          (and (= state.phase :refuse) (<= state.refusals 1)
               (> state.remaining 0)) {:phase :request})
  (action refuse-cap :settled
          (and (= state.phase :refuse) (<= state.refusals 1)
               (= state.remaining 0))
          {:phase :failed
           :cap? true
           :error "tool-call loop exceeded safety cap"})
  (action execute-continue :settled
          (and (= state.phase :execute) (> state.remaining 0))
          {:phase :request :refusals 0})
  (action execute-cap :settled
          (and (= state.phase :execute) (= state.remaining 0))
          {:phase :failed
           :cap? true
           :error "tool-call loop exceeded safety cap"})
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

;; Decisions for one parallel run, over counters only, and the source of
;; packages/core/src/fen/core/batch/machine.fnl. After an edit run
;; `make machines`, then `make check-machines`. See docs/executable-machines.md.
;;
;; The runtime owns the coroutines and the task table, performs the command
;; named by `phase`, and reports the next input:
;;
;;   :launch  start task `next` and resume it once  -> :launched
;;   :resume  resume every live child once, in call order, reporting each
;;            -> :resumed, then :round
;;   :yield   yield the parent -> :yielded or :unwound
;;   :cancel  cancel every live child, resuming each once, as for :resume
;;   :commit  append results for tasks 1..last in call order, then return,
;;            or re-raise when `unwind` is set
;;
;; `unwind` is absent, :cancel or :error, whichever happened first.

(import-macros {: defmachine} :lemma-machines.macros)
(defmachine batch
  (state {:phase (enum :launch :resume :yield :cancel :commit)
          :n int
          :cap int
          :next int
          :active int
          :completed int
          :last int
          :unwind (option (enum :cancel :error))})
  (input :launched {:outcome (enum :suspended :ok :nil :failed :cancelled)})
  (input :resumed
         {:index int :outcome (enum :suspended :ok :nil :failed :cancelled)})
  (input :round)
  (input :yielded)
  (input :unwound {:unwind (enum :cancel :error)})
  (init [n int cap int] (requires (> n 0)) (requires (> cap 0))
        {:phase :launch : n : cap :next 1 :active 0 :completed 0 :last 0})
  ;; A task that ended by itself may extend the committed prefix.
  (defn reach
    [last int task int outcome str]
    (if (or (= outcome :suspended) (= outcome :cancelled)) last (max last task)))
  ;; The result kind committed for one task: its own ending if it finished,
  ;; otherwise the reason the run unwound. Never depends on completion order.
  (defn settle
    [outcome str unwind (option (enum :cancel :error))]
    (if (= outcome :ok) :result
        (= outcome :failed) :failure
        (= outcome :nil) :nil-failure
        (= unwind :cancel) :cancelled
        :interrupted))
  (on :launched (= state.phase :launch)
      (let [ended (not= input.outcome :suspended)
            next (+ state.next 1)
            active (if ended state.active (+ state.active 1))
            completed (if ended (+ state.completed 1) state.completed)
            unwind (if (and (= input.outcome :cancelled)
                            (not (some? state.unwind)))
                       :cancel
                       state.unwind)]
        (action launched {: next
                          : active
                          : completed
                          : unwind
                          :last (reach state.last state.next input.outcome)
                          :phase (if (some? unwind) :cancel
                                     (and (< active state.cap)
                                          (<= next state.n)) :launch
                                     (< completed state.n) :resume
                                     :commit)})))
  (on :resumed (or (= state.phase :resume) (= state.phase :cancel))
      (action resumed-suspended (= input.outcome :suspended) {})
      (action resumed-ended (not= input.outcome :suspended)
              {:active (- state.active 1)
               :completed (+ state.completed 1)
               :last (reach state.last input.index input.outcome)
               :unwind (if (and (= input.outcome :cancelled)
                                (not (some? state.unwind)))
                           :cancel
                           state.unwind)}))
  (action round :round (or (= state.phase :resume) (= state.phase :cancel))
          {:phase (if (= state.phase :cancel) :commit
                      (some? state.unwind) :cancel
                      (= state.completed state.n) :commit
                      :yield)})
  (action yielded :yielded (= state.phase :yield)
          {:phase (if (and (< state.active state.cap) (<= state.next state.n))
                      :launch
                      :resume)})
  (action unwound :unwound (= state.phase :yield)
          {:phase :cancel :unwind input.unwind}))

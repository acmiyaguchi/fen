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
          {:phase :cancel :unwind input.unwind})
  ;; Never shipped. An adversarial runtime: children end in any order with any
  ;; outcome, the parent may unwind at any yield, and a cancelled child may yield
  ;; again. `assume` is what the runtime promises. `task` records what really
  ;; happened, so the laws need not trust the counters above.
  (checking (const size 3)
            (state {:task (array size
                                 (enum :pending :running :abandoned :ok :nil
                                       :failed :cancelled))
                    :answer (array size
                                   (option (enum :result :failure :nil-failure
                                                 :cancelled :interrupted)))
                    :cursor int
                    :done? bool
                    :first-unwind (option (enum :cancel :error))})
            (init (requires (<= n size))
                  {:task :pending :answer nil :cursor 0 :done? false})
            (defn status
              [outcome
               (enum :suspended :ok :nil :failed :cancelled)
               cancelling
               bool]
              (if (= outcome :suspended) (if cancelling :abandoned :running)
                  (= outcome :ok) :ok
                  (= outcome :nil) :nil
                  (= outcome :failed) :failed
                  :cancelled))
            (defn blame
              [first (option (enum :cancel :error)) outcome str]
              (if (and (= outcome :cancelled) (not (some? first))) :cancel
                  first))
            (track :launched
                   {:cursor 0
                    :task (put state.task state.next
                               (status input.outcome false))
                    :first-unwind (blame state.first-unwind input.outcome)})
            ;; One round resumes every running child once, in call order.
            (assume :resumed (and (> input.index 0)
                                  (= input.index
                                     (first [i 1 size]
                                            (and (> i state.cursor)
                                                 (= (at state.task i) :running))
                                            0))))
            (track :resumed
                   {:cursor input.index
                    :task (put state.task input.index
                               (status input.outcome (= state.phase :cancel)))
                    :first-unwind (blame state.first-unwind input.outcome)})
            (assume :round (= 0 (first [i 1 size]
                                       (and (> i state.cursor)
                                            (= (at state.task i) :running))
                                       0)))
            (track :round {:cursor 0})
            (track :unwound
                   {:first-unwind (if (some? state.first-unwind)
                                      state.first-unwind
                                      input.unwind)})
            ;; The runtime answers calls 1..last in order, then returns or raises again.
            (input :commit)
            (action commit :commit
                    (and (= state.phase :commit) (not state.done?))
                    {:done? true
                     :answer (for [i 1 size]
                               (if (<= i state.last)
                                   (settle (at state.task i) state.unwind)
                                   nil))})
            (defn ended? [task str]
              (or (= task :ok) (= task :nil) (= task :failed)
                  (= task :cancelled)))
            (defn alive? [task str] (or (= task :running) (= task :abandoned)))
            (invariant cap-respected (<= state.active state.cap))
            (invariant counters-match
                       (and (= state.active
                               (count (for [i 1 size]
                                        (and (<= i state.n)
                                             (alive? (at state.task i))))))
                            (= state.completed
                               (count (for [i 1 size]
                                        (and (<= i state.n)
                                             (ended? (at state.task i))))))))
            (invariant launch-order
                       (and (for [i 1 size]
                              (or (> i state.n)
                                  (= (= (at state.task i) :pending)
                                     (>= i state.next))))))
            (invariant unwind-first (= state.unwind state.first-unwind))
            (invariant no-yield-unwound
                       (or (not= state.phase :yield) (not (some? state.unwind))))
            ;; Exactly calls 1..last are answered, so the rest stay open for the caller.
            (invariant answers-a-prefix
                       (and (for [i 1 size]
                              (= (some? (at state.answer i))
                                 (and state.done? (<= i state.last))))))
            ;; An unwind stops new launches at once.
            (invariant no-launch-unwound
                       (or (not= state.phase :launch)
                           (not (some? state.unwind))))
            ;; A round starts only with the cap full or every task launched.
            (invariant fills-cap
                       (or (not= state.phase :resume) (> state.cursor 0)
                           (= state.active state.cap) (> state.next state.n)))
            ;; The committed prefix never ends on a task that did not finish by itself.
            (invariant prefix-ends-finished
                       (and (for [i 1 size]
                              (or (not= i state.last) (= (at state.task i) :ok)
                                  (= (at state.task i) :nil)
                                  (= (at state.task i) :failed)))))
            (invariant answer-is-its-own-ending
                       (and (for [i 1 size]
                              (or (not (some? (at state.answer i)))
                                  (= (at state.answer i)
                                     (if (= (at state.task i) :ok) :result
                                         (= (at state.task i) :nil) :nil-failure
                                         (= (at state.task i) :failed) :failure
                                         (= state.unwind :cancel) :cancelled
                                         :interrupted))))))
            (invariant keeps-finished
                       (and (for [i 1 size]
                              (or (not state.done?) (> i state.n)
                                  (<= i state.last)
                                  (not (or (= (at state.task i) :ok)
                                           (= (at state.task i) :nil)
                                           (= (at state.task i) :failed)))))))
            (invariant all-on-success
                       (or (not state.done?) (some? state.unwind)
                           (= state.last state.n)))
            (invariant children-settled
                       (or (not state.done?)
                           (and (for [i 1 size]
                                  (not= (at state.task i) :running)))))))

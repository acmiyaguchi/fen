;; The batch machine with an adversarial runtime: children end in any order with
;; any outcome, the parent may unwind at any yield, and a cancelled child may
;; yield again. The guards are what the runtime promises. `task` records what
;; really happened, so the laws need not trust the machine's counters.
;; Never shipped: refine.fnl checks that each step here is a step of machine.fnl.
;; It repeats that machine's decisions until acmiyaguchi/lemma-machines#68.

(import-macros {: defmachine} :lemma-machines.macros)
(defmachine batch-system
  (const size 3)
  (state {:phase (enum :launch :resume :yield :cancel :commit)
          :n int
          :cap int
          :next int
          :active int
          :completed int
          :last int
          :unwind (option (enum :cancel :error))
          :task (array size (enum :pending :running :abandoned :ok :nil :failed
                                  :cancelled))
          :answer (array size
                         (option (enum :result :failure :nil-failure :cancelled
                                       :interrupted)))
          :cursor int
          :done? bool
          :first-unwind (option (enum :cancel :error))})
  (input :launched {:outcome (enum :suspended :ok :nil :failed :cancelled)})
  (input :resumed {:outcome (enum :suspended :ok :nil :failed :cancelled)})
  (input :round)
  (input :yielded)
  (input :commit)
  (input :unwound {:unwind (enum :cancel :error)})
  (init [n int cap int] (requires (and (> n 0) (<= n size)))
        (requires (> cap 0)) {:phase :launch
                             : n
                             : cap
                             :next 1
                             :active 0
                             :completed 0
                             :last 0
                             :task :pending
                             :answer nil
                             :cursor 0
                             :done? false})
  (defn reach
    [last int task int outcome str]
    (if (or (= outcome :suspended) (= outcome :cancelled)) last (max last task)))
  (defn status
    [outcome (enum :suspended :ok :nil :failed :cancelled) cancelling bool]
    (if (= outcome :suspended) (if cancelling :abandoned :running)
        (= outcome :ok) :ok
        (= outcome :nil) :nil
        (= outcome :failed) :failed
        :cancelled))
  (defn settle
    [task str unwind (option (enum :cancel :error))]
    (if (= task :ok) :result
        (= task :failed) :failure
        (= task :nil) :nil-failure
        (= unwind :cancel) :cancelled
        :interrupted))
  (on :launched (and (= state.phase :launch) (not state.done?))
      (let [ended (not= input.outcome :suspended)
            next (+ state.next 1)
            active (if ended state.active (+ state.active 1))
            completed (if ended (+ state.completed 1) state.completed)
            cancels (= input.outcome :cancelled)
            unwind (if (and cancels (not (some? state.unwind))) :cancel
                       state.unwind)]
        (action launched {: next
                          : active
                          : completed
                          : unwind
                          :cursor 0
                          :last (reach state.last state.next input.outcome)
                          :task (put state.task state.next
                                     (status input.outcome false))
                          :first-unwind (if (and cancels
                                                 (not (some? state.first-unwind)))
                                            :cancel
                                            state.first-unwind)
                          :phase (if (some? unwind) :cancel
                                     (and (< active state.cap)
                                          (<= next state.n)) :launch
                                     (< completed state.n) :resume
                                     :commit)})))
  ;; One round resumes every running child once, in call order.
  (on :resumed (or (= state.phase :resume) (= state.phase :cancel))
      (let [child (first [i 1 size]
                         (and (> i state.cursor) (= (at state.task i) :running))
                         0)
            cancels (= input.outcome :cancelled)]
        (choose (= child 0) (action nobody-left false {})
                (= input.outcome :suspended)
                (action resumed-suspended
                        {:cursor child
                         :task (put state.task child
                                    (status input.outcome
                                            (= state.phase :cancel)))})
                :else
                (action resumed-ended
                        {:active (- state.active 1)
                         :completed (+ state.completed 1)
                         :cursor child
                         :last (reach state.last child input.outcome)
                         :unwind (if (and cancels (not (some? state.unwind)))
                                     :cancel
                                     state.unwind)
                         :first-unwind (if (and cancels
                                                (not (some? state.first-unwind)))
                                           :cancel
                                           state.first-unwind)
                         :task (put state.task child
                                    (status input.outcome false))}))))
  (action round :round (and (or (= state.phase :resume) (= state.phase :cancel))
                            (= 0 (first [i 1 size]
                                        (and (> i state.cursor)
                                             (= (at state.task i) :running))
                                        0)))
          {:cursor 0
           :phase (if (= state.phase :cancel) :commit
                      (some? state.unwind) :cancel
                      (= state.completed state.n) :commit
                      :yield)})
  (action yielded :yielded (= state.phase :yield)
          {:phase (if (and (< state.active state.cap) (<= state.next state.n))
                      :launch
                      :resume)})
  (action unwound :unwound (= state.phase :yield)
          {:phase :cancel
           :unwind input.unwind
           :first-unwind (if (some? state.first-unwind) state.first-unwind
                             input.unwind)})
  ;; The runtime answers calls 1..last in order, then returns or raises again.
  (action commit :commit (and (= state.phase :commit) (not state.done?))
          {:done? true
           :answer (for [i 1 size]
                     (if (<= i state.last)
                         (settle (at state.task i) state.unwind)
                         nil))})
  (defn ended? [task str]
    (or (= task :ok) (= task :nil) (= task :failed) (= task :cancelled)))
  (defn alive? [task str] (or (= task :running) (= task :abandoned)))
  (invariant cap-respected (<= state.active state.cap))
  (invariant counters-match
             (and (= state.active
                     (count (for [i 1 size]
                              (and (<= i state.n) (alive? (at state.task i))))))
                  (= state.completed
                     (count (for [i 1 size]
                              (and (<= i state.n) (ended? (at state.task i))))))))
  (invariant launch-order
             (and (for [i 1 size]
                    (or (> i state.n)
                        (= (= (at state.task i) :pending) (>= i state.next))))))
  (invariant unwind-first (= state.unwind state.first-unwind))
  (invariant no-yield-unwound
             (or (not= state.phase :yield) (not (some? state.unwind))))
  ;; Exactly calls 1..last are answered, so the rest stay open for the caller.
  (invariant answers-a-prefix
             (and (for [i 1 size]
                    (= (some? (at state.answer i))
                       (and state.done? (<= i state.last))))))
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
                    (or (not state.done?) (> i state.n) (<= i state.last)
                        (not (or (= (at state.task i) :ok)
                                 (= (at state.task i) :nil)
                                 (= (at state.task i) :failed)))))))
  (invariant all-on-success
             (or (not state.done?) (some? state.unwind) (= state.last state.n)))
  (invariant children-settled
             (or (not state.done?)
                 (and (for [i 1 size] (not= (at state.task i) :running))))))

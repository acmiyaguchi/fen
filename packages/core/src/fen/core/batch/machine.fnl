;; Decisions for one parallel run, over counters only; see
;; spec/core/batch/machine.qnt. The runtime owns the coroutines and the task
;; table, performs the command named by `phase`, and reports the next input:
;;
;;   :launch  start task `next` and resume it once  -> {:type :launched :outcome}
;;   :resume  resume every live child once, in call order, reporting each
;;            -> {:type :resumed :index :outcome}, then {:type :round}
;;   :yield   yield the parent -> {:type :yielded} or {:type :unwound :unwind}
;;   :cancel  cancel every live child, resuming each once, as for :resume
;;   :commit  append results for tasks 1..last in call order, then return,
;;            or re-raise when `unwind` is set
;;
;; A resume outcome is :suspended, :ok, :nil, :failed or :cancelled.
;; `unwind` is nil, :cancel or :error, whichever happened first.

(fn initial [n cap]
  (assert (> n 0))
  (assert (> cap 0))
  {:phase :launch : n : cap :next 1 :active 0 :completed 0 :last 0 :unwind nil})

(fn state [m phase launch-next active completed last unwind]
  {: phase
   :n m.n
   :cap m.cap
   :next launch-next
   : active
   : completed
   : last
   : unwind})

(fn finish [m i outcome]
  ;; A child that finished on its own may extend the committed prefix; one
  ;; that raised cancellation unwinds the run unless something did first.
  (if (= outcome :suspended)
      m
      (state m m.phase m.next (- m.active 1) (+ m.completed 1)
             (if (and (not= outcome :cancelled) (> i m.last)) i m.last)
             (if (and (= outcome :cancelled) (= m.unwind nil)) :cancel m.unwind))))

(fn with-phase [m phase]
  (state m phase m.next m.active m.completed m.last m.unwind))

(fn after-launch [m]
  (if (not= m.unwind nil) :cancel
      (and (< m.active m.cap) (<= m.next m.n)) :launch
      (< m.completed m.n) :resume
      :commit))

(fn after-round [m]
  (if (not= m.unwind nil) :cancel
      (= m.completed m.n) :commit
      :yield))

(fn after-yield [m]
  (if (and (< m.active m.cap) (<= m.next m.n)) :launch :resume))

(fn accepts? [phase kind]
  "Which inputs each command can produce. Refusal depends on nothing else."
  (case phase
    :launch (= kind :launched)
    :resume (or (= kind :resumed) (= kind :round))
    :cancel (or (= kind :resumed) (= kind :round))
    :yield (or (= kind :yielded) (= kind :unwound))
    _ false))

(fn step [m input]
  (assert (accepts? m.phase input.type)
          (.. "unexpected " (tostring input.type) " in batch phase "
              (tostring m.phase)))
  (case input.type
    :launched
    (let [f (finish (state m m.phase (+ m.next 1) (+ m.active 1) m.completed
                           m.last m.unwind) m.next
                    input.outcome)]
      (with-phase f (after-launch f)))
    :resumed (finish m input.index input.outcome)
    :round (with-phase m (if (= m.phase :cancel) :commit (after-round m)))
    :yielded (with-phase m (after-yield m))
    :unwound (state m :cancel m.next m.active m.completed m.last input.unwind)))

(fn settle [outcome unwind]
  "The result kind committed for one task: its own ending if it finished,
   otherwise the reason the run unwound. Never depends on completion order."
  (case outcome
    :ok :result
    :failed :failure
    :nil :nil-failure
    _ (if (= unwind :cancel) :cancelled :interrupted)))

{: initial : accepts? : step : settle}

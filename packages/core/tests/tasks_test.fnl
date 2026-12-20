;; fen.core.tasks: the session holder and mailbox (spec/core/tasks/proofs/holder).
;; The holder conformance (spec/core/tasks/conform_test.fnl) replays the
;; model through the pure step; these tests cover what it does not.

(local tasks (require :fen.core.tasks))
(local events (require :fen.core.extensions.events))

(local hold (require :fen.testing.tasks))
(local testing (require :fen.testing))
(local protect (require :fen.util.protect))

(fn initial [] (tasks.initial-machine))

(fn run [m inputs]
  "Fold inputs through the pure step; return the final machine and all
   outputs."
  (var cur m)
  (let [all []]
    (each [_ input (ipairs inputs)]
      (let [(m2 outs) (tasks.step cur input)]
        (set cur m2)
        (each [_ o (ipairs outs)] (table.insert all o))))
    (values cur all)))

(fn kind [m] (if m.holder m.holder.kind :none))

(fn of-type [outs typ]
  (icollect [_ o (ipairs outs)] (when (= o.type typ) o)))

(fn texts [items]
  (icollect [_ i (ipairs items)] i.text))

;; A turn starts only from a line (offer + scheduler); an exclusive job only
;; through a request the scheduler starts.
(local TURN {:type :offer-start :text "turn"})
(local EXCL {:type :request-job :spec {} :start-now? true})

(fn offer [text ?opts]
  (let [o (or ?opts {})]
    {:type :offer : text :tag o.tag :turn o.turn :follow-up? o.follow-up?}))

(describe "fen.core.tasks.step"
          (fn []
            (it "is pure: the input machine is never mutated"
                (fn []
                  (let [m (initial)
                        (m2 _) (tasks.step m TURN)
                        (m3 _) (tasks.step m2 (offer "x"))]
                    (assert.are.same (initial) m)
                    (assert.are.equal 0 (length m2.steer))
                    (assert.are.equal 1 (length m3.steer)))))
            (it "never refuses a local offer, whatever holds"
                (fn []
                  (each [_ prefix (ipairs [[] [TURN] [EXCL]])]
                    (let [inputs (icollect [_ i (ipairs prefix)] i)]
                      (table.insert inputs (offer "local"))
                      (let [(_ outs) (run (initial) inputs)]
                        (assert.are.equal 0 (length (of-type outs :refused)))
                        ;; the TURN prefix admits (and consumes) its own line
                        (assert.are.equal (if (= (. prefix 1) TURN) 2 1)
                                          (length (of-type outs :admitted))))))
                  (let [(_ outs) (run (initial) [(offer "")])]
                    (assert.are.equal 1 (length (of-type outs :rejected))))))
            (it "takes by mode, only while a turn holds"
                (fn []
                  (let [(m outs) (run (initial)
                                      [(offer "a" {:follow-up? true})
                                       {:type :take :queue :follow-up}
                                       TURN
                                       (offer "s1")
                                       (offer "s2")
                                       (offer "s3")
                                       {:type :take :queue :steering}
                                       {:type :set-mode
                                        :queue :steering
                                        :mode :all}
                                       {:type :take :queue :steering}])
                        taken (of-type outs :taken)]
                    (assert.are.same [[] ["s1"] ["s2" "s3"]]
                                     (icollect [_ t (ipairs taken)]
                                       (texts t.items)))
                    (assert.are.same ["a"] (texts m.follow-up)))
                  (let [(_ outs) (run (initial)
                                      [TURN
                                       (offer "a" {:follow-up? true})
                                       (offer "b" {:follow-up? true})
                                       (offer "c" {:follow-up? true})
                                       {:type :take :queue :follow-up}
                                       {:type :set-mode
                                        :queue :follow-up
                                        :mode :all}
                                       {:type :take :queue :follow-up}])]
                    (assert.are.same [["a"] ["b" "c"]]
                                     (icollect [_ t (ipairs (of-type outs
                                                                     :taken))]
                                       (texts t.items))))))
            (it "steering wins: no follow-up while a steer line waits"
                (fn []
                  (let [(m outs) (run (initial)
                                      [TURN
                                       (offer "f" {:follow-up? true})
                                       (offer "s")
                                       {:type :take :queue :follow-up}
                                       {:type :take :queue :steering}
                                       {:type :take :queue :follow-up}])]
                    (assert.are.same [[] ["s"] ["f"]]
                                     (icollect [_ t (ipairs (of-type outs
                                                                     :taken))]
                                       (texts t.items)))
                    (assert.are.same [] m.follow-up))))
            (it "next-job starts the line that asked first, holding the turn in the same step"
                (fn []
                  (let [(m outs) (run (initial)
                                      [(offer "a" {:follow-up? true})
                                       {:type :next-job}
                                       (offer "b")
                                       (offer "c")
                                       {:type :next-job}
                                       {:type :next-job}])
                        started (of-type outs :started)]
                    (assert.are.equal 1 (length started))
                    (assert.are.equal "b" (. started 1 :item :text)
                                      "the typed line starts, ahead of the leftover")
                    (assert.are.equal 1 (. started 1 :turn))
                    (assert.are.equal :turn (kind m))
                    (assert.are.equal 1 m.n)
                    (assert.are.equal (. started 1 :hid) m.hid)
                    (assert.are.same ["a" "c"] (texts m.follow-up)
                                     "leftovers stay FIFO for natural stops")
                    (assert.is_false m.start?)
                    (assert.is_nil m.first-up))
                  ;; without a first-up (migrated machine), the oldest starts
                  (let [m (doto (initial)
                            (tset :follow-up
                                  [{:seq 1 :text "old"} {:seq 2 :text "new"}])
                            (tset :start? true))
                        (_ outs) (tasks.step m {:type :next-job})]
                    (assert.are.equal "old"
                                      (. (of-type outs :started) 1 :item :text)))
                  (let [(_ outs) (run (initial)
                                      [EXCL
                                       (offer "x" {:turn 0})
                                       {:type :next-job}])]
                    (assert.are.equal 0 (length (of-type outs :started))
                                      "busy: :turn 0 refused, nothing starts"))))
            (it "rejects unknown inputs without changing state"
                (fn []
                  (let [(m outs) (tasks.step (initial) {:type :bogus})]
                    (assert.are.same (initial) m)
                    (assert.are.equal :rejected (. outs 1 :type)))))))

(describe "fen.core.tasks interpreter and job table"
          (fn []
            (before_each (fn [] (tasks.reset!)))
            (after_each (fn [] (tasks.reset!)))
            (it "emits :queued, status counts, and :steering-returned on the bus"
                (fn []
                  (let [seen []]
                    (each [_ t (ipairs [:queued
                                        :set-status-info
                                        :steering-returned])]
                      (events.on t #(table.insert seen $1) :tasks-test))
                    (hold.run-turn (fn []
                                     (assert.is_true (. (tasks.offer! "x"
                                                                      {:tag 9})
                                                        :ok))))
                    (let [ret (icollect [_ e (ipairs seen)]
                                (when (= e.type :steering-returned) e))]
                      (assert.are.equal 1 (length ret))
                      (assert.are.same ["x"] (. ret 1 :texts))
                      (assert.are.same [9] (. ret 1 :tags))
                      (assert.are.equal 1 (. ret 1 :turn)))
                    (events.unregister-by-owner :tasks-test))))
            (it "a body releases on return, on error, and passes cancel markers through"
                (fn []
                  (let [(ok? v) (hold.run-turn #:done)]
                    (assert.is_true ok?)
                    (assert.are.equal :done v))
                  (assert.are.equal :none (. (tasks.holder) :kind))
                  (let [(ok? err) (hold.run-turn #(error "boom"))]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find (tostring err) "boom" 1 true)))
                  (assert.are.equal :none (. (tasks.holder) :kind))
                  (let [marker {}
                        (ok? err) (hold.run-turn #(error marker))]
                    (assert.is_false ok?)
                    (assert.are.equal marker err))
                  (assert.are.equal :none (. (tasks.holder) :kind))
                  (assert.is_nil (next (. (require :fen.core.tasks.state) :jobs))
                                 "the job table is empty again")))
            (it "every holder id is registered with its coroutine before anything else runs"
                (fn []
                  (let [st (require :fen.core.tasks.state)
                        seen []]
                    (events.on :set-status-info
                               (fn [_]
                                 (let [h (tasks.holder)]
                                   (when (not= h.kind :none)
                                     (table.insert seen
                                                   (not= nil (. st.jobs h.hid))))))
                               :reg-test)
                    (let [co (hold.hold-turn!)]
                      (events.unregister-by-owner :reg-test)
                      (assert.are.same [true] seen)
                      (assert.are.equal co (. (tasks.current-job) :co))))))
            (it "a body builder that throws releases the holder (a)"
                (fn []
                  (let [r (tasks.offer-start! "go"
                                              {:make-turn (fn []
                                                            (error "builder"))})]
                    (assert.is_true r.started?)
                    (let [(ok? err) (coroutine.resume r.co)]
                      (assert.is_false ok?)
                      (assert.is_truthy (string.find (tostring err) "builder" 1
                                                     true)))
                    (assert.are.equal :none (. (tasks.holder) :kind))
                    (assert.is_nil (tasks.current-job)))))
            (it "a failing adopter is fed back as :spawn-failed and releases"
                (fn []
                  (let [errors []]
                    (events.on :error #(table.insert errors $1.error)
                               :spawn-test)
                    (let [r (tasks.offer-start! "go"
                                                {:make-turn (fn [] (fn [] nil))
                                                 :on-turn (fn []
                                                            (error "adopt"))})]
                      (events.unregister-by-owner :spawn-test)
                      (assert.is_false r.ok)
                      (assert.are.equal :none (. (tasks.holder) :kind))
                      (assert.is_nil (tasks.current-job))
                      (assert.are.equal 1 (length errors))))))
            (it "resume-current! resumes the job and forgets it when done; drop-current! abandons"
                (fn []
                  (hold.hold-turn! nil (fn [] (coroutine.yield) :fin))
                  (let [(ok? _ done?) (tasks.resume-current!)]
                    (assert.is_true ok?)
                    (assert.is_false done?))
                  (let [(ok? v done?) (tasks.resume-current!)]
                    (assert.is_true ok?)
                    (assert.are.equal :fin v)
                    (assert.is_true done?))
                  (assert.are.equal :none (. (tasks.holder) :kind))
                  (hold.hold-exclusive!)
                  (tasks.offer! "unread")
                  (tasks.drop-current!)
                  (assert.are.equal :none (. (tasks.holder) :kind))
                  (assert.is_nil (tasks.current-job))))
            (it "a suspended holder releases through the reloaded runtime"
                (fn []
                  (let [co (hold.hold-exclusive! (fn [] (coroutine.yield)))
                        old (require :fen.core.tasks.runtime)]
                    (assert.is_true (coroutine.resume co))
                    (finally (fn []
                               (tset package.loaded :fen.core.tasks.runtime old)
                               (tset package.loaded :fen.core.tasks tasks)))
                    (tset package.loaded :fen.core.tasks.runtime nil)
                    (tset package.loaded :fen.core.tasks nil)
                    (let [fresh (require :fen.core.tasks)
                          runtime (require :fen.core.tasks.runtime)
                          dispatch runtime.dispatch!
                          seen []]
                      (set runtime.dispatch!
                           (fn [input]
                             (table.insert seen input.type)
                             (dispatch input)))
                      (assert.are.equal :exclusive (. (fresh.holder) :kind))
                      (assert.is_true (coroutine.resume co))
                      (assert.are.same [:release] seen)
                      (assert.are.equal :none (. (fresh.holder) :kind))))))
            (it "request-job! starts now when idle, else waits behind running work and a pending turn"
                (fn []
                  (let [r (tasks.request-job! {:run (fn [] (coroutine.yield))})]
                    (assert.is_true r.started?)
                    (assert.are.equal :exclusive (. (tasks.holder) :kind))
                    (let [r2 (tasks.request-job! {:run (fn [] nil) :key :k})
                          r3 (tasks.request-job! {:run (fn [] nil) :key :k})]
                      (assert.is_false r2.started?)
                      (assert.are.equal r2.requested r3.requested "coalesced")
                      (assert.are.equal 1 (. (tasks.snapshot) :jobs))))
                  (tasks.drop-current!)
                  (tasks.offer! "turn first")
                  (let [r (tasks.next-job! {:make-turn (fn [] (fn [] nil))})]
                    (assert.are.equal :turn r.kind))))
            (it "run-exclusive! runs inline inside the current exclusive job's coroutine"
                (fn []
                  (var inner nil)
                  (let [co (hold.hold-exclusive! (fn [hid]
                                                   (set inner
                                                        (tasks.run-exclusive! {:run (fn [h]
                                                                                      [:ran
                                                                                       h])}))
                                                   (assert.is_true (tasks.in-exclusive-job?))
                                                   hid))]
                    (coroutine.resume co)
                    (assert.is_true inner.inline?)
                    (assert.are.equal :ran (. inner.result 1))
                    (assert.is_false (tasks.in-exclusive-job?)))))
            (it "run-exclusive! stays inline through nested protected calls on a coroutine protect backend"
                (fn []
                  ;; The job body runs in protect children here; ownership is logical (#696).
                  (testing.stub-protect! (testing.coroutine-protect-backend))
                  (var inner nil)
                  (var nested nil)
                  (let [(ok? err) (pcall #(let [co (hold.hold-exclusive! (fn [hid]
                                                                           (set inner
                                                                                (tasks.run-exclusive! {:run (fn [h]
                                                                                                              [:ran
                                                                                                               h])}))
                                                                           (coroutine.yield)
                                                                           (let [(ok? err) (protect.call #(protect.call #(set nested
                                                                                                                              (tasks.run-exclusive! {:run (fn [h]
                                                                                                                                                            [:nested
                                                                                                                                                             h])}))))]
                                                                             (assert ok?
                                                                                     err))
                                                                           (assert.is_true (tasks.in-exclusive-job?))
                                                                           hid))]
                                            (coroutine.resume co)
                                            (assert.is_true inner.inline?)
                                            (coroutine.resume co)
                                            (assert.is_true nested.inline?)
                                            (assert.are.equal :nested
                                                              (. nested.result
                                                                 1))
                                            (assert.are.equal :dead
                                                              (coroutine.status co))))]
                    (testing.restore-protect!)
                    (assert ok? err))))
            (it "take! returns texts and tagged items"
                (fn []
                  (hold.run-turn (fn []
                                   (tasks.offer! "s" {:tag 4})
                                   (let [(ts items) (tasks.take! :steering)]
                                     (assert.are.same ["s"] ts)
                                     (assert.are.equal 4 (. items 1 :tag)))))))))

(describe "fen.core.tasks cancel fenced on the holder id"
          (fn []
            (before_each (fn [] (tasks.reset!)))
            (after_each (fn [] (tasks.reset!)))
            (it "a Ctrl-C read for turn N lands after N released: turn N+1 is not cancelled"
                (fn []
                  (let [co1 (hold.hold-turn! nil (fn [] (coroutine.yield)))
                        pressed-for (. (tasks.holder) :hid)]
                    (coroutine.resume co1)
                    (coroutine.resume co1)
                    (let [(_co2 hid2) (hold.hold-turn!)]
                      (assert.is_false (tasks.cancel! pressed-for))
                      (assert.is_false (tasks.cancel-requested? hid2))
                      (assert.is_false (. (tasks.holder) :cancel?))))))
            (it "a Ctrl-C meant for an exclusive job does not cancel the following turn"
                (fn []
                  (let [(co hid) (hold.hold-exclusive! (fn [] (coroutine.yield)))]
                    (coroutine.resume co)
                    (coroutine.resume co)
                    (let [(_ hid2) (hold.hold-turn!)]
                      (assert.is_false (tasks.cancel! hid))
                      (assert.is_false (tasks.cancel-requested? hid2))))))
            (it "cancel! arms the current turn or exclusive job; a stale hid is a no-op"
                (fn []
                  (assert.is_false (tasks.cancel! 0) "nothing holds")
                  (let [(_ hid) (hold.hold-exclusive!)]
                    (assert.is_false (tasks.cancel! (+ hid 1)))
                    (assert.is_true (tasks.cancel-current!))
                    (assert.is_true (tasks.cancel-requested? hid))
                    (tasks.release! hid)
                    (assert.is_false (tasks.cancel-requested? hid)))))))

(fn check-triggers []
  (let [tick {:type :next-job}
        job {:type :request-job :spec {}}
        submit {:type :offer-start :text "later" :follow-up? true}
        line (offer "start")
        none [:none :none :none :none]
        ;; Expected spawn kinds for tick, deferred job, immediate job,
        ;; and a submit that only adds a follow-up, respectively.
        cases [[[] [:none :none :exclusive :none]]
               [[job] [:exclusive :none :exclusive :none]]
               [[line] [:turn :none :none :turn]]
               [[job line] [:turn :none :none :turn]]
               [[TURN job] none]
               [[EXCL job line] none]]]
    (each [_ [setup expected] (ipairs cases)]
      (let [m (run (initial) setup)]
        (each [i input (ipairs [tick job EXCL submit])]
          (let [(_next outs) (tasks.step m input)
                spawns (of-type outs :spawn)
                spawn (. spawns 1)]
            (assert.are.equal (. expected i) (or (?. spawn :kind) :none))
            (assert.is_true (<= (length spawns) 1))
            (case (?. spawn :kind)
              :exclusive (assert.are.equal 1 spawn.job.id)
              :turn (assert.are.equal "start" spawn.item.text))))))))

(describe "scheduler trigger permissions"
          (fn []
            (it "starts only the eligible holder and preserves FIFO job identity"
                check-triggers)))

;; #681: holder release is `requestsAbstract.absEndTurn` and the wire's
;; `returned` notice. Every line is accounted for once (taken, released,
;; refused, or cleared), follow-ups survive release, and nothing queued for
;; one turn reaches another.
(fn dispositions [outs]
  "tag -> list of \"<output type>@<turn>\" for every line an output disposes."
  (let [seen {}]
    (each [_ o (ipairs outs)]
      (when (or (= o.type :taken) (= o.type :released) (= o.type :cleared))
        (each [_ item (ipairs (or o.items []))]
          (when (not (. seen item.tag)) (tset seen item.tag []))
          (table.insert (. seen item.tag) (.. o.type "@" (tostring o.turn)))))
      (when (= o.type :refused)
        (when (not (. seen o.tag)) (tset seen o.tag []))
        (table.insert (. seen o.tag) (.. "refused@" (tostring o.turn)))))
    seen))

(describe "fen.core.tasks turn-end steering accounting (#681)"
          (fn []
            (it "a steer offered after the final poll on success is returned to its own turn"
                (fn []
                  (let [m (run (initial) [TURN])
                        hid m.hid
                        (m2 outs) (run m
                                       [{:type :take :queue :steering}
                                        (offer "late" {:tag 7 :turn 1})
                                        (offer "after"
                                               {:tag 8 :follow-up? true})
                                        {:type :release : hid}])]
                    (assert.are.same {7 ["released@1"]} (dispositions outs))
                    (assert.are.equal :none (kind m2))
                    (assert.are.same [] m2.steer)
                    (assert.are.same ["after"] (texts m2.follow-up)))))
            (it "a cancelled turn's queued steer is returned once; its follow-up waits for the next turn"
                (fn []
                  (let [m (run (initial) [TURN])
                        hid m.hid
                        (m2 outs) (run m
                                       [(offer "steer" {:tag 5 :turn 1})
                                        (offer "later"
                                               {:tag 6 :follow-up? true})
                                        {:type :cancel : hid}
                                        ;; the agent takes nothing once cancel is armed
                                        {:type :release : hid}
                                        {:type :offer-start
                                         :text "next"
                                         :tag 10}
                                        {:type :take :queue :steering}
                                        {:type :take :queue :follow-up}])]
                    (assert.are.same {5 ["released@1"] 6 ["taken@2"]}
                                     (dispositions outs))
                    (assert.are.equal 2 m2.n))))
            (it "a stale release after reacquisition neither returns nor drops the new turn's steering"
                (fn []
                  (let [m (run (initial) [TURN])
                        old m.hid
                        m1 (run m
                                [{:type :release :hid old}
                                 {:type :offer-start :text "second" :tag 20}])
                        new m1.hid
                        (m2 outs) (run m1
                                       [(offer "for two" {:tag 9 :turn 2})
                                        {:type :release :hid old}
                                        (offer "for one" {:tag 11 :turn 1})
                                        {:type :take :queue :steering}
                                        {:type :release :hid new}])]
                    (assert.are_not.equal old new)
                    (assert.are.same {9 ["taken@2"] 11 ["refused@2"]}
                                     (dispositions outs))
                    (assert.are.equal 1
                                      (length (icollect [_ o (ipairs outs)]
                                                (when (= o.type :released) o))))
                    (assert.are.equal :none (kind m2)))))))

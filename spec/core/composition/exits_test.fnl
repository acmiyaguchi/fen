;; Exits of the real scheduler (docs/core-refinement.md, item 4): failed
;; spawning, interruption, abandonment, reacquisition and late callbacks.
;; packages/core/tests/tasks_test.fnl checks each exit's end state; these
;; check the ordered dispatch inputs, bus events and outputs across exits.
;;
;; Abandonment semantics, under these assumptions:
;; A1 drop-current! never closes the coroutine; whoever kept it may resume it.
;; A2 a late body reaches the session only through fen.core.tasks with its
;;    own holder id; every such call is fenced on that id.
;; A3 effects outside fen.core.tasks (bus events, tool I/O) are not fenced.
;; So an orderly exit releases from inside the body (reason :exit) and the
;; runtime's second release is a no-op. Abandonment releases from outside
;; with the same :exit reason while the body stays suspended; its late
;; completion can still emit (A3), but cannot cancel, release or deregister
;; a later holder.
(local tasks (require :fen.core.tasks))
(local st (require :fen.core.tasks.state))
(local runtime (require :fen.core.tasks.runtime))
(local events (require :fen.core.extensions.events))
(local hold (require :fen.testing.tasks))

(local BUS [:turn-line-started :steering-returned :error :exits-late])

(fn show [out]
  (case out.type
    :spawn (.. "out:spawn:" out.kind)
    :released (.. "out:released:" out.reason)
    :cancel (.. "out:cancel:" (tostring out.accepted?))
    (where (or :job-started :started :spawn-error)) (.. "out:" out.type)))

(var log [])
(var orig nil)

(fn record! []
  "Log every dispatch input, bus event and kept output, in order."
  (set log [])
  (set orig runtime.dispatch!)
  (set runtime.dispatch! (fn [input]
                           (table.insert log
                                         (.. "in:" input.type ":"
                                             (tostring (or input.hid "-"))))
                           (let [outs (orig input)]
                             (each [_ o (ipairs outs)]
                               (let [s (show o)] (when s (table.insert log s))))
                             outs)))
  (each [_ t (ipairs BUS)]
    (events.on t #(table.insert log (.. "ev:" $1.type)) :exits-test)))

(fn drain! []
  (let [seen log]
    (set log [])
    seen))

(fn jobs []
  (icollect [hid (pairs st.jobs)] hid))

(describe "scheduler exits #spec"
          (fn []
            (before_each (fn [] (tasks.reset!) (record!)))
            (after_each (fn []
                          (set runtime.dispatch! orig)
                          (events.unregister-by-owner :exits-test)
                          (tasks.reset!)))
            (it "a failed spawn consumes the request and its holder id, then fences both"
                (fn []
                  (let [r (tasks.request-job! {:run (fn [] (error "never runs"))
                                               :on-spawn (fn [] (error "adopt"))})]
                    (assert.is_false r.started?)
                    (assert.are.equal 1 r.requested))
                  (assert.are.same ["in:request-job:-"
                                    "ev:error"
                                    "out:job-started"
                                    "out:spawn:exclusive"
                                    "out:released:spawn-failed"
                                    "out:spawn-error"]
                                   (drain!))
                  (assert.are.equal 0 (. (tasks.snapshot) :jobs) "not retried")
                  (assert.are.same [] (jobs))
                  (assert.is_false (tasks.cancel! 1))
                  (assert.is_nil (tasks.release! 1))
                  (assert.are.same ["in:cancel:1"
                                    "out:cancel:false"
                                    "in:release:1"]
                                   (drain!))
                  (let [(_ hid) (hold.hold-turn!)]
                    (assert.are.equal 2 hid "the failed id is not reused")
                    (assert.are.same [hid] (jobs)))))
            (it "cancel before launch cannot arm the holder it raises"
                (fn []
                  (tasks.offer! "x")
                  (assert.is_true (tasks.start-pending?))
                  (assert.is_false (tasks.cancel-current!))
                  (assert.is_false (tasks.cancel! 1) "the next holder id")
                  (let [r (tasks.next-job! {:make-turn (fn [] (fn [] nil))})]
                    (assert.are.equal 1 r.hid)
                    (assert.is_false (. (tasks.holder) :cancel?)))
                  (assert.are.same ["in:offer:-"
                                    "in:cancel:1"
                                    "out:cancel:false"
                                    "in:next-job:-"
                                    "ev:turn-line-started"
                                    "out:started"
                                    "out:spawn:turn"]
                                   (drain!))))
            (it "an interrupted body releases once from inside, before resume returns"
                (fn []
                  (let [marker {}
                        (_ hid) (hold.hold-turn! "t"
                                                 (fn []
                                                   (let [me (. (tasks.holder)
                                                               :hid)]
                                                     (coroutine.yield)
                                                     (when (tasks.cancel-requested? me)
                                                       (error marker))
                                                     :not-reached)))]
                    (tasks.offer! "steer")
                    (tasks.resume-current!)
                    (drain!)
                    (assert.is_true (tasks.cancel! hid))
                    (let [(ok? v done?) (tasks.resume-current!)]
                      (assert.is_false ok?)
                      (assert.are.equal marker v "cancel markers pass through")
                      (assert.is_true done?))
                    (assert.are.same [(.. "in:cancel:" hid)
                                      "out:cancel:true"
                                      (.. "in:release:" hid)
                                      "ev:steering-returned"
                                      "out:released:exit"
                                      (.. "in:release:" hid)]
                                     (drain!))
                    (assert.is_false (tasks.cancel-requested? hid))
                    (assert.are.same [] (jobs)))))
            (it "a dropped holder's late completion after reacquisition is fenced but may still emit"
                (fn []
                  (var late-cancel nil)
                  (let [(old-co old n) (hold.hold-turn! "old"
                                                        (fn []
                                                          (let [me (. (tasks.holder)
                                                                      :hid)]
                                                            (coroutine.yield)
                                                            (set late-cancel
                                                                 (tasks.cancel! me))
                                                            (tasks.release! me)
                                                            (events.emit {:type :exits-late})
                                                            :late)))]
                    (tasks.resume-current!)
                    (drain!)
                    (tasks.drop-current!)
                    (assert.are.equal :suspended (coroutine.status old-co))
                    (assert.are.equal :none (. (tasks.holder) :kind))
                    (assert.are.same [] (jobs))
                    (let [(new-co hid n2) (hold.hold-turn! "new")]
                      (assert.are.equal (+ old 1) hid)
                      (assert.are.equal (+ n 1) n2)
                      (tasks.drop-current! old-co)
                      (let [(ok? v done?) (tasks.resume-current! old-co)]
                        (assert.is_true ok?)
                        (assert.are.equal :late v)
                        (assert.is_true done?))
                      (assert.is_false late-cancel)
                      (assert.are.same [(.. "in:release:" old)
                                        "out:released:exit"
                                        "in:offer-start:-"
                                        "ev:turn-line-started"
                                        "out:started"
                                        "out:spawn:turn"
                                        (.. "in:cancel:" old)
                                        "out:cancel:false"
                                        (.. "in:release:" old)
                                        "ev:exits-late"
                                        (.. "in:release:" old)]
                                       (drain!))
                      (let [h (tasks.holder)]
                        (assert.are.equal :turn h.kind)
                        (assert.are.equal hid h.hid)
                        (assert.is_false h.cancel?))
                      (assert.are.equal new-co (. (tasks.current-job) :co))
                      (assert.are.same [hid] (jobs))
                      (assert.are.equal :suspended (coroutine.status new-co))))))))

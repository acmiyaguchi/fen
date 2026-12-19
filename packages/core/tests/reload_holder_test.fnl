;; Scheduler and reload composition: an exclusive job that refreshes the tasks
;; modules in place through the real loader keeps the session exclusive, and
;; its release (and the scheduling that follows) runs through the refreshed
;; runtime against the persistent holder state.

(local tasks (require :fen.core.tasks))
(local runtime (require :fen.core.tasks.runtime))
(local st (require :fen.core.tasks.state))
(local ext-state (require :fen.core.extensions.state))
(local reload-loader (require :fen.core.extensions.loader.reload))

(local hold (require :fen.testing.tasks))

;; Isolated reload list: dependencies before consumers, as manifests declare.
(local MODS [:fen.core.tasks.runtime :fen.core.tasks])

(fn fp-key [modname]
  (.. "module:" modname))

(fn snapshot-fingerprints []
  (let [cache (or ext-state.reload-fingerprints {})]
    (collect [_ m (ipairs MODS)]
      m
      {:value (. cache (fp-key m))})))

(fn restore-fingerprints! [saved]
  (when (and saved ext-state.reload-fingerprints)
    (each [m {: value} (pairs saved)]
      (tset ext-state.reload-fingerprints (fp-key m) value))))

(fn refresh! []
  "The real in-place loader refresh of MODS: summary, error, modules reloaded."
  (let [progress []
        (summary err) (reload-loader.clear-reload-modules! {:reload-modules MODS}
                                                           []
                                                           #(table.insert progress
                                                                          $.module)
                                                           {:force? true})]
    (values summary err progress)))

(fn recorder [log key dispatch]
  "Wrap dispatch, logging each input type to log[key]; \"release+\" marks a
release that actually released a holder (the oracle for where release ran)."
  (fn [input]
    (let [outs (dispatch input)
          released? (accumulate [r false _ o (ipairs outs)]
                      (or r (= o.type :released)))]
      (table.insert (. log key) (if released? (.. input.type "+") input.type))
      outs)))

(fn resume! [co expected]
  (let [(ok? v) (coroutine.resume co)]
    (assert.is_true ok? v)
    (assert.are.equal expected v)))

(fn enqueue-behind! []
  "Submit one waiting job and one turn; both must wait behind the holder."
  (let [r (tasks.request-job! {:run (fn [] nil) :key :waiting})]
    (assert.is_false r.started? "a requested job waits behind the holder"))
  (let [r (tasks.offer-start! "queued line" {:make-turn (fn [] (fn [] nil))})]
    (assert.is_true r.ok)
    (assert.is_false r.started? "a submitted line waits behind the holder")
    (assert.is_true r.start-pending?)))

(fn assert-exclusive! [hid]
  "hid holds exclusively, the queued work is pending, and nothing starts.
Read-only apart from the scheduler probe, which must start nothing."
  (let [h (tasks.holder)]
    (assert.are.equal :exclusive h.kind)
    (assert.are.equal hid h.hid))
  (let [snap (tasks.snapshot)]
    (assert.are.equal 1 snap.jobs "exactly one waiting job")
    (assert.are.same ["queued line"] snap.follow-up "exactly one pending line"))
  (assert.is_true (tasks.start-pending?) "the pending turn start survives")
  (assert.is_nil (tasks.next-job!) "the scheduler starts nothing")
  (assert.are.equal hid (. (tasks.holder) :hid)))

(describe "fen.core.tasks across an in-place loader refresh"
          (fn []
            (var saved-fps nil)
            (var fresh-dispatch nil)
            (before_each (fn []
                           (tasks.reset!)
                           (set saved-fps (snapshot-fingerprints))
                           (set fresh-dispatch nil)))
            (after_each (fn []
                          ;; Undo the instrumentation on the in-place table.
                          (when fresh-dispatch
                            (set runtime.dispatch! fresh-dispatch))
                          (restore-fingerprints! saved-fps)
                          (tasks.reset!)))
            (it "an exclusive job that reloads the tasks modules stays exclusive and releases through the refreshed runtime"
                (fn []
                  (let [old-dispatch runtime.dispatch!
                        old-request tasks.request-job!
                        report {}
                        body (fn [_hid]
                               (coroutine.yield :before)
                               (let [(summary err progress) (refresh!)]
                                 (set report.err err)
                                 (set report.checked summary.checked)
                                 (set report.progress progress))
                               (set report.inside? (tasks.in-exclusive-job?))
                               (coroutine.yield :after)
                               :done)
                        (co hid) (hold.hold-exclusive! body)]
                    (assert.are.equal :exclusive (. (tasks.current-job) :kind))
                    (assert.are.equal co (. (tasks.current-job) :co))
                    ;; Before the refresh.
                    (let [(ok? v) (coroutine.resume co)]
                      (assert.is_true ok?)
                      (assert.are.equal :before v))
                    ;; Enqueue once, before the refresh; never again below.
                    (enqueue-behind!)
                    (assert-exclusive! hid)
                    ;; The job body runs the real in-place refresh.
                    (let [(ok? v) (coroutine.resume co)]
                      (assert.is_true ok? v)
                      (assert.are.equal :after v))
                    (assert.is_nil report.err)
                    (assert.are.equal (length MODS) report.checked)
                    (assert.are.same MODS report.progress
                                     "every listed module reloaded, in order")
                    (assert.is_true report.inside?
                                    "the refreshed runtime still sees the job's own coroutine")
                    ;; Table identity preserved, behavior replaced, state kept.
                    (assert.are.equal runtime
                                      (. package.loaded :fen.core.tasks.runtime))
                    (assert.are.equal tasks (. package.loaded :fen.core.tasks))
                    (assert.are.equal st
                                      (. package.loaded :fen.core.tasks.state))
                    (assert.are_not.equal old-dispatch runtime.dispatch!)
                    (assert.are_not.equal old-request tasks.request-job!)
                    (assert.are.equal co (. st.jobs hid :co))
                    ;; After the refresh: still exclusive; the work enqueued
                    ;; before it survived, unduplicated, in the persistent
                    ;; machine.
                    (assert-exclusive! hid)
                    ;; Release must resolve dispatch! through the module table.
                    (set fresh-dispatch runtime.dispatch!)
                    (let [log {:fresh []}]
                      (set runtime.dispatch!
                           (recorder log :fresh fresh-dispatch))
                      (resume! co :done)
                      (assert.are.equal :dead (coroutine.status co))
                      (assert.are.same [:release+] log.fresh)
                      (set runtime.dispatch! fresh-dispatch))
                    (assert.are.equal :none (. (tasks.holder) :kind))
                    (assert.is_nil (. st.jobs hid)
                                   "the released job is forgotten")
                    (assert.is_false (tasks.cancel! hid) "the old hid is stale")
                    ;; The scheduler resumes: the pending turn before the job.
                    (let [turn (tasks.next-job! {:make-turn (fn []
                                                              (fn [] :turned))})]
                      (assert.are.equal :turn turn.kind)
                      (assert.is_true (> turn.hid hid))
                      (assert.are.equal "queued line" turn.item.text)
                      (let [(ok? v done?) (tasks.resume-current!)]
                        (assert.is_true ok?)
                        (assert.are.equal :turned v)
                        (assert.is_true done?)))
                    (assert.are.equal :none (. (tasks.holder) :kind))
                    (assert.are.same [] (. (tasks.snapshot) :follow-up)
                                     "the one pending line ran")
                    (let [job (tasks.next-job!)]
                      (assert.are.equal :exclusive job.kind)
                      (assert.is_true (> job.hid hid))
                      (let [(ok? _ done?) (tasks.resume-current!)]
                        (assert.is_true ok?)
                        (assert.is_true done?)))
                    (assert.are.equal :none (. (tasks.holder) :kind))
                    (assert.are.equal 0 (. (tasks.snapshot) :jobs)
                                      "the one waiting job ran")
                    (assert.is_nil (tasks.next-job!)
                                   "no duplicate work remains")
                    (assert.is_nil (next st.jobs)
                                   "the job table is empty again"))))
            (it "negative control: a seeded dispatch! captured by a suspended frame stays stale, the next dynamic call is fresh, and the old holder cannot interfere"
                (fn []
                  (let [log {:old [] :fresh []}
                        seeded (recorder log :old runtime.dispatch!)
                        report {}
                        body (fn [hid]
                               ;; The seeded bug: a frame-local capture taken
                               ;; before the refresh, used after it.
                               (let [captured runtime.dispatch!]
                                 (coroutine.yield :captured)
                                 (set report.err (select 2 (refresh!)))
                                 (set report.dynamic runtime.dispatch!)
                                 (coroutine.yield :refreshed)
                                 ;; Same old frame: one dynamic call (a probe
                                 ;; that starts nothing), then release through
                                 ;; the capture instead of the module table.
                                 (tasks.next-job!)
                                 (captured {:type :release : hid})
                                 (coroutine.yield :released)
                                 ;; Released, the old holder acts again while
                                 ;; the next holder runs.
                                 (set report.cancel
                                      (captured {:type :cancel : hid}))
                                 (captured {:type :release : hid})
                                 :done))]
                    ;; after_each restores the unseeded dispatch! on early failure.
                    (set fresh-dispatch runtime.dispatch!)
                    (set runtime.dispatch! seeded)
                    (let [(co hid) (hold.hold-exclusive! body)]
                      (resume! co :captured)
                      (enqueue-behind!)
                      (set log.old [])
                      (resume! co :refreshed)
                      (assert.is_nil report.err)
                      (assert.are.same [] log.old
                                       "the refresh dispatches nothing")
                      (assert.are_not.equal seeded runtime.dispatch!
                                            "the refresh replaced the seeded field in place")
                      (assert.are.equal runtime.dispatch! report.dynamic
                                        "the old frame's next lookup is fresh")
                      (set fresh-dispatch runtime.dispatch!)
                      (set runtime.dispatch!
                           (recorder log :fresh fresh-dispatch))
                      (resume! co :released)
                      (assert.are.same [:next-job] log.fresh
                                       "the dynamic call ran the refreshed dispatch!")
                      ;; The oracle the positive test relies on rejects this
                      ;; variant: the effective release bypassed the refresh.
                      (assert.are.same [:release+] log.old
                                       "the release ran the captured pre-refresh dispatch!")
                      (assert.are.equal :none (. (tasks.holder) :kind))
                      (assert.is_nil (. st.jobs hid))
                      ;; Pending work survived; the refreshed scheduler starts
                      ;; the turn ahead of the job.
                      (let [snap (tasks.snapshot)]
                        (assert.are.equal 1 snap.jobs)
                        (assert.are.same ["queued line"] snap.follow-up))
                      (let [turn (tasks.next-job! {:make-turn (fn []
                                                                (fn []
                                                                  (coroutine.yield :turn-held)
                                                                  :turned))})]
                        (assert.are.equal :turn turn.kind)
                        (assert.is_true (> turn.hid hid))
                        (resume! turn.co :turn-held)
                        ;; The old frame finishes while the turn holds: its
                        ;; stale cancel and release, and run-held's exit
                        ;; release through the module table, are all fenced.
                        (set log.old [])
                        (set log.fresh [])
                        (resume! co :done)
                        (assert.are.equal :dead (coroutine.status co))
                        (assert.is_false (. report.cancel 1 :accepted?))
                        (assert.are.same [:cancel :release] log.old)
                        (assert.are.same [:release] log.fresh)
                        (let [h (tasks.holder)]
                          (assert.are.equal :turn h.kind)
                          (assert.are.equal turn.hid h.hid)
                          (assert.is_false h.cancel?))
                        (assert.are.equal turn.co (. st.jobs turn.hid :co))
                        (assert.are.same [] (. (tasks.snapshot) :follow-up))
                        (assert.are.equal 1 (. (tasks.snapshot) :jobs)
                                          "the waiting job is untouched")
                        (let [(ok? v done?) (tasks.resume-current!)]
                          (assert.is_true ok?)
                          (assert.are.equal :turned v)
                          (assert.is_true done?)))
                      (assert.are.same [:release :release+] log.fresh)
                      (let [job (tasks.next-job!)]
                        (assert.are.equal :exclusive job.kind)
                        (let [(ok? _ done?) (tasks.resume-current!)]
                          (assert.is_true ok?)
                          (assert.is_true done?)))
                      (assert.is_nil (tasks.next-job!))
                      (assert.is_nil (next st.jobs))))))))

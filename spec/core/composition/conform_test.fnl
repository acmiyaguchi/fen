;; Drive the mailbox, real agent and parallel tools at parent yield boundaries.
(local testing (require :fen.testing))
(local json (require :fen.util.json))
(local types (require :fen.core.types))
(local tasks (require :fen.core.tasks))
(local submit (require :fen.core.turn.submit))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))
(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

(fn provider.complete []
  (let [reply (assert provider.reply "unexpected provider request")]
    (set provider.reply nil)
    reply))

(fn int [n] (tonumber (. n "#bigint")))

(fn replay [path seen]
  (tasks.reset!)
  (local states (. (json.decode (testing.read-file! path)) :states))
  (var owner 0)
  (var outcome :none)
  (var batch 0)
  (local pending [])
  (var launched [])
  (var serial 0)
  (var job-ran? false)

  (fn check-owner []
    (let [h (tasks.holder)]
      (assert.are.equal :turn h.kind)
      (assert.are.equal owner h.hid)))

  (fn execute [args _ctx yield!]
    (check-owner)
    (set batch (. (tasks.holder) :hid))
    (table.insert launched args.id)
    (yield!)
    (yield!)
    (check-owner)
    {:content [(types.text-block args.id)]})

  (fn observe [ev]
    (when (= ev.type :message-appended)
      (check-owner)
      (let [m ev.message]
        (case m.role
          :assistant (each [_ block (ipairs m.content)]
                       (when (= block.type :tool-call)
                         (table.insert pending block.id)))
          :tool-result (do
                         (assert.are.equal (table.remove pending 1)
                                           m.tool-call-id)
                         (if (tasks.cancel-requested? owner)
                             (assert.is_true m.is-error?)
                             (assert.are.equal m.tool-call-id
                                               (. m.content 1 :text)))
                         (when (= (length pending) 0) (set batch 0)))))))

  (local tool {:name :work
               :label :work
               :description "test"
               :parameters {:type :object :properties {}}
               :parallel-safe? true
               :parallel-cap 2
               : execute})
  (local state {:mailbox? true
                :agent (agent.make-agent {:model :test
                                          :tools [tool]
                                          :on-event observe})})

  (fn body [a text cancelled?]
    (set owner (. (tasks.holder) :hid))
    (set outcome :none)
    (let [(_ result) (agent.step a text cancelled?)]
      (check-owner)
      (set outcome result.status)
      (set owner 0)
      ;; Observe close independently of the held coroutine's final release.
      (coroutine.yield)))

  (fn resume [done?]
    (let [(ok? v dead?) (tasks.resume-current!)]
      (assert ok? (tostring v))
      (assert.are.equal done? dead?)))

  (each [_ st (ipairs states)]
    (let [action (. st "mbt::actionTaken")
          l st.lease]
      (tset seen action true)
      (case action
        :init nil
        :offer (tasks.offer! "go")
        :start (do
                 (submit.start-queued! state body)
                 (resume false))
        :requestJob (tasks.request-job! {:run (fn []
                                                (assert.are.equal 0 owner)
                                                (assert.are.equal 0 batch)
                                                (set job-ran? true))})
        :exclusive (tasks.next-job!)
        :stale (let [old (- (. (tasks.holder) :hid) 1)]
                 (tasks.cancel! old)
                 (tasks.release! old))
        :cancel (tasks.cancel! owner)
        :calls (do
                 (set serial (+ serial 1))
                 (set launched [])
                 (set provider.reply
                      (types.assistant-message {:stop-reason :tool-use
                                                :content (fcollect [i 1 2]
                                                           (let [id (.. serial
                                                                        "-" i)]
                                                             (types.tool-call-block id
                                                                                    :work
                                                                                    {: id})))}))
                 (resume false)
                 (assert.are.same [] launched))
        :launch (do
                  (resume false)
                  (assert.are.same pending launched))
        :commit (resume false)
        :abort (do
                 (tset seen (if (= batch 0) :before :during) true)
                 (let [count (length launched)]
                   (resume false)
                   (assert.are.equal count (length launched))))
        :finish (do
                  (set provider.reply
                       (types.assistant-message {:stop-reason :stop
                                                 :content [(types.text-block "done")]}))
                  (resume false))
        :closeTurn (resume false)
        :release (let [job? (= (. (tasks.holder) :kind) :exclusive)]
                   (resume true)
                   (when job? (assert.is_true job-ran?)))
        :schedule nil
        _ (error (.. "unknown model action " action)))
      (let [h (tasks.holder)]
        (assert.are.equal l.kind h.kind)
        (assert.are.equal (int l.hid) h.hid)
        (assert.are.equal (int l.n) h.n)
        (assert.are.equal l.cancel h.cancel?)
        (assert.are.equal l.startReq (tasks.start-pending?))
        (assert.are.equal l.exReq (> (. (tasks.snapshot) :jobs) 0))
        (assert.are.equal st.turn.turnOpen (> owner 0))
        (assert.are.equal (int st.owner) owner)
        (assert.are.equal (int st.runOwner) (if corrupt? 0 batch))
        (assert.are.equal st.turn.outcome outcome)
        (assert.are.equal (length st.turn.open) (length pending))))))

(describe "mailbox turn and parallel batch composition #slow #spec"
          (fn []
            (it "refines lease, cancellation and delivery across parent yields"
                (fn []
                  (finally tasks.reset!)
                  (let [seen {}
                        paths (testing.quint-traces {:cwd "spec/core/composition"
                                                     :model "model.qnt"
                                                     :main :composition
                                                     :mbt true
                                                     :samples 100
                                                     :max-steps 20}
                                                    finally)]
                    (each [_ path (ipairs paths)] (replay path seen))
                    (each [_ action (ipairs [:before
                                             :during
                                             :commit
                                             :exclusive
                                             :stale])]
                      (assert (. seen action) (.. "missing coverage " action))))))))

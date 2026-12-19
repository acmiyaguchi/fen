;; Reverse direction: drive the real mailbox, agent and two yielding tools under
;; stimuli chosen by a fixed pseudo-random walk, not by Quint's enabled actions.
;; Project each concrete step into a ground allowed(...) claim against the
;; independent relation in ./allowed.qnt.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local effects (require :spec.core.composition.effects))
(local observations (require :spec.core.observations))
(local types (require :fen.core.types))
(local tasks (require :fen.core.tasks))
(local submit (require :fen.core.turn.submit))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(local WALKS 160)
(local STEPS 40)
;; Draw stimuli independently, then cap queued jobs and offers. Cancel targets are
;; stable holder ids 0..5, so most are stale and some hit the holder.
(local STIMULI [:offer :start :request :cancel :reply :answer :tick :tick])
(local IGNORED {:counts true
                :spawn true
                :forget true
                :enter true
                :user true
                :execute true
                :resumed true
                :round true
                :yielded true
                :unwound true
                :settled true})

;; The provider waits, yielding, until the driver stages a reply.
(fn provider.complete [_api _model _context _opts _stream yield!]
  (while (not provider.reply) (yield!))
  (let [reply provider.reply]
    (set provider.reply nil)
    reply))

(var seed 0)
(fn rand [n]
  (set seed (% (+ (* seed 1103515245) 12345) 2147483648))
  (+ 1 (% (// seed 65536) n)))

;; Fixed projection of one recorded effect to a relation label, or nil.
;; Anything unlisted keeps its raw kind so a surprise cannot pass silently.
(fn label [[kind id detail]]
  (case kind
    :admitted :offered
    :refused :refused
    :rejected :refused
    :started :started
    :requested :requested
    :job-started :exclusive
    :released :released
    :cancel (if detail :cancelAck :refused)
    :launched (when (= id 1) :launched)
    :assistant (case detail
                 :tool-use :calls
                 :stop :answer
                 :aborted :aborted
                 _ (.. "assistant:" (tostring detail)))
    :result (.. "result:" id)
    :synthetic (.. "cancelled:" id)
    :close (when (= detail :ok) :closed)
    _ (when (not (. IGNORED kind)) (tostring kind))))

(fn q [s] (string.format "%q" s))

(fn claim [a kind id b labels]
  (let [v #(string.format "vis(%s, %d, %d, %s, %s, %s, %d, %s, %s, %d, %d, %s)"
                          (q $.holder) $.hid $.n (tostring $.cancel)
                          (tostring $.startReq) (tostring $.exReq) $.owner
                          (tostring $.turnOpen) (tostring $.awaiting) $.calls
                          $.runOwner (q $.outcome))]
    (string.format "allowed(%s, inp(%s, %d), %s, [%s])" (v a) (q kind) id (v b)
                   (table.concat (icollect [_ l (ipairs labels)] (q l)) ", "))))

;; Read attribution from the interpreter's effects, independently of the
;; source state used to classify the stimulus. Every child must agree.
(fn attribution [kind raw target]
  (let [source (. {:reply :assistant
                   :answer :assistant
                   :launch :execute
                   :commit :result
                   :release :released} kind)]
    (if (= kind :cancel) target source
        (let [ids (icollect [_ [tag id detail] (ipairs raw)]
                    (when (= tag source)
                      (if (or (= tag :execute) (= tag :result)) detail id)))]
          (assert.are.equal (if (or (= kind :launch) (= kind :commit)) 2 1)
                            (length ids))
          (each [_ hid (ipairs ids)] (assert.are.equal (. ids 1) hid))
          (. ids 1)) 0)))

(fn walk [monitor claims seen]
  (tasks.reset!)
  (monitor.drain)
  (set provider.reply nil)
  (var owner 0)
  (var outcome :none)
  (var batch 0)
  (local pending [])

  (fn execute [args _ctx yield!]
    (set batch (. (tasks.holder) :hid))
    (assert.are.equal owner batch)
    (monitor.record :execute (tonumber args.id) batch)
    (yield!)
    (yield!)
    {:content [(types.text-block (.. "out " args.id))]})

  (fn observe [ev]
    (when (= ev.type :message-appended)
      (let [m ev.message
            hid (. (tasks.holder) :hid)]
        (assert.are.equal owner hid)
        (case m.role
          :assistant (do
                       (monitor.record :assistant hid m.stop-reason)
                       (each [_ block (ipairs m.content)]
                         (when (= block.type :tool-call)
                           (table.insert pending block.id))))
          :tool-result (do
                         (monitor.record (if m.is-error? :synthetic :result)
                                         (tonumber m.tool-call-id) hid)
                         (assert.are.equal (table.remove pending 1)
                                           m.tool-call-id)
                         (when (= 0 (length pending)) (set batch 0)))))))

  (local state {:mailbox? true
                :agent (agent.make-agent {:model :test
                                          :tools [{:name :work
                                                   :label :work
                                                   :description "test"
                                                   :parameters {:type :object
                                                                :properties {}}
                                                   :parallel-safe? true
                                                   :parallel-cap 2
                                                   : execute}]
                                          :on-event observe})})

  (fn body [a text cancelled?]
    (set owner (. (tasks.holder) :hid))
    (monitor.record :enter owner)
    (set outcome :none)
    (let [(_ result) (agent.step a text cancelled?)]
      (set outcome result.status)
      (monitor.record :close owner outcome)
      (set owner 0)
      (coroutine.yield)))

  (fn alpha []
    (let [h (tasks.holder)
          msgs state.agent.messages
          last (. msgs (length msgs))
          open? (> owner 0)]
      {:holder h.kind
       :hid h.hid
       :n h.n
       :cancel h.cancel?
       :startReq (tasks.start-pending?)
       :exReq (> (. (tasks.snapshot) :jobs) 0)
       :owner owner
       :turnOpen open?
       :awaiting (and open? (not= nil last)
                      (or (= last.role :user) (= last.role :tool-result)))
       :calls (length pending)
       :runOwner batch
       :outcome (tostring outcome)}))

  (fn resume! []
    (when (tasks.current-job)
      (let [(ok? v) (tasks.resume-current!)]
        (assert ok? (tostring v)))
      true))

  (fn stage [stop calls?]
    (set provider.reply
         (types.assistant-message {:stop-reason stop
                                   :content (if calls?
                                                (fcollect [i 1 2]
                                                  (types.tool-call-block (tostring i)
                                                                         :work
                                                                         {:id i}))
                                                [(types.text-block "done")])})))

  (for [_ 1 STEPS]
    (let [a (alpha)
          pick (. STIMULI (rand (length STIMULI)))
          ;; Keep one outstanding offer and one job in the visible domain.
          stimulus (if (or (and (= pick :offer) (or a.startReq a.exReq))
                           (and (= pick :request) (or a.exReq (not a.turnOpen))))
                       :start
                       pick)
          target (- (rand 6) 1)]
      (set provider.reply nil)
      (var ran? false)
      (case stimulus
        :offer (tasks.offer! "go" {:turn 0})
        :start (when (submit.start-queued! state body) (resume!))
        :request (tasks.request-job! {:run (fn [] nil)})
        :cancel (tasks.cancel! target)
        :reply (do
                 (stage :tool-use true)
                 (set ran? (resume!)))
        :answer (do
                  (stage :stop false)
                  (set ran? (resume!)))
        :tick (set ran? (resume!)))
      (let [raw (monitor.drain)
            labels (icollect [_ e (ipairs raw)] (label e))
            b (alpha)
            ;; Classify from the source state and stimulus only. A lost
            ;; launch or commit must never turn into a silent tick.
            kind (case stimulus
                   :offer :offer
                   :request :request
                   :start (if (and (= a.holder :none) a.exReq) :exclusive
                              :start)
                   :cancel :cancel
                   _ (if (= a.holder :none) :tick
                         (not a.turnOpen) :release
                         a.cancel :abort
                         (> a.runOwner 0) :commit
                         (> a.calls 0) :launch
                         (not a.awaiting) :close
                         (= stimulus :tick) :tick
                         stimulus))
            id (attribution kind raw target)]
        (assert.is_true (effects.registered? (tasks.holder)))
        (tset claims (claim a kind id b labels) kind)
        (when (and (> id 0) (not= kind :cancel))
          (tset claims (.. "not(" (claim a kind (- id 1) b labels) ")")
                :wrong-owner))
        (tset seen kind (+ 1 (or (. seen kind) 0)))
        (tset seen :steps (+ 1 (or seen.steps 0)))
        (when (and (= kind :start) (not= a.holder :none)) (set seen.busy true))
        (when (and (= kind :cancel)
                   (not (and (= target a.hid) (not= a.holder :none))))
          (set seen.stale true))
        (when (and (= kind :tick) ran?) (set seen.silent true))
        (when (= kind :abort)
          (if (not= a.runOwner 0) (set seen.during true)
              (= a.calls 2) (set seen.before true)))))))

(describe "mailbox composition against the independent relation #slow #spec"
          (fn []
            (it "allows every step of randomly driven runs and rejects a corrupted one"
                (fn []
                  (finally tasks.reset!)
                  (let [claims {}
                        seen {}
                        monitor (effects.install finally)]
                    (for [w 1 WALKS]
                      (set seed w)
                      (walk monitor claims seen))
                    (let [distinct (accumulate [n 0 _ (pairs claims)] (+ n 1))
                          wrong (accumulate [n 0 _ k (pairs claims)]
                                  (if (= k :wrong-owner) (+ n 1) n))
                          report (table.concat (icollect [k v (pairs seen)]
                                                 (.. k "=" (tostring v)))
                                               " ")]
                      (assert.are.equal (* WALKS STEPS) seen.steps)
                      (assert.are.equal 466 (- distinct wrong))
                      (assert.are.equal 57 wrong)
                      (each [_ k (ipairs [:offer
                                          :start
                                          :request
                                          :exclusive
                                          :cancel
                                          :reply
                                          :answer
                                          :launch
                                          :commit
                                          :abort
                                          :close
                                          :release
                                          :tick
                                          :busy
                                          :stale
                                          :silent
                                          :before
                                          :during])]
                        (assert (. seen k)
                                (.. "missing coverage " k ": " report)))
                      (print (.. "reverse: " (- distinct wrong)
                                 " distinct edges, " wrong
                                 " wrong-owner probes, " report))
                      ;; Assert the negation in Quint so a verifier error
                      ;; cannot masquerade as rejection of a bad commit.
                      (let [commits (icollect [c kind (pairs claims)]
                                      (when (= kind :commit) c))]
                        (each [_ good (ipairs commits)]
                          (let [bad (good:gsub "\"result:1\", \"result:2\""
                                               "\"result:2\", \"result:1\"")]
                            (assert.are_not.equal good bad)
                            (tset claims (.. "not(" bad ")") :reordered))))
                      (observations.verify claims
                                           "spec/core/composition/allowed.qnt"
                                           :allowed finally 200)))))))

;; Variable parallel batches inside a real mailbox turn: one to three calls,
;; caps one to three, normal and inverted finish order, cancelled at every
;; parent resume. Test-only probes on the batch machine attribute each result
;; to the batch commit or to the close-turn boundary.
(local types (require :fen.core.types))
(local tasks (require :fen.core.tasks))
(local submit (require :fen.core.turn.submit))
(local machine (require :fen.core.batch.machine))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))
(local CANCELLED "[cancelled] tool call cancelled before completion")
(local probe {})

(fn provider.complete []
  (assert (table.remove provider.replies 1) "unexpected provider request"))

(fn instrument! []
  "Record the committed prefix and tag the result each settle precedes.
   Returns the restore function."
  (let [step machine.step
        settle machine.settle]
    (set machine.step (fn [m input]
                        (let [m2 (step m input)]
                          (when (= m2.phase :commit) (set probe.last m2.last))
                          m2)))
    (set machine.settle (fn [outcome unwind]
                          (set probe.tag :batch)
                          (settle outcome unwind)))
    (fn []
      (set machine.step step)
      (set machine.settle settle))))

(fn run [n cap order cancel-at seen]
  (tasks.reset!)
  (set probe.tag nil)
  (set probe.last nil)
  (var owner 0)
  (var status nil)
  (var active 0)
  (var peak 0)
  (local done {})
  (local finished [])
  (local results [])
  (local calls [])

  (fn check-owner []
    (let [h (tasks.holder)]
      (assert.are.equal :turn h.kind)
      (assert.are.equal owner h.hid)))

  (fn execute [args _ctx yield!]
    (check-owner)
    (set active (+ active 1))
    (set peak (math.max peak active))
    (let [(ok? err) (pcall #(for [_ 1 args.steps] (yield!)))]
      (set active (- active 1))
      (when (not ok?) (error err 0)))
    (check-owner)
    (tset done args.id true)
    (table.insert finished args.id)
    {:content [(types.text-block args.id)]})

  (fn observe [ev]
    (case ev.type
      :tool-call (table.insert calls ev.id)
      :message-appended (when (= ev.message.role :tool-result)
                          (check-owner)
                          (let [m ev.message]
                            (table.insert results
                                          {:id m.tool-call-id
                                           :text (. m.content 1 :text)
                                           :error? (= true m.is-error?)
                                           :by (or probe.tag :close)})
                            (set probe.tag nil)))))

  (local tool {:name :work
               :label :work
               :description "test"
               :parameters {:type :object :properties {}}
               :parallel-safe? true
               :parallel-cap cap
               : execute})
  (local state {:mailbox? true
                :agent (agent.make-agent {:model :test
                                          :tools [tool]
                                          :on-event observe})})

  (fn body [a text cancelled?]
    (set owner (. (tasks.holder) :hid))
    (let [(_ result) (agent.step a text cancelled?)]
      (check-owner)
      (set status result.status)
      (set owner 0)
      (coroutine.yield)))

  (set provider.replies
       [(types.assistant-message {:stop-reason :tool-use
                                  :content (fcollect [i 1 n]
                                             (let [id (.. "c" i)
                                                   steps (if (= order :normal)
                                                             i
                                                             (- n i -1))]
                                               (types.tool-call-block id :work
                                                                      {: id
                                                                       : steps})))})
        (types.assistant-message {:stop-reason :stop
                                  :content [(types.text-block "done")]})])
  (tasks.offer! "go")
  (submit.start-queued! state body)
  (var resumes 0)
  (var dead? false)
  (var cancelled? false)
  (while (not dead?)
    (when (and (= resumes cancel-at) (> owner 0))
      (tasks.cancel! owner)
      (set cancelled? true))
    (let [(ok? v d) (tasks.resume-current!)]
      (assert ok? (tostring v))
      (set dead? d))
    (set resumes (+ resumes 1))
    (assert (< resumes 200) "turn did not finish"))
  (assert.are.equal (if cancelled? :cancelled :ok) status)
  (assert.are.equal :none (. (tasks.holder) :kind))
  (assert.is_nil (tasks.current-job))
  (when (not cancelled?)
    (assert.are.equal (math.min n cap) peak)
    (when (>= cap n)
      (assert.are.same (fcollect [i 1 n]
                         (.. "c" (if (= order :normal) i (+ 1 (- n i)))))
                       finished)))
  (assert (<= peak cap) "cap exceeded")
  (assert.are.equal 0 active)
  (if (= (length provider.replies) 2)
      (do
        ;; Cancelled before the provider produced any calls.
        (assert.are.same [] results)
        (tset seen :early true))
      (let [ids (fcollect [i 1 n] (.. "c" i))
            prefix (accumulate [l 0 i id (ipairs ids)] (if (. done id) i l))]
        ;; Every call answered once, in call order, announced once.
        (assert.are.same ids (icollect [_ r (ipairs results)] r.id))
        (assert.are.same ids calls)
        ;; The batch commits exactly the prefix through its last finisher.
        (assert.are.equal prefix (or probe.last 0) "wrong commit cutoff")
        (each [i id (ipairs ids)]
          (let [r (. results i)]
            (if (. done id)
                (assert.are.same {: id :text id :error? false :by :batch} r)
                (assert.are.same {: id
                                  :text CANCELLED
                                  :error? true
                                  :by (if (<= i prefix) :batch :close)}
                                 r))
            (when (and (not (. done id)) (< i prefix))
              (tset seen :gap true))
            (when (and (= r.by :close) (> prefix 0)) (tset seen :tail true))))
        (when (= status :ok)
          (assert.are.equal n prefix))
        (when cancelled?
          (tset seen (if (= prefix 0) :before
                         (< prefix n) :partial
                         :after) true))))
  resumes)

(describe "variable parallel batches in a mailbox turn #slow #spec"
          (fn []
            (it "rejects a commit that reports a shorter prefix"
                (fn []
                  (finally tasks.reset!)
                  (finally (instrument!))
                  (let [step machine.step]
                    (set machine.step
                         (fn [m input]
                           (let [next-state (step m input)]
                             (when (= next-state.phase :commit)
                               (set probe.last (- next-state.last 1)))
                             next-state))))
                  (let [(ok? err) (pcall run 3 3 :inverted nil {})]
                    (assert (and (not ok?)
                                 (string.find (tostring err)
                                              "wrong commit cutoff" 1 true))))))
            (it "commits the finished prefix and leaves the rest to close"
                (fn []
                  (finally tasks.reset!)
                  (finally (instrument!))
                  (var runs 0)
                  (let [seen {}]
                    (for [n 1 3]
                      (for [cap 1 3]
                        (each [_ order (ipairs [:normal :inverted])]
                          (let [total (run n cap order nil seen)]
                            (set runs (+ runs total -1))
                            ;; Last resume returns the wrapper after close.
                            (for [k 1 (- total 2)]
                              (run n cap order k seen))))))
                    (print (.. "mailbox batch schedules: " runs))
                    (each [_ key (ipairs [:early
                                          :before
                                          :partial
                                          :after
                                          :gap
                                          :tail])]
                      (assert (. seen key) (.. "missing coverage " key))))))))

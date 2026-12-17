;; Project actual agent.step observations into turnAbstract. Check the distinct
;; edges with Quint itself so this harness never reimplements absNext.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local policy (require :spec.core.turn.policy))
(local testing (require :fen.testing))
(local types (require :fen.core.types))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(fn snapshot [s]
  (string.format "{open:[%s],turnOpen:%s,awaiting:%s,outcome:\"%s\",errSignalled:%s,replies:%s}"
                 (table.concat s.open ",") s.turnOpen s.awaiting s.outcome
                 s.errSignalled s.replies))

(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

;; Re-read the actual transcript, including on close. Match absOf in
;; spec/agent-loop/model.qnt. Error replies and empty abort markers are
;; diagnostics, so neither changes the last context role or reply parity.
(fn project [messages signalled? cancelling? outcome]
  (let [open []]
    (var replies false)
    (var last-role nil)
    (each [_ m (ipairs messages)]
      (case m.role
        :user (set last-role :user)
        :assistant (when (not (or (= m.stop-reason :error)
                                  (and (= m.stop-reason :aborted)
                                       (= 0 (length m.content)))))
                     (set last-role :assistant)
                     (set replies (not replies))
                     (each [_ call (ipairs (types.assistant-tool-calls m))]
                       (table.insert open (tonumber call.id))))
        :tool-result
        (when (not (and corrupt? cancelling? m.is-error? (= m.tool-call-id "2")))
          (assert.are.equal (. open 1) (tonumber m.tool-call-id))
          (table.remove open 1)
          (set last-role :tool-result))))
    {: open
     : replies
     :turnOpen (not outcome)
     :outcome (or outcome :none)
     :errSignalled signalled?
     :awaiting (and (= 0 (length open)) (not= last-role nil)
                    (not= last-role :assistant))}))

(fn exercise [edges scenario ?cancel-at]
  (var messages [])
  (var signalled? false)
  (var prev "absInit")
  (var requests 0)
  (var executions 0)
  (var yields 0)
  (var cancelling? false)
  (var appended 0)
  (var follow? scenario.follow?)

  (fn record [?outcome]
    (let [now (snapshot (project messages signalled? cancelling? ?outcome))]
      (tset edges (.. "absNext(" prev "," now ") and absInv(" now ")") true)
      (set prev now)))

  (fn observe [ev]
    (case ev.type
      :error (do
               (set signalled? true)
               (record))
      :message-appended (do
                          (set messages ev.agent.messages)
                          (set appended (+ appended 1))
                          (assert.are.equal ev.message (. messages appended))
                          (record))))

  (fn provider.complete [api model context _opts _event yield!]
    (yield!)
    (let [request (project context.messages signalled? cancelling? nil)]
      (assert.is_true request.awaiting)
      (assert.are.same [] request.open))
    (set requests (+ requests 1))
    (let [stop (assert (. scenario.script requests)
                       "unexpected provider request")
          content (if (or (= stop :length) (= stop :tool-use))
                      [(types.tool-call-block "1" :probe {})
                       (types.tool-call-block "2" :probe {})]
                      [(types.text-block "reply")])]
      (types.assistant-message {: api
                                : model
                                :provider :test
                                : content
                                :stop-reason stop})))

  (let [tool {:name :probe
              :label :probe
              :description :probe
              :parameters {:type :object :properties {}}
              :parallel-safe? scenario.parallel?
              :execute (fn [_args _ctx yield!]
                         (yield!)
                         (set executions (+ executions 1))
                         {:content [(types.text-block "ok")]})}
        a (agent.make-agent {:provider-name :test
                             :model :test
                             :tools [tool]
                             :on-event observe
                             :get-steering (fn []
                                             (when (and scenario.steer?
                                                        (= requests 1))
                                               ["redirect"]))
                             :get-follow-up (fn []
                                              (when follow? (set follow? false)
                                                ["again"]))
                             :tool-context (when scenario.crash?
                                             (fn [] (error "probe crash")))})
        co (coroutine.create #(agent.step a "go"
                                          (fn []
                                            (set cancelling?
                                                 (= yields ?cancel-at))
                                            cancelling?)
                                          {:tool-choice scenario.choice}))]
    (while (not= :dead (coroutine.status co))
      (let [(ok result outcome) (coroutine.resume co)]
        (if (not ok)
            (do
              (assert scenario.crash? (tostring result))
              (assert.truthy (string.find (tostring result) "probe crash"))
              ;; The caller observes a rethrown crash directly. Ordinary errors
              ;; must still have arrived through the event callback.
              (set signalled? true)
              (record))
            (= :dead (coroutine.status co))
            (assert.are.equal a.outcome outcome)
            (set yields (+ yields 1)))))
    (assert.are.equal (length a.messages) appended)
    (assert.are.equal (if ?cancel-at :cancelled scenario.status)
                      a.outcome.status)
    (when (not ?cancel-at)
      (assert.are.equal (length scenario.script) requests)
      (assert.are.equal scenario.executions executions))
    (set messages a.messages)
    (record a.outcome.status)
    yields))

(fn verify [edges source module-name]
  (let [dir (testing.make-tmpdir)
        file (.. dir "/observed.qnt")
        lines ["module observed {"
               (string.format "  import %s.* from %q" module-name
                              (.. "./" source))]]
    (finally #(testing.rmtree dir))
    (testing.write-file (.. dir "/" source ".qnt")
                        (testing.read-file! (.. "spec/core/turn/" source ".qnt")))
    (each [i edge (ipairs (doto (icollect [e (pairs edges)] e)
                            (table.sort)))]
      (table.insert lines
                    (.. "  run edge" i "Test = assert(" edge ") // "
                        (tostring (. edges edge)))))
    (table.insert lines "}")
    (testing.write-file file (table.concat lines "\n"))
    (let [log (.. dir "/report")
          ok (os.execute (.. (testing.shellquote (or (os.getenv :QUINT) :quint))
                             " test " (testing.shellquote file) " >"
                             (testing.shellquote log) " 2>&1"))]
      (when (not ok)
        (error (.. (testing.read-file! log) "\n" (table.concat lines "\n")))))))

(describe "agent.step refines turnAbstract"
          (fn []
            (it "checks observed transitions including cancellation at every cooperative yield"
                (fn []
                  (let [edges {}]
                    (each [_ scenario (ipairs [{:script [:stop :stop]
                                                :follow? true
                                                :status :ok
                                                :executions 0}
                                               {:script [:length :stop]
                                                :status :ok
                                                :executions 2}
                                               {:script [:tool-use :stop]
                                                :parallel? true
                                                :status :ok
                                                :executions 2}
                                               {:script [:error]
                                                :status :error
                                                :executions 0}
                                               {:script [:tool-use
                                                         :tool-use
                                                         :stop]
                                                :steer? true
                                                :choice :none
                                                :status :ok
                                                :executions 0}
                                               {:script [:tool-use :tool-use]
                                                :choice :none
                                                :status :error
                                                :executions 0}
                                               {:script [:tool-use]
                                                :crash? true
                                                :status :error
                                                :executions 0}])]
                      (let [n (exercise edges scenario)]
                        (for [i 1 n] (exercise edges scenario i))))
                    (verify edges :abstract :turnAbstract))))))

(describe "turn policy refinement"
          (fn []
            (it "checks every reachable command at the production request limit"
                (fn []
                  (let [limit agent.SAFETY-CAP
                        (checks states transitions) (policy.explore limit)]
                    (verify checks :policy :turnPolicy)
                    ;; Per budget: three request states, three polls, one execute and
                    ;; two refusals. At the top, no previous refusal is possible.
                    (assert.are.equal (- (* 9 limit) 3) states)
                    ;; 20 replies per request, two poll answers, one batch settlement.
                    (assert.are.equal (- (* 69 limit) 23) transitions))))))

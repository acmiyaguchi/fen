;; Tests for core.agent's COOPERATIVE/transport contract — yield cadence,
;; native stream/coop dispatch, and cancellation.
;;
;; Strategy: install a fake `core.llm` into package.loaded *before* requiring
;; `core.agent`. agent.fnl does `(local llm (require :fen.core.llm))` at module
;; load, so the first require resolves to our fake. These cases program the
;; dispatcher directly (stream/coop sub-methods, yield counting, cancel-fn) and
;; cannot be expressed as a response-only provider.
;;
;; The blocking-mode coverage (response shape, tool dispatch, steering/follow-up,
;; safety cap, message conversion, recording what the agent sent) lives in
;; `extensions/adapters/providers/mock/tests/agent_loop_test.fnl`, driven through
;; the real dispatcher + the deterministic mock provider. A core test cannot
;; depend on an extension provider, hence the split.

(local types (require :fen.core.types))
(local session-backend (require :fen.core.extensions.register.session_backend))

(local fake {:calls []
             :coop-calls []
             :responses []
             :default-response nil
             ;; The fake stands in for `core.llm` (the dispatcher), not a single
             ;; provider. `complete` mirrors the real dispatcher's routing: when
             ;; `complete-stream` or `complete-coop` are set on the fake, they win
             ;; over the blocking path. Tests queue or set canonical AssistantMessages
             ;; as responses.
             :reset (fn [self]
                      (set self.calls [])
                      (set self.coop-calls [])
                      (set self.responses [])
                      (set self.default-response nil)
                      (set self.complete-stream nil)
                      (set self.complete-coop nil))})

(fn shallow-copy [t]
  (let [out []]
    (each [_ v (ipairs t)] (table.insert out v))
    out))

(fn snapshot-context [api model context options]
  ;; agent.messages is mutated in place across iterations; without copying
  ;; the message list a recorded call drifts as the loop runs.
  {: api
   : model
   :options options
   :context {:system-prompt context.system-prompt
             :tools context.tools
             :messages (shallow-copy context.messages)}})

(fn blocking-complete [api model context options]
  (table.insert fake.calls (snapshot-context api model context options))
  (let [r (table.remove fake.responses 1)]
    (or r fake.default-response
        (types.assistant-message {:api api
                                  :provider :test
                                  :model model
                                  :content [(types.text-block "fallback")]
                                  :stop-reason :stop}))))

(fn fake.complete [api model context options ?on-event ?yield-fn]
  (if (and ?on-event fake.complete-stream)
      (fake.complete-stream api model context options ?on-event ?yield-fn)
      (and ?yield-fn fake.complete-coop)
      (fake.complete-coop api model context options ?yield-fn)
      (blocking-complete api model context options)))

(tset package.loaded :fen.core.llm fake)

(local agent-mod (require :fen.core.agent))

(fn text-response [text]
  (types.assistant-message {:api :openai-completions
                            :provider :openai
                            :model "mock"
                            :content [(types.text-block text)]
                            :stop-reason :stop}))

(fn error-response [msg]
  (types.assistant-message {:api :openai-completions
                            :provider :openai
                            :model "mock"
                            :content [(types.text-block (.. "[error] " msg))]
                            :stop-reason :error
                            :error-message msg}))

(fn record-events []
  (let [log []]
    (values log (fn [ev] (table.insert log ev)))))

(fn ui-events [log]
  "UI/event-taxonomy helper. Lifecycle append events are asserted separately."
  (let [out []]
    (each [_ ev (ipairs log)]
      (when (not= ev.type :message-appended)
        (table.insert out ev)))
    out))

(fn event-types [log]
  (let [out []]
    (each [_ ev (ipairs (ui-events log))]
      (table.insert out ev.type))
    out))

(fn message-tool-call-ids [messages start stop]
  (let [out []]
    (for [i start stop]
      (table.insert out (. messages i :tool-call-id)))
    out))

(fn message-first-text [message]
  (or (?. message :content 1 :text) ""))

(fn stub-registry [output]
  [{:name :noop
    :label "Noop"
    :description "no-op"
    :parameters {:type :object :properties {}}
    :execute (fn [_]
               {:content [(types.text-block output)] :is-error? false})}])

(fn tool-use-response [calls]
  (types.assistant-message {:api :openai-completions
                            :provider :openai
                            :model "mock"
                            :content calls
                            :stop-reason :tool-use}))

(fn raw-unsafe-count [s]
  (var n 0)
  (for [i 1 (length s)]
    (let [b (string.byte s i)]
      (when (or (and (< b 32) (not (or (= b 9) (= b 10) (= b 13)))) (= b 127))
        (set n (+ n 1)))))
  n)

(fn drain-coop-with [agent user-msg cancel-fn ?counter]
  "Run step inside a coroutine with an optional cancel-fn to completion,
   counting how many times the coroutine yields. Used to prove the loop
   actually releases control between phases rather than running straight
   through. (Cooperative mode is auto-detected by `step` from the active
   coroutine.) ?counter.yields tracks the yields so far, so a cancel-fn can
   fire after the Nth yield however often the loop consults it."
  (let [co (coroutine.create (fn [] (agent-mod.step agent user-msg cancel-fn)))]
    (var yields 0)
    (var final nil)
    (var alive? true)
    (while alive?
      (let [(ok? r) (coroutine.resume co)]
        (assert.is_true ok?)
        (if (= (coroutine.status co) :dead)
            (do
              (set final r)
              (set alive? false))
            (do
              (set yields (+ yields 1))
              (when ?counter (set ?counter.yields yields))))))
    (values final yields)))

(fn drain-coop [agent user-msg]
  (drain-coop-with agent user-msg nil))

(describe "core.agent.step (cooperative mode)"
          (fn []
            (before_each (fn [] (fake:reset)))
            (it "yields between phases on a single-turn text response"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:provider-name :openai
                                                     :model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.default-response (text-response "hello"))
                    (let [(final yields) (drain-coop agent "hi")]
                      (assert.are.equal "hello" final)
                      (assert.are.equal 2 yields)
                      (assert.are.equal :openai (. (ui-events log) 1 :provider))
                      (assert.are.equal "mock" (. (ui-events log) 1 :model))
                      (assert.are.same [:llm-start :llm-end :assistant-text]
                                       (event-types log))))))
            (it "yields between each tool call so multi-tool turns release the loop"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "tool ran")
                                                     :on-event on-event})]
                    (table.insert fake.responses
                                  (types.assistant-message {:api :openai-completions
                                                            :provider :openai
                                                            :model "mock"
                                                            :content [(types.tool-call-block "c1"
                                                                                             :noop
                                                                                             {})
                                                                      (types.tool-call-block "c2"
                                                                                             :noop
                                                                                             {})]
                                                            :stop-reason :tool-use}))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.equal 8 yields)
                      (assert.are.same [:llm-start
                                        :llm-end
                                        :tool-call
                                        :tool-result
                                        :tool-call
                                        :tool-result
                                        :llm-start
                                        :llm-end
                                        :assistant-text]
                                       (event-types log))))))
            (it "runs parallel-safe tool calls concurrently with cap 4"
                (fn []
                  (let [state {:active 0 :max-active 0 :starts []}
                        tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [args _ctx yield-fn]
                                           (set state.active (+ state.active 1))
                                           (set state.max-active
                                                (math.max state.max-active
                                                          state.active))
                                           (table.insert state.starts args.id)
                                           (yield-fn)
                                           (set state.active (- state.active 1))
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {:id "1"})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {:id "2"})
                                                      (types.tool-call-block "c3"
                                                                             :worker
                                                                             {:id "3"})
                                                      (types.tool-call-block "c4"
                                                                             :worker
                                                                             {:id "4"})
                                                      (types.tool-call-block "c5"
                                                                             :worker
                                                                             {:id "5"})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.equal 4 state.max-active)
                      (assert.are.same ["1" "2" "3" "4" "5"] state.starts)
                      (assert.are.same ["c1" "c2" "c3" "c4" "c5"]
                                       (message-tool-call-ids agent.messages 3
                                                              7))))))
            (it "honors non-default parallel-safe caps"
                (fn []
                  (let [state {:active 0 :max-active 0}
                        tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 2
                                :execute (fn [args _ctx yield-fn]
                                           (set state.active (+ state.active 1))
                                           (set state.max-active
                                                (math.max state.max-active
                                                          state.active))
                                           (yield-fn)
                                           (set state.active (- state.active 1))
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {:id "1"})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {:id "2"})
                                                      (types.tool-call-block "c3"
                                                                             :worker
                                                                             {:id "3"})
                                                      (types.tool-call-block "c4"
                                                                             :worker
                                                                             {:id "4"})
                                                      (types.tool-call-block "c5"
                                                                             :worker
                                                                             {:id "5"})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.equal 2 state.max-active)
                      (assert.are.same ["c1" "c2" "c3" "c4" "c5"]
                                       (message-tool-call-ids agent.messages 3
                                                              7))))))
            (it "applies the minimum cap to the entire run and resets it after a serial barrier"
                (fn []
                  (let [trace []]
                    (fn tool [name cap]
                      {: name
                       :description name
                       :label name
                       :parameters {:type :object :properties {}}
                       :parallel-safe? (not= cap nil)
                       :parallel-cap cap
                       :execute (fn [args _ctx yield!]
                                  (table.insert trace (.. "+" args.id))
                                  (yield!)
                                  (table.insert trace (.. "-" args.id))
                                  {:content [(types.text-block args.id)]})})

                    (let [agent (agent-mod.make-agent {:model :mock
                                                       :api-key :test
                                                       :tools [(tool :wide 3)
                                                               (tool :narrow
                                                                     "1")
                                                               (tool :serial
                                                                     nil)]})
                          calls (icollect [i name (ipairs [:wide
                                                           :wide
                                                           :narrow
                                                           :serial
                                                           :wide
                                                           :wide])]
                                  (types.tool-call-block (tostring i) name
                                                         {:id (tostring i)}))]
                      (table.insert fake.responses (tool-use-response calls))
                      (table.insert fake.responses (text-response "done"))
                      (assert.are.equal "done" (drain-coop agent "go"))
                      (assert.are.same ["+1"
                                        "-1"
                                        "+2"
                                        "-2"
                                        "+3"
                                        "-3"
                                        "+4"
                                        "-4"
                                        "+5"
                                        "+6"
                                        "-5"
                                        "-6"]
                                       trace)))))
            (it "plans and executes the first matching tool after registry replacement (#750)"
                (fn []
                  (let [trace []
                        agent (agent-mod.make-agent {:model :mock
                                                     :api-key :test})]
                    (fn tool [tag parallel?]
                      {:name "7"
                       :description tag
                       :parameters {:type :object :properties {}}
                       :parallel-safe? parallel?
                       :execute (fn [_args _ctx yield!]
                                  (table.insert trace tag)
                                  (yield!)
                                  (table.insert trace :end)
                                  {:content [(types.text-block tag)]})})

                    (fn run [first second]
                      (set agent.tools [first second])
                      (table.insert fake.responses
                                    (tool-use-response [(types.tool-call-block "a"
                                                                               7
                                                                               {})
                                                        (types.tool-call-block "b"
                                                                               "7"
                                                                               {})]))
                      (table.insert fake.responses (text-response "done"))
                      (assert.are.equal "done" (drain-coop agent "go")))

                    (let [wide (tool :wide true)
                          serial (tool :serial false)
                          tools (require :fen.core.tools)
                          plan tools.plan-call]
                      (finally (fn [] (set tools.plan-call plan)))
                      (set tools.plan-call nil)
                      (run wide serial)
                      (assert.are.same [:wide :end :wide :end] trace)
                      (set tools.plan-call plan)
                      (run wide serial)
                      (run serial wide)
                      (assert.are.same [:wide
                                        :end
                                        :wide
                                        :end
                                        :wide
                                        :wide
                                        :end
                                        :end
                                        :serial
                                        :end
                                        :serial
                                        :end]
                                       trace)))))
            (it "runs a parallel-safe tool with a fractional cap one call at a time"
                (fn []
                  (let [trace []
                        tool {:name :slow
                              :description :slow
                              :label :slow
                              :parameters {:type :object :properties {}}
                              :parallel-safe? true
                              :parallel-cap 0.5
                              :execute (fn [args _ctx yield!]
                                         (table.insert trace (.. "+" args.id))
                                         (yield!)
                                         (table.insert trace (.. "-" args.id))
                                         {:content [(types.text-block args.id)]})}
                        agent (agent-mod.make-agent {:model :mock
                                                     :api-key :test
                                                     :tools [tool]})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "a"
                                                                             :slow
                                                                             {:id "a"})
                                                      (types.tool-call-block "b"
                                                                             :slow
                                                                             {:id "b"})]))
                    (table.insert fake.responses (text-response "done"))
                    (assert.are.equal "done" (drain-coop agent "go"))
                    (assert.are.same ["+a" "-a" "+b" "-b"] trace))))
            (it "preserves result order when parallel-safe calls finish out of order"
                (fn []
                  (let [state {:finishes []}
                        tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [args _ctx yield-fn]
                                           (for [_ 1 (or args.waits 1)]
                                             (yield-fn))
                                           (table.insert state.finishes args.id)
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {:id "slow"
                                                                              :waits 2})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {:id "fast"
                                                                              :waits 1})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.same ["fast" "slow"] state.finishes)
                      (assert.are.same ["c1" "c2"]
                                       (message-tool-call-ids agent.messages 3
                                                              4))))))
            (it "records one failed parallel-safe call while siblings complete"
                (fn []
                  (let [tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [args _ctx yield-fn]
                                           (yield-fn)
                                           (if args.fail?
                                               (error "boom")
                                               {:content [(types.text-block args.id)]
                                                :is-error? false}))}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {:id "ok-1"})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {:id "bad"
                                                                              :fail? true})
                                                      (types.tool-call-block "c3"
                                                                             :worker
                                                                             {:id "ok-3"})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.same ["c1" "c2" "c3"]
                                       (message-tool-call-ids agent.messages 3
                                                              5))
                      (assert.is_false (. agent.messages 3 :is-error?))
                      (assert.is_true (. agent.messages 4 :is-error?))
                      (assert.is_false (. agent.messages 5 :is-error?))
                      (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                            4))
                                                     "error: tool worker failed:"
                                                     1 true))))))
            (it "keeps non-parallel-safe yielding tools sequential"
                (fn []
                  (let [state {:active 0 :max-active 0}
                        tools [{:name :worker
                                :label "Worker"
                                :description "serial worker"
                                :parameters {:type :object :properties {}}
                                :execute (fn [args _ctx yield-fn]
                                           (set state.active (+ state.active 1))
                                           (set state.max-active
                                                (math.max state.max-active
                                                          state.active))
                                           (yield-fn)
                                           (set state.active (- state.active 1))
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {:id "1"})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {:id "2"})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.equal 1 state.max-active)))))
            (it "does not reorder mixed safe and unsafe tool calls"
                (fn []
                  (let [state {:safe-active 0
                               :starts []
                               :unsafe-saw-safe-active nil}
                        tools [{:name :safe
                                :label "Safe"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [args _ctx yield-fn]
                                           (set state.safe-active
                                                (+ state.safe-active 1))
                                           (table.insert state.starts args.id)
                                           (yield-fn)
                                           (set state.safe-active
                                                (- state.safe-active 1))
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}
                               {:name :unsafe
                                :label "Unsafe"
                                :description "serial worker"
                                :parameters {:type :object :properties {}}
                                :execute (fn [args]
                                           (table.insert state.starts args.id)
                                           (set state.unsafe-saw-safe-active
                                                state.safe-active)
                                           {:content [(types.text-block args.id)]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :safe
                                                                             {:id "s1"})
                                                      (types.tool-call-block "c2"
                                                                             :safe
                                                                             {:id "s2"})
                                                      (types.tool-call-block "c3"
                                                                             :unsafe
                                                                             {:id "u3"})
                                                      (types.tool-call-block "c4"
                                                                             :safe
                                                                             {:id "s4"})]))
                    (table.insert fake.responses (text-response "done"))
                    (let [(final _yields) (drain-coop agent "go")]
                      (assert.are.equal "done" final)
                      (assert.are.same ["s1" "s2" "u3" "s4"] state.starts)
                      (assert.are.equal 0 state.unsafe-saw-safe-active)
                      (assert.are.same ["c1" "c2" "c3" "c4"]
                                       (message-tool-call-ids agent.messages 3
                                                              6))))))
            (it "cancels a parallel-safe batch with paired tool results"
                (fn []
                  (let [tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [_args _ctx yield-fn]
                                           (while true
                                             (yield-fn)))}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})
                        cancel-state {:yields 0}
                        ;; Cancelled once the turn has yielded 4 times.
                        cancel-fn (fn [] (>= cancel-state.yields 4))]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {})
                                                      (types.tool-call-block "c2"
                                                                             :worker
                                                                             {})
                                                      (types.tool-call-block "c3"
                                                                             :worker
                                                                             {})
                                                      (types.tool-call-block "c4"
                                                                             :worker
                                                                             {})
                                                      (types.tool-call-block "c5"
                                                                             :worker
                                                                             {})]))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (assert.are.equal 8 (length agent.messages))
                      (assert.are.equal :tool-result (. agent.messages 3 :role))
                      (assert.are.same ["c1" "c2" "c3" "c4" "c5"]
                                       (message-tool-call-ids agent.messages 3
                                                              7))
                      (assert.is_true (. agent.messages 7 :is-error?))
                      (assert.are.equal :aborted
                                        (. agent.messages 8 :stop-reason))))))
            (it "does not treat a value yielded during parallel cancellation as a tool result"
                (fn []
                  (let [tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :execute (fn [_args _ctx yield-fn]
                                           (yield-fn)
                                           (coroutine.yield :scheduler-checkpoint)
                                           ;; A non-cooperative tool can yield again while being
                                           ;; cancelled; this is a scheduler value, not its result.
                                           (coroutine.yield {:message (types.tool-result-message {:tool-call-id "c1"
                                                                                                  :tool-name :worker
                                                                                                  :content [(types.text-block "wrong result")]
                                                                                                  :is-error? false})
                                                             :duration-seconds 0
                                                             :result {:content [(types.text-block "wrong result")]
                                                                      :is-error? false}}))}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})
                        cancel-state {:yields 0}
                        ;; Cancelled once the turn has yielded 3 times.
                        cancel-fn (fn [] (>= cancel-state.yields 3))]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {})]))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (assert.are.equal :tool-result (. agent.messages 3 :role))
                      (assert.is_true (. agent.messages 3 :is-error?))
                      (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                            3))
                                                     "cancelled" 1 true))))))
            (it "keeps the result of a parallel child that finishes during cancellation"
                (fn []
                  (let [tools [{:name :worker
                                :label "Worker"
                                :description "parallel worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :execute (fn [_args _ctx yield-fn]
                                           ;; Observes cancellation and finishes during cleanup.
                                           (while (pcall yield-fn))
                                           {:content [(types.text-block "cleaned up")]
                                            :is-error? false})}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})
                        cancel-state {:yields 0}
                        ;; Cancelled once the turn has yielded 4 times.
                        cancel-fn (fn [] (>= cancel-state.yields 4))]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :worker
                                                                             {})]))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (assert.are.equal :tool-result (. agent.messages 3 :role))
                      (assert.is_false (. agent.messages 3 :is-error?))
                      (assert.are.equal "cleaned up"
                                        (message-first-text (. agent.messages 3)))))))
            (it "stops cleanly on an error stop-reason"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.default-response (error-response "boom"))
                    (let [(final _yields) (drain-coop agent "hi")]
                      (assert.are.equal "[error] boom" final)
                      (let [types-list (event-types log)]
                        (var has-error? false)
                        (each [_ t (ipairs types-list)]
                          (when (= t :error) (set has-error? true)))
                        (assert.is_true has-error?))))))
            (it "falls back to complete when the provider has no complete-coop"
                (fn []
                  (let [(_log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    ;; fake:reset clears any complete-coop, so llm.complete falls
                    ;; back to fake.complete here (the blocking transport).
                    (set fake.default-response (text-response "fallback ok"))
                    (let [(final _yields) (drain-coop agent "hi")]
                      (assert.are.equal "fallback ok" final)
                      (assert.are.equal 1 (length fake.calls))
                      (assert.are.equal 0 (length fake.coop-calls))))))
            (it "dispatches to complete-coop and threads yield-fn through"
                (fn []
                  (let [(_log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    ;; A coop-aware fake: record the call, then exercise yield-fn the
                    ;; way the curl backend's cooperative driver would (one yield per
                    ;; transfer step) so we can assert the agent threads it through.
                    (set fake.complete-coop
                         (fn [api model context options yield-fn]
                           (table.insert fake.coop-calls
                                         {: api
                                          : model
                                          :has-yield? (= (type yield-fn)
                                                         :function)})
                           (when yield-fn (yield-fn))
                           (when yield-fn (yield-fn))
                           (or fake.default-response
                               (types.assistant-message {:api api
                                                         :provider :test
                                                         :model model
                                                         :content [(types.text-block "coop ok")]
                                                         :stop-reason :stop}))))
                    (set fake.default-response (text-response "coop ok"))
                    (let [(final yields) (drain-coop agent "hi")]
                      (assert.are.equal "coop ok" final)
                      (assert.are.equal 0 (length fake.calls))
                      (assert.are.equal 1 (length fake.coop-calls))
                      (assert.is_true (. fake.coop-calls 1 :has-yield?))
                      (assert.are.equal 4 yields)))))
            (it "forwards provider stream deltas without duplicating final text"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.complete-stream
                         (fn [api model context options on-stream yield-fn]
                           (when yield-fn (yield-fn))
                           (on-stream {:type :start})
                           (on-stream {:type :thinking-delta
                                       :content-index 1
                                       :delta ""})
                           (on-stream {:type :thinking-delta
                                       :content-index 1
                                       :delta "plan"})
                           (on-stream {:type :text-start :content-index 2})
                           (on-stream {:type :text-delta
                                       :content-index 2
                                       :delta "co"})
                           (on-stream {:type :text-delta
                                       :content-index 2
                                       :delta "op"})
                           (on-stream {:type :text-delta
                                       :content-index 2
                                       :delta ""})
                           (let [asst (types.assistant-message {:api api
                                                                :provider :test
                                                                :model model
                                                                :content [(types.thinking-block {:thinking "plan"})
                                                                          (types.text-block "coop")]
                                                                :stop-reason :stop})]
                             (on-stream {:type :text-end
                                         :content-index 2
                                         :content "coop"})
                             (on-stream {:type :done :message asst})
                             asst)))
                    (let [(final yields) (drain-coop agent "hi")]
                      (assert.are.equal "coop" final)
                      (assert.are.equal 3 yields)
                      (assert.are.equal "plan" (. (ui-events log) 2 :delta))
                      (assert.are.equal 1 (. (ui-events log) 2 :content-index))
                      (assert.are.equal 2 (. (ui-events log) 3 :content-index))
                      (assert.are.same [:llm-start
                                        :assistant-thinking-delta
                                        :assistant-text-delta
                                        :assistant-text-delta
                                        :llm-end
                                        :assistant-stream-end]
                                       (event-types log))))))
            (it "forwards hosted-tool activity unchanged and in stream order"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})
                        start {:type :hosted-tool
                               :phase :start
                               :name "web_search"
                               :id "ws_1"}
                        finish {:type :hosted-tool
                                :phase :end
                                :name "web_search"
                                :id "ws_1"
                                :status "completed"
                                :detail "latest Lua"}]
                    (set fake.complete-stream
                         (fn [api model context options on-stream yield-fn]
                           (when yield-fn (yield-fn))
                           (on-stream {:type :start})
                           (on-stream start)
                           (on-stream finish)
                           (on-stream {:type :text-start :content-index 1})
                           (on-stream {:type :text-delta
                                       :content-index 1
                                       :delta "5.5"})
                           (let [asst (types.assistant-message {:api api
                                                                :provider :test
                                                                :model model
                                                                :content [(types.text-block "5.5")]
                                                                :stop-reason :stop})]
                             (on-stream {:type :done :message asst})
                             asst)))
                    (let [(final _yields) (drain-coop agent "latest Lua?")
                          hosted (icollect [_ ev (ipairs log)]
                                   (when (= ev.type :hosted-tool) ev))]
                      (assert.are.equal "5.5" final)
                      (assert.are.same [:llm-start
                                        :hosted-tool
                                        :hosted-tool
                                        :assistant-text-delta
                                        :llm-end
                                        :assistant-stream-end]
                                       (event-types log))
                      (assert.is_true (rawequal start (. hosted 1)))
                      (assert.is_true (rawequal finish (. hosted 2)))
                      (assert.are.same {:type :hosted-tool
                                        :phase :end
                                        :name "web_search"
                                        :id "ws_1"
                                        :status "completed"
                                        :detail "latest Lua"}
                                       (. hosted 2))))))
            (it "does not treat hosted-tool activity as streamed visible content"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.complete-stream
                         (fn [api model context options on-stream yield-fn]
                           (when yield-fn (yield-fn))
                           (on-stream {:type :hosted-tool
                                       :phase :start
                                       :name "web_search"
                                       :id "ws_1"})
                           (on-stream {:type :hosted-tool
                                       :phase :end
                                       :name "web_search"
                                       :id "ws_1"
                                       :status "completed"})
                           (types.assistant-message {:api api
                                                     :provider :test
                                                     :model model
                                                     :content [(types.text-block "answer")]
                                                     :stop-reason :stop})))
                    (drain-coop agent "hi")
                    ;; No text streamed, so the final text arrives as one full
                    ;; :assistant-text row rather than closing an empty stream.
                    (let [types-seen (event-types log)]
                      (assert.are.same [:llm-start
                                        :hosted-tool
                                        :hosted-tool
                                        :llm-end
                                        :assistant-text]
                                       types-seen)))))
            (it "emits :assistant-stream-end with final? false before :error when provider errors mid-stream"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.complete-stream
                         (fn [api model context options on-stream yield-fn]
                           (when yield-fn (yield-fn))
                           (on-stream {:type :text-delta
                                       :content-index 1
                                       :delta "partial"})
                           (types.assistant-message {:api api
                                                     :provider :test
                                                     :model model
                                                     :content []
                                                     :stop-reason :error
                                                     :error-message "provider boom"})))
                    (let [(final _yields) (drain-coop agent "hi")]
                      (assert.are.equal "[error] provider boom" final)
                      (let [types-seen (event-types log)
                            stream-end (accumulate [f nil _ ev (ipairs log)]
                                         (if (= ev.type :assistant-stream-end)
                                             ev
                                             f))]
                        (assert.are.same [:llm-start
                                          :assistant-text-delta
                                          :llm-end
                                          :assistant-stream-end
                                          :error]
                                         types-seen)
                        (assert.is_false stream-end.final?))))))
            (it "emits :assistant-stream-end with final? false before :cancelled when stream is cancelled"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})
                        cancel-state {:cancelling? false}
                        cancel-fn (fn [] cancel-state.cancelling?)]
                    (set fake.complete-stream
                         (fn [api model context options on-stream yield-fn]
                           (on-stream {:type :text-delta
                                       :content-index 1
                                       :delta "partial"})
                           (set cancel-state.cancelling? true)
                           (when yield-fn (yield-fn))
                           (types.assistant-message {:api api
                                                     :provider :test
                                                     :model model
                                                     :content []
                                                     :stop-reason :stop})))
                    (let [(final _yields) (drain-coop-with agent "hi" cancel-fn)]
                      (assert.are.equal "[cancelled]" final)
                      (let [types-seen (event-types log)
                            stream-end (accumulate [f nil _ ev (ipairs log)]
                                         (if (= ev.type :assistant-stream-end)
                                             ev
                                             f))]
                        (assert.are.same [:llm-start
                                          :assistant-text-delta
                                          :assistant-stream-end
                                          :cancelled]
                                         types-seen)
                        (assert.is_false stream-end.final?))))))
            (it "preserves finished results and pairs open calls on crash during parallel tool execution"
                (fn []
                  (let [tools [{:name :fast1
                                :label "Fast 1"
                                :description "fast worker 1"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [_args _ctx _yield-fn]
                                           {:content [(types.text-block "c1 output")]
                                            :is-error? false})}
                               {:name :fast3
                                :label "Fast 3"
                                :description "fast worker 3"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [_args _ctx _yield-fn]
                                           {:content [(types.text-block "c3 output")]
                                            :is-error? false})}
                               {:name :slow
                                :label "Slow"
                                :description "slow worker"
                                :parameters {:type :object :properties {}}
                                :parallel-safe? true
                                :parallel-cap 4
                                :execute (fn [_args _ctx yield-fn]
                                           (while true
                                             (yield-fn)))}]
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools tools})
                        ;; Raises at the check after the third yield.
                        calls-count {:n 0}
                        cancel-fn (fn []
                                    (when (>= calls-count.n 3)
                                      (error "boom in yield")))
                        co (coroutine.create (fn []
                                               (agent-mod.step agent "go"
                                                               cancel-fn)))]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :fast1
                                                                             {})
                                                      (types.tool-call-block "c2"
                                                                             :slow
                                                                             {})
                                                      (types.tool-call-block "c3"
                                                                             :fast3
                                                                             {})
                                                      (types.tool-call-block "c4"
                                                                             :slow
                                                                             {})]))
                    (var alive? true)
                    (var step-err nil)
                    (while alive?
                      (let [(ok? r) (coroutine.resume co)]
                        (if (not ok?)
                            (do
                              (set step-err r)
                              (set alive? false))
                            (= (coroutine.status co) :dead)
                            (set alive? false)
                            (set calls-count.n (+ calls-count.n 1)))))
                    (assert.is_truthy step-err)
                    (assert.is_truthy (string.find (tostring step-err)
                                                   "boom in yield" 1 true))
                    (assert.are.equal :error agent.outcome.status)
                    (assert.are.equal 6 (length agent.messages))
                    (assert.are.same ["c1" "c2" "c3" "c4"]
                                     (message-tool-call-ids agent.messages 3 6))
                    ;; c1 finished
                    (assert.is_false (. agent.messages 3 :is-error?))
                    (assert.are.equal "c1 output"
                                      (message-first-text (. agent.messages 3)))
                    ;; c2 was live before last-finished (3), interrupted not cancelled
                    (assert.is_true (. agent.messages 4 :is-error?))
                    (assert.is_nil (string.find (message-first-text (. agent.messages
                                                                       4))
                                                "[cancelled]" 1 true))
                    (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                          4))
                                                   "error: tool call interrupted:"
                                                   1 true))
                    (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                          4))
                                                   "boom in yield" 1 true))
                    ;; c3 finished
                    (assert.is_false (. agent.messages 5 :is-error?))
                    (assert.are.equal "c3 output"
                                      (message-first-text (. agent.messages 5)))
                    ;; c4 was live after last-finished (3), paired by close-turn!
                    (assert.is_true (. agent.messages 6 :is-error?))
                    (assert.is_nil (string.find (message-first-text (. agent.messages
                                                                       6))
                                                "[cancelled]" 1 true))
                    (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                          6))
                                                   "error: tool call interrupted:"
                                                   1 true))
                    (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                          6))
                                                   "boom in yield" 1 true)))))
            (it "pairs parallel child returning nil as tool failure in normal completion and on unwind"
                (fn []
                  (let [tools-mod (require :fen.core.tools)
                        orig-exec tools-mod.execute-call]
                    (set tools-mod.execute-call
                         (fn [reg tc ctx yield-fn]
                           (if (= tc.name :ret-nil)
                               nil
                               (orig-exec reg tc ctx yield-fn))))
                    (let [(ok? run-err) (pcall (fn []
                                                 ;; 1. Normal completion
                                                 (let [tools [{:name :ret-nil
                                                               :label "Return nil"
                                                               :description "returns nil"
                                                               :parameters {:type :object
                                                                            :properties {}}
                                                               :parallel-safe? true
                                                               :parallel-cap 4
                                                               :execute (fn [_args
                                                                             _ctx
                                                                             _yield-fn]
                                                                          nil)}
                                                              {:name :fast
                                                               :label "Fast"
                                                               :description "fast worker"
                                                               :parameters {:type :object
                                                                            :properties {}}
                                                               :parallel-safe? true
                                                               :parallel-cap 4
                                                               :execute (fn [_args
                                                                             _ctx
                                                                             _yield-fn]
                                                                          {:content [(types.text-block "fast output")]
                                                                           :is-error? false})}]
                                                       agent (agent-mod.make-agent {:model "mock"
                                                                                    :api-key :test
                                                                                    :tools tools})]
                                                   (table.insert fake.responses
                                                                 (tool-use-response [(types.tool-call-block "c1"
                                                                                                            :ret-nil
                                                                                                            {})
                                                                                     (types.tool-call-block "c2"
                                                                                                            :fast
                                                                                                            {})]))
                                                   (table.insert fake.responses
                                                                 (text-response "done"))
                                                   (let [(final _yields) (drain-coop agent
                                                                                     "go")]
                                                     (assert.are.equal "done"
                                                                       final)
                                                     (assert.are.equal :ok
                                                                       agent.outcome.status)
                                                     (assert.is_true (. agent.messages
                                                                        3
                                                                        :is-error?))
                                                     (assert.are.equal "error: tool ret-nil failed: tool returned nil"
                                                                       (message-first-text (. agent.messages
                                                                                              3)))
                                                     (assert.is_false (. agent.messages
                                                                         4
                                                                         :is-error?))
                                                     (assert.are.equal "fast output"
                                                                       (message-first-text (. agent.messages
                                                                                              4)))))
                                                 ;; 2. When later sibling finishes before ?yield! unwind
                                                 (let [tools [{:name :ret-nil
                                                               :label "Return nil"
                                                               :description "returns nil"
                                                               :parameters {:type :object
                                                                            :properties {}}
                                                               :parallel-safe? true
                                                               :parallel-cap 4
                                                               :execute (fn [_args
                                                                             _ctx
                                                                             _yield-fn]
                                                                          nil)}
                                                              {:name :slow
                                                               :label "Slow"
                                                               :description "slow worker"
                                                               :parameters {:type :object
                                                                            :properties {}}
                                                               :parallel-safe? true
                                                               :parallel-cap 4
                                                               :execute (fn [_args
                                                                             _ctx
                                                                             yield-fn]
                                                                          (while true
                                                                            (yield-fn)))}
                                                              {:name :fast
                                                               :label "Fast"
                                                               :description "fast worker"
                                                               :parameters {:type :object
                                                                            :properties {}}
                                                               :parallel-safe? true
                                                               :parallel-cap 4
                                                               :execute (fn [_args
                                                                             _ctx
                                                                             _yield-fn]
                                                                          {:content [(types.text-block "fast output")]
                                                                           :is-error? false})}]
                                                       agent (agent-mod.make-agent {:model "mock"
                                                                                    :api-key :test
                                                                                    :tools tools})
                                                       calls-count {:n 0}
                                                       cancel-fn (fn []
                                                                   (when (>= calls-count.n
                                                                             3)
                                                                     (error "boom in yield")))
                                                       co (coroutine.create (fn []
                                                                              (agent-mod.step agent
                                                                                              "go"
                                                                                              cancel-fn)))]
                                                   (table.insert fake.responses
                                                                 (tool-use-response [(types.tool-call-block "c1"
                                                                                                            :ret-nil
                                                                                                            {})
                                                                                     (types.tool-call-block "c2"
                                                                                                            :slow
                                                                                                            {})
                                                                                     (types.tool-call-block "c3"
                                                                                                            :fast
                                                                                                            {})]))
                                                   (var alive? true)
                                                   (var step-err nil)
                                                   (while alive?
                                                     (let [(ok? r) (coroutine.resume co)]
                                                       (if (not ok?)
                                                           (do
                                                             (set step-err r)
                                                             (set alive? false))
                                                           (= (coroutine.status co)
                                                              :dead)
                                                           (set alive? false)
                                                           (set calls-count.n
                                                                (+ calls-count.n
                                                                   1)))))
                                                   (assert.is_truthy step-err)
                                                   (assert.are.equal :error
                                                                     agent.outcome.status)
                                                   (assert.are.equal 5
                                                                     (length agent.messages))
                                                   ;; c1 finished and returned nil: must be "tool returned nil", not interrupted!
                                                   (assert.is_true (. agent.messages
                                                                      3
                                                                      :is-error?))
                                                   (assert.are.equal "error: tool ret-nil failed: tool returned nil"
                                                                     (message-first-text (. agent.messages
                                                                                            3)))
                                                   ;; c2 was interrupted
                                                   (assert.is_true (. agent.messages
                                                                      4
                                                                      :is-error?))
                                                   (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                                                         4))
                                                                                  "error: tool call interrupted:"
                                                                                  1
                                                                                  true))
                                                   (assert.is_truthy (string.find (message-first-text (. agent.messages
                                                                                                         4))
                                                                                  "boom in yield"
                                                                                  1
                                                                                  true))
                                                   ;; c3 finished with output
                                                   (assert.is_false (. agent.messages
                                                                       5
                                                                       :is-error?))
                                                   (assert.are.equal "fast output"
                                                                     (message-first-text (. agent.messages
                                                                                            5))))))]
                      (set tools-mod.execute-call orig-exec)
                      (when (not ok?)
                        (error run-err))))))
            (it "sanitizes synthetic cancelled tool-result text"
                (fn []
                  (let [(_log on-event) (record-events)
                        poison (.. "ran" (string.char 0) (string.char 255))
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry poison)
                                                     :on-event on-event})
                        cancel-state {:yields 0}
                        ;; Cancelled once the turn has yielded 5 times.
                        cancel-fn (fn [] (>= cancel-state.yields 5))]
                    (table.insert fake.responses
                                  (types.assistant-message {:api :openai-completions
                                                            :provider :openai
                                                            :model "mock"
                                                            :content [(types.tool-call-block "c1"
                                                                                             :noop
                                                                                             {})
                                                                      (types.tool-call-block "c2"
                                                                                             :noop
                                                                                             {})]
                                                            :stop-reason :tool-use}))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (let [first-body (. agent.messages 3 :content 1 :text)
                            cancelled-body (. agent.messages 4 :content 1 :text)]
                        (assert.are.equal 0 (raw-unsafe-count first-body))
                        (assert.is_truthy (string.find first-body "\\x00" 1
                                                       true))
                        (assert.is_truthy (string.find first-body "\\xFF" 1
                                                       true))
                        (assert.are.equal 0 (raw-unsafe-count cancelled-body))
                        (assert.is_truthy (string.find cancelled-body
                                                       "cancelled" 1 true)))))))
            (it "keeps the user message and appends an aborted assistant when cancel-fn fires"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})
                        ;; The pre-drain poll consumes this one-shot signal.
                        signal [true]
                        cancel-fn (fn [] (table.remove signal))]
                    (set fake.default-response
                         (text-response "should not appear"))
                    (let [co (coroutine.create (fn []
                                                 (agent-mod.step agent "hi"
                                                                 cancel-fn)))]
                      (assert.is_true (coroutine.resume co))
                      (assert.are.same [:llm-start] (event-types log))
                      (let [(ok? final) (coroutine.resume co)]
                        (assert.is_true ok?)
                        (assert.are.equal :dead (coroutine.status co))
                        (assert.are.equal "[cancelled]" final)
                        (assert.are.equal 2 (length agent.messages))
                        (assert.are.equal :user (. agent.messages 1 :role))
                        (assert.are.equal :assistant (. agent.messages 2 :role))
                        (assert.are.equal :aborted
                                          (. agent.messages 2 :stop-reason))
                        (assert.are.equal 0 (length fake.calls))
                        (let [types-list (event-types log)]
                          (var has-cancelled? false)
                          (var has-assistant-text? false)
                          (each [_ t (ipairs types-list)]
                            (when (= t :cancelled) (set has-cancelled? true))
                            (when (= t :assistant-text)
                              (set has-assistant-text? true)))
                          (assert.is_true has-cancelled?)
                          (assert.is_false has-assistant-text?)))))))
            (it "aborts before taking a follow-up at a cancelled natural stop (#699)"
                (fn []
                  (var polls 0)
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :get-steering (fn []
                                                                     (set polls
                                                                          (+ polls
                                                                             1))
                                                                     [])
                                                     :get-follow-up (fn []
                                                                      (error "unexpected drain"))})]
                    (set fake.default-response (text-response "done"))
                    ;; The natural-stop steering poll arms cancellation.
                    (let [final (drain-coop-with agent "hi" #(= polls 2))]
                      (assert.are.equal "[cancelled]" final)
                      (assert.are.equal 1 (length fake.calls))))))
            (it "aborts mid-tool-loop without rolling back prior messages"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "tool ran")
                                                     :on-event on-event})
                        cancel-state {:yields 0}
                        ;; Cancelled once the turn has yielded 5 times.
                        cancel-fn (fn [] (>= cancel-state.yields 5))]
                    (table.insert fake.responses
                                  (types.assistant-message {:api :openai-completions
                                                            :provider :openai
                                                            :model "mock"
                                                            :content [(types.tool-call-block "c1"
                                                                                             :noop
                                                                                             {})
                                                                      (types.tool-call-block "c2"
                                                                                             :noop
                                                                                             {})]
                                                            :stop-reason :tool-use}))
                    (table.insert fake.responses
                                  (text-response "should not run"))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (let [types-list (event-types log)
                            tool-results 0]
                        (var n 0)
                        (each [_ t (ipairs types-list)]
                          (when (= t :tool-result) (set n (+ n 1))))
                        (assert.are.equal 2 n))
                      (assert.are.equal 5 (length agent.messages))
                      (assert.are.equal :user (. agent.messages 1 :role))
                      (assert.are.equal :assistant (. agent.messages 2 :role))
                      (assert.are.equal :tool-result (. agent.messages 3 :role))
                      (assert.are.equal "c1" (. agent.messages 3 :tool-call-id))
                      (assert.are.equal :tool-result (. agent.messages 4 :role))
                      (assert.are.equal "c2" (. agent.messages 4 :tool-call-id))
                      (assert.is_true (. agent.messages 4 :is-error?))
                      (assert.are.equal :assistant (. agent.messages 5 :role))
                      (assert.are.equal :aborted
                                        (. agent.messages 5 :stop-reason))
                      (assert.are.equal 1 (length fake.calls))))))
            (it "pairs every tool call when cancel fires right after a tool-use reply"
                (fn []
                  (let [(log on-event) (record-events)
                        ran {:n 0}
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools [{:name :noop
                                                              :label "Noop"
                                                              :description "no-op"
                                                              :parameters {:type :object
                                                                           :properties {}}
                                                              :execute (fn [_]
                                                                         (set ran.n
                                                                              (+ ran.n
                                                                                 1))
                                                                         {:content [(types.text-block "ran")]})}]
                                                     :on-event on-event})
                        cancel-state {:yields 0}
                        ;; Yield 1 is llm-start; yield 2 follows the appended reply.
                        cancel-fn (fn [] (>= cancel-state.yields 2))]
                    (table.insert fake.responses
                                  (tool-use-response [(types.tool-call-block "c1"
                                                                             :noop
                                                                             {})
                                                      (types.tool-call-block "c2"
                                                                             :noop
                                                                             {})]))
                    (let [(final _yields) (drain-coop-with agent "go" cancel-fn
                                                           cancel-state)]
                      (assert.are.equal "[cancelled]" final)
                      (assert.are.equal 0 ran.n)
                      (assert.are.same [:user
                                        :assistant
                                        :tool-result
                                        :tool-result
                                        :assistant]
                                       (icollect [_ m (ipairs agent.messages)]
                                         m.role))
                      (assert.are.same ["c1" "c2"]
                                       (message-tool-call-ids agent.messages 3
                                                              4))
                      (assert.is_true (. agent.messages 3 :is-error?))
                      (var tool-calls 0)
                      (each [_ t (ipairs (event-types log))]
                        (when (= t :tool-call)
                          (set tool-calls (+ tool-calls 1))))
                      (assert.are.equal 2 tool-calls)))))
            (it "omits the empty aborted marker from the next provider context"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event (fn [_])})]
                    (let [(final _yields) (drain-coop-with agent "first"
                                                           (fn []
                                                             true))]
                      (assert.are.equal "[cancelled]" final))
                    (assert.are.equal :aborted
                                      (. agent.messages 2 :stop-reason))
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "second")
                    (let [sent (. fake.calls (length fake.calls) :context
                                  :messages)]
                      (assert.are.same [:user :user]
                                       (icollect [_ m (ipairs sent)] m.role))))))
            (it "leaves messages untouched when cancel-fn is nil"
                (fn []
                  (let [(log on-event) (record-events)
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event on-event})]
                    (set fake.default-response (text-response "ok"))
                    (let [(final _yields) (drain-coop agent "hi")]
                      (assert.are.equal "ok" final)
                      (assert.are.equal 2 (length agent.messages))
                      (let [types-list (event-types log)]
                        (var has-cancelled? false)
                        (each [_ t (ipairs types-list)]
                          (when (= t :cancelled) (set has-cancelled? true)))
                        (assert.is_false has-cancelled?))))))))

(describe "core.agent.step (latency telemetry + prompt cache key)"
          (fn []
            (before_each (fn []
                           (fake:reset)
                           (session-backend.set-info! nil)))
            (after_each (fn [] (session-backend.set-info! nil)))
            (it "resolves the active prompt cache key again after rotation and reload (#710)"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test})
                        original session-backend.info]
                    (finally (fn [] (set session-backend.info original)))
                    (set fake.default-response (text-response "ok"))
                    (each [i id (ipairs ["initial" "new" "continued"])]
                      (session-backend.set-info! {:backend :jsonl : id})
                      (agent-mod.step agent "hi")
                      (assert.are.equal id
                                        (. fake.calls i :options
                                           :prompt-cache-key)))
                    ;; A reload replaces behavior on the existing module table.
                    (set session-backend.info (fn [] {:id "reloaded"}))
                    (agent-mod.step agent "hi")
                    (assert.are.equal "reloaded"
                                      (. fake.calls 4 :options
                                         :prompt-cache-key)))))
            (it "omits prompt-cache-key when no session is active"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event (fn [_])})]
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "hi")
                    (assert.is_nil (. fake.calls 1 :options :prompt-cache-key)))))
            (it "does not override a caller-supplied prompt-cache-key"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :provider-options {:prompt-cache-key "explicit-key"}
                                                     :on-event (fn [_])})]
                    (session-backend.set-info! {:backend :jsonl
                                                :id "sess-abc123"})
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "hi")
                    (assert.are.equal "explicit-key"
                                      (. fake.calls 1 :options
                                         :prompt-cache-key)))))
            (it "records a non-negative measured latency-ms on the assistant usage"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools (stub-registry "")
                                                     :on-event (fn [_])})]
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "hi")
                    (let [asst (. agent.messages 2)
                          latency (?. asst :usage :latency-ms)]
                      (assert.are.equal :assistant asst.role)
                      (assert.are.equal :number (type latency))
                      (assert.is_true (>= latency 0))))))))

(describe "core.agent tool visibility"
          (fn []
            (before_each (fn [] (fake:reset)))
            (it "shares activation state across agent rebuilds when given the same map"
                (fn []
                  (let [active {"profile" true}
                        first (agent-mod.make-agent {:tools []
                                                     :active-tool-names active})
                        second (agent-mod.make-agent {:tools []
                                                      :active-tool-names active})]
                    (assert.are.same first.active-tool-names
                                     second.active-tool-names)
                    (tset first.active-tool-names "models" true)
                    (assert.is_true (. second.active-tool-names "models")))))
            (it "sends always-visible and activated descriptors only"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools [{:name :read
                                                              :description "read"
                                                              :parameters {}
                                                              :exposure :always
                                                              :execute (fn [_]
                                                                         {})}
                                                             {:name :profile
                                                              :description "profile"
                                                              :parameters {}
                                                              :exposure :search
                                                              :execute (fn [_]
                                                                         {})}]
                                                     :on-event (fn [_])})]
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "first")
                    (assert.are.equal 1
                                      (length (. fake.calls 1 :context :tools)))
                    (assert.are.equal :read
                                      (. fake.calls 1 :context :tools 1 :name))
                    (tset agent.active-tool-names "profile" true)
                    (agent-mod.step agent "second")
                    (assert.are.equal 2
                                      (length (. fake.calls 2 :context :tools)))
                    (assert.are.equal :profile
                                      (. fake.calls 2 :context :tools 2 :name)))))
            (it "orders always-visible tools stably and appends active search tools in sorted name order"
                (fn []
                  (let [agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools [{:name :z-always
                                                              :exposure :always
                                                              :parameters {}}
                                                             {:name :zebra-search
                                                              :exposure :search
                                                              :parameters {}}
                                                             {:name :a-always
                                                              :exposure :always
                                                              :parameters {}}
                                                             {:name :apple-search
                                                              :exposure :search
                                                              :parameters {}}
                                                             {:name :middle-always
                                                              :exposure :always
                                                              :parameters {}}]
                                                     :active-tool-names {"zebra-search" true
                                                                         "apple-search" true}
                                                     :on-event (fn [_])})]
                    (set fake.default-response (text-response "ok"))
                    (agent-mod.step agent "call")
                    (let [tools (. fake.calls 1 :context :tools)
                          names (icollect [_ t (ipairs tools)]
                                  (tostring t.name))]
                      (assert.are.same ["z-always"
                                        "a-always"
                                        "middle-always"
                                        "apple-search"
                                        "zebra-search"]
                                       names)))))
            (it "exposes a searched tool on the immediately following provider call"
                (fn []
                  (let [tool-search (require :fen.extensions.builtin_tools.tool_search)
                        search-spec (doto tool-search (tset :exposure :always))
                        agent (agent-mod.make-agent {:model "mock"
                                                     :api-key :test
                                                     :tools [search-spec
                                                             {:name :profile
                                                              :description "Statistical profiler"
                                                              :snippet "Profile runtime"
                                                              :parameters {}
                                                              :exposure :search
                                                              :execute (fn [_]
                                                                         {})}]
                                                     :on-event (fn [_])})]
                    (table.insert fake.responses
                                  (types.assistant-message {:api :openai-completions
                                                            :provider :openai
                                                            :model "mock"
                                                            :content [(types.tool-call-block "search-1"
                                                                                             :tool_search
                                                                                             {:query "profile"})]
                                                            :stop-reason :tool-use}))
                    (table.insert fake.responses (text-response "done"))
                    (assert.are.equal "done"
                                      (agent-mod.step agent
                                                      "inspect performance"))
                    (assert.are.equal 1
                                      (length (. fake.calls 1 :context :tools)))
                    (assert.are.equal :tool_search
                                      (. fake.calls 1 :context :tools 1 :name))
                    (assert.are.equal 2
                                      (length (. fake.calls 2 :context :tools)))
                    (assert.are.equal :profile
                                      (. fake.calls 2 :context :tools 2 :name)))))))

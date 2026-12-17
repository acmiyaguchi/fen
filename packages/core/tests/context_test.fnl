;; Compare actual provider requests to accounting without using the context
;; helpers to construct expected values.
(local tokens (require :fen.core.tokens))
(local types (require :fen.core.types))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(fn provider.complete [_api _model request]
  (set provider.request request)
  (types.assistant-message {:content [(types.text-block "ok")]
                            :stop-reason :stop}))

(fn assistant [stop content count]
  {:role :assistant :stop-reason stop : content :usage {:input count}})

(describe "provider context and token accounting"
          (fn []
            (it "keeps history positions but ignores diagnostics in estimates and usage baselines"
                (fn []
                  (let [a (agent.make-agent {:model :test})
                        fragment (assistant :aborted
                                            [(types.text-block "fragment")] 17)
                        failed (assistant :error [(types.text-block "failed")]
                                          999)
                        cancelled (assistant :aborted [] 888)
                        history [fragment failed cancelled]]
                    (set a.messages history)
                    (let [ledger (tokens.rebuild-agent-ledger! a)]
                      (assert.are.same [(tokens.message-tokens fragment) 0 0]
                                       ledger.message-tokens)
                      (assert.is_true (> ledger.total 0)))
                    (assert.are.same {:tokens 17
                                      :source :provider-reported
                                      :estimated? false}
                                     (tokens.context-token-info a))
                    (agent.step a "next")
                    (assert.are.same [fragment (. history 4)]
                                     provider.request.messages)
                    (assert.are.equal failed (. history 2))
                    (assert.are.equal cancelled (. history 3))
                    (assert.are.same a.context-token-ledger.message-tokens
                                     (. (tokens.rebuild-ledger a.system-prompt
                                                               history)
                                        :message-tokens)))))
            (it "keeps a hidden usage report from reviving a pre-compaction baseline"
                (fn []
                  (let [ledger (require :fen.core.usage.ledger)
                        old (assistant :stop [(types.text-block "kept")] 999)
                        marker (assistant :aborted [] 888)
                        a {:messages [old marker]}]
                    (ledger.reset!)
                    (finally #(ledger.reset!))
                    (ledger.record! old.usage)
                    (ledger.rewrite!)
                    (ledger.record! marker.usage)
                    (assert.are.same {:tokens (tokens.message-tokens old)
                                      :source :estimated
                                      :estimated? true}
                                     (ledger.context-info a)))))
            (it "estimates only sent descriptors and preserves equal-name order and registry data"
                (fn []
                  (let [exec (fn [] (error "unexpected tool execution"))
                        first {:name :z
                               :description "first"
                               :exposure :search
                               :execute exec
                               :parallel-safe? true}
                        always {:name :read
                                :parameters {:type :object}
                                :execute exec
                                :label "Read"}
                        second {:name :z
                                :description "second"
                                :exposure :search
                                :execute exec}
                        hidden {:name :hidden :exposure :search}
                        tools [first always second hidden]
                        active {:z true :hidden false}
                        a (agent.make-agent {:tools tools
                                             :active-tool-names active
                                             :model :test})]
                    (each [_ enabled (ipairs [true false true])]
                      (set active.z enabled)
                      (agent.step a "go")
                      (let [sent provider.request.tools
                            read {:name :read :parameters {:type :object}}
                            expected (if enabled
                                         [read
                                          {:name :z :description "first"}
                                          {:name :z :description "second"}]
                                         [read])
                            cost (accumulate [n 0 _ d (ipairs expected)]
                                   (+ n
                                      (tokens.approx-tokens (tokens.safe-json d))))]
                        (assert.are.same expected sent)
                        (tokens.estimated-context-tokens a)
                        (assert.are.equal cost
                                          a.context-token-ledger.tools-tokens)
                        (assert.are.same [first always second hidden] tools)
                        (assert.are.equal exec first.execute)
                        (assert.are.same {:z enabled :hidden false} active))))))))

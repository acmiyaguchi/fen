(local tokens (require :fen.util.tokens))

(describe "fen.util.tokens"
          (fn []
            (it "estimates message and context tokens"
                (fn []
                  (let [agent {:system-prompt "system"
                               :messages [{:role :user :content "hello"}
                                          {:role :assistant
                                           :content [{:type :text
                                                      :text "answer"}
                                                     {:type :tool-call
                                                      :name :read
                                                      :arguments {:path "README.md"}}]}
                                          {:role :tool-result
                                           :tool-name :read
                                           :content [{:type :text
                                                      :text "contents"}]}]}]
                    (assert.is_true (> (tokens.estimated-context-tokens agent)
                                       0))
                    (assert.are.equal (tokens.estimated-context-tokens agent)
                                      (. agent.context-token-ledger :total)))))
            (it "counts each image block at the fixed estimate, not its base64 length"
                (fn []
                  (let [small {:type :image
                               :mime-type "image/png"
                               :data "AAAA"}
                        big {:type :image
                             :mime-type "image/jpeg"
                             :data (string.rep "A" 400000)}]
                    (assert.are.equal tokens.IMAGE-TOKENS
                                      (tokens.content-tokens [small]))
                    (assert.are.equal (+ 2 (* 2 tokens.IMAGE-TOKENS))
                                      (tokens.content-tokens [{:type :text
                                                               :text "abcd"}
                                                              small
                                                              {:type :text
                                                               :text "abcd"}
                                                              big]))
                    (assert.are.equal 1600 tokens.IMAGE-TOKENS))))
            (it "includes encrypted thinking signatures and active tool schemas in fallback estimates"
                (fn []
                  (let [base {:system-prompt "sys" :messages [] :tools []}
                        with-context {:system-prompt "sys"
                                      :messages [{:role :assistant
                                                  :content [{:type :thinking
                                                             :thinking "think"
                                                             :thinking-signature (string.rep "x"
                                                                                             400)}]}]
                                      :tools [{:name :read
                                               :description "read a file"
                                               :parameters {:type :object}}
                                              {:name :hidden
                                               :description "search only"
                                               :exposure :search
                                               :parameters {:type :object}}]
                                      :active-tool-names {}}]
                    (let [base-n (tokens.estimated-context-tokens base)
                          with-n (tokens.estimated-context-tokens with-context)]
                      (assert.is_true (> with-n (+ base-n 100)))
                      (assert.is_true (> with-context.context-token-ledger.tools-tokens
                                         0))
                      (let [before with-context.context-token-ledger.tools-tokens]
                        (set with-context.active-tool-names.hidden true)
                        (tokens.estimated-context-tokens with-context)
                        (assert.is_true (> with-context.context-token-ledger.tools-tokens
                                           before)))))))
            (it "prefers provider-reported context at an assistant boundary"
                (fn []
                  (let [agent {:system-prompt (string.rep "s" 4000)
                               :messages [{:role :user :content "hello"}
                                          {:role :assistant
                                           :content "answer"
                                           :usage {:input 20
                                                   :output 5
                                                   :cache-read 70
                                                   :cache-write 3}}]}
                        info (tokens.context-token-info agent)]
                    (assert.are.equal 98 info.tokens)
                    (assert.are.equal :provider-reported info.source)
                    (assert.is_false info.estimated?)
                    (table.insert agent.messages
                                  {:role :tool-result :content "result"})
                    (let [fallback (tokens.context-token-info agent)]
                      (assert.are.equal :estimated fallback.source)
                      (assert.is_true fallback.estimated?)))))
            (it "preserves provider-reported baseline and adds estimated tokens for messages after reported boundary"
                (fn []
                  (let [agent {:system-prompt (string.rep "s" 4000)
                               :messages [{:role :user :content "hello"}
                                          {:role :assistant
                                           :content "answer"
                                           :usage {:input 100
                                                   :output 20
                                                   :cache-read 30
                                                   :cache-write 10}}]}
                        baseline (tokens.context-token-info agent)
                        tr1 {:role :tool-result
                             :tool-name :read
                             :content "first tool result"}
                        tr2 {:role :tool-result
                             :tool-name :grep
                             :content "second tool result"}]
                    (assert.are.equal 160 baseline.tokens)
                    (assert.are.equal :provider-reported baseline.source)
                    (assert.is_false baseline.estimated?)
                    (table.insert agent.messages tr1)
                    (let [after-tr1 (tokens.context-token-info agent)
                          expected-tr1 (+ 160 (tokens.message-tokens tr1))]
                      (assert.are.equal expected-tr1 after-tr1.tokens)
                      (assert.are.equal :estimated after-tr1.source)
                      (assert.is_true after-tr1.estimated?))
                    (table.insert agent.messages tr2)
                    (let [after-tr2 (tokens.context-token-info agent)
                          expected-tr2 (+ 160 (tokens.message-tokens tr1)
                                          (tokens.message-tokens tr2))]
                      (assert.are.equal expected-tr2 after-tr2.tokens)
                      (assert.are.equal :estimated after-tr2.source)
                      (assert.is_true after-tr2.estimated?)))))
            (it "excludes persisted failed assistant turns from context"
                (fn []
                  (let [agent {:system-prompt "sys"
                               :messages [{:role :assistant
                                           :stop-reason :error
                                           :content (string.rep "partial" 100)
                                           :usage {:input 90000 :output 1000}}]}
                        info (tokens.context-token-info agent)]
                    (assert.are.equal :estimated info.source)
                    (assert.are.equal (tokens.approx-tokens "sys") info.tokens))))
            (it "updates a valid agent ledger incrementally on append"
                (fn []
                  (let [agent {:system-prompt "sys" :messages []}
                        first {:role :user :content "12345678"}
                        second {:role :assistant
                                :content [{:type :text :text "abcd"}]}]
                    (assert.are.equal 1 (tokens.estimated-context-tokens agent))
                    (table.insert agent.messages first)
                    (tokens.note-message-appended! agent first 1)
                    (let [after-first (tokens.estimated-context-tokens agent)
                          ledger agent.context-token-ledger]
                      (assert.are.equal 1 ledger.message-count)
                      (assert.are.equal after-first ledger.total)
                      (table.insert agent.messages second)
                      (tokens.note-message-appended! agent second 2)
                      (assert.are.equal 2
                                        agent.context-token-ledger.message-count)
                      (assert.is_true (> (tokens.estimated-context-tokens agent)
                                         after-first))))))
            (it "rebuilds once after direct message-table replacement"
                (fn []
                  (let [agent {:system-prompt "sys" :messages []}]
                    (tokens.estimated-context-tokens agent)
                    (let [old-ledger agent.context-token-ledger]
                      (set agent.messages
                           [{:role :user :content "replacement"}])
                      (let [n (tokens.estimated-context-tokens agent)]
                        (assert.is_true (> n 0))
                        (assert.are_not.equal old-ledger
                                              agent.context-token-ledger)
                        (assert.are.equal agent.messages
                                          agent.context-token-ledger.messages-ref)
                        (assert.are.equal 1
                                          agent.context-token-ledger.message-count))))))
            (it "invalidates instead of walking history when append sees a stale ledger"
                (fn []
                  (let [agent {:system-prompt "sys"
                               :messages [{:role :user :content "manual"}]}
                        msg {:role :assistant :content "later"}]
                    (tokens.estimated-context-tokens agent)
                    (set agent.messages [{:role :user :content "other"}])
                    (table.insert agent.messages msg)
                    (assert.is_nil (tokens.note-message-appended! agent msg 2))
                    (assert.is_nil agent.context-token-ledger)
                    (assert.is_true (> (tokens.estimated-context-tokens agent)
                                       0)))))
            (it "formats token counts and usage summaries"
                (fn []
                  (assert.are.equal "999" (tokens.fmt-tokens 999))
                  (assert.are.equal "1.5k" (tokens.fmt-tokens 1500))
                  (assert.are.equal "12k" (tokens.fmt-tokens 12345))
                  (assert.are.equal "1.2M" (tokens.fmt-tokens 1200000))
                  (let [usage (tokens.usage-totals [{:role :assistant
                                                     :usage {:input 10
                                                             :output 5}}
                                                    {:role :assistant
                                                     :usage {:input 2
                                                             :output 3
                                                             :cache-read 4
                                                             :cache-write 1
                                                             :total-tokens 99}}])]
                    (assert.are.equal 12 usage.input)
                    (assert.are.equal 8 usage.output)
                    (assert.are.equal 4 usage.cache-read)
                    (assert.are.equal 1 usage.cache-write)
                    (assert.are.equal 114 usage.total-tokens)
                    (assert.are.equal "↑12 ↓8 R4 W1  ctx:~42"
                                      (tokens.format-token-summary usage 42))
                    (assert.are.equal "↑12 ↓8 R4 W1  ctx:42"
                                      (tokens.format-token-summary usage 42
                                                                   false)))))))

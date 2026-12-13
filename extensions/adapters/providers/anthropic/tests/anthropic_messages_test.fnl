(local am (require :fen.extensions.provider_anthropic.anthropic_messages))
(local types (require :fen.core.types))
(local json (require :fen.util.json))
(local http (require :fen.util.http))

(describe "providers.anthropic_messages.list-models"
          (fn []
            (it "checks Anthropic's authenticated model catalog"
                (fn []
                  (let [old-request http.request]
                    (var captured nil)
                    (set http.request
                         (fn [opts]
                           (set captured opts)
                           {:status 200
                            :headers {}
                            :body (json.encode {:data [{:id "claude-test"}]})}))
                    (let [(ok? result) (pcall am.list-models
                                              {:api-key "secret"})]
                      (set http.request old-request)
                      (assert.is_true ok?)
                      (assert.are.equal "https://api.anthropic.com/v1/models"
                                        captured.url)
                      (assert.are.equal "secret" captured.headers.x-api-key)
                      (assert.are.equal "claude-test" (. result 1 :id))))))))

(describe "providers.anthropic_messages.convert-tools"
          (fn []
            (it "produces flat tools with input_schema (no `function` wrapper)"
                (fn []
                  (let [out (am.convert-tools [{:name "ls"
                                                :description "list"
                                                :parameters {:type :object
                                                             :properties {}
                                                             :required []}}])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal "ls" (. out 1 :name))
                    (assert.are.equal "list" (. out 1 :description))
                    (assert.is_table (. out 1 :input_schema))
                    (assert.is_nil (. out 1 :function))
                    (assert.is_nil (. out 1 :type)))))
            (it "returns an empty array for nil/empty input"
                (fn []
                  (assert.are.equal 0 (length (am.convert-tools nil)))
                  (assert.are.equal 0 (length (am.convert-tools [])))))))

(describe "providers.anthropic_messages.convert-messages"
          (fn []
            (it "does NOT prepend system prompt as a message (system is top-level)"
                (fn []
                  (let [out (am.convert-messages [(types.user-message "hi")]
                                                 "you are a test")]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role)))))
            (it "passes a string user content through verbatim"
                (fn []
                  (let [out (am.convert-messages [(types.user-message "hello")]
                                                 nil)]
                    (assert.are.equal "hello" (. out 1 :content)))))
            (it "converts assistant text and tool-call blocks into typed wire blocks"
                (fn []
                  (let [asst (types.assistant-message {:api :anthropic-messages
                                                       :provider :anthropic
                                                       :model "m"
                                                       :content [(types.text-block "answer")
                                                                 (types.tool-call-block "toolu-1"
                                                                                        "bash"
                                                                                        {:cmd "ls"})]
                                                       :stop-reason :tool-use})
                        out (am.convert-messages [asst] nil)
                        blocks (. out 1 :content)]
                    (assert.are.equal 2 (length blocks))
                    (assert.are.equal :text (. blocks 1 :type))
                    (assert.are.equal "answer" (. blocks 1 :text))
                    (assert.are.equal :tool_use (. blocks 2 :type))
                    (assert.are.equal "toolu-1" (. blocks 2 :id))
                    (assert.are.equal "bash" (. blocks 2 :name))
                    (assert.are.equal "ls" (. blocks 2 :input :cmd)))))
            (it "preserves thinking blocks with their signature for multi-turn echo"
                (fn []
                  (let [asst (types.assistant-message {:api :anthropic-messages
                                                       :provider :anthropic
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "..."
                                                                                        :thinking-signature "opaque-sig"})
                                                                 (types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (am.convert-messages [asst] nil)
                        blocks (. out 1 :content)]
                    (assert.are.equal :thinking (. blocks 1 :type))
                    (assert.are.equal "..." (. blocks 1 :thinking))
                    (assert.are.equal "opaque-sig" (. blocks 1 :signature)))))
            (it "wraps a tool-result message in a {role:user} with a tool_result block"
                (fn []
                  (let [tr (types.tool-result-message {:tool-call-id "toolu-1"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "stdout!")]
                                                       :is-error? false})
                        out (am.convert-messages [tr] nil)]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role))
                    (let [block (. out 1 :content 1)]
                      (assert.are.equal :tool_result block.type)
                      (assert.are.equal "toolu-1" block.tool_use_id)
                      (assert.is_nil block.is_error)
                      (assert.are.equal "stdout!" (. block.content 1 :text))))))
            (it "marks is_error=true on the wire when canonical is-error? is true"
                (fn []
                  (let [tr (types.tool-result-message {:tool-call-id "toolu-1"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "boom")]
                                                       :is-error? true})
                        out (am.convert-messages [tr] nil)
                        block (. out 1 :content 1)]
                    (assert.is_true block.is_error))))
            (it "batches consecutive tool-result messages into one user message"
                (fn []
                  (let [tr1 (types.tool-result-message {:tool-call-id "a"
                                                        :tool-name "bash"
                                                        :content [(types.text-block "out-a")]
                                                        :is-error? false})
                        tr2 (types.tool-result-message {:tool-call-id "b"
                                                        :tool-name "bash"
                                                        :content [(types.text-block "out-b")]
                                                        :is-error? false})
                        out (am.convert-messages [tr1 tr2] nil)]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role))
                    (assert.are.equal 2 (length (. out 1 :content)))
                    (assert.are.equal "a" (. out 1 :content 1 :tool_use_id))
                    (assert.are.equal "b" (. out 1 :content 2 :tool_use_id)))))
            (it "coalesces consecutive user messages into a single user wire message with blocks"
                (fn []
                  (let [u1 (types.user-message "first instruction")
                        u2 (types.user-message "second instruction")
                        out (am.convert-messages [u1 u2] nil)]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role))
                    (let [content (. out 1 :content)]
                      (assert.is_table content)
                      (assert.are.equal 2 (length content))
                      (assert.are.equal :text (. content 1 :type))
                      (assert.are.equal "first instruction" (. content 1 :text))
                      (assert.are.equal :text (. content 2 :type))
                      (assert.are.equal "second instruction"
                                        (. content 2 :text))))))
            (it "coalesces compaction summary followed by kept user message with string or blocks"
                (fn []
                  (let [summary (types.user-message "Compaction summary of earlier session")
                        kept-str (types.user-message "continue where we left off")
                        kept-block (types.user-message [(types.text-block "detailed instruction")])
                        out1 (am.convert-messages [summary kept-str] nil)
                        out2 (am.convert-messages [summary kept-block] nil)]
                    (assert.are.equal 1 (length out1))
                    (assert.are.equal :user (. out1 1 :role))
                    (assert.are.equal 2 (length (. out1 1 :content)))
                    (assert.are.equal "Compaction summary of earlier session"
                                      (. out1 1 :content 1 :text))
                    (assert.are.equal "continue where we left off"
                                      (. out1 1 :content 2 :text))
                    (assert.are.equal 1 (length out2))
                    (assert.are.equal :user (. out2 1 :role))
                    (assert.are.equal 2 (length (. out2 1 :content)))
                    (assert.are.equal "Compaction summary of earlier session"
                                      (. out2 1 :content 1 :text))
                    (assert.are.equal "detailed instruction"
                                      (. out2 1 :content 2 :text)))))))

(describe "providers.anthropic_messages.map-stop-reason"
          (fn []
            (it "maps Anthropic stop_reason values to canonical StopReason"
                (fn []
                  (let [(s _) (am.map-stop-reason :end_turn)]
                    (assert.are.equal :stop s))
                  (let [(s _) (am.map-stop-reason :max_tokens)]
                    (assert.are.equal :length s))
                  (let [(s _) (am.map-stop-reason :tool_use)]
                    (assert.are.equal :tool-use s))
                  (let [(s msg) (am.map-stop-reason :refusal)]
                    (assert.are.equal :error s)
                    (assert.is_truthy (string.find msg "refusal")))
                  (let [(s _) (am.map-stop-reason :stop_sequence)]
                    (assert.are.equal :stop s))
                  (let [(s _) (am.map-stop-reason :pause_turn)]
                    (assert.are.equal :stop s))))))

(describe "providers.anthropic_messages.parse-response"
          (fn []
            (it "produces a canonical AssistantMessage from a stop response"
                (fn []
                  (let [resp {:content [{:type :text :text "yes"}]
                              :stop_reason :end_turn
                              :usage {:input_tokens 10
                                      :output_tokens 5
                                      :cache_read_input_tokens 0
                                      :cache_creation_input_tokens 0}}
                        asst (am.parse-response resp "claude-x")]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal :anthropic-messages asst.api)
                    (assert.are.equal :anthropic asst.provider)
                    (assert.are.equal "claude-x" asst.model)
                    (assert.are.equal "yes" (. asst.content 1 :text))
                    (assert.are.equal 10 asst.usage.input)
                    (assert.are.equal 5 asst.usage.output)
                    (assert.are.equal 15 asst.usage.total-tokens))))
            (it "extracts thinking blocks and preserves the signature"
                (fn []
                  (let [resp {:content [{:type :thinking
                                         :thinking "..."
                                         :signature "sig-1"}
                                        {:type :text :text "answer"}]
                              :stop_reason :end_turn
                              :usage {}}
                        asst (am.parse-response resp "claude-x")
                        tb (. asst.content 1)
                        text (. asst.content 2)]
                    (assert.are.equal :thinking tb.type)
                    (assert.are.equal "..." tb.thinking)
                    (assert.are.equal "sig-1" tb.thinking-signature)
                    (assert.are.equal :text text.type))))
            (it "extracts tool_use blocks as canonical ToolCall (input is parsed)"
                (fn []
                  (let [resp {:content [{:type :tool_use
                                         :id "toolu-1"
                                         :name "bash"
                                         :input {:cmd "ls"}}]
                              :stop_reason :tool_use
                              :usage {}}
                        asst (am.parse-response resp "claude-x")
                        tc (. asst.content 1)]
                    (assert.are.equal :tool-use asst.stop-reason)
                    (assert.are.equal :tool-call tc.type)
                    (assert.are.equal "toolu-1" tc.id)
                    (assert.are.equal "bash" tc.name)
                    (assert.are.equal "ls" tc.arguments.cmd))))
            (it "preserves multiple tool_use blocks in order"
                (fn []
                  (let [resp {:content [{:type :tool_use
                                         :id "toolu-1"
                                         :name "read"
                                         :input {:path "a"}}
                                        {:type :tool_use
                                         :id "toolu-2"
                                         :name "grep"
                                         :input {:pattern "x"}}]
                              :stop_reason :tool_use
                              :usage {}}
                        asst (am.parse-response resp "claude-x")]
                    (assert.are.equal 2 (length asst.content))
                    (assert.are.equal "toolu-1" (. asst.content 1 :id))
                    (assert.are.equal "read" (. asst.content 1 :name))
                    (assert.are.equal "a" (. asst.content 1 :arguments :path))
                    (assert.are.equal "toolu-2" (. asst.content 2 :id))
                    (assert.are.equal "grep" (. asst.content 2 :name))
                    (assert.are.equal "x"
                                      (. asst.content 2 :arguments :pattern)))))))

(describe "providers.anthropic_messages streaming reducer"
          (fn []
            (it "reduces text deltas into a canonical assistant message"
                (fn []
                  (let [state {:model "claude-x"
                               :content []
                               :blocks {}
                               :usage {:input 0
                                       :output 0
                                       :cache-read 0
                                       :cache-write 0
                                       :total-tokens 0}
                               :stop-reason :stop}
                        events []]
                    (am.process-stream-event! state
                                              {:type :message_start
                                               :message {:usage {:input_tokens 10
                                                                 :output_tokens 0}}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_start
                                               :index 0
                                               :content_block {:type :text
                                                               :text ""}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :text_delta
                                                       :text "he"}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :text_delta
                                                       :text "llo"}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_stop
                                               :index 0}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :message_delta
                                               :delta {:stop_reason :end_turn}
                                               :usage {:output_tokens 5}}
                                              #(table.insert events $1))
                    (let [asst (am.finalize-stream-state state
                                                         #(table.insert events
                                                                        $1))]
                      (assert.are.equal :stop asst.stop-reason)
                      (assert.are.equal "hello" (. asst.content 1 :text))
                      (assert.are.equal 10 asst.usage.input)
                      (assert.are.equal 5 asst.usage.output)
                      (assert.are.equal :text-start (. events 1 :type))
                      (assert.are.equal :text-delta (. events 2 :type))
                      (assert.are.equal :text-delta (. events 3 :type))
                      (assert.are.equal :text-end (. events 4 :type))
                      (assert.are.equal :done (. events 5 :type))))))
            (it "buffers tool_use input_json_delta until block stop"
                (fn []
                  (let [state {:model "claude-x"
                               :content []
                               :blocks {}
                               :usage {:input 0
                                       :output 0
                                       :cache-read 0
                                       :cache-write 0
                                       :total-tokens 0}
                               :stop-reason :stop}
                        events []
                        full "{\"cmd\":\"ls\"}"]
                    (am.process-stream-event! state
                                              {:type :content_block_start
                                               :index 0
                                               :content_block {:type :tool_use
                                                               :id "toolu-1"
                                                               :name "bash"
                                                               :input {}}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :input_json_delta
                                                       :partial_json (string.sub full
                                                                                 1
                                                                                 8)}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :input_json_delta
                                                       :partial_json (string.sub full
                                                                                 9)}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_stop
                                               :index 0}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :message_delta
                                               :delta {:stop_reason :tool_use}}
                                              #(table.insert events $1))
                    (let [asst (am.finalize-stream-state state
                                                         #(table.insert events
                                                                        $1))
                          tc (. asst.content 1)]
                      (assert.are.equal :tool-use asst.stop-reason)
                      (assert.are.equal :tool-call tc.type)
                      (assert.are.equal "toolu-1" tc.id)
                      (assert.are.equal "bash" tc.name)
                      (assert.are.equal "ls" tc.arguments.cmd)
                      (assert.is_nil tc.partial-json)
                      (assert.are.equal :tool-call-start (. events 1 :type))
                      (assert.are.equal :tool-call-delta (. events 2 :type))
                      (assert.are.equal :tool-call-delta (. events 3 :type))
                      (assert.are.equal :tool-call-end (. events 4 :type))
                      (assert.are.equal :done (. events 5 :type))))))
            (it "preserves thinking signatures from signature deltas"
                (fn []
                  (let [state {:model "claude-x"
                               :content []
                               :blocks {}
                               :usage {:input 0
                                       :output 0
                                       :cache-read 0
                                       :cache-write 0
                                       :total-tokens 0}
                               :stop-reason :stop}
                        events []]
                    (am.process-stream-event! state
                                              {:type :content_block_start
                                               :index 0
                                               :content_block {:type :thinking
                                                               :thinking ""}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :thinking_delta
                                                       :thinking "hmm"}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_delta
                                               :index 0
                                               :delta {:type :signature_delta
                                                       :signature "sig-1"}}
                                              #(table.insert events $1))
                    (am.process-stream-event! state
                                              {:type :content_block_stop
                                               :index 0}
                                              #(table.insert events $1))
                    (let [asst (am.finalize-stream-state state
                                                         #(table.insert events
                                                                        $1))
                          tb (. asst.content 1)]
                      (assert.are.equal :thinking tb.type)
                      (assert.are.equal "hmm" tb.thinking)
                      (assert.are.equal "sig-1" tb.thinking-signature)
                      (assert.are.equal :thinking-start (. events 1 :type))
                      (assert.are.equal :thinking-delta (. events 2 :type))
                      (assert.are.equal :thinking-end (. events 3 :type))))))))

(describe "providers.anthropic_messages.build-body"
          (fn []
            (it "puts system-prompt at the top level (NOT in messages)"
                (fn []
                  (let [body (am.build-body "claude-x"
                                            {:system-prompt "be helpful"
                                             :messages []
                                             :tools []}
                                            1024 nil)]
                    (assert.is_table body.system)
                    (assert.are.equal "be helpful" (. body.system 1 :text)))))
            (it "omits tools and tool_choice when empty/nil"
                (fn []
                  (let [body (am.build-body "m" {:messages [] :tools []} 1024
                                            nil)]
                    (assert.is_nil body.tools)
                    (assert.is_nil body.tool_choice))
                  (let [body (am.build-body "m" {:messages []} 1024 nil)]
                    (assert.is_nil body.tools)
                    (assert.is_nil body.tool_choice))))
            (it "declares inert stub tools when tool history is sent without tools"
                (fn []
                  ;; Anthropic 400s on tool_use/tool_result history with no tools
                  ;; defined, which is exactly a --no-tools resumed finalization.
                  (let [history [(types.user-message "task")
                                 (types.assistant-message {:content [(types.tool-call-block "toolu_1"
                                                                                            "read"
                                                                                            {:path "a"})
                                                                     (types.tool-call-block "toolu_2"
                                                                                            "grep"
                                                                                            {:pattern "x"})
                                                                     (types.tool-call-block "toolu_3"
                                                                                            "read"
                                                                                            {:path "b"})]
                                                           :stop-reason :tool-use})
                                 (types.tool-result-message {:tool-call-id "toolu_1"
                                                             :tool-name "read"
                                                             :content [(types.text-block "one")]})
                                 (types.tool-result-message {:tool-call-id "toolu_2"
                                                             :tool-name "grep"
                                                             :content [(types.text-block "two")]})
                                 (types.tool-result-message {:tool-call-id "toolu_3"
                                                             :tool-name "read"
                                                             :content [(types.text-block "three")]})
                                 (types.user-message "finalize now")]]
                    (each [_ tools (ipairs [[] nil])]
                      (let [body (am.build-body "m"
                                                {:messages history
                                                 :tools tools}
                                                1024 nil)]
                        (assert.are.equal 2 (length body.tools))
                        (assert.are.equal "read" (. body.tools 1 :name))
                        (assert.are.equal "grep" (. body.tools 2 :name))
                        (assert.are.equal :object
                                          (. body.tools 1 :input_schema :type))
                        (assert.is_string (. body.tools 1 :description))
                        (assert.are.same {:type :none} body.tool_choice)
                        ;; The wire body stays encodable with the stubs.
                        (assert.is_string (json.encode body)))))))
            (it "keeps tool-free history tool-free"
                (fn []
                  (let [body (am.build-body "m"
                                            {:messages [(types.user-message "hi")]
                                             :tools []}
                                            1024 nil)]
                    (assert.is_nil body.tools)
                    (assert.is_nil body.tool_choice))))
            (it "sets tool_choice as {type:auto, disable_parallel_tool_use:false} when tools are present"
                (fn []
                  (let [body (am.build-body "m"
                                            {:messages []
                                             :tools [{:name "ls"
                                                      :description "list"
                                                      :parameters {:type :object}}]}
                                            1024 nil)]
                    (assert.are.equal :auto (. body.tool_choice :type))
                    (assert.is_false (. body.tool_choice
                                        :disable_parallel_tool_use)))))
            (it "maps options.tool-choice :none to tool_choice {type:none}, keeping tools"
                (fn []
                  (let [body (am.build-body "m"
                                            {:messages []
                                             :tools [{:name "ls"
                                                      :description "list"
                                                      :parameters {:type :object}}]}
                                            1024
                                            {:tool-choice :none
                                             :parallel-tool-calls false})]
                    (assert.are.equal 1 (length body.tools))
                    (assert.are.equal "ls" (. body.tools 1 :name))
                    (assert.are.same {:type :none} body.tool_choice))))
            (it "keeps tool_choice none alongside extended thinking"
                (fn []
                  (let [body (am.build-body "claude-haiku-5-5"
                                            {:messages []
                                             :tools [{:name "ls"
                                                      :description "list"
                                                      :parameters {:type :object}}]}
                                            4096
                                            {:tool-choice :none
                                             :thinking-level :high})]
                    (assert.are.same {:type :none} body.tool_choice)
                    (assert.are.equal :adaptive (. body.thinking :type)))))
            (it "honors options.parallel-tool-calls=false"
                (fn []
                  (let [body (am.build-body "m"
                                            {:messages []
                                             :tools [{:name "ls"
                                                      :description "list"
                                                      :parameters {:type :object}}]}
                                            1024 {:parallel-tool-calls false})]
                    (assert.is_true (. body.tool_choice
                                       :disable_parallel_tool_use)))))))

(fn thinking-body [options]
  (let [body (am.build-body "claude-haiku-5-5" {:messages [] :tools []} 16384
                            options)]
    {:thinking body.thinking
     :output_config body.output_config
     :max_tokens body.max_tokens}))

(describe "providers.anthropic_messages.build-body thinking"
          (fn []
            (it "sends adaptive thinking plus effort for each level"
                (fn []
                  (each [level effort (pairs {:minimal :low
                                              :low :low
                                              :medium :medium
                                              :high :high
                                              :xhigh :xhigh})]
                    (assert.are.same {:thinking {:type :adaptive}
                                      :output_config {: effort}
                                      :max_tokens 16384}
                                     (thinking-body {:thinking-level level})))))
            (it "sends no thinking fields for off or no level"
                (fn []
                  (assert.are.same {:max_tokens 16384} (thinking-body {}))
                  (assert.are.same {:max_tokens 16384}
                                   (thinking-body {:thinking-level :off}))
                  (assert.are.same {:max_tokens 16384} (thinking-body nil))))
            (it "returns an error message for a thinking budget without sending a request"
                (fn []
                  (let [old-request http.request
                        events []]
                    (var requested? false)
                    (set http.request
                         (fn [_]
                           (set requested? true)
                           {:status 200 :headers {} :body "{}"}))
                    (let [(ok? asst) (pcall am.complete "claude-haiku-5-5"
                                            {:messages []}
                                            {:thinking-budget 4096}
                                            #(table.insert events $1))]
                      (set http.request old-request)
                      (assert.is_true ok?)
                      (assert.is_false requested?)
                      (assert.are.equal :error asst.stop-reason)
                      (assert.are.equal 1
                                        (string.find asst.error-message
                                                     "--thinking-budget is not supported by Anthropic models"
                                                     1 true))
                      (assert.are.same [:start :error]
                                       (icollect [_ e (ipairs events)] e.type))))))))

(describe "providers.anthropic_messages.build-body cache_control"
          (fn []
            (it "marks the system block with cache_control (1h ephemeral)"
                (fn []
                  (let [body (am.build-body "claude-x"
                                            {:system-prompt "be helpful"
                                             :messages [(types.user-message "hi")]
                                             :tools []}
                                            1024 nil)]
                    (assert.is_table body.system)
                    (assert.are.equal 1 (length body.system))
                    (assert.are.equal "be helpful" (. body.system 1 :text))
                    (assert.are.equal :ephemeral
                                      (. body.system 1 :cache_control :type))
                    (assert.are.equal :1h (. body.system 1 :cache_control :ttl)))))
            (it "marks the LAST tool with cache_control (and only the last)"
                (fn []
                  (let [body (am.build-body "claude-x"
                                            {:messages [(types.user-message "hi")]
                                             :tools [{:name "ls"
                                                      :description ""
                                                      :parameters {}}
                                                     {:name "bash"
                                                      :description ""
                                                      :parameters {}}]}
                                            1024 nil)]
                    (assert.is_nil (. body.tools 1 :cache_control))
                    (assert.are.equal :ephemeral
                                      (. body.tools 2 :cache_control :type)))))
            (it "marks the LAST block of the LAST message with cache_control"
                (fn []
                  (let [body (am.build-body "claude-x"
                                            {:messages [(types.user-message "hi")]
                                             :tools []}
                                            1024 nil)
                        last-msg (. body.messages (length body.messages))]
                    (assert.is_table last-msg.content)
                    (let [blocks last-msg.content
                          last-block (. blocks (length blocks))]
                      (assert.are.equal :ephemeral
                                        (. last-block :cache_control :type))))))
            (it "marks tool_result block when last message is a tool-result"
                (fn []
                  (let [tr (types.tool-result-message {:tool-call-id "toolu-1"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "stdout")]
                                                       :is-error? false})
                        body (am.build-body "claude-x"
                                            {:messages [tr] :tools []} 1024 nil)
                        last-msg (. body.messages (length body.messages))
                        block (. last-msg.content 1)]
                    (assert.are.equal :ephemeral (. block :cache_control :type)))))
            (it "preserves cache_control on the last block of coalesced consecutive user messages"
                (fn []
                  (let [summary (types.user-message "Compaction summary")
                        kept (types.user-message [(types.text-block "user task")])
                        body (am.build-body "claude-x"
                                            {:messages [summary kept]
                                             :tools []}
                                            1024 nil)]
                    (assert.are.equal 1 (length body.messages))
                    (let [msg (. body.messages 1)
                          blocks msg.content]
                      (assert.are.equal :user msg.role)
                      (assert.are.equal 2 (length blocks))
                      (assert.is_nil (. blocks 1 :cache_control))
                      (assert.are.equal :ephemeral
                                        (. blocks 2 :cache_control :type))
                      (assert.are.equal :1h (. blocks 2 :cache_control :ttl))))))
            (it "options.no-cache? suppresses all cache markers"
                (fn []
                  (let [body (am.build-body "claude-x"
                                            {:system-prompt "x"
                                             :messages [(types.user-message "y")]
                                             :tools [{:name "ls"
                                                      :description ""
                                                      :parameters {}}]}
                                            1024 {:no-cache? true})]
                    (assert.are.equal "x" body.system)
                    (assert.is_nil (. body.tools 1 :cache_control))
                    (let [last-msg (. body.messages (length body.messages))]
                      (if (= (type last-msg.content) :string)
                          (assert.are.equal "y" last-msg.content)
                          (assert.is_nil (. last-msg.content 1 :cache_control)))))))))

(describe "providers.anthropic_messages.complete retry"
          (fn []
            (it "retries transient HTTP failures before parsing success"
                (fn []
                  (let [old-request http.request]
                    (var calls 0)
                    (set http.request
                         (fn [_opts]
                           (set calls (+ calls 1))
                           (if (= calls 1)
                               {:status 429
                                :body "rate limited"
                                :headers {:retry-after-ms "0"}}
                               {:status 200
                                :body (json.encode {:content [{:type :text
                                                               :text "ok"}]
                                                    :stop_reason :end_turn
                                                    :usage {:input_tokens 1
                                                            :output_tokens 2}})})))
                    (let [asst (am.complete "claude-x" {:messages [] :tools []}
                                            {:retry-base-delay-ms 0
                                             :retry-max-delay-ms 0})]
                      (set http.request old-request)
                      (assert.are.equal 2 calls)
                      (assert.are.equal :stop asst.stop-reason)
                      (assert.are.equal "ok" (. asst.content 1 :text))))))
            (it "does not retry terminal HTTP failures"
                (fn []
                  (let [old-request http.request]
                    (var calls 0)
                    (set http.request
                         (fn [_opts]
                           (set calls (+ calls 1))
                           {:status 401 :body "{}"}))
                    (let [asst (am.complete "claude-x" {:messages [] :tools []}
                                            {:retry-base-delay-ms 0
                                             :retry-max-delay-ms 0})]
                      (set http.request old-request)
                      (assert.are.equal 1 calls)
                      (assert.are.equal :error asst.stop-reason)
                      (assert.is_truthy (string.find asst.error-message
                                                     "HTTP 401" 1 true))))))))

(describe "providers.anthropic_messages.finalize-stream"
          (fn []
            (it "treats a 200 stream with no terminal event as an incomplete error"
                (fn []
                  (let [state (am.new-stream-state "claude")
                        events []
                        emit #(table.insert events $1)
                        parser {:finish (fn [] nil)}
                        resp {:status 200 :body "" :headers {}}]
                    (assert.is_false state.saw-terminal?)
                    (let [asst (am.finalize-stream state parser {:message nil}
                                                   "claude" resp emit)]
                      (assert.are.equal :error asst.stop-reason)
                      (assert.is_truthy (string.find asst.error-message
                                                     "without a completion event"
                                                     1 true))
                      (assert.are.equal :error (. events (length events) :type))))))
            (it "finalizes a stream ending in message_stop as a success"
                (fn []
                  (let [state (am.new-stream-state "claude")
                        events []
                        emit #(table.insert events $1)]
                    (am.process-stream-event! state
                                              {:type :message_delta
                                               :delta {:stop_reason :end_turn}
                                               :usage {:output_tokens 1}}
                                              emit)
                    (am.process-stream-event! state {:type :message_stop} emit)
                    (assert.is_true state.saw-terminal?)
                    (let [parser {:finish (fn [] nil)}
                          resp {:status 200 :body "ok" :headers {}}
                          asst (am.finalize-stream state parser {:message nil}
                                                   "claude" resp emit)]
                      (assert.are.equal :stop asst.stop-reason)
                      (assert.are.equal :done (. events (length events) :type))))))))

(local images (require :fen.testing.images))

(describe "providers.anthropic_messages images"
          (fn []
            (let [B64 images.PNG-BASE64
                  img (types.image-block "image/png" B64)
                  wire-img {:type :image
                            :source {:type :base64
                                     :media_type "image/png"
                                     :data B64}}
                  call (types.assistant-message {:content [(types.tool-call-block "t1"
                                                                                  :read
                                                                                  {:path "a.png"})]
                                                 :stop-reason :tool-use})]
              (it "sends a user image as a base64 source block after its text"
                  (fn []
                    (assert.are.same [{:role :user
                                       :content [{:type :text :text "look"}
                                                 wire-img]}]
                                     (am.convert-messages [(types.user-message [(types.text-block "look")
                                                                                img])]
                                                          nil))))
              (it "keeps images when batching consecutive user messages"
                  (fn []
                    (assert.are.same [{:role :user
                                       :content [{:type :text :text "first"}
                                                 {:type :text :text "look"}
                                                 wire-img
                                                 wire-img]}]
                                     (am.convert-messages [(types.user-message "first")
                                                           (types.user-message [(types.text-block "look")
                                                                                img
                                                                                img])]
                                                          nil))))
              (it "carries tool-result images natively inside tool_result.content"
                  (fn []
                    (let [out (am.convert-messages [call
                                                    (types.tool-result-message {:tool-call-id "t1"
                                                                                :tool-name :read
                                                                                :content [(types.text-block "Read image a.png")
                                                                                          img]})]
                                                   nil)]
                      (assert.are.same {:role :user
                                        :content [{:type :tool_result
                                                   :tool_use_id "t1"
                                                   :content [{:type :text
                                                              :text "Read image a.png"}
                                                             wire-img]}]}
                                       (. out 2))))))))

(describe "providers.anthropic_messages.complete error bodies without an HTTP status"
          (fn []
            (fn error-body [t message]
              (json.encode {:type :error :error {:type t : message}}))

            (fn sse-ok []
              (table.concat (icollect [_ ev (ipairs [{:type :message_start
                                                      :message {:usage {:input_tokens 1
                                                                        :output_tokens 0}}}
                                                     {:type :content_block_start
                                                      :index 0
                                                      :content_block {:type :text
                                                                      :text ""}}
                                                     {:type :content_block_delta
                                                      :index 0
                                                      :delta {:type :text_delta
                                                              :text "ok"}}
                                                     {:type :content_block_stop
                                                      :index 0}
                                                     {:type :message_delta
                                                      :delta {:stop_reason :end_turn}
                                                      :usage {:output_tokens 1}}
                                                     {:type :message_stop}])]
                              (.. "event: " ev.type "\ndata: " (json.encode ev)
                                  "\n\n"))))

            (fn run [responses]
              "Stream am.complete against `responses`, one per attempt; each is
               {:body s :status n?} and its body is also streamed to on-chunk."
              (let [old-request http.request
                    events []]
                (var calls 0)
                (set http.request
                     (fn [opts]
                       (set calls (+ calls 1))
                       (let [r (. responses calls)]
                         (opts.on-chunk r.body)
                         {:status r.status :body r.body})))
                (let [(ok? asst) (pcall am.complete "claude-x"
                                        {:messages [] :tools []}
                                        {:retry-base-delay-ms 0
                                         :retry-max-delay-ms 0}
                                        #(table.insert events $1))]
                  (set http.request old-request)
                  (assert.is_true ok? (tostring asst))
                  (values asst calls events))))

            (it "surfaces an authentication_error body with no status as HTTP 401, unretried"
                (fn []
                  (let [(asst calls) (run [{:body (error-body :authentication_error
                                                              "invalid x-api-key")}])]
                    (assert.are.equal 1 calls)
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_truthy (string.find asst.error-message
                                                   "HTTP 401" 1 true))
                    (assert.is_truthy (string.find asst.error-message
                                                   "invalid x-api-key" 1 true))
                    (assert.is_nil (string.find asst.error-message
                                                types.INCOMPLETE-STREAM-MSG 1
                                                true)))))
            (it "retries overloaded_error and rate_limit_error bodies with no status"
                (fn []
                  (let [(asst calls) (run [{:body (error-body :overloaded_error
                                                              "Overloaded")}
                                           {:body (error-body :rate_limit_error
                                                              "slow down")}
                                           {:body (sse-ok)}])]
                    (assert.are.equal 3 calls)
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal "ok" (. asst.content 1 :text)))))
            (it "treats an error body behind a 200 (proxy) as the error"
                (fn []
                  (let [(asst calls) (run [{:status 200
                                            :body (error-body :permission_error
                                                              "forbidden here")}])]
                    (assert.are.equal 1 calls)
                    (assert.is_truthy (string.find asst.error-message
                                                   "HTTP 403: " 1 true))
                    (assert.is_truthy (string.find asst.error-message
                                                   "forbidden here" 1 true)))))
            (it "completes a normal stream with no status"
                (fn []
                  (let [(asst calls) (run [{:body (sse-ok)}])]
                    (assert.are.equal 1 calls)
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal "ok" (. asst.content 1 :text)))))
            (it "non-streaming: an error body with no status becomes the HTTP error"
                (fn []
                  (let [old-request http.request]
                    (set http.request
                         (fn [_]
                           {:body (error-body :authentication_error
                                              "invalid x-api-key")}))
                    (let [(ok? asst) (pcall am.complete "claude-x"
                                            {:messages [] :tools []}
                                            {:retry-base-delay-ms 0
                                             :retry-max-delay-ms 0})]
                      (set http.request old-request)
                      (assert.is_true ok?)
                      (assert.is_truthy (string.find asst.error-message
                                                     "HTTP 401" 1 true))))))
            (it "list-models reports a no-status authentication_error as auth failure"
                (fn []
                  (let [old-request http.request]
                    (set http.request
                         (fn [_]
                           {:body (error-body :authentication_error
                                              "invalid x-api-key")}))
                    (let [(ok? err) (pcall am.list-models {:api-key "bad"})]
                      (set http.request old-request)
                      (assert.is_false ok?)
                      (assert.are.equal :authentication-failed err.reason)))))))

(describe "providers.anthropic_messages.complete malformed frames and chunking"
          (fn []
            (local prop (require :fen.testing.prop))

            (fn sse [events]
              (table.concat (icollect [_ ev (ipairs events)]
                              (.. "event: " ev.type "\ndata: " (json.encode ev)
                                  "\n\n"))))

            (fn sse-ok [text]
              (sse [{:type :message_start
                     :message {:usage {:input_tokens 1 :output_tokens 0}}}
                    {:type :content_block_start
                     :index 0
                     :content_block {:type :text :text ""}}
                    {:type :content_block_delta
                     :index 0
                     :delta {:type :text_delta : text}}
                    {:type :content_block_stop :index 0}
                    {:type :message_delta
                     :delta {:stop_reason :end_turn}
                     :usage {:output_tokens 1}}
                    {:type :message_stop}]))

            (fn run [body chunks ?status]
              "One streaming attempt (no retries): `chunks` go to on-chunk and
               resp.body is the transport's 65,536-byte head."
              (let [old-request http.request]
                (var calls 0)
                (set http.request
                     (fn [opts]
                       (set calls (+ calls 1))
                       (each [_ c (ipairs chunks)] (opts.on-chunk c))
                       {:status ?status :body (string.sub body 1 65536)}))
                (let [(ok? asst) (pcall am.complete "claude-x"
                                        {:messages [] :tools []}
                                        {:retry-max-attempts 1} (fn [_]))]
                  (set http.request old-request)
                  (values ok? asst calls))))

            (it "a 403 with an unterminated data: null frame reports the HTTP error"
                (fn []
                  (let [(ok? asst) (run "event: error\ndata: null"
                                        ["event: error\ndata: null"] 403)]
                    (assert.is_true ok? (tostring asst))
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_truthy (string.find asst.error-message
                                                   "HTTP 403" 1 true)))))
            (it "records a data: null frame in a 200 stream as a parser error"
                (fn []
                  (let [body (.. "event: ping\ndata: null\n\n" (sse-ok "hi"))
                        (ok? asst) (run body [body] 200)]
                    (assert.is_true ok? (tostring asst))
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_truthy (string.find asst.error-message
                                                   "malformed stream event" 1
                                                   true)))))
            (it "property: splitting the body into chunks never changes the outcome"
                (fn []
                  (local KNOWN
                         [:authentication_error
                          :permission_error
                          :rate_limit_error
                          :overloaded_error
                          :invalid_request_error])
                  (local gen-body
                         (prop.one-of [(prop.fmap sse-ok (prop.utf8-string 30))
                                       (fn [rng size]
                                         (json.encode {:type :error
                                                       :error {:type ((prop.one-of [(prop.choose KNOWN)
                                                                                    (prop.fmap #(.. "new_"
                                                                                                    $1)
                                                                                               (prop.string nil
                                                                                                            6))]) rng
                                                                                                                  size)
                                                               :message ((prop.utf8-string 40) rng
                                                                                               size)}}))
                                       (fn [rng size]
                                         (json.encode {:error ((prop.choose [:invalid_grant
                                                                             :invalid_client
                                                                             :whatever]) rng)
                                                       :error_description ((prop.utf8-string 20) rng
                                                                                                 size)}))
                                       (fn [rng]
                                         (.. "{\"content\":[],\"error\":null,\"n\":"
                                             (rng:int 0 9) "}"))
                                       (prop.constant "event: error\ndata: null")]))

                  (fn split [body cuts]
                    (let [out []]
                      (var start 1)
                      (each [_ c (ipairs cuts)]
                        (when (and (> c start) (<= c (length body)))
                          (table.insert out (string.sub body start (- c 1)))
                          (set start c)))
                      (table.insert out (string.sub body start))
                      out))

                  (prop.check "anthropic chunk-split invariance"
                              (fn [rng size]
                                (let [body (gen-body rng size)
                                      cuts (fcollect [_ 1 (rng:int 0 6)]
                                             (rng:int 1 (+ 1 (length body))))]
                                  (table.sort cuts)
                                  {: body
                                   : cuts
                                   :status ((prop.choose [:none 200]) rng)}))
                              (fn [{: body : cuts : status}]
                                (let [s (if (= status :none) nil status)
                                      (ok1? whole) (run body [body] s)
                                      (ok2? split-asst) (run body
                                                             (split body cuts) s)]
                                  (and ok1? ok2?
                                       (= whole.stop-reason
                                          split-asst.stop-reason)
                                       (= whole.error-message
                                          split-asst.error-message)
                                       (= (?. whole.content 1 :text)
                                          (?. split-asst.content 1 :text)))))
                              {:n 150})))))

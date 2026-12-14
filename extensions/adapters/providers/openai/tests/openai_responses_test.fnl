(local shared (require :fen.extensions.provider_openai.openai_responses_shared))
(local responses (require :fen.extensions.provider_openai.openai_responses))
(local types (require :fen.core.types))
(local json (require :fen.util.json))
(local sse (require :fen.util.http.sse))
(local diagnostics (require :fen.core.diagnostics))

(fn run-events [events emit]
  (let [state (shared.new-stream-state "gpt-5.5")]
    (each [_ ev (ipairs events)]
      (shared.process-event! state ev emit))
    (shared.finalize-stream-state state :openai-responses :openai emit)))

(fn run-sse [raw emit]
  "Drive a fixture SSE string through the real parser + reducer."
  (let [state (shared.new-stream-state "gpt-5.5")
        parser (sse.new-parser (fn [ev]
                                 (when (and (not= ev.data nil)
                                            (not= ev.data "")
                                            (not= ev.data "[DONE]"))
                                   (let [(ok? decoded) (pcall json.decode
                                                              ev.data)]
                                     (when ok?
                                       (shared.process-event! state decoded
                                                              emit))))))]
    (parser.feed raw)
    (parser.finish)
    (shared.finalize-stream-state state :openai-responses :openai emit)))

(fn stub-parser []
  "A parser whose feed/finish are no-ops; finalize-stream only calls finish."
  {:feed (fn [_chunk] nil) :finish (fn [] nil)})

(fn capture-events []
  "Return (events emit) where emit records into the events array."
  (let [events []]
    (values events (fn [ev] (table.insert events ev)))))

(fn terminal-event [events]
  (var out nil)
  (each [_ ev (ipairs events)]
    (when (or (= ev.type :done) (= ev.type :error))
      (set out ev)))
  out)

(fn cleanup-diagnostic! [asst]
  "finalize-stream writes a real failure diagnostic and appends its path to the
   error message. Remove exactly that file so error-path tests don't litter the
   state dir; the path has no spaces (safe-name + timestamp + random)."
  (when (and asst asst.error-message)
    (let [path (string.match asst.error-message "Diagnostic: (%S+)")]
      (when path (os.remove path)))))

;; finalize-stream is the resp-aware wrapper (transport/HTTP/parser/incomplete
;; branches) that turns the streamed state into a final AssistantMessage. It is
;; distinct from finalize-stream-state (the pure reducer-finalizer exercised
;; above) and was previously untested.
(describe "providers.openai_responses_shared.finalize-stream"
          (fn []
            (it "maps a transport error to an error assistant message"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)
                        resp {:error "Couldn't connect to server" :curl-code 7}
                        asst (shared.finalize-stream state (stub-parser)
                                                     {:message nil}
                                                     :openai-responses :openai
                                                     "gpt-5.5" resp emit nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_not_nil (string.find asst.error-message
                                                    "Couldn't connect" 1 true))
                    (assert.are.equal :error (. (terminal-event events) :type))
                    (cleanup-diagnostic! asst))))
            (it "maps a non-2xx HTTP status to an error assistant message"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)
                        resp {:status 500 :body "upstream boom" :headers {}}
                        asst (shared.finalize-stream state (stub-parser)
                                                     {:message nil}
                                                     :openai-responses :openai
                                                     "gpt-5.5" resp emit nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_not_nil (string.find asst.error-message
                                                    "HTTP 500" 1 true))
                    (assert.is_not_nil (string.find asst.error-message
                                                    "upstream boom" 1 true))
                    (assert.are.equal :error (. (terminal-event events) :type))
                    (cleanup-diagnostic! asst))))
            (it "maps a mid-stream JSON parse error to an error assistant message"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)
                        resp {:status 200 :body "data: {bad" :headers {}}
                        asst (shared.finalize-stream state (stub-parser)
                                                     {:message "parse failed near {bad"}
                                                     :openai-responses :openai
                                                     "gpt-5.5" resp emit nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_not_nil (string.find asst.error-message
                                                    "parse failed" 1 true))
                    (assert.are.equal :error (. (terminal-event events) :type))
                    (cleanup-diagnostic! asst))))
            (it "treats a 200 stream with no terminal event as an incomplete error"
                (fn []
                  ;; Real-world stall: a text delta arrived but the connection closed
                  ;; before response.completed. Previously this finalized as an empty
                  ;; :stop success the agent loop swallowed silently.
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)]
                    (shared.process-event! state
                                           {:type :response.output_item.added
                                            :item {:type :message :id "msg_1"}}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.output_text.delta
                                            :delta "partial"}
                                           nil)
                    (assert.is_false state.saw-terminal?)
                    (let [resp {:status 200 :body "partial" :headers {}}
                          asst (shared.finalize-stream state (stub-parser)
                                                       {:message nil}
                                                       :openai-responses :openai
                                                       "gpt-5.5" resp emit nil)]
                      (assert.are.equal :error asst.stop-reason)
                      (assert.is_not_nil (string.find asst.error-message
                                                      "without a completion event"
                                                      1 true))
                      (assert.are.equal :error
                                        (. (terminal-event events) :type))
                      (cleanup-diagnostic! asst)))))
            (it "treats a 200 empty body as an incomplete error"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)
                        resp {:status 200 :body "" :headers {}}
                        asst (shared.finalize-stream state (stub-parser)
                                                     {:message nil}
                                                     :openai-responses :openai
                                                     "gpt-5.5" resp emit nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_not_nil (string.find asst.error-message
                                                    "without a completion event"
                                                    1 true))
                    (cleanup-diagnostic! asst))))
            (it "finalizes a normal completed stream as a success"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)]
                    (shared.process-event! state
                                           {:type :response.output_item.added
                                            :item {:type :message :id "msg_1"}}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.output_text.delta
                                            :delta "hi"}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.completed
                                            :response {:id "resp_1"
                                                       :status :completed}}
                                           nil)
                    (assert.is_true state.saw-terminal?)
                    (let [resp {:status 200 :body "ok" :headers {}}
                          asst (shared.finalize-stream state (stub-parser)
                                                       {:message nil}
                                                       :openai-responses :openai
                                                       "gpt-5.5" resp emit nil)]
                      (assert.are.equal :stop asst.stop-reason)
                      (assert.are.equal :done (. (terminal-event events) :type))))))
            (it "treats response.incomplete as a terminal :length stop"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        (events emit) (capture-events)]
                    (shared.process-event! state
                                           {:type :response.output_item.added
                                            :item {:type :message :id "msg_1"}}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.output_text.delta
                                            :delta "hi"}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.incomplete
                                            :response {:id "resp_1"
                                                       :status :incomplete}}
                                           nil)
                    (assert.is_true state.saw-terminal?)
                    (assert.are.equal :length state.stop-reason)
                    (let [resp {:status 200 :body "ok" :headers {}}
                          asst (shared.finalize-stream state (stub-parser)
                                                       {:message nil}
                                                       :openai-responses :openai
                                                       "gpt-5.5" resp emit nil)]
                      (assert.are.equal :length asst.stop-reason)
                      (assert.are.equal :done (. (terminal-event events) :type))))))))

(describe "providers.openai_responses_shared.convert-tools"
          (fn []
            (it "produces flat {type:function, name, description, parameters, strict} entries"
                (fn []
                  (let [out (shared.convert-tools [{:name "ls"
                                                    :description "list"
                                                    :parameters {:type :object}}])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :function (. out 1 :type))
                    (assert.are.equal "ls" (. out 1 :name))
                    (assert.are.equal "list" (. out 1 :description))
                    (assert.is_nil (. out 1 :function)))))))

(describe "providers.openai_responses_shared.convert-messages"
          (fn []
            (it "wraps a user string in [{type:input_text, text}]"
                (fn []
                  (let [out (shared.convert-messages [(types.user-message "hi there")])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role))
                    (assert.are.equal :input_text (. out 1 :content 1 :type))
                    (assert.are.equal "hi there" (. out 1 :content 1 :text)))))
            (it "emits assistant text as a {type:message, role:assistant} item"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal :message (. out 1 :type))
                    (assert.are.equal :assistant (. out 1 :role))
                    (assert.are.equal :output_text (. out 1 :content 1 :type))
                    (assert.are.equal "answer" (. out 1 :content 1 :text)))))
            (it "JSON-encodes annotations as an array, not an object"
                ;; Regression: cjson encodes empty Lua tables as `{}`. The Responses
                ;; API rejects `annotations: {}` with `expected an array of objects`.
                ;; Must use cjson's empty-array sentinel so the wire stays `[]`.
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst])
                        encoded (json.encode out)]
                    (assert.is_truthy (string.find encoded
                                                   "\"annotations\":%[%]"))
                    (assert.is_nil (string.find encoded "\"annotations\":%{%}")))))
            (it "skips assistant thinking blocks without a serialized reasoning signature"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "thoughts"})
                                                                 (types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :message (. out 1 :type)))))
            (it "round-trips a thinking block when its signature is a serialized reasoning item"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_1"
                                        :summary [{:type :summary_text
                                                   :text "thoughts"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "thoughts"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal "rs_1" (. out 1 :id))
                    (assert.are.equal :message (. out 2 :type)))))
            (it "splits compound tool-call ids into call_id and item id on the wire"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_abc|fc_xyz"
                                                                                        "bash"
                                                                                        {:cmd "ls"})]
                                                       :stop-reason :tool-use})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal "call_abc" (. out 1 :call_id))
                    (assert.are.equal "fc_xyz" (. out 1 :id))
                    (assert.are.equal "bash" (. out 1 :name))
                    (assert.is_string (. out 1 :arguments))
                    (let [parsed (json.decode (. out 1 :arguments))]
                      (assert.are.equal "ls" parsed.cmd)))))
            (it "converts a tool-result paired with its call to {type:function_call_output}"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_abc|fc_xyz"
                                                                                        "bash"
                                                                                        {:cmd "ls"})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_abc|fc_xyz"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "stdout!")]})
                        out (shared.convert-messages [asst tr])]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.are.equal "call_abc" (. out 2 :call_id))
                    (assert.are.equal "stdout!" (. out 2 :output)))))
            (it "repairs unsafe legacy tool-result output before Responses replay (#130)"
                (fn []
                  (let [unsafe (.. "a" (string.char 0) "b" (string.char 5) "\n")
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_bad|fc_bad"
                                                                                        "bash"
                                                                                        {:cmd "cat /dev/pps"})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_bad|fc_bad"
                                                       :tool-name "bash"
                                                       :content [(types.text-block unsafe)]})
                        out (shared.convert-messages [asst tr])
                        output (. out 2 :output)]
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.are.equal "call_bad" (. out 2 :call_id))
                    (assert.is_nil (string.find output (string.char 0) 1 true))
                    (assert.is_nil (string.find output (string.char 5) 1 true))
                    (assert.is_truthy (string.find output "\\x00" 1 true))
                    (assert.is_truthy (string.find output "\\x05" 1 true))
                    (assert.is_truthy (string.find output
                                                   "tool output sanitized" 1
                                                   true)))))
            (it "caps oversized legacy tool-result output before Responses replay (#130)"
                (fn []
                  (let [big (string.rep "x" 70000)
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_big|fc_big"
                                                                                        "bash"
                                                                                        {:cmd "cat huge.log"})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_big|fc_big"
                                                       :tool-name "bash"
                                                       :content [(types.text-block big)]})
                        out (shared.convert-messages [asst tr])
                        output (. out 2 :output)]
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.are.equal "call_big" (. out 2 :call_id))
                    (assert.is_true (< (length output) (length big)))
                    (assert.is_truthy (string.find output
                                                   "tool output truncated" 1
                                                   true)))))
            (it "drops an orphaned function_call_output with no matching emitted call (#3)"
                ;; A lone tool-result (model switch / partial projection / hand-edited
                ;; session) would 400 with "No tool call found for function call
                ;; output with call_id ..." and wedge every future turn.
                (fn []
                  (let [tr (types.tool-result-message {:tool-call-id "call_nope|fc_z"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "out")]})
                        out (shared.convert-messages [tr
                                                      (types.user-message "next")])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role))
                    (assert.is_nil (. out 2)))))
            (it "synthesizes missing outputs for orphaned tool calls in replayed history"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_orphan|fc_1"
                                                                                        "agent_state"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        out (shared.convert-messages [asst
                                                      (types.user-message "continue")])]
                    (assert.are.equal 3 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.are.equal "call_orphan" (. out 2 :call_id))
                    (assert.is_truthy (string.find (. out 2 :output)
                                                   "missing tool output" 1 true))
                    (assert.are.equal :user (. out 3 :role)))))
            (it "strips the fc_ item id and drops reasoning for a cross-model turn (#1)"
                ;; Resuming / switching models replays another model's fc_/rs_ ids;
                ;; OpenAI pairing validation 400s and store:false makes it permanent.
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_old"
                                        :summary [{:type :summary_text
                                                   :text "old"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "old-model"
                                                       :content [(types.thinking-block {:thinking "old"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.tool-call-block "call_x|fc_y"
                                                                                        "bash"
                                                                                        {:cmd "ls"})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_x|fc_y"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "ok")]})
                        out (shared.convert-messages [asst tr]
                                                     {:model "new-model"})]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal "call_x" (. out 1 :call_id))
                    (assert.is_nil (. out 1 :id))
                    (assert.are.equal "bash" (. out 1 :name))
                    (assert.are.equal :function_call_output (. out 2 :type)))))
            (it "keeps the fc_ id and reasoning when the assistant model matches (#1)"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_1"
                                        :summary [{:type :summary_text
                                                   :text "thoughts"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "thoughts"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.tool-call-block "call_x|fc_y"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_x|fc_y"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "ok")]})
                        out (shared.convert-messages [asst tr] {:model "m"})]
                    (assert.are.equal 3 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal :function_call (. out 2 :type))
                    (assert.are.equal "fc_y" (. out 2 :id))
                    (assert.are.equal :function_call_output (. out 3 :type)))))
            (it "does not strip cross-model shapes when called with one arg (#1 back-compat)"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "old-model"
                                                       :content [(types.tool-call-block "call_x|fc_y"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal "fc_y" (. out 1 :id)))))
            (it "encodes replayed function_call arguments with deterministic sorted keys"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_1|fc_1"
                                                                                        "write_file"
                                                                                        {:path "out.txt"
                                                                                         :content "data"
                                                                                         :options {:overwrite true
                                                                                                   :backup false}})]
                                                       :stop-reason :tool-use})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal "{\"content\":\"data\",\"options\":{\"backup\":false,\"overwrite\":true},\"path\":\"out.txt\"}"
                                      (. out 1 :arguments)))))
            (it "drops a reasoning-only assistant turn with no following output (#2)"
                ;; stop-reason :length/:incomplete after reasoning-only: a lone
                ;; reasoning item 400s ("provided without its required following item").
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_1"
                                        :summary [{:type :summary_text
                                                   :text "thoughts"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "thoughts"
                                                                                        :thinking-signature (json.encode reasoning-item)})]
                                                       :stop-reason :length})
                        out (shared.convert-messages [asst
                                                      (types.user-message "go on")])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :user (. out 1 :role)))))
            (it "keeps reasoning when the same turn also has a tool-call (#2)"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_1"
                                        :summary [{:type :summary_text
                                                   :text "thoughts"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "thoughts"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.tool-call-block "call_a|fc_b"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_a|fc_b"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "ok")]})
                        out (shared.convert-messages [asst tr])]
                    (assert.are.equal 3 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal :function_call (. out 2 :type))
                    (assert.are.equal :function_call_output (. out 3 :type)))))
            (it "still pairs a cross-model tool-call with its result by call_id (#1/#3)"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "old-model"
                                                       :content [(types.tool-call-block "call_p|fc_q"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_p|fc_q"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "done")]})
                        out (shared.convert-messages [asst tr]
                                                     {:model "new-model"})]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.is_nil (. out 1 :id))
                    (assert.are.equal "call_p" (. out 1 :call_id))
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.are.equal "call_p" (. out 2 :call_id))
                    (assert.are.equal "done" (. out 2 :output)))))
            (it "drops a trailing reasoning item with no following output (#2)"
                ;; Reasoning after the message/tool-call (interleaved or incomplete
                ;; turn) also 400s with store:false, not just reasoning-only turns.
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_t"
                                        :summary [{:type :summary_text
                                                   :text "after"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.text-block "answer")
                                                                 (types.thinking-block {:thinking "after"
                                                                                        :thinking-signature (json.encode reasoning-item)})]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst])]
                    (assert.are.equal 1 (length out))
                    (assert.are.equal :message (. out 1 :type)))))
            (it "keeps interleaved reasoning items, each followed by a tool-call (#2)"
                (fn []
                  (let [r1 {:type :reasoning
                            :id "rs_1"
                            :summary [{:type :summary_text :text "one"}]}
                        r2 {:type :reasoning
                            :id "rs_2"
                            :summary [{:type :summary_text :text "two"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "one"
                                                                                        :thinking-signature (json.encode r1)})
                                                                 (types.tool-call-block "call_1|fc_1"
                                                                                        "bash"
                                                                                        {})
                                                                 (types.thinking-block {:thinking "two"
                                                                                        :thinking-signature (json.encode r2)})
                                                                 (types.tool-call-block "call_2|fc_2"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr1 (types.tool-result-message {:tool-call-id "call_1|fc_1"
                                                        :tool-name "bash"
                                                        :content [(types.text-block "a")]})
                        tr2 (types.tool-result-message {:tool-call-id "call_2|fc_2"
                                                        :tool-name "bash"
                                                        :content [(types.text-block "b")]})
                        out (shared.convert-messages [asst tr1 tr2])]
                    (assert.are.equal 6 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal :function_call (. out 2 :type))
                    (assert.are.equal :reasoning (. out 3 :type))
                    (assert.are.equal :function_call (. out 4 :type))
                    (assert.are.equal :function_call_output (. out 5 :type))
                    (assert.are.equal :function_call_output (. out 6 :type)))))
            (it "drops a duplicate function_call_output for an already-paired call (#3)"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_a|fc_a"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_a|fc_a"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "out")]})
                        out (shared.convert-messages [asst tr tr])]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal :function_call_output (. out 2 :type)))))
            (it "does not double-emit when a real result arrives after a synthesized one (#3)"
                (fn []
                  (let [asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.tool-call-block "call_a|fc_a"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_a|fc_a"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "late")]})
                        out (shared.convert-messages [asst
                                                      (types.user-message "hi")
                                                      tr])]
                    (assert.are.equal 3 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.are.equal :function_call_output (. out 2 :type))
                    (assert.is_truthy (string.find (. out 2 :output)
                                                   "missing tool output" 1 true))
                    (assert.are.equal :user (. out 3 :role))
                    (var n 0)
                    (each [_ it (ipairs out)]
                      (when (= it.type :function_call_output) (set n (+ n 1))))
                    (assert.are.equal 1 n))))
            (it "treats same model-id from a different backend as foreign (#1 cross-backend)"
                ;; Codex (chatgpt.com) ↔ vanilla (api.openai.com) can share a model id;
                ;; the rs_/fc_ ids are still backend-scoped and 400 if replayed.
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_cdx"
                                        :summary [{:type :summary_text
                                                   :text "cdx"}]}
                        asst (types.assistant-message {:api :openai-codex-responses
                                                       :provider :openai-codex
                                                       :model "gpt-5.2"
                                                       :content [(types.thinking-block {:thinking "cdx"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.tool-call-block "call_c|fc_c"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_c|fc_c"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "ok")]})
                        out (shared.convert-messages [asst tr]
                                                     {:model "gpt-5.2"
                                                      :api :openai-responses
                                                      :provider :openai})]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :function_call (. out 1 :type))
                    (assert.is_nil (. out 1 :id))
                    (assert.are.equal "call_c" (. out 1 :call_id))
                    (assert.are.equal :function_call_output (. out 2 :type)))))
            (it "keeps reasoning/fc_ when model, api and provider all match (#1)"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_s"
                                        :summary [{:type :summary_text
                                                   :text "s"}]}
                        asst (types.assistant-message {:api :openai-responses
                                                       :provider :openai
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "s"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.tool-call-block "call_s|fc_s"
                                                                                        "bash"
                                                                                        {})]
                                                       :stop-reason :tool-use})
                        tr (types.tool-result-message {:tool-call-id "call_s|fc_s"
                                                       :tool-name "bash"
                                                       :content [(types.text-block "ok")]})
                        out (shared.convert-messages [asst tr]
                                                     {:model "m"
                                                      :api :openai-responses
                                                      :provider :openai})]
                    (assert.are.equal 3 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal :function_call (. out 2 :type))
                    (assert.are.equal "fc_s" (. out 2 :id))
                    (assert.are.equal :function_call_output (. out 3 :type)))))
            (it "does not over-strip when only ?model is supplied (#1 partial identity)"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_p"
                                        :summary [{:type :summary_text
                                                   :text "p"}]}
                        asst (types.assistant-message {:api :openai-codex-responses
                                                       :provider :openai-codex
                                                       :model "m"
                                                       :content [(types.thinking-block {:thinking "p"
                                                                                        :thinking-signature (json.encode reasoning-item)})
                                                                 (types.text-block "answer")]
                                                       :stop-reason :stop})
                        out (shared.convert-messages [asst] {:model "m"})]
                    (assert.are.equal 2 (length out))
                    (assert.are.equal :reasoning (. out 1 :type))
                    (assert.are.equal :message (. out 2 :type)))))))

(describe "providers.openai_responses_shared failure diagnostics"
          (fn []
            (it "redacts sensitive headers"
                (fn []
                  (let [headers (shared.redact-headers {:authorization "Bearer secret"
                                                        :chatgpt-account-id "acct"
                                                        :accept "text/event-stream"})]
                    (assert.are.equal "[redacted]" headers.authorization)
                    (assert.are.equal "[redacted]" headers.chatgpt-account-id)
                    (assert.are.equal "text/event-stream" headers.accept))))
            (it "includes runtime metadata in provider failure diagnostics"
                (fn []
                  (diagnostics.set-runtime-info! {:version "test-version"
                                                  :source "test"})
                  (let [doc (shared.failure-diagnostic :openai-codex-responses
                                                       :openai-codex "gpt-5.5"
                                                       {:error "Transferred a partial file"
                                                        :curl-code 18}
                                                       {:method :POST
                                                        :url "https://example.invalid"}
                                                       :transport)]
                    (assert.are.equal 18 doc.http.curl-code)
                    (assert.is_table doc.runtime)
                    (assert.are.equal "test-version" doc.runtime.version)
                    (assert.are.equal "test" doc.runtime.source))))
            (it "summarizes request bodies without prompt or tool output text"
                (fn []
                  (let [body {:model "gpt-5.5"
                              :stream true
                              :store false
                              :instructions "secret system prompt"
                              :input [{:role :user
                                       :content [{:type :input_text
                                                  :text "secret user text"}]}
                                      {:type :function_call
                                       :call_id "call_1"
                                       :id "fc_1"
                                       :name "bash"
                                       :arguments "{\"cmd\":\"secret command\"}"}
                                      {:type :function_call_output
                                       :call_id "call_1"
                                       :output "secret stdout"}]
                              :tools [{:type :function
                                       :name "bash"
                                       :parameters {:type :object}}]}
                        summary (shared.summarize-body body)
                        encoded (json.encode summary)]
                    (assert.are.equal "gpt-5.5" summary.model)
                    (assert.are.equal 3 summary.input-count)
                    (assert.are.equal 1 summary.tools-count)
                    (assert.are.equal (length "secret system prompt")
                                      summary.instructions-length)
                    (assert.are.equal (length "secret user text")
                                      (. summary :input 1 :content 1
                                         :text-length))
                    (assert.are.equal (length "{\"cmd\":\"secret command\"}")
                                      (. summary :input 2 :arguments-length))
                    (assert.are.equal (length "secret stdout")
                                      (. summary :input 3 :output-length))
                    (assert.are.equal 1
                                      (. summary :function-call-outputs :count))
                    (assert.are.equal (length "secret stdout")
                                      (. summary :function-call-outputs
                                         :max-output-length))
                    (assert.are.equal (length "secret stdout")
                                      (. summary :function-call-outputs
                                         :cumulative-output-length))
                    (assert.are.equal 0
                                      (. summary :function-call-outputs
                                         :sanitized-count))
                    (assert.are.equal 0
                                      (. summary :function-call-outputs
                                         :truncated-count))
                    (assert.is_nil (string.find encoded "secret user text" 1
                                                true))
                    (assert.is_nil (string.find encoded "secret command" 1 true))
                    (assert.is_nil (string.find encoded "secret stdout" 1 true)))))
            (it "flags repaired function outputs in redacted diagnostics (#130)"
                (fn []
                  (let [body {:input [{:type :function_call_output
                                       :call_id "call_s"
                                       :output "ok\n\n[fen: tool output sanitized: 1 unsafe bytes escaped]"}
                                      {:type :function_call_output
                                       :call_id "call_t"
                                       :output "xx\n\n[fen: tool output truncated: kept 2 of 10 sanitized bytes]"}]}
                        summary (shared.summarize-body body)
                        stats summary.function-call-outputs]
                    (assert.are.equal 2 stats.count)
                    (assert.are.equal 1 stats.sanitized-count)
                    (assert.are.equal 1 stats.truncated-count)
                    (assert.are.equal 2 (length stats.affected))
                    (assert.are.equal "call_s" (. stats :affected 1 :call-id))
                    (assert.is_true (. stats :affected 1 :sanitized?))
                    (assert.are.equal "call_t" (. stats :affected 2 :call-id))
                    (assert.is_true (. stats :affected 2 :truncated?)))))))

(describe "providers.openai_responses_shared images"
          (fn []
            (let [images (require :fen.testing.images)
                  B64 images.PNG-BASE64
                  img (types.image-block "image/png" B64)
                  wire-img {:type :input_image
                            :image_url (.. "data:image/png;base64," B64)
                            :detail :auto}
                  call (types.assistant-message {:content [(types.tool-call-block "call_1|fc_1"
                                                                                  :read
                                                                                  {:path "a.png"})]
                                                 :stop-reason :tool-use})
                  result (types.tool-result-message {:tool-call-id "call_1|fc_1"
                                                     :tool-name :read
                                                     :content [(types.text-block "Read image a.png")
                                                               img]})]
              (it "sends user images as input_text and input_image parts"
                  (fn []
                    (assert.are.same [{:role :user
                                       :content [{:type :input_text
                                                  :text "look"}
                                                 wire-img]}]
                                     (shared.convert-messages [(types.user-message [(types.text-block "look")
                                                                                    img])]))))
              (it "sends tool-result images as an array function_call_output"
                  (fn []
                    (let [out (shared.convert-messages [call result])
                          item (. out (length out))]
                      (assert.are.same {:type :function_call_output
                                        :call_id "call_1"
                                        :output [{:type :input_text
                                                  :text "Read image a.png"}
                                                 wire-img]}
                                       item))))
              (it "summarizes array outputs by text length and image count, never the payload"
                  (fn []
                    (let [body {:model "gpt-5.5"
                                :input (shared.convert-messages [call result])}
                          summary (shared.summarize-body body)
                          entry (. summary.input (length summary.input))
                          encoded (json.encode summary)]
                      (assert.are.equal (length "Read image a.png")
                                        entry.output-length)
                      (assert.are.equal 1 entry.output-images)
                      (assert.are.equal 1 summary.function-call-outputs.count)
                      (assert.are.equal (length "Read image a.png")
                                        summary.function-call-outputs.max-output-length)
                      (assert.is_nil (string.find encoded B64 1 true))))))))

(describe "providers.openai_responses_shared.map-stop-reason"
          (fn []
            (it "maps Responses status to canonical StopReason"
                (fn []
                  (let [(s _) (shared.map-stop-reason :completed)]
                    (assert.are.equal :stop s))
                  (let [(s _) (shared.map-stop-reason :incomplete)]
                    (assert.are.equal :length s))
                  (let [(s _) (shared.map-stop-reason :failed)]
                    (assert.are.equal :error s))
                  (let [(s _) (shared.map-stop-reason :cancelled)]
                    (assert.are.equal :error s))
                  (let [(s _) (shared.map-stop-reason nil)]
                    (assert.are.equal :stop s))))))

(describe "providers.openai_responses_shared streaming reducer"
          (fn []
            (it "reduces text deltas into a canonical assistant message"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content []}}
                                {:type :response.content_part.added
                                 :part {:type :output_text :text ""}}
                                {:type :response.output_text.delta :delta "he"}
                                {:type :response.output_text.delta
                                 :delta "llo"}
                                {:type :response.output_item.done
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content [{:type :output_text
                                                   :text "hello"}]}}
                                {:type :response.completed
                                 :response {:id "resp_1"
                                            :status :completed
                                            :usage {:input_tokens 5
                                                    :output_tokens 2
                                                    :total_tokens 7}}}]
                        seen []
                        asst (run-events events #(table.insert seen $1))]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal "hello" (. asst.content 1 :text))
                    (assert.are.equal 5 asst.usage.input)
                    (assert.are.equal 2 asst.usage.output)
                    (assert.are.equal :text-start (. seen 1 :type))
                    (assert.are.equal :text-delta (. seen 2 :type))
                    (assert.are.equal "he" (. seen 2 :delta))
                    (assert.are.equal :text-delta (. seen 3 :type))
                    (assert.are.equal "llo" (. seen 3 :delta))
                    (assert.are.equal :text-end (. seen 4 :type))
                    (assert.are.equal :done (. seen 5 :type)))))
            (it "subtracts cached_tokens from input_tokens"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content []}}
                                {:type :response.output_text.delta :delta "ok"}
                                {:type :response.output_item.done
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content [{:type :output_text
                                                   :text "ok"}]}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 100
                                                    :output_tokens 5
                                                    :total_tokens 105
                                                    :input_tokens_details {:cached_tokens 80}}}}]
                        asst (run-events events nil)]
                    (assert.are.equal 20 asst.usage.input)
                    (assert.are.equal 80 asst.usage.cache-read)
                    (assert.are.equal 5 asst.usage.output))))
            (it "captures usage from response.done events"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content []}}
                                {:type :response.output_text.delta
                                 :delta "done"}
                                {:type :response.output_item.done
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content [{:type :output_text
                                                   :text "done"}]}}
                                {:type :response.done
                                 :response {:status :completed
                                            :usage {:input_tokens 50
                                                    :output_tokens 10
                                                    :total_tokens 60}}}]
                        asst (run-events events nil)]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal 50 asst.usage.input)
                    (assert.are.equal 10 asst.usage.output)
                    (assert.are.equal 60 asst.usage.total-tokens))))
            (it "extracts usage when prompt_tokens and cached details are present"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content []}}
                                {:type :response.output_text.delta :delta "ok"}
                                {:type :response.output_item.done
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content [{:type :output_text
                                                   :text "ok"}]}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:prompt_tokens 120
                                                    :completion_tokens 8
                                                    :total_tokens 128
                                                    :prompt_tokens_details {:cached_tokens 100}}}}]
                        asst (run-events events nil)]
                    (assert.are.equal 20 asst.usage.input)
                    (assert.are.equal 100 asst.usage.cache-read)
                    (assert.are.equal 8 asst.usage.output)
                    (assert.are.equal 28 asst.usage.total-tokens))))
            (it "preserves usage on failed responses when usage is provided"
                (fn []
                  (let [events [{:type :response.failed
                                 :response {:status :failed
                                            :error {:code "rate_limit"
                                                    :message "limit reached"}
                                            :usage {:input_tokens 45
                                                    :output_tokens 0
                                                    :total_tokens 45}}}]
                        asst (run-events events nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.are.equal 45 asst.usage.input)
                    (assert.are.equal 0 asst.usage.output)
                    (assert.are.equal 45 asst.usage.total-tokens))))
            (it "buffers streamed tool-call arguments and parses on done"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :function_call
                                        :call_id "call_1"
                                        :id "fc_1"
                                        :name "bash"
                                        :arguments ""}}
                                {:type :response.function_call_arguments.delta
                                 :delta "{\"cmd"}
                                {:type :response.function_call_arguments.delta
                                 :delta "\":\"ls"}
                                {:type :response.function_call_arguments.delta
                                 :delta "\"}"}
                                {:type :response.function_call_arguments.done
                                 :arguments "{\"cmd\":\"ls\"}"}
                                {:type :response.output_item.done
                                 :item {:type :function_call
                                        :call_id "call_1"
                                        :id "fc_1"
                                        :name "bash"
                                        :arguments "{\"cmd\":\"ls\"}"}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        seen []
                        asst (run-events events #(table.insert seen $1))
                        tc (. asst.content 1)]
                    (assert.are.equal :tool-use asst.stop-reason)
                    (assert.are.equal :tool-call tc.type)
                    (assert.are.equal "call_1|fc_1" tc.id)
                    (assert.are.equal "bash" tc.name)
                    (assert.are.equal "ls" tc.arguments.cmd)
                    (assert.is_nil tc.partial-json)
                    (assert.are.equal :tool-call-start (. seen 1 :type))
                    (assert.are.equal :tool-call-delta (. seen 2 :type))
                    (assert.are.equal :tool-call-delta (. seen 3 :type))
                    (assert.are.equal :tool-call-delta (. seen 4 :type))
                    (assert.are.equal :tool-call-end (. seen 5 :type))
                    (assert.are.equal :done (. seen 6 :type)))))
            (it "does not parse tool-call arguments on every delta"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")]
                    (shared.process-event! state
                                           {:type :response.output_item.added
                                            :item {:type :function_call
                                                   :call_id "call_1"
                                                   :id "fc_1"
                                                   :name "bash"
                                                   :arguments ""}}
                                           nil)
                    (shared.process-event! state
                                           {:type :response.function_call_arguments.delta
                                            :delta "{\"cmd\":\"ls\"}"}
                                           nil)
                    (assert.is_nil state.current-block.arguments.cmd)
                    (shared.process-event! state
                                           {:type :response.function_call_arguments.done
                                            :arguments "{\"cmd\":\"ls\"}"}
                                           nil)
                    (assert.are.equal "ls" state.current-block.arguments.cmd))))
            (it "captures reasoning summary deltas as canonical thinking"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_1"
                                        :summary [{:type :summary_text
                                                   :text "first thought"}]}
                        events [{:type :response.output_item.added
                                 :item {:type :reasoning :id "rs_1"}}
                                {:type :response.reasoning_summary_part.added
                                 :part {:type :summary_text :text ""}}
                                {:type :response.reasoning_summary_text.delta
                                 :delta "first "}
                                {:type :response.reasoning_summary_text.delta
                                 :delta "thought"}
                                {:type :response.output_item.done
                                 :item reasoning-item}
                                {:type :response.output_item.added
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content []}}
                                {:type :response.output_text.delta
                                 :delta "answer"}
                                {:type :response.output_item.done
                                 :item {:type :message
                                        :id "msg_1"
                                        :role :assistant
                                        :content [{:type :output_text
                                                   :text "answer"}]}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        asst (run-events events nil)
                        thinking (. asst.content 1)
                        text (. asst.content 2)]
                    (assert.are.equal :thinking thinking.type)
                    (assert.are.equal "first thought" thinking.thinking)
                    (assert.is_string thinking.thinking-signature)
                    (let [decoded (json.decode thinking.thinking-signature)]
                      (assert.are.equal "rs_1" decoded.id))
                    (assert.are.equal :text text.type)
                    (assert.are.equal "answer" text.text))))
            (it "captures reasoning_text deltas as canonical thinking"
                (fn []
                  (let [reasoning-item {:type :reasoning
                                        :id "rs_2"
                                        :content [{:type :reasoning_text
                                                   :text "raw thought"}]}
                        events [{:type :response.output_item.added
                                 :item {:type :reasoning :id "rs_2"}}
                                {:type :response.reasoning_text.delta
                                 :delta "raw "}
                                {:type :response.reasoning_text.delta
                                 :delta "thought"}
                                {:type :response.output_item.done
                                 :item reasoning-item}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        seen []
                        asst (run-events events #(table.insert seen $1))
                        thinking (. asst.content 1)]
                    (assert.are.equal :thinking thinking.type)
                    (assert.are.equal "raw thought" thinking.thinking)
                    (assert.are.equal :thinking-start (. seen 1 :type))
                    (assert.are.equal :thinking-delta (. seen 2 :type))
                    (assert.are.equal "raw " (. seen 2 :delta))
                    (assert.are.equal :thinking-delta (. seen 3 :type))
                    (assert.are.equal :thinking-end (. seen 4 :type)))))
            (it "opens a thinking block for reasoning deltas without output_item.added"
                (fn []
                  (let [events [{:type :response.reasoning_text.delta
                                 :delta "raw "}
                                {:type :response.reasoning_text.delta
                                 :delta "thought"}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        seen []
                        asst (run-events events #(table.insert seen $1))
                        thinking (. asst.content 1)]
                    (assert.are.equal :thinking thinking.type)
                    (assert.are.equal "raw thought" thinking.thinking)
                    (assert.are.equal :thinking-start (. seen 1 :type))
                    (assert.are.equal :thinking-delta (. seen 2 :type))
                    (assert.are.equal :thinking-delta (. seen 3 :type))
                    (assert.are.equal :thinking-end (. seen 4 :type)))))
            (it "finalizes a reasoning block from output_item.done without output_item.added"
                (fn []
                  (let [events [{:type :response.output_item.done
                                 :item {:type :reasoning
                                        :id "rs_3"
                                        :summary [{:type :summary_text
                                                   :text "final thought"}]}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        seen []
                        asst (run-events events #(table.insert seen $1))
                        thinking (. asst.content 1)]
                    (assert.are.equal :thinking thinking.type)
                    (assert.are.equal "final thought" thinking.thinking)
                    (assert.are.equal :thinking-start (. seen 1 :type))
                    (assert.are.equal :thinking-end (. seen 2 :type)))))
            (it "uses reasoning_summary_text.done as a final snapshot"
                (fn []
                  (let [events [{:type :response.output_item.added
                                 :item {:type :reasoning :id "rs_4"}}
                                {:type :response.reasoning_summary_text.delta
                                 :delta "partial"}
                                {:type :response.reasoning_summary_text.done
                                 :text "final thought"}
                                {:type :response.output_item.done
                                 :item {:type :reasoning
                                        :id "rs_4"
                                        :summary [{:type :summary_text
                                                   :text "final thought"}]}}
                                {:type :response.completed
                                 :response {:status :completed
                                            :usage {:input_tokens 0
                                                    :output_tokens 0
                                                    :total_tokens 0}}}]
                        asst (run-events events nil)
                        thinking (. asst.content 1)]
                    (assert.are.equal :thinking thinking.type)
                    (assert.are.equal "final thought" thinking.thinking))))
            (it "marks stop-reason :error on response.failed"
                (fn []
                  (let [events [{:type :response.failed
                                 :response {:error {:code "rate_limited"
                                                    :message "slow down"}}}]
                        asst (run-events events nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_string asst.error-message)
                    (assert.is_truthy (string.find asst.error-message
                                                   "rate_limited" 1 true))
                    (assert.is_truthy (string.find asst.error-message
                                                   "slow down" 1 true)))))
            (it "marks stop-reason :error on top-level error event"
                (fn []
                  (let [events [{:type :error
                                 :code "server_error"
                                 :message "boom"}]
                        asst (run-events events nil)]
                    (assert.are.equal :error asst.stop-reason)
                    (assert.is_string asst.error-message)
                    (assert.is_truthy (string.find asst.error-message
                                                   "server_error" 1 true)))))
            (it "ignores non-table stream events and fields without callback errors"
                (fn []
                  (let [state (shared.new-stream-state "gpt-5.5")
                        userdata (io.tmpfile)
                        events [userdata
                                {:type :response.created :response userdata}
                                {:type :response.output_item.added
                                 :item userdata}
                                {:type :response.function_call_arguments.delta
                                 :delta userdata}
                                {:type :response.function_call_arguments.done
                                 :arguments userdata}
                                {:type :response.output_item.done
                                 :item userdata}
                                {:type :response.completed :response userdata}
                                {:type :response.failed :response userdata}
                                {:type :error :code userdata :message userdata}]
                        (ok? err) (pcall (fn []
                                           (each [_ ev (ipairs events)]
                                             (shared.process-event! state ev
                                                                    nil))))]
                    (when userdata (userdata:close))
                    (assert.is_true ok?)
                    (assert.is_nil err)
                    (assert.are.equal :error state.stop-reason)
                    (assert.is_string state.error-message))))))

(describe "providers.openai_responses_shared.clamp-reasoning-effort"
          (fn []
            (it "clamps :minimal to :low on gpt-5.2/5.3/5.4/5.5/5.6 and gpt-6"
                (fn []
                  (assert.are.equal :low
                                    (shared.clamp-reasoning-effort "gpt-5.5"
                                                                   :minimal))
                  (assert.are.equal :low
                                    (shared.clamp-reasoning-effort "gpt-5.2"
                                                                   :minimal))
                  (assert.are.equal :low
                                    (shared.clamp-reasoning-effort "gpt-5.6-sol"
                                                                   :minimal))
                  (assert.are.equal :low
                                    (shared.clamp-reasoning-effort "gpt-6.1-sol"
                                                                   :minimal))
                  (assert.are.equal :low
                                    (shared.clamp-reasoning-effort "gpt-6-luna"
                                                                   :minimal))
                  (assert.are.equal :high
                                    (shared.clamp-reasoning-effort "gpt-5.5"
                                                                   :high))
                  (assert.are.equal :xhigh
                                    (shared.clamp-reasoning-effort "gpt-6.1-sol"
                                                                   :xhigh))))
            (it "clamps :xhigh to :high on gpt-5.1"
                (fn []
                  (assert.are.equal :high
                                    (shared.clamp-reasoning-effort "gpt-5.1"
                                                                   :xhigh))
                  (assert.are.equal :medium
                                    (shared.clamp-reasoning-effort "gpt-5.1"
                                                                   :medium))))
            (it "clamps gpt-5.1-codex-mini to :high or :medium"
                (fn []
                  (assert.are.equal :high
                                    (shared.clamp-reasoning-effort "gpt-5.1-codex-mini"
                                                                   :high))
                  (assert.are.equal :high
                                    (shared.clamp-reasoning-effort "gpt-5.1-codex-mini"
                                                                   :xhigh))
                  (assert.are.equal :medium
                                    (shared.clamp-reasoning-effort "gpt-5.1-codex-mini"
                                                                   :low))))
            (it "passes through for unknown models"
                (fn []
                  (assert.are.equal :high
                                    (shared.clamp-reasoning-effort "gpt-4o"
                                                                   :high))
                  (assert.are.equal :minimal
                                    (shared.clamp-reasoning-effort "gpt-4o"
                                                                   :minimal))))))

(describe "providers.openai_responses build-url"
          (fn []
            (it "appends /responses to a v1-root base URL"
                (fn []
                  (assert.are.equal "https://api.openai.com/v1/responses"
                                    (responses.build-url "https://api.openai.com/v1"))))
            (it "respects an already-fully-qualified responses URL"
                (fn []
                  (assert.are.equal "https://api.openai.com/v1/responses"
                                    (responses.build-url "https://api.openai.com/v1/responses"))))))

(describe "providers.openai_responses build-body"
          (fn []
            (it "puts the system prompt in `instructions`, not in `input`"
                (fn []
                  (let [body (responses.build-body "gpt-5.5"
                                                   {:system-prompt "be helpful"
                                                    :messages [(types.user-message "hi")]
                                                    :tools []}
                                                   16384 {})]
                    (assert.are.equal "be helpful" body.instructions)
                    (assert.are.equal :user (. body.input 1 :role))
                    (assert.are.equal 1 (length body.input)))))
            (it "sets stream:true and store:false"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64 {})]
                    (assert.is_true body.stream)
                    (assert.is_false body.store))))
            (it "sets max_output_tokens (not max_completion_tokens)"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   256 {})]
                    (assert.are.equal 256 body.max_output_tokens)
                    (assert.is_nil body.max_completion_tokens)
                    (assert.is_nil body.max_tokens))))
            (it "adds tool_choice + parallel_tool_calls when tools are present"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools [{:name "ls"
                                                             :description ""
                                                             :parameters {:type :object}}]}
                                                   64 {})]
                    (assert.are.equal 1 (length body.tools))
                    (assert.are.equal :auto body.tool_choice)
                    (assert.is_true body.parallel_tool_calls))))
            (it "maps options.tool-choice :none to tool_choice none, keeping tools"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools [{:name "ls"
                                                             :description "list"
                                                             :parameters {:type :object}}]}
                                                   64 {:tool-choice :none})]
                    (assert.are.equal 1 (length body.tools))
                    (assert.are.equal :none body.tool_choice))))
            (it "carries reasoning effort with summary:auto when set, clamped per-model"
                (fn []
                  (let [body (responses.build-body "gpt-5.5"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64
                                                   {:reasoning-effort :minimal})]
                    (assert.are.equal :low (. body :reasoning :effort))
                    (assert.are.equal :auto (. body :reasoning :summary)))))
            (it "carries text.verbosity, include[], service_tier, prompt_cache_key when set"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64
                                                   {:verbosity :low
                                                    :include ["reasoning.encrypted_content"]
                                                    :service-tier :priority
                                                    :prompt-cache-key "session-abc"})]
                    (assert.are.equal :low (. body :text :verbosity))
                    (assert.are.equal "reasoning.encrypted_content"
                                      (. body :include 1))
                    (assert.are.equal :priority body.service_tier)
                    (assert.are.equal "session-abc" body.prompt_cache_key))))
            ;; store:false + reasoning round-trips only if the encrypted payload is
            ;; requested; otherwise replaying a bare rs_ id 404s on a tool turn (#132).
            (it "requests reasoning.encrypted_content whenever reasoning is enabled"
                (fn []
                  (let [body (responses.build-body "gpt-5.5"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64 {:reasoning-effort :high})]
                    (assert.are.equal "reasoning.encrypted_content"
                                      (. body :include 1)))))
            (it "omits include when reasoning is not enabled"
                (fn []
                  (let [body (responses.build-body "m"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64 {})]
                    (assert.is_nil body.include))))
            (it "does not duplicate reasoning.encrypted_content already supplied"
                (fn []
                  (let [body (responses.build-body "gpt-5.5"
                                                   {:system-prompt nil
                                                    :messages []
                                                    :tools []}
                                                   64
                                                   {:reasoning-effort :high
                                                    :include ["reasoning.encrypted_content"]})]
                    (assert.are.equal 1 (length body.include))
                    (assert.are.equal "reasoning.encrypted_content"
                                      (. body :include 1)))))))

(describe "providers.openai_responses_shared end-to-end SSE"
          (fn []
            (it "drives a real SSE fixture through the parser+reducer"
                (fn []
                  (let [raw (.. "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"id\":\"msg_1\",\"role\":\"assistant\",\"content\":[]}}\n\n"
                                "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hello\"}\n\n"
                                "data: {\"type\":\"response.output_text.delta\",\"delta\":\", world\"}\n\n"
                                "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"id\":\"msg_1\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"Hello, world\"}]}}\n\n"
                                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_1\",\"status\":\"completed\",\"usage\":{\"input_tokens\":5,\"output_tokens\":3,\"total_tokens\":8}}}\n\n"
                                "data: [DONE]\n\n")
                        seen []
                        asst (run-sse raw #(table.insert seen $1))]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal "Hello, world" (. asst.content 1 :text))
                    (assert.are.equal 5 asst.usage.input)
                    (assert.are.equal :done (. seen (length seen) :type)))))
            (it "tolerates 1-byte SSE chunk boundaries"
                (fn []
                  (let [raw (.. "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"id\":\"msg_1\",\"role\":\"assistant\",\"content\":[]}}\n\n"
                                "data: {\"type\":\"response.output_text.delta\",\"delta\":\"hi\"}\n\n"
                                "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"message\",\"id\":\"msg_1\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"hi\"}]}}\n\n"
                                "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":0,\"output_tokens\":0,\"total_tokens\":0}}}\n\n")
                        state (shared.new-stream-state "m")
                        parser (sse.new-parser (fn [ev]
                                                 (when (and (not= ev.data nil)
                                                            (not= ev.data "")
                                                            (not= ev.data
                                                                  "[DONE]"))
                                                   (let [(ok? decoded) (pcall json.decode
                                                                              ev.data)]
                                                     (when ok?
                                                       (shared.process-event! state
                                                                              decoded
                                                                              nil))))))]
                    (for [i 1 (length raw)]
                      (parser.feed (string.sub raw i i)))
                    (parser.finish)
                    (let [asst (shared.finalize-stream-state state
                                                             :openai-responses
                                                             :openai nil)]
                      (assert.are.equal :stop asst.stop-reason)
                      (assert.are.equal "hi" (. asst.content 1 :text))))))))

;; Codex store:false reasoning poison-pill (#132): a turn with function_call
;; items but no rs_ reasoning 400s forever. Fix A recovers a dropped
;; reasoning item from the terminal response.completed.output; Fix B strips
;; the fc_ item id from any same-backend turn that ends up reasoning-less.
(describe "providers.openai_responses_shared #132 reasoning poison"
          (fn []
            (let [id {:model "gpt-5.5"
                      :api :openai-codex-responses
                      :provider :openai-codex}
                  fc-events [{:type :response.output_item.added
                              :item {:type :function_call
                                     :call_id "call_1"
                                     :id "fc_1"
                                     :name "bash"
                                     :arguments "{\"cmd\":\"ls\"}"}}
                             {:type :response.output_item.done
                              :item {:type :function_call
                                     :call_id "call_1"
                                     :id "fc_1"
                                     :name "bash"
                                     :arguments "{\"cmd\":\"ls\"}"}}
                             {:type :response.output_item.added
                              :item {:type :function_call
                                     :call_id "call_2"
                                     :id "fc_2"
                                     :name "bash"
                                     :arguments "{\"cmd\":\"pwd\"}"}}
                             {:type :response.output_item.done
                              :item {:type :function_call
                                     :call_id "call_2"
                                     :id "fc_2"
                                     :name "bash"
                                     :arguments "{\"cmd\":\"pwd\"}"}}]
                  completed-with-reasoning {:type :response.completed
                                            :response {:id "resp_1"
                                                       :status :completed
                                                       :usage {:input_tokens 5
                                                               :output_tokens 2
                                                               :total_tokens 7}
                                                       :output [{:type :reasoning
                                                                 :id "rs_1"
                                                                 :encrypted_content "ENC"}
                                                                {:type :function_call
                                                                 :call_id "call_1"
                                                                 :id "fc_1"
                                                                 :name "bash"
                                                                 :arguments "{\"cmd\":\"ls\"}"}
                                                                {:type :function_call
                                                                 :call_id "call_2"
                                                                 :id "fc_2"
                                                                 :name "bash"
                                                                 :arguments "{\"cmd\":\"pwd\"}"}]}}]
              ;; ---- Fix B: convert-messages strips fc_ on reasoning-less turns ----
              (it "strips fc_ on a same-backend turn with tool-calls but no reasoning"
                  (fn []
                    (let [asst (types.assistant-message {:api :openai-codex-responses
                                                         :provider :openai-codex
                                                         :model "gpt-5.5"
                                                         :content [(types.tool-call-block "call_a|fc_a"
                                                                                          "bash"
                                                                                          {:cmd "ls"})]
                                                         :stop-reason :tool-use})
                          tr (types.tool-result-message {:tool-call-id "call_a|fc_a"
                                                         :tool-name "bash"
                                                         :content [(types.text-block "ok")]})
                          out (shared.convert-messages [asst tr] id)]
                      (assert.are.equal 2 (length out))
                      (assert.are.equal :function_call (. out 1 :type))
                      (assert.are.equal "call_a" (. out 1 :call_id))
                      (assert.is_nil (. out 1 :id))
                      (assert.are.equal :function_call_output (. out 2 :type))
                      (assert.are.equal "call_a" (. out 2 :call_id)))))
              (it "keeps fc_ when the turn has a surviving reasoning item"
                  (fn []
                    (let [sig (json.encode {:type :reasoning
                                            :id "rs_keep"
                                            :encrypted_content "E"})
                          asst (types.assistant-message {:api :openai-codex-responses
                                                         :provider :openai-codex
                                                         :model "gpt-5.5"
                                                         :content [(types.thinking-block {:thinking ""
                                                                                          :thinking-signature sig})
                                                                   (types.tool-call-block "call_b|fc_b"
                                                                                          "bash"
                                                                                          {})]
                                                         :stop-reason :tool-use})
                          out (shared.convert-messages [asst] id)]
                      (assert.are.equal :reasoning (. out 1 :type))
                      (assert.are.equal :function_call (. out 2 :type))
                      (assert.are.equal "fc_b" (. out 2 :id)))))
              (it "strips fc_ when the only reasoning is trailing (dropped by #2)"
                  (fn []
                    (let [sig (json.encode {:type :reasoning :id "rs_t"})
                          asst (types.assistant-message {:api :openai-codex-responses
                                                         :provider :openai-codex
                                                         :model "gpt-5.5"
                                                         :content [(types.tool-call-block "call_c|fc_c"
                                                                                          "bash"
                                                                                          {})
                                                                   (types.thinking-block {:thinking ""
                                                                                          :thinking-signature sig})]
                                                         :stop-reason :tool-use})
                          out (shared.convert-messages [asst] id)]
                      (assert.are.equal :function_call (. out 1 :type))
                      (assert.is_nil (. out 1 :id)))))
              ;; ---- Fix A: reducer recovers reasoning from response.completed ----
              (it "recovers a reasoning item the stream dropped, before its calls"
                  (fn []
                    (let [events []]
                      (each [_ e (ipairs fc-events)] (table.insert events e))
                      (table.insert events completed-with-reasoning)
                      (let [asst (run-events events nil)]
                        (assert.are.equal 3 (length asst.content))
                        (assert.are.equal :thinking (. asst.content 1 :type))
                        (assert.is_string (. asst.content 1 :thinking-signature))
                        (let [dec (json.decode (. asst.content 1
                                                  :thinking-signature))]
                          (assert.are.equal "rs_1" (. dec :id))
                          (assert.are.equal "ENC" (. dec :encrypted_content)))
                        (assert.are.equal :tool-call (. asst.content 2 :type))
                        (assert.are.equal :tool-call (. asst.content 3 :type))
                        (assert.are.equal :tool-use asst.stop-reason)))))
              (it "does not duplicate reasoning streamed normally (no-op guard)"
                  (fn []
                    (let [asst (run-events [{:type :response.output_item.added
                                             :item {:type :reasoning
                                                    :id "rs_1"
                                                    :encrypted_content "ENC"}}
                                            {:type :response.output_item.done
                                             :item {:type :reasoning
                                                    :id "rs_1"
                                                    :encrypted_content "ENC"}}
                                            {:type :response.output_item.added
                                             :item {:type :function_call
                                                    :call_id "call_1"
                                                    :id "fc_1"
                                                    :name "bash"
                                                    :arguments "{}"}}
                                            {:type :response.output_item.done
                                             :item {:type :function_call
                                                    :call_id "call_1"
                                                    :id "fc_1"
                                                    :name "bash"
                                                    :arguments "{}"}}
                                            {:type :response.completed
                                             :response {:id "r"
                                                        :status :completed
                                                        :usage {:input_tokens 1
                                                                :output_tokens 1
                                                                :total_tokens 2}
                                                        :output [{:type :reasoning
                                                                  :id "rs_1"
                                                                  :encrypted_content "ENC"}
                                                                 {:type :function_call
                                                                  :call_id "call_1"
                                                                  :id "fc_1"
                                                                  :name "bash"
                                                                  :arguments "{}"}]}}]
                                           nil)]
                      (assert.are.equal 2 (length asst.content))
                      (assert.are.equal :thinking (. asst.content 1 :type))
                      (assert.are.equal :tool-call (. asst.content 2 :type)))))
              (it "recovers dropped reasoning through the Codex response.done alias"
                  (fn []
                    (let [codex (require :fen.extensions.provider_openai.openai_codex_responses)
                          done-event {}
                          events []]
                      (each [k v (pairs completed-with-reasoning)]
                        (tset done-event k v))
                      (tset done-event :type :response.done)
                      (each [_ e (ipairs fc-events)]
                        (table.insert events (codex.map-codex-event e)))
                      (table.insert events (codex.map-codex-event done-event))
                      (let [asst (run-events events nil)]
                        (assert.are.equal 3 (length asst.content))
                        (assert.are.equal :thinking (. asst.content 1 :type))
                        (let [dec (json.decode (. asst.content 1
                                                  :thinking-signature))]
                          (assert.are.equal "rs_1" (. dec :id))))))))))

;; Hosted web search (#574). Event shapes follow live Codex traces: the
;; web_search_call item carries no action at output_item.added, only at
;; output_item.done; response.web_search_call.* and annotation events carry
;; nothing the reducer needs; Codex's response.completed.output is [].

(fn ws-added [id]
  {:type :response.output_item.added
   :output_index 1
   :item {:id id :type :web_search_call :status :in_progress}})

(fn ws-progress [id]
  [{:type :response.web_search_call.in_progress :item_id id :output_index 1}
   {:type :response.web_search_call.searching :item_id id :output_index 1}
   {:type :response.web_search_call.completed :item_id id :output_index 1}])

(fn ws-done [id action ?status]
  {:type :response.output_item.done
   :output_index 1
   :item {:id id
          :type :web_search_call
          :status (or ?status :completed)
          :action action}})

(fn ws-events [id action ?status]
  (let [out [(ws-added id)]]
    (each [_ e (ipairs (ws-progress id))]
      (table.insert out e))
    (table.insert out (ws-done id action ?status))
    out))

(fn rs-events [id summary]
  [{:type :response.output_item.added
    :item {:id id
           :type :reasoning
           :content []
           :encrypted_content "ENC"
           :summary []}}
   {:type :response.reasoning_summary_text.delta :item_id id :delta summary}
   {:type :response.output_item.done
    :item {:id id
           :type :reasoning
           :content []
           :encrypted_content "ENC"
           :summary [{:type :summary_text :text summary}]}}])

(fn fc-events [call-id id]
  [{:type :response.output_item.added
    :item {:id id
           :type :function_call
           :status :in_progress
           :arguments ""
           :call_id call-id
           :name "read"}}
   {:type :response.function_call_arguments.delta
    :item_id id
    :delta "{\"path\":\"./VERSION\"}"}
   {:type :response.function_call_arguments.done
    :item_id id
    :arguments "{\"path\":\"./VERSION\"}"}
   {:type :response.output_item.done
    :item {:id id
           :type :function_call
           :status :completed
           :arguments "{\"path\":\"./VERSION\"}"
           :call_id call-id
           :name "read"}}])

(fn codex-completed [?output]
  {:type :response.completed
   :response {:id "resp_1"
              :status :completed
              :output (or ?output [])
              :usage {:input_tokens 8400 :output_tokens 40 :total_tokens 8440}}})

(fn concat-events [...]
  (let [out []]
    (each [_ part (ipairs [...])]
      (if (. part :type)
          (table.insert out part)
          (each [_ e (ipairs part)] (table.insert out e))))
    out))

(fn of-type [events typ]
  (let [out []]
    (each [_ ev (ipairs events)]
      (when (= ev.type typ) (table.insert out ev)))
    out))

(fn index-of-type [events typ]
  (var found nil)
  (each [i ev (ipairs events)]
    (when (and (not found) (= ev.type typ)) (set found i)))
  found)

(fn hosted-end-for [item]
  "Reduce one web_search_call added/done pair; return its :end event."
  (let [seen []]
    (run-events [{:type :response.output_item.added
                  :item {:id "ws_1"
                         :type :web_search_call
                         :status :in_progress}}
                 {:type :response.output_item.done :item item}
                 (codex-completed)] #(table.insert seen $1))
    (. (of-type seen :hosted-tool) 2)))

(describe "providers.openai_responses_shared hosted web search"
          (fn []
            (it "reduces a searching turn to thinking + text and reports the search as activity"
                (fn []
                  (let [cited "([lua.org](https://lua.org/download.html?utm_source=openai))"
                        text (.. "Lua 5.5.1 is the latest release. " cited)
                        annotation {:type :url_citation
                                    :start_index 33
                                    :end_index 93
                                    :title "Lua: download"
                                    :url "https://lua.org/download.html?utm_source=openai"}
                        events (concat-events (rs-events "rs_1"
                                                         "**Planning Lua version search**")
                                              (ws-events "ws_1"
                                                         {:type :search
                                                          :queries ["site:lua.org latest Lua release version"
                                                                    "latest Lua release version"]
                                                          :query "site:lua.org latest Lua release version"})
                                              {:type :response.output_item.added
                                               :item {:id "msg_1"
                                                      :type :message
                                                      :status :in_progress
                                                      :content []
                                                      :phase :final_answer
                                                      :role :assistant}}
                                              {:type :response.content_part.added
                                               :content_index 0
                                               :part {:type :output_text
                                                      :annotations []
                                                      :text ""}}
                                              {:type :response.output_text.delta
                                               :delta "Lua 5.5.1 is the latest release. "}
                                              {:type :response.output_text.delta
                                               :delta cited}
                                              {:type :response.output_text.annotation.added
                                               :annotation annotation
                                               :annotation_index 0
                                               :content_index 0
                                               :item_id "msg_1"
                                               :output_index 2}
                                              {:type :response.output_text.done
                                               :content_index 0
                                               :text text}
                                              {:type :response.content_part.done
                                               :content_index 0
                                               :part {:type :output_text
                                                      :annotations [annotation]
                                                      :text text}}
                                              {:type :response.output_item.done
                                               :item {:id "msg_1"
                                                      :type :message
                                                      :status :completed
                                                      :role :assistant
                                                      :content [{:type :output_text
                                                                 :annotations [annotation]
                                                                 :text text}]}}
                                              (codex-completed))
                        seen []
                        asst (run-events events #(table.insert seen $1))
                        hosted (of-type seen :hosted-tool)]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal 2 (length asst.content))
                    (assert.are.equal :thinking (. asst.content 1 :type))
                    (assert.are.equal :text (. asst.content 2 :type))
                    (assert.are.equal text (. asst.content 2 :text))
                    (assert.are.equal 0
                                      (length (of-type seen :tool-call-start)))
                    (assert.are.equal 2 (length hosted))
                    (assert.are.same {:type :hosted-tool
                                      :phase :start
                                      :name "web_search"
                                      :id "ws_1"}
                                     (. hosted 1))
                    (assert.are.same {:type :hosted-tool
                                      :phase :end
                                      :name "web_search"
                                      :id "ws_1"
                                      :status "completed"
                                      :detail "site:lua.org latest Lua release version"}
                                     (. hosted 2))
                    ;; Activity arrives in stream order: after the reasoning block
                    ;; closes, before the answer text starts.
                    (assert.is_true (< (index-of-type seen :thinking-end)
                                       (index-of-type seen :hosted-tool)
                                       (index-of-type seen :text-start))))))
            (it "keeps a search followed by a function call a tool-use turn"
                (fn []
                  (let [seen []
                        asst (run-events (concat-events (rs-events "rs_1"
                                                                   "**Planning separate web search**")
                                                        (ws-events "ws_1"
                                                                   {:type :search
                                                                    :query "latest released Lua version"})
                                                        (fc-events "call_1"
                                                                   "fc_1")
                                                        (codex-completed))
                                         #(table.insert seen $1))]
                    (assert.are.equal :tool-use asst.stop-reason)
                    (assert.are.equal 2 (length asst.content))
                    (assert.are.equal :thinking (. asst.content 1 :type))
                    (assert.are.equal :tool-call (. asst.content 2 :type))
                    (assert.are.equal "call_1|fc_1" (. asst.content 2 :id))
                    (assert.are.equal 2 (length (of-type seen :hosted-tool))))))
            (it "summarizes each web search action for the :end event"
                (fn []
                  (let [detail (fn [action]
                                 (. (hosted-end-for {:id "ws_1"
                                                     :type :web_search_call
                                                     :status :completed
                                                     :action action})
                                    :detail))]
                    (assert.are.equal "a query"
                                      (detail {:type :search
                                               :query "a query"
                                               :queries ["a query" "b"]}))
                    (assert.are.equal "first, second"
                                      (detail {:type :search
                                               :queries ["first" "second"]}))
                    (assert.are.equal "https://www.lua.org/manual/5.4/readme.html"
                                      (detail {:type :open_page
                                               :url "https://www.lua.org/manual/5.4/readme.html"}))
                    (assert.are.equal "'coroutine.close' in https://www.lua.org/manual/5.4/manual.html"
                                      (detail {:type :find_in_page
                                               :pattern "coroutine.close"
                                               :url "https://www.lua.org/manual/5.4/manual.html"}))
                    (assert.is_nil (detail nil))
                    (assert.is_nil (detail {:type :search}))
                    (assert.is_nil (detail {:type :search :queries []}))
                    (assert.is_nil (detail {:type :something_new
                                            :url "https://x"})))))
            (it "reports a non-completed search status on the :end event"
                (fn []
                  (let [ev (hosted-end-for {:id "ws_1"
                                            :type :web_search_call
                                            :status :failed
                                            :action {:type :search :query "q"}})]
                    (assert.are.equal :end ev.phase)
                    (assert.are.equal "failed" ev.status)
                    (assert.are.equal "q" ev.detail))))
            (it "tolerates malformed web_search_call fields without callback errors"
                (fn []
                  (let [userdata (io.tmpfile)
                        seen []
                        events [{:type :response.output_item.added
                                 :item {:id userdata :type :web_search_call}}
                                {:type :response.output_item.done
                                 :item {:id userdata
                                        :type :web_search_call
                                        :status userdata
                                        :action userdata}}
                                {:type :response.output_item.done
                                 :item {:id "ws_2"
                                        :type :web_search_call
                                        :status :completed
                                        :action {:type :search
                                                 :query userdata
                                                 :queries userdata}}}
                                {:type :response.output_item.done
                                 :item {:id "ws_3"
                                        :type :web_search_call
                                        :status :completed
                                        :action {:type :find_in_page
                                                 :pattern userdata
                                                 :url "https://x"}}}
                                (codex-completed)]
                        (ok? err) (pcall run-events events
                                         #(table.insert seen $1))]
                    (when userdata (userdata:close))
                    (assert.is_true ok? (tostring err))
                    (let [hosted (of-type seen :hosted-tool)]
                      (assert.are.equal 4 (length hosted))
                      (assert.is_nil (. hosted 1 :id))
                      (assert.is_nil (. hosted 2 :status))
                      (assert.is_nil (. hosted 2 :detail))
                      (assert.is_nil (. hosted 3 :detail))
                      (assert.are.equal "https://x" (. hosted 4 :detail))))))
            (it "drives a recorded open_page/find_in_page stream through the SSE parser"
                (fn []
                  (let [raw (.. "data: {\"type\":\"response.output_item.added\",\"item\":{\"id\":\"ws_a\",\"type\":\"web_search_call\",\"status\":\"in_progress\"},\"output_index\":0,\"sequence_number\":2}\n\n"
                                "data: {\"type\":\"response.web_search_call.in_progress\",\"item_id\":\"ws_a\",\"output_index\":0,\"sequence_number\":3}\n\n"
                                "data: {\"type\":\"response.web_search_call.searching\",\"item_id\":\"ws_a\",\"output_index\":0,\"sequence_number\":4}\n\n"
                                "data: {\"type\":\"response.web_search_call.completed\",\"item_id\":\"ws_a\",\"output_index\":0,\"sequence_number\":5}\n\n"
                                "data: {\"type\":\"response.output_item.done\",\"item\":{\"id\":\"ws_a\",\"type\":\"web_search_call\",\"status\":\"completed\",\"action\":{\"type\":\"open_page\",\"url\":\"https://www.lua.org/manual/5.4/manual.html\"}},\"output_index\":0,\"sequence_number\":6}\n\n"
                                "data: {\"type\":\"response.output_item.added\",\"item\":{\"id\":\"ws_b\",\"type\":\"web_search_call\",\"status\":\"in_progress\"},\"output_index\":1,\"sequence_number\":7}\n\n"
                                "data: {\"type\":\"response.output_item.done\",\"item\":{\"id\":\"ws_b\",\"type\":\"web_search_call\",\"status\":\"completed\",\"action\":{\"type\":\"find_in_page\",\"pattern\":\"coroutine.close\",\"url\":\"https://www.lua.org/manual/5.4/manual.html\"}},\"output_index\":1,\"sequence_number\":11}\n\n"
                                "data: {\"type\":\"response.output_item.added\",\"item\":{\"id\":\"msg_c\",\"type\":\"message\",\"status\":\"in_progress\",\"content\":[],\"phase\":\"final_answer\",\"role\":\"assistant\"},\"output_index\":2,\"sequence_number\":12}\n\n"
                                "data: {\"type\":\"response.content_part.added\",\"content_index\":0,\"item_id\":\"msg_c\",\"output_index\":2,\"part\":{\"type\":\"output_text\",\"annotations\":[],\"logprobs\":[],\"text\":\"\"},\"sequence_number\":13}\n\n"
                                "data: {\"type\":\"response.output_text.delta\",\"content_index\":0,\"delta\":\"🌙 `coroutine.close (co)` \",\"item_id\":\"msg_c\",\"output_index\":2,\"sequence_number\":14}\n\n"
                                "data: {\"type\":\"response.output_text.delta\",\"content_index\":0,\"delta\":\"([lua.org](https://www.lua.org/manual/5.4/manual.html))\",\"item_id\":\"msg_c\",\"output_index\":2,\"sequence_number\":15}\n\n"
                                "data: {\"type\":\"response.output_text.annotation.added\",\"annotation\":{\"type\":\"url_citation\",\"end_index\":80,\"start_index\":25,\"title\":\"Lua 5.4 Reference Manual\",\"url\":\"https://www.lua.org/manual/5.4/manual.html\"},\"annotation_index\":0,\"content_index\":0,\"item_id\":\"msg_c\",\"output_index\":2,\"sequence_number\":16}\n\n"
                                "data: {\"type\":\"response.output_item.done\",\"item\":{\"id\":\"msg_c\",\"type\":\"message\",\"status\":\"completed\",\"content\":[{\"type\":\"output_text\",\"annotations\":[{\"type\":\"url_citation\",\"end_index\":80,\"start_index\":25,\"title\":\"Lua 5.4 Reference Manual\",\"url\":\"https://www.lua.org/manual/5.4/manual.html\"}],\"logprobs\":[],\"text\":\"🌙 `coroutine.close (co)` ([lua.org](https://www.lua.org/manual/5.4/manual.html))\"}],\"phase\":\"final_answer\",\"role\":\"assistant\"},\"output_index\":2,\"sequence_number\":17}\n\n"
                                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_c\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":8900,\"output_tokens\":30,\"total_tokens\":8930}}}\n\n")
                        seen []
                        asst (run-sse raw #(table.insert seen $1))
                        hosted (of-type seen :hosted-tool)]
                    (assert.are.equal :stop asst.stop-reason)
                    (assert.are.equal 1 (length asst.content))
                    (assert.are.equal "🌙 `coroutine.close (co)` ([lua.org](https://www.lua.org/manual/5.4/manual.html))"
                                      (. asst.content 1 :text))
                    (assert.are.same [:start :end :start :end]
                                     (icollect [_ ev (ipairs hosted)] ev.phase))
                    (assert.are.same ["ws_a" "ws_a" "ws_b" "ws_b"]
                                     (icollect [_ ev (ipairs hosted)] ev.id))
                    (assert.are.equal "https://www.lua.org/manual/5.4/manual.html"
                                      (. hosted 2 :detail))
                    (assert.are.equal "'coroutine.close' in https://www.lua.org/manual/5.4/manual.html"
                                      (. hosted 4 :detail)))))))

(describe "providers.openai_responses build-body hosted tools"
          (fn []
            (let [ls {:name "ls"
                      :description "list"
                      :parameters {:type :object}}
                  web-search {:type :web_search :external_web_access true}]
              (it "appends hosted tools after the function tools"
                  (fn []
                    (let [body (responses.build-body "m"
                                                     {:messages [] :tools [ls]}
                                                     64
                                                     {:hosted-tools [web-search]})]
                      (assert.are.equal 2 (length body.tools))
                      (assert.are.equal :function (. body.tools 1 :type))
                      (assert.are.equal "ls" (. body.tools 1 :name))
                      (assert.are.same web-search (. body.tools 2))
                      (assert.are.equal :auto body.tool_choice)
                      (assert.is_true body.parallel_tool_calls))))
              (it "sends no tools at all on a tool-less request, hosted ones included"
                  (fn []
                    (let [body (responses.build-body "m"
                                                     {:messages [] :tools []} 64
                                                     {:hosted-tools [web-search]})]
                      (assert.is_nil body.tools)
                      (assert.is_nil body.tool_choice)
                      (assert.is_nil body.parallel_tool_calls))))
              (it "keeps hosted tools in the array under tool_choice none"
                  (fn []
                    (let [body (responses.build-body "m"
                                                     {:messages [] :tools [ls]}
                                                     64
                                                     {:tool-choice :none
                                                      :hosted-tools [web-search]})]
                      (assert.are.equal 2 (length body.tools))
                      (assert.are.equal :web_search (. body.tools 2 :type))
                      (assert.are.equal :none body.tool_choice)))))))

;; #132 recovery with hosted tool items: a web_search_call streams no block,
;; so the reconcile walk must skip it instead of pairing it with the next
;; streamed block (which made every searching turn bail out).
(describe "providers.openai_responses_shared #132 recovery around web_search_call"
          (fn []
            (let [ws-item {:id "ws_1"
                           :type :web_search_call
                           :status :completed
                           :action {:type :search :query "q"}}
                  rs-item (fn [id]
                            {:id id
                             :type :reasoning
                             :encrypted_content (.. "ENC-" id)
                             :summary []})
                  fc-item {:id "fc_1"
                           :type :function_call
                           :call_id "call_1"
                           :name "read"
                           :arguments "{\"path\":\"./VERSION\"}"}
                  msg-item {:id "msg_1"
                            :type :message
                            :role :assistant
                            :content [{:type :output_text :text "checking"}]}
                  msg-events [{:type :response.output_item.added
                               :item {:id "msg_1"
                                      :type :message
                                      :role :assistant
                                      :content []}}
                              {:type :response.output_text.delta
                               :delta "checking"}
                              {:type :response.output_item.done :item msg-item}]
                  signature-id (fn [block]
                                 (. (json.decode block.thinking-signature) :id))]
              (it "recovers a dropped reasoning item that preceded a search and a call"
                  (fn []
                    (let [asst (run-events (concat-events (ws-events "ws_1"
                                                                     ws-item.action)
                                                          (fc-events "call_1"
                                                                     "fc_1")
                                                          (codex-completed [(rs-item "rs_1")
                                                                            ws-item
                                                                            fc-item]))
                                           nil)]
                      (assert.are.equal 2 (length asst.content))
                      (assert.are.equal :thinking (. asst.content 1 :type))
                      (assert.are.equal "rs_1"
                                        (signature-id (. asst.content 1)))
                      (assert.are.equal :tool-call (. asst.content 2 :type))
                      (assert.are.equal :tool-use asst.stop-reason))))
              (it "recovers a dropped reasoning item between a search and a call"
                  (fn []
                    (let [asst (run-events (concat-events (rs-events "rs_2"
                                                                     "seen")
                                                          (ws-events "ws_1"
                                                                     ws-item.action)
                                                          (fc-events "call_1"
                                                                     "fc_1")
                                                          (codex-completed [(rs-item "rs_2")
                                                                            ws-item
                                                                            (rs-item "rs_1")
                                                                            fc-item]))
                                           nil)]
                      (assert.are.equal 3 (length asst.content))
                      (assert.are.equal "rs_2"
                                        (signature-id (. asst.content 1)))
                      (assert.are.equal "seen" (. asst.content 1 :thinking))
                      (assert.are.equal "rs_1"
                                        (signature-id (. asst.content 2)))
                      (assert.are.equal :tool-call (. asst.content 3 :type)))))
              (it "recovers a dropped reasoning item ahead of a search, text, and a call"
                  (fn []
                    (let [asst (run-events (concat-events (ws-events "ws_1"
                                                                     ws-item.action)
                                                          msg-events
                                                          (fc-events "call_1"
                                                                     "fc_1")
                                                          (codex-completed [(rs-item "rs_1")
                                                                            ws-item
                                                                            msg-item
                                                                            fc-item]))
                                           nil)]
                      (assert.are.same [:thinking :text :tool-call]
                                       (icollect [_ b (ipairs asst.content)]
                                         b.type))
                      (assert.are.equal "rs_1"
                                        (signature-id (. asst.content 1)))
                      (assert.are.equal "checking" (. asst.content 2 :text)))))
              (it "leaves a fully streamed searching turn untouched"
                  (fn []
                    (let [asst (run-events (concat-events (rs-events "rs_1"
                                                                     "plan")
                                                          (ws-events "ws_1"
                                                                     ws-item.action)
                                                          (fc-events "call_1"
                                                                     "fc_1")
                                                          (codex-completed [(rs-item "rs_1")
                                                                            ws-item
                                                                            fc-item]))
                                           nil)]
                      (assert.are.same [:thinking :tool-call]
                                       (icollect [_ b (ipairs asst.content)]
                                         b.type))
                      (assert.are.equal "plan" (. asst.content 1 :thinking))))))))

(describe "providers.openai_responses_shared malformed frames"
          (fn []
            (it "records a data: null frame as a parser error instead of raising"
                (fn []
                  (let [(state parser parser-error) (shared.make-stream-pipeline "gpt-5.5"
                                                                                 nil)]
                    (parser.feed "data: null\n\n")
                    (assert.is_truthy (string.find parser-error.message
                                                   "malformed stream event" 1
                                                   true))
                    (assert.is_false state.saw-terminal?))))
            (it "records a throwing event mapper as a parser error"
                (fn []
                  (let [(_ parser parser-error) (shared.make-stream-pipeline "gpt-5.5"
                                                                             nil
                                                                             (fn [ev]
                                                                               (. ev.response
                                                                                  :id)))]
                    (parser.feed "data: {\"type\":\"response.done\"}")
                    (parser.finish)
                    (assert.is_truthy parser-error.message))))
            (it "a 403 with an unterminated data: null frame reports the HTTP error"
                (fn []
                  (let [(state parser parser-error) (shared.make-stream-pipeline "gpt-5.5"
                                                                                 nil)
                        body "event: error\ndata: null"]
                    (parser.feed body)
                    (let [(ok? asst) (pcall shared.finalize-stream state parser
                                            parser-error :openai-responses
                                            :openai "gpt-5.5"
                                            {:status 403 : body :headers {}} nil
                                            nil)]
                      (assert.is_true ok? (tostring asst))
                      (assert.is_nil parser-error.message)
                      (assert.is_truthy (string.find asst.error-message
                                                     "HTTP 403" 1 true))
                      (cleanup-diagnostic! asst)))))))

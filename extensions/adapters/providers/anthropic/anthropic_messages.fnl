;; Anthropic Messages provider.
;;
;; Mirrors pi-mono's `packages/ai/src/providers/anthropic.ts` surface:
;; convert-messages, convert-tools, map-stop-reason, parse-response, complete.
;;
;; Wire shape highlights vs OpenAI Chat Completions:
;;   - System prompt is a top-level field, NOT a {role:system} message.
;;   - Tools are flat {name, description, input_schema}, no `function:` wrap.
;;   - Assistant content is always an array of typed blocks
;;     (text/thinking/tool_use). No separate `tool_calls` field.
;;   - Tool results live INSIDE a {role:user} message as
;;     {type:"tool_result", tool_use_id, content, is_error?} blocks.
;;     Consecutive tool results are batched into one user message.
;;   - Images (user and tool-result content) are
;;     {type:"image", source:{type:"base64", media_type, data}} blocks.
;;   - Auth header is `x-api-key`, plus `anthropic-version: 2023-06-01`.
;;
;; Extended thinking: `thinking-config` maps the neutral `:thinking-level`
;; (or an exact `:thinking-budget N`) to the wire. Models on BUDGET-ONLY-MODELS
;; get `thinking {type: enabled, budget_tokens}`; every other model, including
;; unknown and future ids, gets `thinking {type: adaptive}` plus
;; `output_config {effort}`. Returned blocks are surfaced as canonical
;; ThinkingContent and must be echoed back on the next turn (with their
;; opaque `signature`, even when the thinking text is omitted) —
;; convert-messages preserves them.

(local types (require :fen.core.types))
(local json (require :fen.util.json))
(local log (require :fen.util.log))
(local stream-chunks (require :fen.util.stream_chunks))
(local streaming (require :fen.extensions.provider_shared.streaming))
(local http (require :fen.util.http))

(local API :anthropic-messages)
(local PROVIDER :anthropic)
(local DEFAULT-BASE-URL "https://api.anthropic.com/v1/messages")
(local DEFAULT-VERSION "2023-06-01")
;; Bound how long the request can hang. Anthropic's extended-thinking
;; responses are minutes-long; the overall cap is generous, and the
;; connect cap fails fast on bad endpoints. Override per-call via
;; options :timeout-ms / :connect-timeout-ms.
(local DEFAULT-TIMEOUT-MS 600000)
(local DEFAULT-CONNECT-TIMEOUT-MS 30000)

;; Prompt cache marker. Anthropic engages prefix caching only when
;; cache_control is set on a block; the same prefix on later turns then
;; counts as a read against the cached entry. We mark up to four cut points
;; (system / last tool / previous tail / last message) — mirrors pi-mono's anthropic.ts.
;; The 1h tier matches pi-mono; fall back to the default 5m if Anthropic
;; ever retires it.
(local CACHE-CONTROL-1H {:type :ephemeral :ttl :1h})

;; ----------------------------------------------------------------
;; Outbound: canonical → Anthropic wire
;; ----------------------------------------------------------------

(fn block-to-wire [block]
  (if (= block.type :text)
      {:type :text :text (or block.text "")}
      (= block.type :thinking)
      (let [out {:type :thinking :thinking (or block.thinking "")}]
        ;; Anthropic's field is `signature`; canonical is `thinking-signature`.
        (when block.thinking-signature
          (set out.signature block.thinking-signature))
        out)
      (= block.type :tool-call)
      {:type :tool_use
       :id block.id
       :name block.name
       :input (or block.arguments {})}
      (error (.. "anthropic_messages: unhandled block type: "
                 (tostring block.type)))))

(fn assistant-content-to-wire [content]
  (let [out []]
    (each [_ b (ipairs (or content []))]
      (table.insert out (block-to-wire b)))
    out))

(fn image-to-wire [b]
  "Canonical ImageContent → Anthropic base64 image block."
  {:type :image :source {:type :base64 :media_type b.mime-type :data b.data}})

(fn input-block-to-wire [b]
  "A user or tool-result content block → Anthropic wire, or nil for kinds
   those messages do not carry. Text keeps any cache marker."
  (if (= b.type :text)
      (let [block {:type :text :text (or b.text "")}]
        (when b.cache_control
          (set block.cache_control b.cache_control))
        block)
      (= b.type :image)
      (image-to-wire b)))

(fn input-blocks-to-wire [content ?out]
  (let [out (or ?out [])]
    (each [_ b (ipairs (or content []))]
      (let [w (input-block-to-wire b)]
        (when w (table.insert out w))))
    out))

(fn user-content-to-wire [content]
  ;; Canonical UserMessage.content is a string OR [TextContent|ImageContent].
  ;; Anthropic accepts either; pass strings through and convert block arrays.
  (if (= (type content) :string)
      content
      (input-blocks-to-wire content)))

(fn tool-result-block [m]
  ;; Canonical ToolResultMessage → Anthropic tool_result block; images ride natively.
  (let [block {:type :tool_result
               :tool_use_id m.tool-call-id
               :content (input-blocks-to-wire m.content)}]
    (when m.is-error? (set block.is_error true))
    block))

(fn convert-messages [messages _system-prompt]
  "Canonical Messages → Anthropic MessageParam[]. The system prompt is NOT
   included; it goes in the top-level `system` field. Consecutive
   user messages and consecutive tool-result messages are each batched
   into one user message, since Anthropic requires alternating roles."
  (let [out []
        n (length (or messages []))]
    (var i 1)
    (while (<= i n)
      (let [m (. messages i)]
        (if (= m.role :user)
            ;; Batch this and any directly-following user messages.
            (let [user-msgs []]
              (var j i)
              (while (and (<= j n) (= (. messages j :role) :user))
                (table.insert user-msgs (. messages j))
                (set j (+ j 1)))
              (if (= (length user-msgs) 1)
                  (table.insert out
                                {:role :user
                                 :content (user-content-to-wire m.content)})
                  (let [blocks []]
                    (each [_ u (ipairs user-msgs)]
                      (if (= (type u.content) :string)
                          (table.insert blocks {:type :text :text u.content})
                          (= (type u.content) :table)
                          (input-blocks-to-wire u.content blocks)))
                    (table.insert out {:role :user :content blocks})))
              (set i j))
            (= m.role :assistant)
            (do
              (table.insert out
                            {:role :assistant
                             :content (assistant-content-to-wire m.content)})
              (set i (+ i 1)))
            (= m.role :tool-result)
            ;; Batch this and any directly-following tool-result messages.
            (let [blocks []]
              (var j i)
              (while (and (<= j n) (= (. messages j :role) :tool-result))
                (table.insert blocks (tool-result-block (. messages j)))
                (set j (+ j 1)))
              (table.insert out {:role :user :content blocks})
              (set i j))
            (error (.. "anthropic_messages: unhandled message role: "
                       (tostring m.role))))))
    out))

(fn convert-tools [tools]
  "Canonical Tool[] → Anthropic Tool[] (flat, with input_schema)."
  (let [out []]
    (each [_ t (ipairs (or tools []))]
      (table.insert out {:name t.name
                         :description t.description
                         :input_schema t.parameters}))
    out))

;; ----------------------------------------------------------------
;; Inbound: Anthropic wire → canonical
;; ----------------------------------------------------------------

(fn map-stop-reason [reason]
  "Anthropic stop_reason → canonical StopReason. Mirrors pi-mono
   anthropic.ts:1146-1166."
  (case reason
    :end_turn
    (values :stop nil)
    :max_tokens
    (values :length nil)
    :tool_use
    (values :tool-use nil)
    :refusal
    (values :error "Provider stop_reason: refusal")
    ;; Stop is good enough; caller can resubmit if they want.
    :pause_turn
    (values :stop nil)
    :stop_sequence
    (values :stop nil)
    :sensitive
    (values :error "Provider stop_reason: sensitive")
    ;; default — preserve the raw value rather than throwing.
    _
    (values :error (.. "Provider stop_reason: " (tostring reason)))))

(fn parse-response [resp model]
  "Anthropic response → canonical AssistantMessage."
  (let [(stop-reason error-message) (map-stop-reason resp.stop_reason)
        usage (or resp.usage {})
        content []]
    (each [_ b (ipairs (or resp.content []))]
      (case b.type
        :text
        (table.insert content (types.text-block (or b.text "")))
        :thinking
        (table.insert content
                      (types.thinking-block {:thinking (or b.thinking "")
                                             :thinking-signature b.signature
                                             :redacted false}))
        :tool_use
        (table.insert content
                      (types.tool-call-block b.id b.name (or b.input {})))
        ;; Unknown block type — skip with a log.
        _
        (log.warn (.. "anthropic_messages: unknown content block type: "
                      (tostring b.type)))))
    (types.assistant-message {:api API
                              :provider PROVIDER
                              : model
                              : content
                              :usage {:input (or usage.input_tokens 0)
                                      :output (or usage.output_tokens 0)
                                      :cache-read (or usage.cache_read_input_tokens
                                                      0)
                                      :cache-write (or usage.cache_creation_input_tokens
                                                       0)
                                      :total-tokens (+ (or usage.input_tokens 0)
                                                       (or usage.output_tokens
                                                           0))}
                              : stop-reason
                              : error-message})))

;; ----------------------------------------------------------------
;; HTTP transport
;; ----------------------------------------------------------------

(fn mark-message-cache! [message]
  "Set cache_control on the last content block of MESSAGE, in place. A string
   content becomes a single-block array first."
  (if (= (type message.content) :string)
      (set message.content
           [{:type :text :text message.content :cache_control CACHE-CONTROL-1H}])
      (let [blocks message.content
            bn (length blocks)]
        (when (> bn 0)
          (set (. blocks bn :cache_control) CACHE-CONTROL-1H)))))

(fn mark-last-message-cache! [messages]
  "Mark the request's tail and, when the history is [... user assistant user],
   the previous request's tail too (#623). Anthropic reads a cached prefix only
   up to ~20 blocks before a breakpoint, and a round of parallel tool calls
   moves the tail further than that; the previous tail is the last block the
   prior request marked, so re-marking it keeps the hit. That is 4 breakpoints
   with the system prompt and last tool, Anthropic's maximum. No-ops on an
   empty list."
  (let [n (length messages)]
    (when (> n 0)
      (when (and (>= n 3) (= (. messages n :role) :user)
                 (= (. messages (- n 1) :role) :assistant)
                 (= (. messages (- n 2) :role) :user))
        (mark-message-cache! (. messages (- n 2))))
      (mark-message-cache! (. messages n)))))

(fn parallel-tool-calls? [options]
  "Provider option normalized across providers. Defaults on; only explicit
   `:parallel-tool-calls false` disables it."
  (let [v (?. options :parallel-tool-calls)]
    (if (= v nil)
        true
        v)))

(fn history-tool-names [wire-messages]
  "Distinct tool_use names in wire history, in first-seen order, plus whether
   any tool_use/tool_result block appears at all."
  (let [names []
        seen {}]
    (var tool-blocks? false)
    (each [_ m (ipairs wire-messages)]
      (when (= (type m.content) :table)
        (each [_ b (ipairs m.content)]
          (when (or (= b.type :tool_use) (= b.type :tool_result))
            (set tool-blocks? true))
          (when (and (= b.type :tool_use) b.name (not (. seen b.name)))
            (tset seen b.name true)
            (table.insert names b.name)))))
    (values names tool-blocks?)))

(fn history-stub-tools [names]
  "Anthropic rejects tool_use/tool_result history unless the request defines
   tools. When the agent has no tools (for example `--continue --no-tools` or
   `fen session send --no-tools` on a session with tool history), declare
   inert stubs for the names used in history;
   the caller pairs them with tool_choice none so none can be called.
   Callers that still have tools should prefer the per-step
   `:tool-choice :none` option, which keeps the real definitions."
  (let [out []]
    (each [_ name (ipairs (if (> (length names) 0) names ["unavailable"]))]
      (table.insert out {:name name
                         :description "Unavailable in this turn; appears only in earlier history."
                         :input_schema {:type :object}}))
    out))

;; Models that reject adaptive thinking and take only `budget_tokens`. Every
;; id not listed here gets adaptive thinking.
(local BUDGET-ONLY-MODELS
       ["^claude%-3%f[%D]"
        "^claude%-haiku%-4%-5%f[%D]"
        "^claude%-sonnet%-4%-5%f[%D]"
        "^claude%-opus%-4%-5%f[%D]"
        "^claude%-opus%-4%-1%f[%D]"
        "^claude%-sonnet%-4%-0%f[%D]"
        "^claude%-opus%-4%-0%f[%D]"
        "^claude%-sonnet%-4$"
        "^claude%-opus%-4$"
        "^claude%-sonnet%-4%-%d%d%d%d%d%d%d%d"
        "^claude%-opus%-4%-%d%d%d%d%d%d%d%d"])

;; Adaptive models that do not accept `xhigh` effort.
(local NO-XHIGH-MODELS ["^claude%-opus%-4%-6%f[%D]"
                        "^claude%-sonnet%-4%-6%f[%D]"])

(local LEVEL-BUDGETS {:minimal 1024
                      :low 2048
                      :medium 4096
                      :high 8192
                      :xhigh 16384})

(local LEVEL-EFFORTS {:minimal :low
                      :low :low
                      :medium :medium
                      :high :high
                      :xhigh :xhigh})

(fn model-matches? [model patterns]
  (let [id (tostring (or model ""))]
    (accumulate [hit? false _ pattern (ipairs patterns) &until hit?]
      (not= nil (string.find id pattern)))))

;; @doc fen.extensions.provider_anthropic.anthropic_messages.thinking-config
;; kind: function
;; signature: (thinking-config model options) -> {:thinking table? :output-config table? :budget number?}
;; summary: Map `:thinking-budget` / `:thinking-level` to Anthropic thinking fields: budget-only models get `budget_tokens` (exact budget wins over the level's bucket); adaptive models get `{type: adaptive}` plus effort (xhigh clamped to high on 4.6) and reject an exact budget. No level and no budget sends nothing.
;; tags: provider anthropic request thinking
(fn thinking-config [model options]
  (let [level (?. options :thinking-level)
        exact (?. options :thinking-budget)]
    (if (model-matches? model BUDGET-ONLY-MODELS)
        (let [budget (or exact (and level (. LEVEL-BUDGETS level)))]
          (if budget
              {:thinking {:type :enabled :budget_tokens budget} : budget}
              {}))
        exact
        (error (.. "--thinking-budget is not supported by " (tostring model)
                   ", which uses adaptive thinking; use --thinking LEVEL"
                   " (minimal, low, medium, high, xhigh) instead")
               0)
        (let [effort (and level (. LEVEL-EFFORTS level))
              effort (if (and (= effort :xhigh)
                              (model-matches? model NO-XHIGH-MODELS))
                         :high
                         effort)]
          (if effort
              {:thinking {:type :adaptive} :output-config {: effort}}
              {})))))

;; @doc fen.extensions.provider_anthropic.anthropic_messages.build-body
;; kind: function
;; signature: (build-body model context max-tokens options) -> table
;; summary: Build an Anthropic Messages request body with system prompt/cache markers, tools, parallel-tool policy, `options.tool-choice :none` (tool_choice {type: none}), and thinking fields from `thinking-config`. Tool-less requests whose history contains tool blocks get inert stub tools with tool_choice none.
;; tags: provider anthropic request cache
(fn build-body [model context max-tokens options]
  (let [;; Prompt-cache markers: opt out via options.no-cache? for tests
        ;; or pathological one-shot requests where caching would hurt.
        cache? (not (and options options.no-cache?))
        wire-messages (convert-messages context.messages context.system-prompt)
        raw-max (or max-tokens 16384)
        thinking (thinking-config model options)
        budget thinking.budget
        effective-max (if (and budget (>= budget raw-max))
                          (+ budget 4096)
                          raw-max)
        body {: model :max_tokens effective-max :messages wire-messages}]
    (when (and context.system-prompt (not= context.system-prompt ""))
      (if cache?
          ;; Convert string system → array form so we can attach
          ;; cache_control. Anthropic accepts both shapes.
          (set body.system
               [{:type :text
                 :text context.system-prompt
                 :cache_control CACHE-CONTROL-1H}])
          (set body.system context.system-prompt)))
    (when (and context.tools (> (length context.tools) 0))
      (let [tools (convert-tools context.tools)]
        (when cache?
          (set (. tools (length tools) :cache_control) CACHE-CONTROL-1H))
        (set body.tools tools)
        (set body.tool_choice
             (if (= (?. options :tool-choice) :none)
                 {:type :none}
                 {:type :auto
                  :disable_parallel_tool_use (not (parallel-tool-calls? options))}))))
    (when (not body.tools)
      (let [(names tool-blocks?) (history-tool-names wire-messages)]
        (when tool-blocks?
          (set body.tools (history-stub-tools names))
          (set body.tool_choice {:type :none}))))
    (when cache?
      (mark-last-message-cache! wire-messages))
    (when thinking.thinking
      (set body.thinking thinking.thinking))
    (when thinking.output-config
      (set body.output_config thinking.output-config))
    body))

(fn request-headers [api-key version streaming?]
  (let [headers {:x-api-key (or api-key "")
                 :anthropic-version version
                 :content-type "application/json"}]
    (when streaming?
      (set headers.accept "text/event-stream"))
    headers))

(fn models-url [base-url]
  (let [url (or base-url DEFAULT-BASE-URL)]
    (if (= (string.sub url -9) "/messages")
        (.. (string.sub url 1 -10) "/models")
        (if (= (string.sub url -1) "/")
            (.. url "models")
            (.. url "/models")))))

(fn list-models [opts]
  (let [opts (or opts {})
        resp (http.request {:method :GET
                            :url (models-url opts.base-url)
                            :headers (request-headers opts.api-key
                                                      (or opts.anthropic-version
                                                          DEFAULT-VERSION)
                                                      false)
                            :timeout-ms (or opts.timeout-ms 30000)
                            :connect-timeout-ms (or opts.connect-timeout-ms
                                                    10000)
                            :yield opts.yield})]
    (when resp.error
      (error {:reason :request-failed}))
    (when (or (< resp.status 200) (>= resp.status 300))
      (error {:reason (if (or (= resp.status 401) (= resp.status 403))
                          :authentication-failed
                          :request-failed)}))
    (let [body (json.decode (or resp.body ""))
          out []]
      (each [_ item (ipairs (or body.data []))]
        (when (and (= (type item) :table) item.id)
          (table.insert out {:id item.id})))
      out)))

(fn build-request-opts [model context options ?on-chunk]
  "Assemble a fen.util.http opts table for a Messages POST. When ?on-chunk
   is provided, the request is configured for streaming (`stream:true`,
   `Accept: text/event-stream`)."
  (streaming.build-request-opts {:url (fn [opts _streaming?]
                                        (or opts.base-url DEFAULT-BASE-URL))
                                 :headers (fn [opts streaming?]
                                            (request-headers opts.api-key
                                                             (or opts.anthropic-version
                                                                 DEFAULT-VERSION)
                                                             streaming?))
                                 :build-body (fn [model
                                                  context
                                                  opts
                                                  streaming?]
                                               (let [body (build-body model
                                                                      context
                                                                      (or opts.max-tokens
                                                                          16384)
                                                                      opts)]
                                                 (when streaming?
                                                   (set body.stream true))
                                                 body))
                                 :default-timeout-ms DEFAULT-TIMEOUT-MS
                                 :default-connect-timeout-ms DEFAULT-CONNECT-TIMEOUT-MS}
                                model context options ?on-chunk))

(fn response->assistant [model resp]
  (if resp.error
      (do
        (log.error (.. "http transport failed: " resp.error))
        (types.assistant-error API PROVIDER model resp.error))
      (let [raw resp.body
            (decoded? value) (pcall json.decode raw)]
        (if (not decoded?)
            (do
              (log.error (.. "json decode failed: " (tostring value) " body="
                             raw))
              (types.assistant-error API PROVIDER model value))
            (if (or (< resp.status 200) (>= resp.status 300))
                (do
                  (log.error (.. "http " resp.status ": " raw))
                  (types.assistant-error API PROVIDER model
                                         (.. "HTTP " resp.status ": " raw)))
                (parse-response value model))))))

(fn decode-partial-json [s]
  (if (or (= s nil) (= s ""))
      {}
      (let [(ok? value) (pcall json.decode s)]
        (if ok? value (do
                        (log.warn (.. "anthropic_messages: bad streamed tool args JSON: "
                                      (tostring value)))
                        {})))))

(fn usage-from-anthropic [usage]
  (let [u (or usage {})]
    {:input (or u.input_tokens 0)
     :output (or u.output_tokens 0)
     :cache-read (or u.cache_read_input_tokens 0)
     :cache-write (or u.cache_creation_input_tokens 0)
     :total-tokens (+ (or u.input_tokens 0) (or u.output_tokens 0))}))

(fn merge-usage! [state usage]
  (when usage
    (let [u (usage-from-anthropic usage)]
      ;; Streaming `message_delta.usage` often contains only output_tokens.
      ;; Preserve input/cache counts from message_start when omitted later.
      (when (> u.input 0) (set state.usage.input u.input))
      (when (> u.output 0) (set state.usage.output u.output))
      (when (> u.cache-read 0) (set state.usage.cache-read u.cache-read))
      (when (> u.cache-write 0) (set state.usage.cache-write u.cache-write))
      (set state.usage.total-tokens
           (+ (or state.usage.input 0) (or state.usage.output 0))))))

(fn new-stream-state [model]
  {:model model
   :content []
   :blocks {}
   :usage {:input 0 :output 0 :cache-read 0 :cache-write 0 :total-tokens 0}
   :stop-reason :stop
   :error-message nil
   ;; True once a terminal signal (message_stop, a message_delta carrying a
   ;; stop_reason, or a top-level error) is seen. A 200 stream that closes
   ;; without one is incomplete, not an empty :stop success.
   :saw-terminal? false})

(fn content-index-for-wire-index [wire-index]
  (+ (or wire-index 0) 1))

(fn start-stream-block! [state ev emit]
  (let [wire-index (or ev.index 0)
        idx (content-index-for-wire-index wire-index)
        b ev.content_block]
    (if (= (?. b :type) :text)
        (let [block (types.text-block (or b.text ""))]
          (table.insert state.content block)
          (tset state.blocks wire-index block)
          (when emit (emit {:type :text-start :content-index idx}))
          (when (not= block.text "")
            (when emit
              (emit {:type :text-delta :content-index idx :delta block.text}))))
        (= (?. b :type) :thinking)
        (let [block (types.thinking-block {:thinking (or b.thinking "")
                                           :thinking-signature b.signature
                                           :redacted false})]
          (table.insert state.content block)
          (tset state.blocks wire-index block)
          (when emit (emit {:type :thinking-start :content-index idx}))
          (when (not= block.thinking "")
            (when emit
              (emit {:type :thinking-delta
                     :content-index idx
                     :delta block.thinking}))))
        (= (?. b :type) :tool_use)
        (let [block (types.tool-call-block b.id b.name (or b.input {}))]
          (set block.partial-json "")
          (table.insert state.content block)
          (tset state.blocks wire-index block)
          (when emit (emit {:type :tool-call-start :content-index idx})))
        nil)))

(fn delta-stream-block! [state ev emit]
  (let [wire-index (or ev.index 0)
        idx (content-index-for-wire-index wire-index)
        block (. state.blocks wire-index)
        d ev.delta]
    (when (and block d)
      (if (and (= block.type :text) (= d.type :text_delta))
          (do
            (stream-chunks.append! block :text :text-chunks (or d.text ""))
            (when emit
              (emit {:type :text-delta
                     :content-index idx
                     :delta (or d.text "")})))
          (and (= block.type :thinking) (= d.type :thinking_delta))
          (do
            (stream-chunks.append! block :thinking :thinking-chunks
                                   (or d.thinking ""))
            (when emit
              (emit {:type :thinking-delta
                     :content-index idx
                     :delta (or d.thinking "")})))
          (and (= block.type :thinking) (= d.type :signature_delta))
          (set block.thinking-signature d.signature)
          (and (= block.type :tool-call) (= d.type :input_json_delta))
          (let [chunk (or d.partial_json "")]
            (stream-chunks.append! block :partial-json :partial-json-chunks
                                   chunk)
            (when emit
              (emit {:type :tool-call-delta :content-index idx :delta chunk})))
          nil))))

(fn stop-stream-block! [state ev emit]
  (let [wire-index (or ev.index 0)
        idx (content-index-for-wire-index wire-index)
        block (. state.blocks wire-index)]
    (when block
      (if (= block.type :text)
          (let [text (stream-chunks.materialize! block :text :text-chunks)]
            (when emit
              (emit {:type :text-end :content-index idx :content text})))
          (= block.type :thinking)
          (let [thinking (stream-chunks.materialize! block :thinking
                                                     :thinking-chunks)]
            (when emit
              (emit {:type :thinking-end :content-index idx :content thinking})))
          (= block.type :tool-call)
          (do
            (let [partial-json (stream-chunks.materialize! block :partial-json
                                                           :partial-json-chunks)]
              (when (not= partial-json "")
                (set block.arguments (decode-partial-json partial-json))))
            (set block.partial-json nil)
            (when emit
              (emit {:type :tool-call-end :content-index idx :tool-call block})))))))

(fn process-stream-event! [state ev emit]
  "Consume one decoded Anthropic Messages stream event table."
  (let [etype ev.type]
    (if (= etype :message_start)
        (merge-usage! state (?. ev :message :usage))
        (= etype :content_block_start)
        (start-stream-block! state ev emit)
        (= etype :content_block_delta)
        (delta-stream-block! state ev emit)
        (= etype :content_block_stop)
        (stop-stream-block! state ev emit)
        (= etype :message_delta)
        (do
          (merge-usage! state ev.usage)
          (when (?. ev :delta :stop_reason)
            (set state.saw-terminal? true)
            (let [(stop err) (map-stop-reason ev.delta.stop_reason)]
              (set state.stop-reason stop)
              (set state.error-message err))))
        (= etype :message_stop)
        (set state.saw-terminal? true)
        (= etype :error)
        (do
          (set state.saw-terminal? true)
          (set state.stop-reason :error)
          (set state.error-message
               (or (?. ev :error :message) (?. ev :error :type)
                   "Anthropic stream error")))
        nil))
  state)

;; @doc fen.extensions.provider_anthropic.anthropic_messages.finalize-stream-state
;; kind: function
;; signature: (finalize-stream-state state emit) -> AssistantMessage
;; summary: Finalize Anthropic streaming state into a canonical assistant message and emit the terminal done/error event.
;; tags: provider anthropic streaming
(fn finalize-stream-state [state emit]
  (streaming.finalize-stream-state {:api API
                                    :provider PROVIDER
                                    :state state
                                    :emit emit}))

(fn make-stream-pipeline [model on-event]
  "Build a fresh (state parser parser-error) tuple for one streaming POST.
   The parser feeds decoded SSE frames into process-stream-event! and
   captures JSON-decode failures into parser-error.message."
  (streaming.make-stream-pipeline {:model model
                                   :on-event on-event
                                   :new-state new-stream-state
                                   :process-event process-stream-event!}))

(fn finalize-stream [state parser parser-error model resp on-event]
  "Shared post-request handling for the streaming pipeline."
  (streaming.finalize-stream {:api API
                              :provider PROVIDER
                              :model model
                              :state state
                              :parser parser
                              :parser-error parser-error
                              :resp resp
                              :on-event on-event
                              :finalize-state finalize-stream-state
                              :incomplete-log-prefix "anthropic"}))

(fn complete [model context options ?on-event ?yield-fn]
  "Single entry. Routes by ?on-event / ?yield-fn:
     - `?on-event` set → native streaming pipeline (typed SSE), driving
       the transport cooperatively when ?yield-fn is given, blocking
       otherwise.
     - `?on-event` nil → non-streaming POST. Cooperative when ?yield-fn is
       given, blocking otherwise.
   Returns a canonical AssistantMessage in every case; on invalid thinking
   options, transport, or HTTP failure the message has stop-reason :error
   with error-message set."
  (let [(ok? err) (pcall thinking-config model options)]
    (if ok?
        (streaming.complete {:provider PROVIDER
                             :model model
                             :context context
                             :options options
                             :on-event ?on-event
                             :yield-fn ?yield-fn
                             :build-request-opts build-request-opts
                             :make-stream-pipeline make-stream-pipeline
                             :finalize-stream finalize-stream
                             :response->assistant response->assistant})
        (let [asst (types.assistant-error API PROVIDER model err)]
          (when ?on-event
            (?on-event {:type :start})
            (?on-event {:type :error :message asst}))
          asst))))

;; @doc fen.extensions.provider_anthropic.anthropic_messages.api
;; kind: data
;; signature: keyword
;; summary: Provider API family keyword used by registry metadata for the Anthropic Messages adapter.
;; tags: provider anthropic metadata
;; @doc fen.extensions.provider_anthropic.anthropic_messages.provider
;; kind: data
;; signature: keyword
;; summary: Provider owner keyword used on canonical assistant messages emitted by the Anthropic adapter.
;; tags: provider anthropic metadata
;; @doc fen.extensions.provider_anthropic.anthropic_messages.default-base-url
;; kind: data
;; signature: string
;; summary: Default Anthropic Messages endpoint used when provider options do not override base-url.
;; tags: provider anthropic metadata
;; @doc fen.extensions.provider_anthropic.anthropic_messages.default-version
;; kind: data
;; signature: string
;; summary: Default anthropic-version header sent with Messages API requests.
;; tags: provider anthropic metadata
{:api API
 :provider PROVIDER
 :default-base-url DEFAULT-BASE-URL
 :default-version DEFAULT-VERSION
 : convert-messages
 : convert-tools
 : map-stop-reason
 : parse-response
 : process-stream-event!
 : new-stream-state
 : finalize-stream-state
 : finalize-stream
 : build-body
 : thinking-config
 : list-models
 : complete}

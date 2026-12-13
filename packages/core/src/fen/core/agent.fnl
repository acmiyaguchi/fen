;; Agent loop over canonical messages; wire shaping/auth/transport live in providers.

(local llm (require :fen.core.llm))
(local tools-mod (require :fen.core.tools))
(local types (require :fen.core.types))
(local log (require :fen.util.log))
(local text-util (require :fen.util.text))
(local token-util (require :fen.util.tokens))
(local clock (require :fen.util.clock))
(local coroutines (require :fen.util.coroutines))
(local protect (require :fen.util.protect))
(local sort (require :fen.util.sort))
(local session-backend (require :fen.core.extensions.register.session_backend))

;; @doc fen.core.agent.SAFETY-CAP
;; kind: constant
;; signature: number
;; summary: Hard ceiling on tool-call iterations per step. Bump if a real workflow needs more, don't remove.
;; tags: agent loop limits
(local SAFETY-CAP 1000)
(local DEFAULT-PARALLEL-TOOL-CAP 4)

;; Unique table sentinel so a cancellation error can't collide with downstream error values.
(local CANCEL-MARKER {:type :cancel-marker})

(fn in-coroutine? []
  "True when we're running inside a coroutine, false on the main thread.
   Lua 5.4: `coroutine.running` returns (thread, is-main?); `protect.running`
   keeps that logical across protected calls. The agent loop
   uses this to decide whether to thread a yield-fn through providers and
   tools; non-coop callers never yield."
  (let [(_co main?) (protect.running)]
    (not main?)))

(fn make-yield [cancel-fn]
  "Returns a yield function: plain `coroutine.yield` if no cancel-fn was
   given; otherwise yields then raises CANCEL-MARKER when cancel-fn returns
   truthy. Provider coop transports receive this same function as their
   yield-fn so cancellation propagates through HTTP."
  (if cancel-fn
      (fn []
        (coroutine.yield)
        (when (cancel-fn) (error CANCEL-MARKER)))
      (fn [] (coroutine.yield))))

;; @doc fen.core.agent.make-agent
;; kind: function
;; signature: (make-agent {:provider-name :model :system :tools :api-key :on-event :max-tokens :convert-to-llm :user-content :provider-options}) -> Agent
;; summary: Construct an Agent record with empty messages, ready for repeated step calls. :api-key and :max-tokens are auto-injected into provider-options. :convert-to-llm projects custom AgentMessages onto canonical Messages before each provider call. :user-content `(fn [line ?yield-fn] content)` turns each user line (the step's prompt, injected steering and follow-up lines) into UserMessage content, a string or [TextContent|ImageContent]; the default keeps the line as is. Hosts use it to attach images; core does no filesystem I/O.
;; tags: agent loop
(fn make-agent [opts]
  (let [provider-name (or (. opts :provider-name) (. opts :provider-api))
        model (. opts :model)
        system (. opts :system)
        tools (. opts :tools)
        api-key (. opts :api-key)
        on-event (. opts :on-event)
        max-tokens (. opts :max-tokens)
        convert-to-llm (. opts :convert-to-llm)
        user-content (. opts :user-content)
        provider-options (. opts :provider-options)
        get-steering (. opts :get-steering)
        get-follow-up (. opts :get-follow-up)
        tool-context (. opts :tool-context)
        thinking-status (. opts :thinking-status)
        tool-list (or tools [])]
    {:provider-name (or provider-name :openai)
     : model
     : thinking-status
     : api-key
     :system-prompt system
     :messages []
     ;; Full executable registry; provider contexts see only visible/activated tools.
     :tools tool-list
     :tool-restriction opts.tool-restriction
     :active-tool-names (or opts.active-tool-names {})
     :max-tokens (or max-tokens 16384)
     :on-event (or on-event (fn [_] nil))
     ;; Seam for custom AgentMessage projections; default identity.
     :convert-to-llm (or convert-to-llm (fn [msgs] msgs))
     ;; Seam for host-built user content (image references); default keeps the line.
     :user-content (or user-content (fn [line] line))
     ;; Queue callbacks return raw user lines; wrapped as UserMessages at safe injection boundaries.
     :get-steering (or get-steering (fn [] []))
     :get-follow-up (or get-follow-up (fn [] []))
     :tool-context (or tool-context (fn [_agent] {}))
     ;; Passed verbatim into provider complete options; :api-key/:max-tokens injected automatically.
     :provider-options (or provider-options {})}))

(fn build-options [agent ?tool-choice]
  (let [opts {:api-key agent.api-key :max-tokens agent.max-tokens}]
    (each [k v (pairs agent.provider-options)]
      (tset opts k v))
    ;; Tool policy is per-step only, so the request always matches what the loop enforces.
    (set opts.tool-choice ?tool-choice)
    ;; Resolve session id at call time: /new and /continue rotate it mid-process; a stable
    ;; prompt-cache-key keeps OpenAI prompt caching sticky. Never override a caller-supplied value.
    (when (= opts.prompt-cache-key nil)
      (let [info (session-backend.info)
            id (and info info.id)]
        (when id (set opts.prompt-cache-key id))))
    opts))

(fn emit [agent ev] (agent.on-event ev))

(fn append-message! [agent message]
  "Append one canonical message and emit the lifecycle append event."
  (table.insert agent.messages message)
  (let [index (length agent.messages)]
    (token-util.note-message-appended! agent message index)
    (emit agent {:type :message-appended :message message :agent agent : index}))
  message)

(fn context-message? [m]
  "Errored assistant turns are recorded in the session (for debugging and
   replay tooling) but excluded from provider context. Their `[error] ...`
   text — and any partial, possibly-malformed content left by a failed or
   aborted stream — only pollutes later turns, and re-sending malformed
   partial content is exactly the poison-pill that wedges a session into
   repeated provider 4xx. The agent loop stops on `:error` without running
   tools, so dropping the whole turn never orphans a tool-call/result pair.
   The empty `:aborted` marker a cancelled step appends is dropped too:
   providers such as Anthropic reject an assistant message with no content."
  (not (and (= m.role :assistant)
            (or (= m.stop-reason :error)
                (and (= m.stop-reason :aborted)
                     (= 0 (length (or m.content []))))))))

(fn tool-visible? [agent tool]
  (or (not= tool.exposure :search)
      (= true (. (or agent.active-tool-names {}) (tostring tool.name)))))

(fn visible-tools [agent]
  "Visible tools for provider context: always-visible tools (exposure != :search)
   come first in their stable agent.tools order, followed by dynamically
   activated :search tools sorted deterministically by tool name (equal names
   keep agent.tools order) so tool prefixes never shuffle across turns,
   reloads, or hosts."
  (let [always []
        search-tools []]
    (each [_ tool (ipairs (or agent.tools []))]
      (if (not= tool.exposure :search)
          (table.insert always tool)
          (when (= true
                   (. (or agent.active-tool-names {}) (tostring tool.name)))
            (table.insert search-tools tool))))
    (sort.stable! search-tools #(< (tostring $1.name) (tostring $2.name)))
    (each [_ tool (ipairs search-tools)]
      (table.insert always tool))
    always))

(fn build-context [agent]
  (let [msgs []]
    (each [_ m (ipairs agent.messages)]
      (when (context-message? m) (table.insert msgs m)))
    {:system-prompt agent.system-prompt
     :messages (agent.convert-to-llm msgs)
     :tools (tools-mod.descriptors (visible-tools agent))}))

(fn user-message [agent line]
  "Build the UserMessage for one raw user line through the agent's
   :user-content hook. In cooperative mode the hook may yield (large image
   encoding); a plain yield, so a cancel is seen at the loop's next checked
   yield rather than losing a line that has already left its queue. A
   hook that raises keeps the line as typed, so it is never lost."
  (types.user-message (if (= (type line) :string)
                          (let [(ok? content) (pcall agent.user-content line
                                                     (when (in-coroutine?)
                                                       coroutine.yield))]
                            (if ok? content
                                (do
                                  (log.warn (.. "agent: user-content hook failed: "
                                                (tostring content)))
                                  line)))
                          line)))

(fn inject-user-lines! [agent lines event-type]
  "Append queued raw user lines as canonical messages and emit an event for
   the live UI. A line is a string or a mailbox item {:text :tag}; the tag
   rides on the event. Empty/nil callback returns are fine. Returns the
   number of lines injected."
  (var n 0)
  (each [_ entry (ipairs (or lines []))]
    (let [line (if (= (type entry) :table) entry.text entry)
          tag (when (= (type entry) :table) entry.tag)]
      (when (and line (not= line ""))
        (append-message! agent (user-message agent line))
        (emit agent {:type event-type :text line : tag})
        (set n (+ n 1)))))
  n)

(fn inject-after-natural-stop! [agent]
  "Poll queues when the agent would otherwise stop. Steering wins over
   follow-up, matching pi-mono: a steering message typed while the assistant is
   responding should run before any follow-up messages. Returns true only when
   a line was actually appended (#608): a drained list of empty lines appends
   nothing, so continuing would send a request that ends on the assistant's
   own reply. Follow-ups are polled when steering appended nothing."
  (or (> (inject-user-lines! agent (agent.get-steering) :steering-injected) 0)
      (> (inject-user-lines! agent (agent.get-follow-up) :follow-up-injected) 0)))

(fn visible-assistant-block? [block]
  (or (and (= block.type :text) (= (type block.text) :string)
           (not= block.text ""))
      (and (= block.type :thinking) (= (type block.thinking) :string)
           (not= block.thinking ""))))

(fn emit-assistant-display [agent asst final?]
  "Emit assistant text/thinking transcript events in content-block order.
   Thinking events are visible rows like pi-mono's assistant message renderer;
   `final?` marks the last visible block as turn-completing. Returns true when
   at least one visible block was emitted."
  (var last-visible nil)
  (each [i block (ipairs (or asst.content []))]
    (when (visible-assistant-block? block)
      (set last-visible i)))
  (var emitted? false)
  (each [i block (ipairs (or asst.content []))]
    (when (visible-assistant-block? block)
      (set emitted? true)
      (if (= block.type :thinking)
          (emit agent {:type :assistant-thinking
                       :text block.thinking
                       :final? (and final? (= i last-visible))
                       :spacer-after? (< i last-visible)})
          (= block.type :text)
          (emit agent
                {:type :assistant-text
                 :text block.text
                 :final? (and final? (= i last-visible))}))))
  emitted?)

(fn assistant-tool-calls [msg]
  "Return tool-call content blocks without depending on a reloadable accessor.
   This keeps the agent loop robust when fen.core.types has been hot-reloaded
   across versions with slightly different helper exports."
  (let [out []]
    (each [_ block (ipairs (or msg.content []))]
      (when (= block.type :tool-call)
        (table.insert out block)))
    out))

(fn safe-tool-text [s]
  (. (text-util.scrub-tool-text (tostring (or s ""))) :text))

(fn synthetic-tool-result [tc message ?details]
  "Build a tool-result message for a tool call that did not return normally.
   This keeps provider history valid: APIs like OpenAI Responses reject any
   prior function_call that is missing a matching function_call_output."
  (types.tool-result-message {:tool-call-id tc.id
                              :tool-name tc.name
                              :content [(types.text-block (safe-tool-text message))]
                              :is-error? true
                              :details ?details}))

(fn emit-tool-call! [agent tc]
  "Emit the :tool-call event for `tc` and record it in the newest assistant's
   emitted set, so the close-turn boundary never announces a call twice."
  (when agent.emitted-tool-calls
    (tset agent.emitted-tool-calls tc true))
  (emit agent {:type :tool-call
               :name tc.name
               :arguments tc.arguments
               :id tc.id}))

(fn append-synthetic-tool-result! [agent tc message ?emit-call?]
  (when ?emit-call?
    (emit-tool-call! agent tc))
  (let [msg (synthetic-tool-result tc message {:synthetic? true})
        result {:content msg.content :is-error? true :details msg.details}]
    (append-message! agent msg)
    (emit agent {:type :tool-result
                 :name tc.name
                 :id tc.id
                 :duration-seconds 0
                 :result result})
    msg))

(local CANCELLED-RESULT "[cancelled] tool call cancelled before completion")

(fn open-tool-calls [agent]
  "Tool calls of the newest provider-visible assistant that no later
   tool-result answers, in call order. Matching is by call id, counted, so a
   result answers one call however the results were ordered. Only the
   assistant of the current exchange counts: a user message after it means
   its calls were settled (or belong to history the boundary must not touch)."
  (let [msgs (or agent.messages [])
        answered {}]
    (var asst nil)
    (var stop? false)
    (for [i (length msgs) 1 -1 &until (or asst stop?)]
      (let [m (. msgs i)]
        (if (= m.role :tool-result)
            (let [key (tostring m.tool-call-id)]
              (tset answered key (+ 1 (or (. answered key) 0))))
            (= m.role :user)
            (set stop? true)
            (and (= m.role :assistant) (context-message? m))
            (set asst m))))
    (let [open []]
      (when asst
        (each [_ tc (ipairs (assistant-tool-calls asst))]
          (let [key (tostring tc.id)
                n (or (. answered key) 0)]
            (if (> n 0)
                (tset answered key (- n 1))
                (table.insert open tc)))))
      open)))

(fn close-open-calls! [agent message]
  "The close-turn boundary's pairing (#668): answer every call the newest
   assistant left open with a synthetic error result, in call order. A call
   whose :tool-call event never went out gets one first, so tool events keep
   mirroring the result messages. Returns the number of calls paired."
  (let [open (open-tool-calls agent)
        emitted (or agent.emitted-tool-calls {})]
    (each [_ tc (ipairs open)]
      (append-synthetic-tool-result! agent tc message (not (. emitted tc))))
    (length open)))

(fn edit-tool-call? [tc]
  (= (tostring tc.name) "edit"))

(fn append-unique! [xs seen v]
  (let [key (tostring v)]
    (when (and (or (= (type v) :string) (= (type v) :number)) (not= key "")
               (not (. seen key)))
      (tset seen key true)
      (table.insert xs key))))

(fn edit-call-paths [tc]
  "Return every file path targeted by an edit tool call, deduped per call.
   Reads raw model arguments before schema validation, so any shape is
   tolerated (#607): malformed arguments yield no paths here and fail in the
   edit tool's own validation as an ordinary tool error."
  (let [args (if (= (type tc.arguments) :table) tc.arguments {})
        files (if (= (type args.files) :table) args.files [])
        paths []
        seen {}]
    (when (edit-tool-call? tc)
      (append-unique! paths seen args.path)
      (each [_ f (ipairs files)]
        (when (= (type f) :table)
          (append-unique! paths seen f.path))))
    paths))

(fn same-turn-edit-conflicts [tool-calls]
  "Detect edit calls in one assistant turn that target the same file.
   Separate same-file edit calls would otherwise mutate sequentially and
   validate against different snapshots. Force a retry as one batched edit so
   the edit tool's normal all-or-nothing validation applies."
  (let [path-indices {}]
    (each [i tc (ipairs tool-calls)]
      (each [_ path (ipairs (edit-call-paths tc))]
        (when (not (. path-indices path))
          (tset path-indices path []))
        (table.insert (. path-indices path) i)))
    (let [conflict-paths-by-index {}]
      (each [path indices (pairs path-indices)]
        (when (> (length indices) 1)
          (each [_ i (ipairs indices)]
            (when (not (. conflict-paths-by-index i))
              (tset conflict-paths-by-index i []))
            (table.insert (. conflict-paths-by-index i) path))))
      (let [reasons {}]
        (each [i paths (pairs conflict-paths-by-index)]
          (tset reasons i
                (.. "error: multiple edit calls in the same assistant turn target "
                    (table.concat paths ", ")
                    ". Retry with a single batched edit call containing all non-overlapping edits for each file.")))
        reasons))))

(fn tool-context [agent]
  (let [base {:agent agent}
        extra (agent.tool-context agent)]
    (each [k v (pairs (or extra {}))]
      (tset base k v))
    base))

(fn find-tool-record [reg name]
  (var found nil)
  (each [_ t (ipairs (or reg []))]
    (when (and (= found nil) (= (tostring t.name) (tostring name)))
      (set found t)))
  found)

(fn tool-parallel-cap [tool]
  (let [raw (or (?. tool :parallel-cap) DEFAULT-PARALLEL-TOOL-CAP)
        cap (tonumber raw)]
    (if (and cap (> cap 0))
        (math.floor cap)
        DEFAULT-PARALLEL-TOOL-CAP)))

(fn parallel-safe-tool-call? [agent tc edit-conflicts i ?yield!]
  "Only cooperative callers can benefit from parallel-safe tools: the scheduler
   relies on each tool's yield callback to multiplex child work. A tool must
   explicitly opt in with internal metadata; provider descriptors strip this."
  (let [tool (find-tool-record agent.tools tc.name)]
    (and ?yield! (not (. edit-conflicts i)) tool (?. tool :parallel-safe?))))

(fn append-tool-output! [agent tc out]
  (append-message! agent out.message)
  (emit agent {:type :tool-result
               :name tc.name
               :id tc.id
               :duration-seconds out.duration-seconds
               :result out.result}))

(fn append-tool-failure! [agent tc err emitted?]
  (append-synthetic-tool-result! agent tc
                                 (.. "error: tool " (tostring tc.name)
                                     " failed: " (tostring err))
                                 (not emitted?)))

(fn run-serial-tool-call [agent tc edit-conflict ?yield!]
  "Run one serial tool call and append its result. A cancel at a yield, or
   inside the tool, just unwinds: `step`'s close-turn boundary pairs every
   call still open. A tool's own error is an ordinary error result."
  (emit-tool-call! agent tc)
  (when ?yield! (?yield!))
  (if edit-conflict
      (append-synthetic-tool-result! agent tc edit-conflict false)
      (let [(ok? out-or-err) (pcall tools-mod.execute-call agent.tools tc
                                    (tool-context agent) ?yield!)]
        (if ok?
            (do
              (append-tool-output! agent tc out-or-err)
              (when ?yield! (?yield!)))
            (= out-or-err CANCEL-MARKER)
            (error CANCEL-MARKER)
            (append-tool-failure! agent tc out-or-err true)))))

(fn batch-parallel-cap [agent tasks]
  ;; Mixed batches use the most conservative cap so no tool exceeds its own resource limit.
  (var cap nil)
  (each [_ task (ipairs tasks)]
    (let [tool (find-tool-record agent.tools task.tc.name)
          c (tool-parallel-cap tool)]
      (set cap (if cap (math.min cap c) c))))
  (or cap DEFAULT-PARALLEL-TOOL-CAP))

(fn run-parallel-tool-batch [agent tasks ?yield!]
  "Run a consecutive batch of explicitly parallel-safe tool calls. Results are
   appended after the batch in original order, regardless of completion order;
   on cancel or error, finished children keep their results and the rest of the
   batch is answered, still in call order. Raises any error or cancel observed."
  (let [ctx (tool-context agent)
        cap (batch-parallel-cap agent tasks)
        n (length tasks)]
    (var next-index 1)
    (var active 0)
    (var completed 0)
    (var unwound-err nil)

    (fn mark-done! [task]
      (when (not task.done?)
        (set task.done? true)
        (set active (- active 1))
        (set completed (+ completed 1))))

    (fn child-yield [task]
      (when task.cancel? (error CANCEL-MARKER))
      (coroutine.yield)
      (when task.cancel? (error CANCEL-MARKER)))

    (fn resume-task! [task]
      (when (and task.co (not task.done?))
        (let [(ok? out-or-err) (coroutine.resume task.co)]
          (when (or (not ok?) (= (coroutine.status task.co) :dead))
            (mark-done! task)
            (if ok?
                (set task.out out-or-err)
                (= out-or-err CANCEL-MARKER)
                (do
                  (set task.cancelled? true)
                  (set unwound-err (or unwound-err CANCEL-MARKER)))
                (set task.error out-or-err))))))

    (fn launch-task! [task]
      (set task.emitted? true)
      (emit-tool-call! agent task.tc)
      (set task.co
           (coroutines.create (fn []
                                (tools-mod.execute-call agent.tools task.tc ctx
                                                        #(child-yield task)))))
      (set active (+ active 1))
      (resume-task! task))

    (fn cancel-active! []
      ;; Each live child throws from its next yield, then one resume runs its cleanup;
      ;; parallel-safe tools must release resources synchronously after observing cancel.
      ;; Only a finished child produces a result; one that yields again is abandoned
      ;; as cancelled, so its yielded value never becomes task.out.
      (each [_ task (ipairs tasks)]
        (when (and task.co (not task.done?))
          (set task.cancel? true)))
      (each [_ task (ipairs tasks)]
        (when (and task.co (not task.done?))
          (resume-task! task)
          (when (not task.done?)
            (set task.cancelled? true)))))

    (while (and (< completed n) (not unwound-err))
      (while (and (< active cap) (<= next-index n) (not unwound-err))
        (launch-task! (. tasks next-index))
        (set next-index (+ next-index 1)))
      (when (and (< completed n) (not unwound-err))
        (each [_ task (ipairs tasks)]
          (resume-task! task))
        (when (and (< completed n) (not unwound-err))
          (let [(ok? thrown) (pcall ?yield!)]
            (when (not ok?)
              (set unwound-err thrown))))))
    (when unwound-err
      (cancel-active!))
    (var last-finished 0)
    (for [i 1 n]
      (let [task (. tasks i)]
        (when (or task.out task.error (and task.done? (not task.cancelled?)))
          (set last-finished i))))
    (for [i 1 last-finished]
      (let [task (. tasks i)]
        (if task.out
            (append-tool-output! agent task.tc task.out)
            task.error
            (append-tool-failure! agent task.tc task.error task.emitted?)
            (and task.done? (not task.cancelled?))
            (append-tool-failure! agent task.tc "tool returned nil"
                                  task.emitted?)
            (= unwound-err CANCEL-MARKER)
            (append-synthetic-tool-result! agent task.tc CANCELLED-RESULT
                                           (not task.emitted?))
            (append-synthetic-tool-result! agent task.tc
                                           (.. "error: tool call interrupted: "
                                               (text-util.first-line (tostring unwound-err)))
                                           (not task.emitted?)))))
    (when unwound-err
      (error unwound-err 0))))

(fn run-tool-calls [agent tool-calls ?yield!]
  "Execute the tool-call blocks of the latest assistant turn; append a
   canonical ToolResultMessage for each. Pass ?yield! for cooperative mode:
   yields between each tool and forwards yield-fn into the tool's
   `:execute` so a coop-aware tool can yield while waiting on its own I/O.
   Explicitly parallel-safe tools may run concurrently in capped batches;
   all other tools remain serial. A tool's failure appends an error result; a
   cancel (or any other unwind) just stops here, and `step`'s close-turn
   boundary pairs every call still open, so history stays provider-valid."
  (let [edit-conflicts (same-turn-edit-conflicts tool-calls)]
    (var i 1)
    (while (<= i (length tool-calls))
      (let [tc (. tool-calls i)]
        (if (parallel-safe-tool-call? agent tc edit-conflicts i ?yield!)
            (let [tasks []]
              (var j i)
              (while (and (<= j (length tool-calls))
                          (parallel-safe-tool-call? agent (. tool-calls j)
                                                    edit-conflicts j ?yield!))
                (table.insert tasks {:tc (. tool-calls j)})
                (set j (+ j 1)))
              (run-parallel-tool-batch agent tasks ?yield!)
              (set i j))
            (do
              (run-serial-tool-call agent tc (. edit-conflicts i) ?yield!)
              (set i (+ i 1))))))))

(local TOOL-CHOICE-NONE-RESULT
       "error: tool calls are disabled for this turn; answer in text without calling tools.")

(fn refuse-tool-calls! [agent tool-calls]
  "Under `:tool-choice :none`, pair every tool call that arrives anyway with a
   synthetic error result instead of executing it, so history stays valid."
  (each [_ tc (ipairs tool-calls)]
    (append-synthetic-tool-result! agent tc TOOL-CHOICE-NONE-RESULT true)))

(fn make-provider-stream-handler [agent state]
  "Translate provider stream events into lightweight agent/TUI delta events.
   The final canonical AssistantMessage still arrives from the provider return
   value and is appended exactly once by step-loop."
  (fn [ev]
    (if (= ev.type :text-delta)
        (when (and ev.delta (not= ev.delta ""))
          (set state.visible? true)
          (emit agent {:type :assistant-text-delta
                       :content-index ev.content-index
                       :delta ev.delta}))
        ;; Activity with no content block: retries and server-executed (hosted) tools.
        (or (= ev.type :provider-retry) (= ev.type :hosted-tool))
        (emit agent ev)
        (= ev.type :thinking-delta)
        (when (and ev.delta (not= ev.delta ""))
          (set state.visible? true)
          (emit agent {:type :assistant-thinking-delta
                       :content-index ev.content-index
                       :delta ev.delta}))
        nil)))

(fn finish-stream-display [agent state final?]
  (when (and state state.visible? (not state.closed?))
    (set state.closed? true)
    (emit agent {:type :assistant-stream-end :final? final?})))

(fn complete-once [agent context opts ?yield!]
  "Single dispatch through `llm.complete`. In cooperative mode (?yield!
   present) we pass an on-stream handler and yield-fn; the dispatcher
   prefers the provider's native streaming, falls back through coop and
   blocking, and synthesizes block events when needed. The returned
   stream-state lets step-loop tell whether visible content arrived through
   the stream so it can pick the right end-of-turn presentation."
  (if (not ?yield!)
      (do
        (set agent.stream-state nil)
        (values (llm.complete agent.provider-name agent.model context opts) nil))
      (let [stream-state {:visible? false :closed? false}
            on-stream (make-provider-stream-handler agent stream-state)]
        (set agent.stream-state stream-state)
        (let [asst (llm.complete agent.provider-name agent.model context opts
                                 on-stream ?yield!)]
          (values asst stream-state)))))

(fn complete-messages [agent messages ?model ?opts ?on-event ?yield-fn]
  "Run one provider completion against explicit canonical messages and no
   tools. This is an internal helper for first-party extensions that need a
   one-shot model call without adding the helper to the public extension api."
  (let [opts (build-options agent)
        context {:system-prompt agent.system-prompt
                 :messages (agent.convert-to-llm (or messages []))
                 :tools []}]
    (each [k v (pairs (or ?opts {}))]
      (tset opts k v))
    (llm.complete agent.provider-name (or ?model agent.model) context opts
                  ?on-event ?yield-fn)))

(fn tool-turn? [asst]
  "Dispatch on content, not on the stop label (#606, pi-mono's rule): a reply
   that is neither an error nor aborted and carries tool calls takes the tool
   path, even when it stopped on `:length` or an incomplete status."
  (and (not= asst.stop-reason :error) (not= asst.stop-reason :aborted)
       (> (length (assistant-tool-calls asst)) 0)))

(fn fail-step [agent err-text]
  "Announce an error exit on the bus; returns the step's `[error] ...` text."
  (emit agent {:type :error :error err-text})
  (.. "[error] " err-text))

(fn step-loop [agent ?yield! ?tool-choice]
  "Shared body of `step`. ?yield! nil = blocking mode (no yields, plain
   llm.complete, blocking tool execute). ?yield! present = cooperative
   mode (yields between phases, threads on-stream + yield-fn into
   `llm.complete` so the dispatcher picks streaming/coop transports, and
   forwards yield-fn into each tool's :execute so coop-aware tools can
   yield).

   `step` always wraps this in a protected call and owns the close-turn boundary:
   any unwind (cancel or crash) leaves pairing to it, so no path here pairs
   calls on the way out.

   `?tool-choice :none` keeps tool definitions in the request but tells the
   provider not to call tools; tool calls that arrive anyway are refused with
   paired error results. The model gets one more turn to answer in text; a
   second refused turn ends the step with an error. Injected steering or
   follow-up input starts a fresh allowance.

   Returns (values text status ?error): status is :ok or :error. Every
   error exit (provider error, second refusal, safety cap) emits `:error`."
  (var done? false)
  (var refused-turns 0)
  (var final nil)
  (var status :ok)
  (var err nil)
  (var safety SAFETY-CAP)

  (fn stop-with-error! [err-text]
    (set err err-text)
    (set status :error)
    (set final (fail-step agent err-text))
    (set done? true))

  (while (and (not done?) (> safety 0))
    (set safety (- safety 1))
    (when (> (inject-user-lines! agent (agent.get-steering) :steering-injected)
             0)
      (set refused-turns 0))
    (emit agent {:type :llm-start
                 :provider agent.provider-name
                 :model agent.model})
    (when ?yield! (?yield!))
    (let [context (build-context agent)
          opts (build-options agent ?tool-choice)
          ;; Monotonic wall-clock around the provider round-trip; persisted into usage.
          t0 (clock.monotonic-ms)
          (asst stream-state) (complete-once agent context opts ?yield!)
          streamed? (and stream-state stream-state.visible?)]
      (when asst.usage
        (set asst.usage.latency-ms (- (clock.monotonic-ms) t0)))
      (emit agent {:type :llm-end :usage asst.usage})
      ;; A fresh emitted set per assistant: the boundary pairs this reply's calls.
      (set agent.emitted-tool-calls {})
      (append-message! agent asst)
      (when ?yield! (?yield!))
      (if (= asst.stop-reason :error)
          (do
            (finish-stream-display agent stream-state false)
            (stop-with-error! (tostring (or asst.error-message "unknown"))))
          (tool-turn? asst)
          (do
            (if streamed?
                (finish-stream-display agent stream-state false)
                (emit-assistant-display agent asst false))
            (if (= ?tool-choice :none)
                (do
                  (refuse-tool-calls! agent (assistant-tool-calls asst))
                  (set refused-turns (+ refused-turns 1))
                  (when (> refused-turns 1)
                    (stop-with-error! "model called tools while tool-choice is none")))
                (run-tool-calls agent (assistant-tool-calls asst) ?yield!)))
          (let [text (types.assistant-text asst)]
            (if streamed?
                (finish-stream-display agent stream-state true)
                (when (not (emit-assistant-display agent asst true))
                  (emit agent {:type :assistant-text :text text})))
            (set final text)
            (set done? true)
            (when (inject-after-natural-stop! agent)
              (set refused-turns 0)
              (set done? false))))))
  (when (not done?)
    ;; The safety cap is an ordinary error exit (#610): announced like the others.
    (log.warn (.. "agent: hit step safety cap (" SAFETY-CAP " turns)"))
    (stop-with-error! "tool-call loop exceeded safety cap"))
  (values final status err))

(fn append-aborted-assistant! [agent]
  (append-message! agent
                   (types.assistant-message {:api agent.provider-name
                                             :provider :agent
                                             :model agent.model
                                             :content []
                                             :stop-reason :aborted})))

(fn close-turn! [agent ok? result status err]
  "The close-turn boundary (#668), run once on every exit from `step-loop`.
   Pairs every call the newest assistant left open (a cancel, a crash, or a
   reply that never reached its tools), appends one `:aborted` assistant and
   emits `:cancelled` on cancel, and records the step's one Outcome in
   `agent.outcome`. Returns the Outcome; a crash re-raises after closing."
  (let [cancelled? (and (not ok?) (= result CANCEL-MARKER))
        crash-text (when (and (not ok?) (not cancelled?))
                     (text-util.first-line (tostring result)))]
    (close-open-calls! agent
                       (if cancelled? CANCELLED-RESULT crash-text
                           (.. "error: tool call interrupted: " crash-text)
                           "error: tool call was not run before the turn ended"))
    (finish-stream-display agent agent.stream-state false)
    (set agent.stream-state nil)
    (if cancelled?
        (do
          (append-aborted-assistant! agent)
          (emit agent {:type :cancelled})
          (set agent.outcome (types.outcome :cancelled "[cancelled]")))
        crash-text
        (do
          (set agent.outcome (types.outcome :error nil crash-text))
          (error result))
        (set agent.outcome (types.outcome status result err)))
    agent.outcome))

(fn step [agent user-msg ?cancel-fn ?step-opts]
  "Run one user turn through the loop. Appends a UserMessage, then iterates
   provider call → tool execution until the assistant stops without tool
   calls or we hit the safety cap. Returns (values text outcome): the final
   visible text (or \"[error] ...\" / \"[cancelled]\") and the step's
   Outcome `{:status :ok|:error|:cancelled :text :error}`, also kept in
   `agent.outcome` for `turn_lifecycle`.

   Cooperative mode auto-detects: if called inside a coroutine the loop
   yields between phases (so the TUI can interleave redraws, resize
   handling, input editing), threads an on-stream handler + yield-fn into
   `llm.complete` (the dispatcher picks the best transport — native
   streaming, coop, or blocking — and synthesizes events when needed),
   and forwards yield-fn into each tool's `:execute`. Called on the main
   thread, the loop runs straight through and tools run blocking.

   Every exit goes through one close-turn boundary: whatever tool calls the
   last assistant left open are answered (by call id) with synthetic error
   results, so history stays provider-valid however the step ended.
   `?cancel-fn` is only meaningful in cooperative mode: every yield checks
   it after resuming. A truthy return preserves messages appended so far,
   pairs open calls as cancelled, appends an assistant message with
   `:stop-reason :aborted`, emits `:cancelled`, and returns \"[cancelled]\".
   Any other error is re-raised after open calls are paired, with
   `agent.outcome` set to `:error`.

   `?step-opts` is `{:tool-choice :auto|:none}` (nil means :auto). With
   `:none` the provider request keeps its tool definitions but forbids tool
   calls for every model turn in this step, and the loop executes none."
  (set agent.outcome nil)
  (let [tool-choice (?. ?step-opts :tool-choice)
        _ (when (and tool-choice (not= tool-choice :auto)
                     (not= tool-choice :none))
            (error (.. "agent.step: unknown :tool-choice "
                       (tostring tool-choice))))
        tool-choice (when (= tool-choice :none) :none)
        coop? (in-coroutine?)
        yield! (when coop? (make-yield ?cancel-fn))]
    (set agent.emitted-tool-calls {})
    (append-message! agent (user-message agent user-msg))
    (let [(ok? result status err) (protect.call #(step-loop agent yield!
                                                            tool-choice)
                                                #(if (= $1 CANCEL-MARKER)
                                                     $1
                                                     (protect.traceback (tostring $1)
                                                                        $2)))
          outcome (close-turn! agent ok? result status err)]
      (values outcome.text outcome))))

{: make-agent : step : SAFETY-CAP : complete-messages}

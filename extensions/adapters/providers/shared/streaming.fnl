;; Shared streaming-provider transport skeleton.
;;
;; Provider adapters keep their wire conversion and event reducers locally, but
;; the retry loop, SSE/parser plumbing, HTTP opts shape, and terminal stream
;; error handling live here.

(local types (require :fen.core.types))
(local json (require :fen.util.json))
(local log (require :fen.util.log))
(local provider-http (require :fen.extensions.provider_shared.response))
(local sse (require :fen.util.http.sse))
(local retry (require :fen.extensions.provider_shared.retry))

(local M {})

(fn call [f ...]
  (if (= (type f) :function)
      (f ...)
      f))

(fn M.event-object? [decoded]
  "True when a decoded SSE payload is a JSON object reducers can index (not
   JSON null, whatever the host's null sentinel is, nor a scalar)."
  (and (= (type decoded) :table) (not (json.null? decoded))))

(fn M.guard-frame [parser-error f ...]
  "Call `(f ...)`, recording a string error (a reducer indexing a malformed
   event shape) as `parser-error.message` instead of raising out of the SSE
   feed/flush, so an HTTP error status decided later still takes precedence.
   Non-string errors (cancellation markers) propagate."
  (let [(ok? err) (pcall f ...)]
    (when (not ok?)
      (if (= (type err) :string)
          (set parser-error.message err)
          (error err 0)))))

(fn default-process-frame [state frame emit parser-error config]
  (when (not parser-error.message)
    (let [data (or frame.data "")]
      (if (and config.done-sentinel (= data config.done-sentinel))
          (set state.saw-terminal? true)
          (not= data "")
          (let [(ok? decoded) (pcall json.decode data)]
            (if (not ok?) (set parser-error.message decoded)
                (not (M.event-object? decoded))
                (set parser-error.message
                     (.. "malformed stream event: " (string.sub data 1 200)))
                (config.process-event state decoded emit)))))))

(fn M.success? [resp]
  "True for a transport success with a 2xx status (after response.normalize)."
  (and resp (not resp.error) resp.status (>= resp.status 200)
       (< resp.status 300) true))

(fn M.make-stream-pipeline [config]
  "Build a fresh (state parser parser-error) tuple.
   config: {:model :new-state :process-event :on-event :done-sentinel
            :process-frame}
   `process-event` owns provider-specific decoded event folding; adapters may
   override frame handling with `process-frame`."
  (let [state (config.new-state config.model)
        parser-error {:message nil}
        process-frame (or config.process-frame default-process-frame)
        parser (sse.new-parser (fn [frame]
                                 (when (not parser-error.message)
                                   (M.guard-frame parser-error process-frame
                                                  state frame config.on-event
                                                  parser-error config))))]
    (values state parser parser-error)))

(fn M.build-request-opts [spec model context options ?on-chunk]
  "Assemble a fen.util.http opts table for a provider POST.
   spec callbacks: :url, :headers, :build-body. The body callback receives
   (model context opts streaming?) and should set provider-specific stream
   fields when streaming? is true."
  (let [opts (or options {})
        streaming? (not= ?on-chunk nil)
        body (spec.build-body model context opts streaming?)]
    {:method :POST
     :url (call spec.url opts streaming?)
     :headers (spec.headers opts streaming?)
     :body (json.encode body)
     :timeout-ms (or opts.timeout-ms spec.default-timeout-ms)
     :connect-timeout-ms (or opts.connect-timeout-ms
                             spec.default-connect-timeout-ms)
     :idle-timeout-ms opts.idle-timeout-ms
     ;; Streaming success builds the result from parsed stream state, never
     ;; resp.body. Non-streaming response parsers need the full body.
     :accumulate-body? (not streaming?)
     :on-chunk ?on-chunk}))

(fn M.finalize-stream-state [config]
  "Shared reducer-state finalization for streaming providers.
   config: {:api :provider :state :emit :finish}. `finish`, when present,
   closes provider-specific in-progress blocks before the canonical assistant
   message is built."
  (let [state config.state
        emit config.emit]
    (when config.finish
      (config.finish state emit))
    (when (and (= state.stop-reason :stop)
               (> (length (types.assistant-tool-calls {:content state.content}))
                  0))
      (set state.stop-reason :tool-use))
    (let [asst (types.assistant-message {:api config.api
                                         :provider config.provider
                                         :model state.model
                                         :content state.content
                                         :usage state.usage
                                         :stop-reason state.stop-reason
                                         :error-message state.error-message})]
      (when emit
        (emit (if (= asst.stop-reason :error)
                  {:type :error :message asst}
                  {:type :done :message asst})))
      asst)))

(fn M.finalize-stream [config]
  "Shared post-request handling for streaming pipelines.
   config: {:api :provider :model :state :parser :parser-error :resp :on-event
            :finalize-state :incomplete-log-prefix}"
  (let [api config.api
        provider config.provider
        model config.model
        state config.state
        parser config.parser
        parser-error config.parser-error
        resp config.resp
        on-event config.on-event]
    ;; Flush a buffered final frame only for a 2xx: a non-2xx body is reported
    ;; as the HTTP error, not parsed.
    (when (M.success? resp)
      (parser.finish))
    (if (and resp resp.error)
        (let [asst (types.assistant-error api provider model resp.error)]
          (when on-event (on-event {:type :error :message asst}))
          asst)
        ;; The HTTP error wins over a parser error: an error body (possibly
        ;; behind a 200 or no status, see response.normalize) was fed to the
        ;; stream parser too.
        (not (M.success? resp))
        (let [body (or (and resp resp.body) "")
              status (or (and resp resp.status) "?")
              asst (types.assistant-error api provider model
                                          (.. "HTTP " status ": " body))]
          (log.error (.. "http " status ": " body))
          (when on-event (on-event {:type :error :message asst}))
          asst)
        (and parser-error (not= parser-error.message nil))
        (let [asst (types.assistant-error api provider model
                                          parser-error.message)]
          (when on-event (on-event {:type :error :message asst}))
          asst)
        (not state.saw-terminal?)
        (let [asst (types.assistant-error api provider model
                                          types.INCOMPLETE-STREAM-MSG)]
          (log.error (.. (or config.incomplete-log-prefix (tostring provider))
                         ": " types.INCOMPLETE-STREAM-MSG))
          (when on-event (on-event {:type :error :message asst}))
          asst)
        (config.finalize-state state on-event))))

(fn M.complete-streaming [config]
  "Shared provider entry loop for adapters that always stream, even when the
   caller did not request delta events."
  (let [model config.model
        context config.context
        options config.options
        on-event config.on-event
        yield-fn config.yield-fn
        latest {:state nil :parser nil :parser-error nil :request-opts nil}]
    (when on-event (on-event {:type :start}))
    (let [resp (retry.with-retry (retry.options config.provider options
                                                on-event)
                 (fn [_attempt]
                   (let [(state parser parser-error) (config.make-stream-pipeline model
                                                                                  on-event)
                         req-opts (config.build-request-opts model context
                                                             options
                                                             (fn [chunk]
                                                               (parser.feed chunk)))]
                     (set latest.state state)
                     (set latest.parser parser)
                     (set latest.parser-error parser-error)
                     (set latest.request-opts req-opts)
                     (set req-opts.yield yield-fn)
                     (let [raw (provider-http.request req-opts)
                           resp (if config.process-response
                                    (config.process-response raw)
                                    raw)]
                       (when (M.success? resp) (parser.finish))
                       (retry.mark-incomplete-stream resp
                                                     (and (not parser-error.message)
                                                          (not state.saw-terminal?))))))
                 yield-fn)]
      (config.finalize-stream latest.state latest.parser latest.parser-error
                              model resp on-event latest.request-opts))))

(fn M.complete [config]
  "Shared provider entry loop.
   config callbacks preserve adapter-local public signatures:
   :build-request-opts, :make-stream-pipeline, :finalize-stream,
   :response->assistant."
  (let [model config.model
        context config.context
        options config.options
        on-event config.on-event
        yield-fn config.yield-fn]
    (if on-event
        (let [latest {:state nil :parser nil :parser-error nil}]
          (on-event {:type :start})
          (let [resp (retry.with-retry (retry.options config.provider options
                                                      on-event)
                       (fn [_attempt]
                         (let [(state parser parser-error) (config.make-stream-pipeline model
                                                                                        on-event)
                               req-opts (config.build-request-opts model
                                                                   context
                                                                   options
                                                                   (fn [chunk]
                                                                     (parser.feed chunk)))]
                           (set latest.state state)
                           (set latest.parser parser)
                           (set latest.parser-error parser-error)
                           (set req-opts.yield yield-fn)
                           (let [resp (provider-http.request req-opts)]
                             ;; Flush a terminal event the parser buffered (one
                             ;; whose trailing blank line never arrived) before
                             ;; judging completeness, so a complete-but-
                             ;; unterminated stream is not needlessly retried.
                             ;; finish is idempotent; finalize-stream calls it again.
                             (when (M.success? resp) (parser.finish))
                             (retry.mark-incomplete-stream resp
                                                           (and (not parser-error.message)
                                                                (not state.saw-terminal?))))))
                       yield-fn)]
            (config.finalize-stream latest.state latest.parser
                                    latest.parser-error model resp on-event)))
        (let [resp (retry.with-retry (retry.options config.provider options
                                                    on-event)
                     (fn [_attempt]
                       (let [req-opts (config.build-request-opts model context
                                                                 options nil)]
                         (set req-opts.yield yield-fn)
                         (provider-http.request req-opts)))
                     yield-fn)]
          (config.response->assistant model resp)))))

M

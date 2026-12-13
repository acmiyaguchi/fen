;; Bus -> web transcript/status ingestion; independent of TUI/termbox state.

(local state (require :fen.extensions.web.state))
(local json (require :fen.util.json))
(local image (require :fen.util.image))

(local M {})

(fn ensure-status! []
  (when (= state.status-info nil)
    (set state.status-info {}))
  (let [s state.status-info]
    (when (= s.last-input nil) (set s.last-input 0))
    (when (= s.approx-context nil) (set s.approx-context 0))
    (when (= s.context-estimated? nil) (set s.context-estimated? true))
    (when (= s.context-source nil) (set s.context-source :estimated))
    (when (= s.steering-queued nil) (set s.steering-queued 0))
    (when (= s.follow-up-queued nil) (set s.follow-up-queued 0))
    (when (= s.turn-start nil) (set s.turn-start 0))
    (when (= s.spin-frame nil) (set s.spin-frame 0))))

(fn args->string [args]
  (let [(ok? out) (pcall json.encode (or args {}))]
    (if ok? out (tostring args))))

(fn content->text [content]
  (if (= (type content) :string) content (= (type content) :table)
      (let [parts []]
        (each [_ item (ipairs content)]
          (if (= (type item) :string) (table.insert parts item)
              (and (= (type item) :table) item.text)
              (table.insert parts (tostring item.text))
              (and (= (type item) :table) (= item.type :image))
              (table.insert parts (image.label item))))
        (table.concat parts "\n")) (tostring (or content ""))))

(fn copy-event [ev]
  (let [out {}]
    (each [k v (pairs ev)]
      ;; Avoid accidentally retaining huge/non-serializable provider internals.
      ;; JSON sentinels may be functions (pure backend) and must survive.
      (when (or (not= (type v) :function) (json.null? v) (= v json.empty-array))
        (tset out k v)))
    out))

(fn find-streaming-row [row-type content-index]
  (var found nil)
  (var i (length state.transcript))
  (while (and (> i 0) (not found))
    (let [row (. state.transcript i)]
      (if (and row row.streaming? (= row.type row-type)
               (= row.content-index content-index))
          (set found row)
          (and row (not row.streaming?)
               (or (= row.type :assistant-text)
                   (= row.type :assistant-thinking) (= row.type :tool-call)
                   (= row.type :tool-result) (= row.type :user)))
          (set i 0)))
    (set i (- i 1)))
  found)

(fn append-assistant-delta! [row-type content-index delta]
  (let [row (or (find-streaming-row row-type content-index)
                (let [new-row {:type row-type
                               :text ""
                               :final? false
                               :streaming? true
                               :content-index content-index}]
                  (table.insert state.transcript new-row)
                  new-row))]
    (set row.text (.. (or row.text "") (or delta "")))))

(fn finish-streaming-assistant! [final?]
  (each [_ row (ipairs state.transcript)]
    (when row.streaming?
      (set row.streaming? nil)
      (set row.final? final?))))

(fn drop-superseded-attempt! []
  "A provider retry discards the failed attempt (#631): history never holds its
   text, so the open streaming rows are cleared and the next attempt's deltas
   start them over instead of joining onto them."
  (each [_ row (ipairs state.transcript)]
    (when row.streaming?
      (set row.text ""))))

;; @doc fen.extensions.web.ingest.append-event
;; kind: function
;; signature: (append-event ev) -> nil
;; summary: Ingest one bus event into web transcript and status state, including streaming assistant deltas and tool summaries.
;; tags: web ingest events transcript status
(fn M.append-event [ev]
  (ensure-status!)
  (let [s state.status-info]
    (if (= ev.type :set-status-info)
        (each [k v (pairs (or ev.info {}))]
          (tset s k v))
        (= ev.type :llm-start)
        (do
          (set s.thinking? true)
          (when (= (or s.turn-start 0) 0)
            (set s.turn-start (os.time))))
        (= ev.type :llm-end)
        (do
          (set s.thinking? false)
          (when ev.usage
            (let [u ev.usage
                  prompt-tokens (+ (or u.input 0) (or u.cache-read 0)
                                   (or u.cache-write 0))
                  total-context (+ prompt-tokens (or u.output 0))]
              (set s.last-input
                   (if (> prompt-tokens 0) prompt-tokens
                       (or u.input s.last-input)))
              (when (> total-context 0)
                (set s.approx-context total-context)
                (set s.context-estimated? false)))))
        (= ev.type :tool-call)
        (do
          (set ev.args-pretty (args->string ev.arguments))
          (set s.running-label (tostring (or ev.name "tool")))
          (table.insert state.transcript (copy-event ev)))
        (= ev.type :tool-result)
        (do
          (set s.running-label nil)
          (set ev.body-pretty (content->text (?. ev :result :content)))
          (table.insert state.transcript (copy-event ev)))
        (= ev.type :cancelled)
        (do
          ;; A dead turn's open row must not take the next turn's text.
          (finish-streaming-assistant! false)
          (set s.thinking? false)
          (set s.running-label nil)
          (set s.cancelling? false)
          (set s.turn-start 0)
          (table.insert state.transcript (copy-event ev)))
        (or (= ev.type :assistant-text) (= ev.type :assistant-thinking))
        (do
          (when (not= ev.final? false)
            (set s.thinking? false)
            (set s.running-label nil)
            (set s.turn-start 0))
          (table.insert state.transcript (copy-event ev)))
        (= ev.type :assistant-text-delta)
        (append-assistant-delta! :assistant-text ev.content-index ev.delta)
        (= ev.type :assistant-thinking-delta)
        (append-assistant-delta! :assistant-thinking ev.content-index ev.delta)
        (= ev.type :assistant-stream-end)
        (do
          (finish-streaming-assistant! ev.final?)
          (when ev.final?
            (set s.thinking? false)
            (set s.running-label nil)
            (set s.turn-start 0)))
        (= ev.type :provider-retry)
        (do
          (drop-superseded-attempt!)
          (table.insert state.transcript (copy-event ev)))
        (= ev.type :error)
        (do
          (finish-streaming-assistant! false)
          (set s.thinking? false)
          (set s.running-label nil)
          (set s.turn-start 0)
          (table.insert state.transcript (copy-event ev)))
        (= ev.type :extension-loaded)
        (table.insert state.transcript
                      {:type :info
                       :text (.. "extension-loaded: "
                                 (tostring (or ev.name "")))})
        (not (= ev.type :redraw))
        (table.insert state.transcript (copy-event ev)))))

M

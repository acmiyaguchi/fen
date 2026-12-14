;; One-shot structured presenter: writes the result blob to FEN_JSON_OUTPUT_PATH (a file avoids stdout corruption) or stdout.

(local usage-ledger (require :fen.core.extensions.usage_ledger))
(local agent-mod (require :fen.core.agent))
(local turn-lifecycle (require :fen.core.turn_lifecycle))
(local json (require :fen.util.json))
(local text (require :fen.util.text))
(local turn-result (require :fen.core.turn_result))
(local headless-progress (require :fen.util.turn.progress))

(local M {})

(fn encode-blob [blob]
  "Encode the result blob, falling back to dropping :messages if the full
   structure is not JSON-encodable, then to a minimal all-strings blob if even
   that fails — so the child always writes a decodable result rather than
   crashing and leaving the parent with no output file."
  (let [(ok? encoded) (pcall json.encode blob)]
    (if ok?
        encoded
        (do
          (set blob.messages nil)
          (tset blob :messages-error "messages omitted: not JSON-encodable")
          (let [(ok2? encoded2) (pcall json.encode blob)]
            (if ok2?
                encoded2
                (json.encode {:final-text (tostring (?. blob :final-text))
                              :error "result not JSON-encodable"})))))))

(fn output-path [state]
  "Resolve where the result blob is written: an explicit opts override (used in
   tests) wins, then FEN_JSON_OUTPUT_PATH; nil means stdout."
  (or (text.blank->nil (?. state :opts :json-output-file))
      (text.blank->nil (os.getenv :FEN_JSON_OUTPUT_PATH))))

(fn write-output [path text]
  "Write TEXT to PATH when given, else stdout. Returns true on success."
  (if path
      (let [(f err) (io.open path :w)]
        (if f
            (do
              (f:write text)
              (f:write "\n")
              (f:close)
              true)
            (do
              (io.stderr:write (.. "json presenter: cannot write " path ": "
                                   (tostring err) "\n"))
              false)))
      (do
        (print text)
        true)))

;; @doc fen.extensions.json.run
;; kind: function
;; signature: (run ctx) -> exit-code
;; summary: Step the agent once and write a structured JSON result blob. Returns a non-zero CLI exit code (1) when the turn failed or the output could not be written, and 0 otherwise, leaving the process exit to the CLI layer.
;; tags: json presenter run
(fn M.run [ctx]
  (let [state ctx.state
        prompt (or (?. state :opts :print) ctx.prompt)]
    (when (not prompt)
      (error "json presenter requires a prompt"))
    (let [marker (usage-ledger.mark!)
          (ok? result outcome) (xpcall #(agent-mod.step state.agent prompt)
                                       debug.traceback)
          outcome (or outcome (?. state :agent :outcome))]
      (turn-lifecycle.emit-complete! state ok? result)
      (let [agent state.agent
            messages (or (?. agent :messages) [])
            asst (turn-result.last-assistant messages)
            ;; ok? alone is insufficient: failures surface as assistant stop-reason :error or a final :tool-use.
            failed? (turn-result.failed? ok? messages outcome)
            blob {:final-text (if failed? nil result)
                  :messages messages
                  :usage (usage-ledger.delta marker)
                  :stop-reason (?. asst :stop-reason)
                  :error-details (when failed? (?. asst :error-details))
                  :error (if failed? (tostring result) nil)}
            wrote? (write-output (output-path state) (encode-blob blob))]
        (if (or failed? (not wrote?)) 1 0)))))

(fn M.register [api]
  (headless-progress.register api)
  (api.on :error
          (fn [ev]
            (io.stderr:write (.. "error: " (tostring ev.error) "\n"))))
  (api.register :presenter
                {:name :json
                 :active? true
                 :init (fn [_ctx] nil)
                 :run (fn [ctx] (M.run ctx))
                 :shutdown (fn [_ctx] nil)})
  true)

M

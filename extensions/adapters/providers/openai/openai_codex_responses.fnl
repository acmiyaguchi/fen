;; ChatGPT Plus/Pro Codex subscription provider.
;;
;; Talks to chatgpt.com/backend-api/codex/responses with an OAuth access
;; token read from fen's auth.json for each request. The wire shape is OpenAI Responses with two Codex aliases
;; the reducer doesn't natively understand (`response.done`,
;; `response.incomplete` → `response.completed`), handled by
;; `map-codex-event`.
;;
;; Auth: fen has its own PKCE login flow (openai_codex_login.fnl); refresh
;; and the auth lock live in openai_codex_oauth.fnl.

(local streaming (require :fen.extensions.provider_shared.streaming))
(local compat (require :fen.extensions.provider_openai.openai_responses_shared))
(local codex-auth (require :fen.extensions.provider_openai.openai_codex_oauth))
(local json (require :fen.util.json))
(local provider-http (require :fen.extensions.provider_shared.response))

(local usage (require :fen.extensions.provider_openai.usage))
(local types (require :fen.core.types))

(local API :openai-codex-responses)
(local PROVIDER :openai-codex)
(local DEFAULT-BASE-URL "https://chatgpt.com/backend-api")
(local CODEX-PATH "/codex/responses")
(local CODEX-MODELS-PATH "/codex/models")
(local CODEX-CLIENT-VERSION "0.200.0")
;; `reasoning.encrypted_content` is what the server uses to round-trip
;; reasoning state between turns; without it multi-turn reasoning
;; continuity degrades.
(local DEFAULT-INCLUDE ["reasoning.encrypted_content"])
;; The authenticated Codex catalog can lag rollout / omit published models.
;; Keep a small Pi-aligned allowlist for known Codex model IDs so model
;; resolution can select them before the catalog catches up. Dynamic catalog
;; entries win on duplicate IDs.
(local PINNED-CODEX-MODELS
       [{:id "gpt-5.6-luna"
         :name "GPT-5.6 Luna"
         :context-window 372000
         :default-reasoning-level :medium}
        {:id "gpt-5.6-sol"
         :name "GPT-5.6 Sol"
         :context-window 372000
         :default-reasoning-level :medium}
        {:id "gpt-5.6-terra"
         :name "GPT-5.6 Terra"
         :context-window 372000
         :default-reasoning-level :medium}])

;; @doc fen.extensions.provider_openai.openai_codex_responses.build-url
;; kind: function
;; signature: (build-url base-url) -> string
;; summary: Normalize a ChatGPT backend base URL into the Codex Responses endpoint while preserving fully-qualified Codex URLs.
;; tags: codex provider responses http
(fn build-url [base-url]
  (compat.build-url base-url CODEX-PATH))

;; @doc fen.extensions.provider_openai.openai_codex_responses.build-models-url
;; kind: function
;; signature: (build-models-url base-url ?client-version) -> string
;; summary: Normalize a ChatGPT backend base URL into the Codex model catalog endpoint.
;; tags: codex provider models http
(fn ends-with? [s suffix]
  (let [n (length suffix)]
    (and (>= (length s) n) (= (string.sub s (- (length s) n -1)) suffix))))

(fn replace-suffix [s old new]
  (if (ends-with? s old)
      (.. (string.sub s 1 (- (length s) (length old))) new)
      s))

(fn build-models-url [base-url ?client-version]
  (let [catalog-base (replace-suffix base-url CODEX-PATH CODEX-MODELS-PATH)
        root (compat.build-url catalog-base CODEX-MODELS-PATH)
        sep (if (string.find root "?" 1 true) "&" "?")]
    (.. root sep "client_version=" (or ?client-version CODEX-CLIENT-VERSION))))

(fn detect-user-agent []
  "Best-effort `pi (linux ${release}; ${arch})`. Falls back to `pi (lua)`
   if uname is missing or fails. Guards `io.popen`, which is absent on some
   embedding hosts (e.g. wasmoon), via pcall/truthiness so detection degrades
   to the documented fallback instead of erroring."
  (let [(ok? pipe) (pcall #(io.popen "uname -s -r -m 2>/dev/null"))
        line (and ok? pipe (pipe:read "*l"))]
    (when (and ok? pipe) (pipe:close))
    (if (and line (not= line ""))
        (.. "pi (" line ")")
        "pi (lua)")))

;; Defer detection to first use and memoize: probing `uname` at require time is
;; both an embedding hazard (io.popen may be nil) and a hot-reload side effect.
(var USER-AGENT nil)

(fn user-agent []
  (when (= USER-AGENT nil)
    ;; lint-allow reload/state: lazy probe; re-detected after /reload
    (set USER-AGENT (detect-user-agent)))
  USER-AGENT)

;; @doc fen.extensions.provider_openai.openai_codex_responses.build-headers
;; kind: function
;; signature: (build-headers creds) -> table
;; summary: Build ChatGPT Codex streaming request headers from OAuth credentials, including account id, beta flag, and user agent.
;; tags: codex provider responses http
(fn build-headers [creds]
  {:accept "text/event-stream"
   :content-type "application/json"
   :authorization (.. "Bearer " creds.access)
   :chatgpt-account-id creds.accountId
   :originator "pi"
   :openai-beta "responses=experimental"
   :user-agent (user-agent)})

(fn map-codex-event [ev]
  "Codex emits `response.done` and `response.incomplete` aliases for
   `response.completed`. Pass everything else through unchanged."
  (case (?. ev :type)
    :response.done (let [out {}]
                     (each [k v (pairs ev)] (tset out k v))
                     (set out.type :response.completed)
                     out)
    :response.incomplete (let [out {}]
                           (each [k v (pairs ev)] (tset out k v))
                           (set out.type :response.completed)
                           out)
    _ ev))

(fn web-search-tools [mode]
  "Hosted tool descriptors for the provider-neutral `:web-search` mode:
   `cached` searches OpenAI's index only, `live` may fetch live pages, and
   nil or `off` sends none."
  (case (and mode (tostring mode))
    :cached [{:type :web_search :external_web_access false}]
    :live [{:type :web_search :external_web_access true}]
    _ nil))

(fn merge-options [opts]
  "Set Codex-specific defaults onto the per-call options table without
   mutating the caller's table. `:hosted-tools` is always derived here from
   `:web-search`, never taken from the caller."
  (let [out {}]
    (each [k v (pairs (or opts {}))]
      (tset out k v))
    (when (or (not out.include) (= (length out.include) 0))
      (set out.include DEFAULT-INCLUDE))
    ;; Codex rejects max_output_tokens; the vanilla Responses provider
    ;; honors this flag and skips that body field.
    (set out.skip-max-output-tokens? true)
    (set out.hosted-tools (web-search-tools out.web-search))
    out))

(fn selectable-codex-model? [m]
  (and (= (type m) :table) (= (or m.visibility :list) :list)
       (not= m.supported_in_api false)))

(fn parse-models [decoded]
  "Keep only list-visible models supported by the Codex Responses API. Hidden
   helpers like codex-auto-review and list-visible non-API models are omitted."
  (let [out []]
    (each [_ m (ipairs (or (?. decoded :models) []))]
      (when (selectable-codex-model? m)
        (let [id (or m.slug m.id)]
          (when (and id (not= id ""))
            (table.insert out
                          {:id id
                           :name m.display_name
                           :context-window m.context_window
                           :default-reasoning-level m.default_reasoning_level})))))
    out))

(fn append-pinned-models [models catalog-models]
  "Append known Codex models absent from the authenticated catalog.
   An explicit hidden or unsupported catalog entry remains excluded."
  (let [seen {}]
    ;; Mark every raw catalog ID, not merely selectable entries: an explicit
    ;; server exclusion takes precedence over the pinned compatibility list.
    (each [_ m (ipairs (or catalog-models []))]
      (let [id (or m.slug m.id)]
        (when id (tset seen id true))))
    (each [_ m (ipairs (or models []))]
      (when m.id (tset seen m.id true)))
    (each [_ m (ipairs PINNED-CODEX-MODELS)]
      (when (not (. seen m.id))
        (table.insert models m)
        (tset seen m.id true)))
    models))

(fn resolve-creds [opts ?yield]
  "Resolve credentials per request (#614). Credentials that can expire
   (`:expires`, as main.fnl passes the stored OAuth record through
   `provider-options.creds`) are never pinned: every request reads auth.json
   through get-fresh-creds!, which refreshes an expiring token under the auth
   lock, so expiry, rotation by another process, logout, and /reload all take
   effect on the next request. Static credentials without an expiry (tests,
   embedders) are used as given."
  (if (and opts.creds (= nil opts.creds.expires))
      opts.creds
      (codex-auth.get-fresh-creds! nil {:yield ?yield})))

;; Only a recognized quota envelope changes ordinary 429 retry policy.
(fn limit-response [resp creds yield-fn]
  (when (= resp.status 429)
    (let [(ok body) (pcall json.decode (or resp.body ""))
          err (when (and ok (= (type body) :table))
                body.error)]
      (when (and (= (type err) :table) (= err.type :usage_limit_reached))
        (fn positive [n]
          (and (= (type n) :number) (= n n) (> n 0) (< n math.huge)))

        (let [seconds (when (and (positive err.limit_window_minutes)
                                 (< err.limit_window_minutes 5259600000))
                        (* 60 err.limit_window_minutes))
              reset (when (and (positive err.resets_at)
                               (<= err.resets_at 253402300799))
                      (math.floor err.resets_at))
              details {:code :usage_limit_reached
                       :retryable false
                       :length-seconds seconds
                       :reset-at reset
                       :resets-in-seconds (when reset
                                            (math.max 0 (- reset (os.time))))}
              message (.. "codex usage limit reached"
                          (if seconds
                              (.. " ("
                                  (usage.label {:length-seconds seconds
                                                :name "quota"})
                                  " window)")
                              "")
                          (if reset
                              (.. "; resets " (os.date "!%H:%M UTC" reset)
                                  " (in "
                                  (usage.relative details.resets-in-seconds) ")")
                              ""))]
          (set resp.retryable false)
          (set resp.error message)
          (set resp.error-details details)
          ;; The known error must never enter raw-body diagnostic logging.
          (set resp.body "")
          (var cancelled nil)
          (local cache-yield
                 (when yield-fn
                   (fn []
                     (let [(ok value) (pcall yield-fn)]
                       (when (not ok)
                         (set cancelled value)
                         (error value 0))))))
          ;; Cache/storage failure must not replace the actionable provider error.
          (pcall usage.record-limit details creds.accountId cache-yield)
          (when cancelled (error cancelled 0))))))
  resp)

;; @doc fen.extensions.provider_openai.openai_codex_responses.list-models
;; kind: function
;; signature: (list-models opts) -> [{:id string}]
;; summary: Fetch the authenticated ChatGPT/Codex model catalog.
;; tags: codex provider models http
(fn list-models [opts]
  (let [opts (or opts {})
        creds (resolve-creds opts opts.yield)
        base-url (or opts.base-url DEFAULT-BASE-URL)
        resp (provider-http.request {:method :GET
                                     :url (build-models-url base-url
                                                            opts.client-version)
                                     :headers (build-headers creds)
                                     :timeout-ms (or opts.timeout-ms 30000)
                                     :connect-timeout-ms (or opts.connect-timeout-ms
                                                             10000)
                                     :yield opts.yield})]
    (when resp.error
      (error {:reason :request-failed}))
    (when (or (< resp.status 200) (>= resp.status 300))
      (error {:reason (if (or (= resp.status 401) (= resp.status 403))
                          :authentication-failed
                          :request-failed)
              :status resp.status}))
    (let [(ok? decoded) (pcall json.decode (or resp.body ""))]
      (when (not ok?)
        (error (.. "invalid model catalog JSON: " (tostring decoded))))
      (append-pinned-models (parse-models decoded) decoded.models))))

(fn complete [model context options ?on-event ?yield-fn]
  "Single entry. Drives the same Codex SSE pipeline regardless of caller —
   blocking when no yield-fn is given (print mode / tests), cooperative
   otherwise. `?on-event` is plumbed through for callers that want stream
   deltas; passing nil yields just the final AssistantMessage."
  (let [opts (merge-options options)
        creds (resolve-creds opts ?yield-fn)
        base-url (or opts.base-url DEFAULT-BASE-URL)
        url (build-url base-url)
        headers (build-headers creds)]
    (streaming.complete-streaming {:provider PROVIDER
                                   :model model
                                   :context context
                                   :options opts
                                   :on-event ?on-event
                                   :yield-fn ?yield-fn
                                   :process-response (fn [resp]
                                                       (limit-response resp
                                                                       creds
                                                                       ?yield-fn))
                                   :make-stream-pipeline (fn [model on-event]
                                                           (compat.make-stream-pipeline model
                                                                                        on-event
                                                                                        map-codex-event))
                                   :build-request-opts (fn [model
                                                            context
                                                            opts
                                                            on-chunk]
                                                         (compat.build-request-opts model
                                                                                    context
                                                                                    opts
                                                                                    on-chunk
                                                                                    headers
                                                                                    url
                                                                                    DEFAULT-BASE-URL
                                                                                    CODEX-PATH
                                                                                    {:model model
                                                                                     :api API
                                                                                     :provider PROVIDER}))
                                   :finalize-stream (fn [state
                                                         parser
                                                         parser-error
                                                         model
                                                         resp
                                                         on-event
                                                         request-opts]
                                                      (if resp.error-details
                                                          (let [asst (types.assistant-error API
                                                                                            PROVIDER
                                                                                            model
                                                                                            resp.error)]
                                                            (set asst.error-details
                                                                 resp.error-details)
                                                            (when on-event
                                                              (on-event {:type :error
                                                                         :message asst}))
                                                            asst)
                                                          (compat.finalize-stream state
                                                                                  parser
                                                                                  parser-error
                                                                                  API
                                                                                  PROVIDER
                                                                                  model
                                                                                  resp
                                                                                  on-event
                                                                                  request-opts)))})))

;; @doc fen.extensions.provider_openai.openai_codex_responses.api
;; kind: data
;; signature: keyword
;; summary: Provider API family keyword used by registry metadata for the ChatGPT Codex Responses adapter.
;; tags: codex provider responses metadata
;; @doc fen.extensions.provider_openai.openai_codex_responses.provider
;; kind: data
;; signature: keyword
;; summary: Provider owner keyword used on canonical assistant messages emitted by the Codex adapter.
;; tags: codex provider responses metadata
;; @doc fen.extensions.provider_openai.openai_codex_responses.default-base-url
;; kind: data
;; signature: string
;; summary: Default ChatGPT backend API root used by the Codex Responses adapter before appending /codex/responses.
;; tags: codex provider responses metadata
{:api API
 :provider PROVIDER
 :default-base-url DEFAULT-BASE-URL
 : build-url
 : build-models-url
 : map-codex-event
 : build-headers
 : detect-user-agent
 : merge-options
 : parse-models
 :append-pinned-models append-pinned-models
 :pinned-models PINNED-CODEX-MODELS
 : list-models
 : complete}

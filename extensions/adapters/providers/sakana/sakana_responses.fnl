;; Sakana AI provider (api.sakana.ai/v1/responses).
;;
;; Sakana speaks the OpenAI Responses wire protocol, so this adapter reuses
;; the shared OpenAI-compatible reducer/transport in
;; `fen.extensions.provider_openai.openai_responses_shared` (the same module
;; the vanilla and Codex Responses providers build on). This module owns only
;; what is Sakana-specific: the endpoint, the API-key Bearer auth, the
;; canonical provider identity (`:sakana`, not `:openai`), and the reasoning
;; effort mapping Sakana requires.
;;
;; Reasoning effort: Sakana's Fugu models only accept `high` and `xhigh`
;; (`max` is an alias of `xhigh`); any other value is rejected. fen's
;; provider-neutral thinking levels are mapped onto those two values, and
;; `off` (which sends no reasoning-effort at all) leaves reasoning unset so the
;; API uses its own default. This mirrors pi-mono's `pi-sakana-provider`
;; `thinkingLevelMap`.

(local streaming (require :fen.extensions.provider_shared.streaming))
(local compat (require :fen.extensions.provider_openai.openai_responses_shared))
(local json (require :fen.util.json))
(local provider-http (require :fen.extensions.provider_shared.response))

(local API :openai-responses)
(local PROVIDER :sakana)
(local DEFAULT-BASE-URL "https://api.sakana.ai/v1")
(local RESPONSES-PATH "/responses")
(local MODELS-PATH "/models")
;; `reasoning.encrypted_content` lets a reasoning item round-trip across a tool
;; turn on a store:false backend, matching the vanilla Responses provider.
(local DEFAULT-INCLUDE ["reasoning.encrypted_content"])

;; @doc fen.extensions.provider_sakana.sakana_responses.build-url
;; kind: function
;; signature: (build-url base-url) -> string
;; summary: Normalize a Sakana base URL into the /responses endpoint while preserving already-qualified Responses URLs.
;; tags: sakana provider responses http
(fn build-url [base-url]
  (compat.build-url base-url RESPONSES-PATH))

;; @doc fen.extensions.provider_sakana.sakana_responses.build-models-url
;; kind: function
;; signature: (build-models-url base-url) -> string
;; summary: Normalize a Sakana base URL into the /models catalog endpoint.
;; tags: sakana provider models http
(fn ends-with? [s suffix]
  (let [n (length suffix)]
    (and (>= (length s) n) (= (string.sub s (- (length s) n -1)) suffix))))

(fn replace-suffix [s old new]
  (if (ends-with? s old)
      (.. (string.sub s 1 (- (length s) (length old))) new)
      s))

(fn build-models-url [base-url]
  (compat.build-url (replace-suffix base-url RESPONSES-PATH MODELS-PATH)
                    MODELS-PATH))

(fn clamp-reasoning-effort [effort]
  "Sakana rejects every reasoning effort except `high` and `xhigh`. Map
   `xhigh` (and its `max` alias) to `xhigh`; map every other non-nil level up
   to `high`. Returns nil for nil/off so the caller omits reasoning-effort and
   lets Sakana apply its default."
  (if (or (= effort nil) (= effort "") (= effort :off)) nil
      (or (= effort :xhigh) (= effort :max)) :xhigh
      :high))

;; @doc fen.extensions.provider_sakana.sakana_responses.request-headers
;; kind: function
;; signature: (request-headers api-key) -> table
;; summary: Build Sakana streaming request headers, adding an Authorization Bearer line only when an API key is present.
;; tags: sakana provider responses http
(fn request-headers [api-key]
  (let [headers {:accept "text/event-stream" :content-type "application/json"}]
    (when (and api-key (not= api-key ""))
      (set headers.authorization (.. "Bearer " api-key)))
    headers))

(fn model-id [m]
  (if (= (type m) :table) m.id m))

(fn parse-models [decoded]
  "Accept the standard OpenAI-compatible {data:[{id}]} shape, plus a tolerant
   {models:[...]} variant for forward compatibility with provider changes."
  (let [items (or (?. decoded :data) (?. decoded :models) [])
        out []]
    (each [_ m (ipairs items)]
      (let [id (model-id m)]
        (when (and id (not= id ""))
          (table.insert out {:id id}))))
    out))

;; @doc fen.extensions.provider_sakana.sakana_responses.list-models
;; kind: function
;; signature: (list-models opts) -> [{:id string}]
;; summary: Fetch Sakana's authenticated model catalog from /v1/models.
;; tags: sakana provider models http
(fn list-models [opts]
  (let [opts (or opts {})
        api-key opts.api-key
        base-url (or opts.base-url DEFAULT-BASE-URL)
        resp (provider-http.request {:method :GET
                                     :url (build-models-url base-url)
                                     :headers (request-headers api-key)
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
      (parse-models decoded))))

(fn include-present? [includes value]
  (accumulate [found false _ item (ipairs (or includes [])) &until found]
    (= item value)))

(fn with-default-include [includes]
  "Return a fresh include list containing Sakana's reasoning continuity include.
   Preserve caller-provided entries and never mutate the caller's table."
  (let [out (icollect [_ v (ipairs (or includes []))]
              v)]
    (when (not (include-present? out (. DEFAULT-INCLUDE 1)))
      (table.insert out (. DEFAULT-INCLUDE 1)))
    out))

(fn merge-options [opts]
  "Return a copy of the per-call options with Sakana's constraints applied,
   without mutating the caller's table. Clamps reasoning-effort to what Sakana
   accepts and ensures `include` carries the encrypted reasoning payload when
   reasoning is enabled so multi-turn reasoning continuity works."
  (let [out {}]
    (each [k v (pairs (or opts {}))]
      (tset out k v))
    (let [clamped (clamp-reasoning-effort out.reasoning-effort)]
      (if clamped
          (set out.reasoning-effort clamped)
          ;; nil/off: omit reasoning-effort entirely so the shared body builder
          ;; does not send a `reasoning` block Sakana would reject.
          (set out.reasoning-effort nil)))
    (when out.reasoning-effort
      (set out.include (with-default-include out.include)))
    out))

(fn complete [model context options ?on-event ?yield-fn]
  "Single entry. Always streams under the hood; blocking when no yield-fn is
   given (print mode / tests), cooperative otherwise. `?on-event` is plumbed
   through for callers that want stream deltas; passing nil yields just the
   final AssistantMessage."
  (let [opts (merge-options options)
        api-key opts.api-key
        base-url (or opts.base-url DEFAULT-BASE-URL)
        url (build-url base-url)
        headers (request-headers api-key)]
    (streaming.complete-streaming {:provider PROVIDER
                                   :model model
                                   :context context
                                   :options opts
                                   :on-event ?on-event
                                   :yield-fn ?yield-fn
                                   :make-stream-pipeline (fn [model on-event]
                                                           (compat.make-stream-pipeline model
                                                                                        on-event
                                                                                        nil))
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
                                                                                    RESPONSES-PATH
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
                                                      (compat.finalize-stream state
                                                                              parser
                                                                              parser-error
                                                                              API
                                                                              PROVIDER
                                                                              model
                                                                              resp
                                                                              on-event
                                                                              request-opts))})))

;; @doc fen.extensions.provider_sakana.sakana_responses.api
;; kind: data
;; signature: keyword
;; summary: Provider API family keyword (openai-responses) used by registry metadata for the Sakana adapter.
;; tags: sakana provider responses metadata
;; @doc fen.extensions.provider_sakana.sakana_responses.provider
;; kind: data
;; signature: keyword
;; summary: Provider owner keyword used on canonical assistant messages emitted by the Sakana adapter.
;; tags: sakana provider responses metadata
;; @doc fen.extensions.provider_sakana.sakana_responses.default-base-url
;; kind: data
;; signature: string
;; summary: Default Sakana API root used before appending /responses.
;; tags: sakana provider responses metadata
{:api API
 :provider PROVIDER
 :default-base-url DEFAULT-BASE-URL
 : build-url
 : build-models-url
 : clamp-reasoning-effort
 : request-headers
 : parse-models
 : list-models
 : merge-options
 : complete}

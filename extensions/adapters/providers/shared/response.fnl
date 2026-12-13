;; Provider response normalization.
;;
;; fen.util.http lets a transport-success response omit :status (a transport
;; with no status line), and proxies sometimes wrap an API error in a 200.
;; Provider error-envelope knowledge lives here, not in fen.util.http or core:
;; `normalize` fills in the status a provider error body implies so the retry
;; layer and the HTTP-error branches see a real status.

(local json (require :fen.util.json))

;; Error type/code strings from Anthropic (`error.type`) and OpenAI-compatible
;; APIs (`error.code` / `error.type`) mapped to the HTTP status the API sends
;; with them. Anything else in an error envelope maps to 500.
(local ERROR-STATUS {:invalid_request_error 400
                     :authentication_error 401
                     :invalid_api_key 401
                     :billing_error 402
                     :permission_error 403
                     :not_found_error 404
                     :request_too_large 413
                     :rate_limit_error 429
                     :rate_limit_exceeded 429
                     :insufficient_quota 429
                     :usage_limit_reached 429
                     :api_error 500
                     :server_error 500
                     :timeout_error 504
                     :overloaded_error 529})

(fn http-error-code [code]
  ;; JSON numbers decode as floats; statuses are printed, so keep integers.
  (let [n (math.tointeger (tonumber code))]
    (when (and n (>= n 400) (< n 600))
      n)))

(fn envelope-status [decoded]
  "Status implied by a decoded provider error envelope, or nil when `decoded`
   is not one. Anthropic: {type: error, error: {type}}; OpenAI-compatible:
   {error: {code?, type?}} (OpenRouter sends a numeric HTTP code)."
  (let [err (and (= (type decoded) :table) decoded.error)]
    (when (= (type err) :table)
      (if (= decoded.type :error)
          (or (. ERROR-STATUS (tostring err.type)) 500)
          (or (http-error-code err.code) (. ERROR-STATUS (tostring err.code))
              (. ERROR-STATUS (tostring err.type)) 500)))))

;; @doc fen.extensions.provider_shared.response.status-from-body
;; kind: function
;; signature: (status-from-body body) -> number?
;; summary: HTTP status implied by a provider error-envelope body (Anthropic or OpenAI-compatible), or nil when the body is not a single JSON error object.
;; tags: llm provider http errors
(fn status-from-body [body]
  ;; Cheap guards first: only a lone JSON object mentioning "error" is decoded,
  ;; so SSE streams and ordinary success bodies skip the parse.
  (when (and (= (type body) :string) (string.find body "^%s*{")
             (string.find body "\"error\"" 1 true))
    (let [(ok? decoded) (pcall json.decode body)]
      (when ok?
        (envelope-status decoded)))))

;; @doc fen.extensions.provider_shared.response.normalize
;; kind: function
;; signature: (normalize resp) -> resp
;; summary: Give a transport-success response a status: one derived from a provider error-envelope body when the status is missing or 2xx, else 200 when missing. Transport failures and non-2xx statuses are left as given.
;; tags: llm provider http errors
(fn normalize [resp]
  (when (and resp (not resp.error)
             (or (= resp.status nil)
                 (and (>= resp.status 200) (< resp.status 300))))
    (let [derived (status-from-body resp.body)]
      (set resp.status (or derived resp.status 200))))
  resp)

;; @doc fen.extensions.provider_shared.response.request
;; kind: function
;; signature: (request opts) -> resp
;; summary: fen.util.http.request followed by normalize; the one way provider adapters issue HTTP requests.
;; tags: llm provider http
(fn request [opts]
  ;; Resolve fen.util.http per call so a module swapped into package.loaded
  ;; (tests, embedders) is honoured like a direct require in the caller.
  (normalize ((. (require :fen.util.http) :request) opts)))

{: status-from-body : normalize : request}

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
;; with them. The 429/5xx entries are the retryable ones.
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
                     :service_unavailable 503
                     :server_is_overloaded 503
                     :timeout_error 504
                     :overloaded_error 529})

;; OAuth 2.0 token-endpoint error codes (RFC 6749 5.2, RFC 6750 3.1), sent as
;; a string `error` member next to `error_description`.
(local OAUTH-ERROR-STATUS
       {:invalid_request 400
        :invalid_grant 400
        :unauthorized_client 400
        :unsupported_grant_type 400
        :invalid_scope 400
        :invalid_client 401
        :invalid_token 401
        :access_denied 403
        :insufficient_scope 403
        :server_error 500
        :temporarily_unavailable 503})

;; An envelope whose type/code is not recognised is a permanent client error
;; unless it carries an HTTP status: retrying it would only repeat it.
(local UNKNOWN-ERROR-STATUS 400)

;; How much of an undecodable (truncated) body the fallback scan looks at.
(local PREFIX-SCAN-BYTES 8192)

;; A streaming request's transport may keep only a bounded head of the body
;; (see fen.util.http :accumulate-body?). A body that opens as a JSON object
;; (never an SSE stream) is kept whole up to this many bytes so it can be
;; classified; beyond it the prefix scan decides.
(local CAPTURE-CAP-BYTES 1048576)

(fn scalar [v]
  ;; Strings and numbers only: JSON null (whatever the host's sentinel is),
  ;; arrays and objects never name an error.
  (when (or (= (type v) :string) (= (type v) :number))
    v))

(fn http-error-code [code]
  ;; JSON numbers decode as floats; statuses are printed, so keep integers.
  (let [n (and (scalar code) (math.tointeger (tonumber code)))]
    (when (and n (>= n 400) (< n 600))
      n)))

(fn known-status [name]
  (let [s (scalar name)]
    (when s
      (. ERROR-STATUS (tostring s)))))

(fn error-object? [err]
  ;; A JSON object with at least one scalar error field. Rejects JSON null
  ;; even when the host's null sentinel is a table, arrays, and {}. rawget
  ;; because a host null sentinel may raise when indexed.
  (and (= (type err) :table) (not (json.null? err))
       (or (scalar (rawget err :type)) (scalar (rawget err :code))
           (scalar (rawget err :status)) (scalar (rawget err :message)))
       true))

(fn object-status [err]
  (or (http-error-code (rawget err :code))
      (http-error-code (rawget err :status)) (known-status (rawget err :code))
      (known-status (rawget err :type)) UNKNOWN-ERROR-STATUS))

(fn string-status [code]
  (or (. OAUTH-ERROR-STATUS code) (. ERROR-STATUS code) UNKNOWN-ERROR-STATUS))

;; @doc fen.extensions.provider_shared.response.status-from-decoded
;; kind: function
;; signature: (status-from-decoded decoded) -> number?
;; summary: HTTP status implied by a decoded provider error envelope (Anthropic, OpenAI-compatible, or OAuth string error), or nil when `decoded` is not one.
;; tags: llm provider http errors
(fn status-from-decoded [decoded]
  ;; Anthropic: {type: error, error: {type}}; OpenAI-compatible: {error:
  ;; {code?, type?}} (OpenRouter sends a numeric HTTP code); OAuth: {error:
  ;; "invalid_grant", error_description}.
  (when (and (= (type decoded) :table) (not (json.null? decoded)))
    (let [err (rawget decoded :error)]
      (if (and (= (type err) :string) (not= err "")) (string-status err)
          (error-object? err) (object-status err)))))

(fn prefix-status [body]
  ;; Fallback for a body that opens as a JSON object but does not decode,
  ;; typically a transport-truncated head: look for the error member and the
  ;; first recognisable code/type in a bounded prefix.
  (let [head (string.sub body 1 PREFIX-SCAN-BYTES)
        at (string.find head "\"error\"%s*:%s*[{\"]")]
    (when at
      (let [rest (string.sub head at)
            oauth (string.match rest "^\"error\"%s*:%s*\"([^\"]*)\"")]
        (if oauth
            (string-status oauth)
            (or (http-error-code (string.match rest "\"code\"%s*:%s*(%d+)"))
                (http-error-code (string.match rest "\"status\"%s*:%s*(%d+)"))
                (known-status (string.match rest "\"code\"%s*:%s*\"([^\"]*)\""))
                (known-status (string.match rest "\"type\"%s*:%s*\"([^\"]*)\""))
                UNKNOWN-ERROR-STATUS))))))

;; @doc fen.extensions.provider_shared.response.status-from-body
;; kind: function
;; signature: (status-from-body body) -> number?
;; summary: HTTP status implied by a provider error-envelope body, or nil when the body is not a JSON error object. A body that does not decode (a truncated head) falls back to a bounded prefix scan.
;; tags: llm provider http errors
(fn status-from-body [body]
  ;; Only a body that opens as a JSON object is decoded, so SSE streams skip
  ;; the parse.
  (when (and (= (type body) :string) (string.find body "^%s*{"))
    (let [(ok? decoded) (pcall json.decode body)]
      (if ok?
          (status-from-decoded decoded)
          (prefix-status body)))))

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

(fn capture-json-body [on-chunk]
  "Wrap `on-chunk` so a body that opens as a JSON object is also kept whole
   (up to CAPTURE-CAP-BYTES). Returns (wrapped captured-fn); captured-fn
   returns the body, or nil when it was not a JSON object or overflowed."
  (let [cap {:mode :undecided :parts [] :size 0}]
    (fn keep! [chunk]
      (if (> (+ cap.size (length chunk)) CAPTURE-CAP-BYTES)
          (do
            (set cap.mode :overflow)
            (set cap.parts []))
          (do
            (table.insert cap.parts chunk)
            (set cap.size (+ cap.size (length chunk))))))

    (values (fn [chunk]
              (when (and (= (type chunk) :string)
                         (or (= cap.mode :undecided) (= cap.mode :json)))
                (when (= cap.mode :undecided)
                  ;; A whitespace-only chunk leaves the mode undecided.
                  (let [first (string.match chunk "^%s*(%S)")]
                    (when first
                      (set cap.mode (if (= first "{") :json :other)))))
                (when (not= cap.mode :other)
                  (keep! chunk)))
              (on-chunk chunk))
            (fn []
              (when (= cap.mode :json)
                (table.concat cap.parts))))))

;; @doc fen.extensions.provider_shared.response.request
;; kind: function
;; signature: (request opts) -> resp
;; summary: fen.util.http.request followed by normalize; the one way provider adapters issue HTTP requests. With :on-chunk, a body that is a JSON object rather than a stream is classified (and returned) whole even when the transport kept only a bounded head.
;; tags: llm provider http
(fn request [opts]
  ;; Resolve fen.util.http per call so a module swapped into package.loaded
  ;; (tests, embedders) is honoured like a direct require in the caller.
  (let [http-request (. (require :fen.util.http) :request)]
    (if opts.on-chunk
        (let [(on-chunk captured) (capture-json-body opts.on-chunk)
              req (collect [k v (pairs opts)] k v)]
          (set req.on-chunk on-chunk)
          (let [resp (http-request req)
                body (captured)]
            (when (and resp (not resp.error) body
                       (> (length body) (length (or resp.body ""))))
              (set resp.body body))
            (normalize resp)))
        (normalize (http-request opts)))))

{: status-from-body : status-from-decoded : normalize : request}

(local response (require :fen.extensions.provider_shared.response))
(local json (require :fen.util.json))
(local http (require :fen.util.http))
(local prop (require :fen.testing.prop))

;; The native streaming transport keeps only this much of resp.body when
;; :accumulate-body? is false (packages/util/vendor/fen_http.c).
(local HEAD-CAP 65536)

(fn anthropic-error [t ?message]
  (json.encode {:type :error :error {:type t :message (or ?message "boom")}}))

(fn openai-error [err]
  (json.encode {:error err}))

;; A host JSON shim's null sentinel that is a table (Picotron's
;; `json.null = setmetatable({}, ...)`), which raises when indexed.
(local TABLE-NULL
       (setmetatable {} {:__index (fn [] (error "indexed JSON null"))}))

(fn replace-null [v null]
  (if (= v json.null) null
      (= (type v) :table) (do
                            (each [k x (pairs v)]
                              (tset v k (replace-null x null)))
                            v)
      v))

(fn with-table-null-backend [f]
  "Run (f response-module) with fen.util.json backed by a cjson stand-in whose
   decoded null is TABLE-NULL, as an embedding host's shim would provide."
  (let [real-decode json.decode
        fake {:encode json.encode
              :decode (fn [s] (replace-null (real-decode s) TABLE-NULL))
              :null TABLE-NULL
              :empty_array json.empty-array
              :array_mt {}
              :decode_array_with_array_mt (fn [])}
        saved {:cjson (. package.loaded :cjson)
               :json (. package.loaded :fen.util.json)
               :response (. package.loaded
                            :fen.extensions.provider_shared.response)}]
    (tset package.loaded :cjson fake)
    (tset package.loaded :fen.util.json nil)
    (tset package.loaded :fen.extensions.provider_shared.response nil)
    (let [(ok? err) (pcall #(f (require :fen.extensions.provider_shared.response)))]
      (tset package.loaded :cjson saved.cjson)
      (tset package.loaded :fen.util.json saved.json)
      (tset package.loaded :fen.extensions.provider_shared.response
            saved.response)
      (when (not ok?) (error err 0)))))

(fn stream-request [body chunks ?status]
  "Classify `body` the way a streaming provider does: the fake transport feeds
   it to on-chunk in `chunks` and returns only a bounded head as resp.body."
  (let [old-request http.request
        seen []]
    (set http.request
         (fn [opts]
           (each [_ c (ipairs chunks)] (opts.on-chunk c))
           {:status ?status :body (string.sub body 1 HEAD-CAP)}))
    (let [(ok? resp) (pcall response.request
                            {:url "x" :on-chunk #(table.insert seen $1)})]
      (set http.request old-request)
      (assert ok? resp)
      (assert (= (table.concat seen) body) "on-chunk must see the whole body")
      resp)))

(fn split-at [body cuts]
  "Split `body` at the sorted byte offsets `cuts`."
  (let [out []]
    (var start 1)
    (each [_ c (ipairs cuts)]
      (when (and (> c start) (<= c (length body)))
        (table.insert out (string.sub body start (- c 1)))
        (set start c)))
    (table.insert out (string.sub body start))
    out))

(describe "provider_shared.response.status-from-body"
          (fn []
            (it "maps Anthropic error types; unknown types are a permanent 400"
                (fn []
                  (each [t status (pairs {:invalid_request_error 400
                                          :authentication_error 401
                                          :billing_error 402
                                          :permission_error 403
                                          :not_found_error 404
                                          :request_too_large 413
                                          :rate_limit_error 429
                                          :api_error 500
                                          :timeout_error 504
                                          :overloaded_error 529
                                          :something_new 400})]
                    (assert.are.equal status
                                      (response.status-from-body (anthropic-error t))))))
            (it "maps OpenAI-compatible envelopes by numeric code/status, then code/type strings"
                (fn []
                  (assert.are.equal 401
                                    (response.status-from-body (openai-error {:code 401
                                                                              :message "No auth credentials found"})))
                  (assert.are.equal 503
                                    (response.status-from-body (openai-error {:status 503
                                                                              :type :mystery})))
                  (assert.are.equal 401
                                    (response.status-from-body (openai-error {:type :invalid_request_error
                                                                              :code :invalid_api_key
                                                                              :message "Incorrect API key"})))
                  (assert.are.equal 429
                                    (response.status-from-body (openai-error {:type :insufficient_quota
                                                                              :code :insufficient_quota})))
                  (assert.are.equal 429
                                    (response.status-from-body (openai-error {:code :rate_limit_exceeded})))
                  (assert.are.equal 500
                                    (response.status-from-body (openai-error {:type :server_error})))
                  (assert.are.equal 400
                                    (response.status-from-body (openai-error {:type :brand_new_thing
                                                                              :code json.null})))
                  (assert.are.equal 400
                                    (response.status-from-body (openai-error {:message "?"})))))
            (it "maps OAuth string errors; unknown strings are a permanent 400"
                (fn []
                  (fn oauth [code]
                    (response.status-from-body (json.encode {:error code
                                                             :error_description "why"})))

                  (assert.are.equal 400 (oauth :invalid_grant))
                  (assert.are.equal 401 (oauth :invalid_client))
                  (assert.are.equal 403 (oauth :access_denied))
                  (assert.are.equal 503 (oauth :temporarily_unavailable))
                  (assert.are.equal 400 (oauth :never_heard_of_it))))
            (it "finds the error key however it is spelled on the wire"
                (fn []
                  (assert.are.equal 429
                                    (response.status-from-body "{\"\\u0065rror\":{\"type\":\"rate_limit_error\"}}"))
                  (assert.are.equal 401
                                    (response.status-from-body "  {\n \"error\" : {\"code\":401}}"))))
            (it "classifies a truncated (undecodable) envelope head by a prefix scan"
                (fn []
                  (assert.are.equal 429
                                    (response.status-from-body "{\"error\":{\"type\":\"rate_limit_error\",\"message\":\"aaa"))
                  (assert.are.equal 401
                                    (response.status-from-body "{\"error\":{\"code\":401,\"message\":\"aa"))
                  (assert.are.equal 400
                                    (response.status-from-body "{\"error\":\"invalid_grant\",\"error_description\":\"aa"))
                  (assert.is_nil (response.status-from-body "{\"choices\":[{\"text\":\"abc"))))
            (it "returns nil for bodies that are not a JSON error object"
                (fn []
                  (assert.is_nil (response.status-from-body nil))
                  (assert.is_nil (response.status-from-body ""))
                  (assert.is_nil (response.status-from-body "{\"content\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":null,\"output\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":[],\"output\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":{},\"output\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":\"\"}"))
                  (assert.is_nil (response.status-from-body "[{\"error\":{\"code\":401}}]"))
                  (assert.is_nil (response.status-from-body (.. "event: error\ndata: "
                                                                (anthropic-error :overloaded_error)
                                                                "\n\n")))))
            (it "ignores error = JSON null when the host's null sentinel is a table"
                (fn []
                  (assert.is_nil (response.status-from-decoded {:choices [{:text "hi"}]
                                                                :error TABLE-NULL}))
                  (with-table-null-backend (fn [r]
                                             (assert.is_nil (r.status-from-body "{\"choices\":[{\"text\":\"hi\"}],\"error\":null}"))
                                             (assert.are.equal 200
                                                               (. (r.normalize {:body "{\"choices\":[],\"error\":null}"})
                                                                  :status))
                                             (assert.are.equal 401
                                                               (r.status-from-body (anthropic-error :authentication_error)))))))))

(describe "provider_shared.response.normalize"
          (fn []
            (it "derives a status from an error body when none or 2xx was given"
                (fn []
                  (assert.are.equal 401
                                    (. (response.normalize {:body (anthropic-error :authentication_error)})
                                       :status))
                  (assert.are.equal 529
                                    (. (response.normalize {:status 200
                                                            :body (anthropic-error :overloaded_error)})
                                       :status))))
            (it "defaults a missing status to 200 for a non-error body"
                (fn []
                  (assert.are.equal 200
                                    (. (response.normalize {:body "data: {}\n\n"})
                                       :status))
                  (assert.are.equal 200 (. (response.normalize {}) :status))))
            (it "never overrides a non-2xx status or touches transport failures"
                (fn []
                  (assert.are.equal 503
                                    (. (response.normalize {:status 503
                                                            :body (anthropic-error :authentication_error)})
                                       :status))
                  (let [failure {:error "timeout" :curl-code 28}]
                    (assert.are.same {:error "timeout" :curl-code 28}
                                     (response.normalize failure)))))
            (it "request normalizes what fen.util.http.request returns"
                (fn []
                  (let [old-request http.request]
                    (set http.request
                         (fn [_] {:body (anthropic-error :rate_limit_error)}))
                    (let [(ok? resp) (pcall response.request {:url "x"})]
                      (set http.request old-request)
                      (assert.is_true ok?)
                      (assert.are.equal 429 resp.status)))))
            (it "request classifies a JSON body from on-chunk when resp.body is only the head"
                (fn []
                  ;; OpenAI puts message before type: the type is past the head.
                  (let [body (.. "{\"error\":{\"message\":\""
                                 (string.rep "x" 70000)
                                 "\",\"type\":\"rate_limit_error\"}}")
                        resp (stream-request body
                                             (split-at body [10 40000 69000])
                                             200)]
                    (assert.are.equal 429 resp.status)
                    (assert.are.equal body resp.body))))
            (it "request leaves an SSE stream's head body alone"
                (fn []
                  (let [body (.. "data: " (string.rep "y" 70000) "\n\n")
                        resp (stream-request body (split-at body [5 100]))]
                    (assert.are.equal 200 resp.status)
                    (assert.are.equal HEAD-CAP (length resp.body)))))))

;; Generators for the property tests.

(local KNOWN-TYPES [:invalid_request_error
                    :authentication_error
                    :permission_error
                    :rate_limit_error
                    :api_error
                    :overloaded_error
                    :server_error
                    :invalid_api_key
                    :insufficient_quota])

(local gen-key (prop.fmap #(.. "k" $1)
                          (prop.string (prop.choose [:a :b :c :d :_ :x :y :z])
                                       8)))

(local gen-type
       (prop.one-of [(prop.choose KNOWN-TYPES)
                     (prop.fmap #(.. "unknown_" $1) gen-key)]))

(local gen-scalar (prop.one-of [(prop.utf8-string 20)
                                (prop.int -1000 1000)
                                (prop.bool)
                                (prop.constant json.null)]))

(local gen-message (prop.utf8-string 40))

(fn gen-long-message [rng]
  (string.rep (prop.ascii-char rng) (rng:int 0 200000)))

(fn gen-anthropic-error [rng size]
  (json.encode {:type :error
                :error {:type (gen-type rng size)
                        :message (gen-message rng size)}}))

(local gen-http-code (prop.choose [400 401 403 429 500 503]))

(fn gen-openai-error [rng size]
  (let [err {:message (gen-message rng size)}]
    (case (rng:int 1 3)
      1 (set err.code (gen-http-code rng))
      2 (set err.code (gen-type rng size))
      _ (set err.type (gen-type rng size)))
    (json.encode {:error err})))

(local gen-oauth-code (prop.one-of [(prop.choose [:invalid_grant
                                                  :invalid_client
                                                  :access_denied])
                                    gen-key]))

(fn gen-string-error [rng size]
  (json.encode {:error (gen-oauth-code rng size)
                :error_description (gen-message rng size)}))

(fn gen-escaped-error [rng size]
  (.. "{\"\\u0065rror\":{\"type\":\"" (gen-type rng size)
      "\",\"message\":\"m\"}}"))

(local gen-empty-error (prop.choose [json.null json.empty-array {}]))

(fn gen-success-object [?error-gen]
  "A provider success object with random extra members and, sometimes, an
   `error` member that is null / [] / {}."
  (fn [rng size]
    (let [obj ((prop.map gen-key gen-scalar 6) rng size)]
      (case (rng:int 1 3)
        1 (set obj.choices
               [{:index 0 :message {:role :assistant :content "hi"}}])
        2 (set obj.content [{:type :text :text "hi"}])
        _ (set obj.output [{:type :message}]))
      (when (= 0 (rng:int 0 1))
        (set obj.error ((or ?error-gen gen-empty-error) rng size)))
      obj)))

(fn gen-sse [rng]
  (table.concat (fcollect [_ 1 (rng:int 1 4)]
                  (.. "event: message\ndata: "
                      (json.encode {:type :ping :n (rng:int 0 9)}) "\n\n"))))

(local gen-body (prop.one-of [gen-sse
                              (prop.fmap json.encode (gen-success-object))
                              gen-anthropic-error
                              gen-openai-error
                              gen-string-error
                              gen-escaped-error]))

(fn with-cuts [gen]
  "Pair a generated body with random sorted split offsets."
  (fn [rng size]
    (let [body (gen rng size)
          cuts (fcollect [_ 1 (rng:int 0 8)]
                 (rng:int 1 (+ 1 (length body))))]
      (table.sort cuts)
      {: body : cuts})))

(fn gen-large-envelope [rng size]
  (let [message (gen-long-message rng)
        t (gen-type rng size)]
    (if (= 0 (rng:int 0 1))
        (json.encode {:type :error :error {:type t : message}})
        (json.encode {:error {:type t : message}}))))

(describe "provider_shared.response properties"
          (fn []
            (it "chunk-split invariance: streaming classification matches the whole body"
                (fn []
                  (prop.check "chunk-split invariance" (with-cuts gen-body)
                              (fn [{: body : cuts}]
                                (let [whole (response.normalize {: body})
                                      streamed (stream-request body
                                                               (split-at body
                                                                         cuts))]
                                  (and (= whole.status streamed.status)
                                       (= whole.body streamed.body))))
                              {:n 300})))
            (it "never misclassifies a success object (both null representations)"
                (fn []
                  (prop.check "success stays 2xx (decoded)"
                              (gen-success-object (prop.choose [TABLE-NULL
                                                                json.null
                                                                json.empty-array
                                                                {}]))
                              (fn [obj]
                                (= nil (response.status-from-decoded obj))))
                  (prop.check "success stays 2xx (body)"
                              (prop.fmap json.encode (gen-success-object))
                              (fn [body]
                                (= 200
                                   (. (response.normalize {: body :status 200})
                                      :status))))
                  (with-table-null-backend (fn [r]
                                             (prop.check "success stays 2xx (body, table-null backend)"
                                                         (prop.fmap json.encode
                                                                    (gen-success-object))
                                                         (fn [body]
                                                           (= 200
                                                              (. (r.normalize {: body})
                                                                 :status))))))))
            (it "envelope truncation: a head-only resp.body classifies like the whole body"
                (fn []
                  (prop.check "envelope truncation"
                              (with-cuts gen-large-envelope)
                              (fn [{: body : cuts}]
                                (let [expected (response.status-from-body body)
                                      chunks (split-at body cuts)]
                                  (and expected
                                       (= expected
                                          (. (stream-request body chunks)
                                             :status))
                                       (= expected
                                          (. (stream-request body chunks 200)
                                             :status)))))
                              {:n 40})))))

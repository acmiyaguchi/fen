(local response (require :fen.extensions.provider_shared.response))
(local json (require :fen.util.json))
(local http (require :fen.util.http))

(fn anthropic-error [t]
  (json.encode {:type :error :error {:type t :message "boom"}}))

(fn openai-error [err]
  (json.encode {:error err}))

(describe "provider_shared.response.status-from-body"
          (fn []
            (it "maps Anthropic error types, unknown types to 500"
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
                                          :something_new 500})]
                    (assert.are.equal status
                                      (response.status-from-body (anthropic-error t))))))
            (it "maps OpenAI-compatible envelopes by numeric code, then code/type strings"
                (fn []
                  (assert.are.equal 401
                                    (response.status-from-body (openai-error {:code 401
                                                                              :message "No auth credentials found"})))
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
                  (assert.are.equal 500
                                    (response.status-from-body (openai-error {:message "?"})))))
            (it "returns nil for bodies that are not a lone JSON error object"
                (fn []
                  (assert.is_nil (response.status-from-body nil))
                  (assert.is_nil (response.status-from-body ""))
                  (assert.is_nil (response.status-from-body "{\"content\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":null,\"output\":[]}"))
                  (assert.is_nil (response.status-from-body "{\"error\":\"invalid_grant\"}"))
                  (assert.is_nil (response.status-from-body "{\"error\": {"))
                  (assert.is_nil (response.status-from-body (.. "event: error\ndata: "
                                                                (anthropic-error :overloaded_error)
                                                                "\n\n")))))))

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
                      (assert.are.equal 429 resp.status)))))))

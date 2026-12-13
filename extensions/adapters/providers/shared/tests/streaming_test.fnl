(local streaming (require :fen.extensions.provider_shared.streaming))

(fn pipeline [process-event]
  (streaming.make-stream-pipeline {:model "m"
                                   :new-state (fn [model]
                                                {: model :seen []})
                                   : process-event}))

(describe "provider_shared.streaming.make-stream-pipeline malformed frames"
          (fn []
            (it "records a data: null frame as a parser error instead of raising"
                (fn []
                  (let [(state parser parser-error) (pipeline (fn [state ev]
                                                                (table.insert state.seen
                                                                              ev.type)))]
                    (parser.feed "data: null\n\ndata: {\"type\":\"a\"}\n\n")
                    (assert.is_truthy (string.find parser-error.message
                                                   "malformed stream event" 1
                                                   true))
                    (assert.are.same [] state.seen))))
            (it "records a reducer error during feed or flush as a parser error"
                (fn []
                  (let [(state parser parser-error) (pipeline (fn [state ev]
                                                                (table.insert state.seen
                                                                              ev.type)
                                                                (when (= ev.type
                                                                         :bad)
                                                                  (error "attempt to index a nil value"))))]
                    (parser.feed "data: {\"type\":\"ok\"}\n\ndata: {\"type\":\"bad\"}")
                    (assert.is_nil parser-error.message)
                    (parser.finish)
                    (assert.is_truthy (string.find parser-error.message
                                                   "attempt to index" 1 true))
                    (parser.feed "\n\ndata: {\"type\":\"later\"}\n\n")
                    (assert.are.same [:ok :bad] state.seen))))
            (it "lets a non-string error (a cancellation marker) propagate"
                (fn []
                  (let [marker {:type :cancel-marker}
                        (_ parser parser-error) (pipeline (fn [] (error marker)))
                        (ok? err) (pcall parser.feed "data: {}\n\n")]
                    (assert.is_false ok?)
                    (assert.are.equal marker err)
                    (assert.is_nil parser-error.message))))))

(describe "provider_shared.streaming.finalize-stream"
          (fn []
            (fn finalize [resp]
              (var finished? false)
              (let [asst (streaming.finalize-stream {:api :test
                                                     :provider :test
                                                     :model "m"
                                                     :state {:saw-terminal? false}
                                                     :parser {:finish (fn []
                                                                        (set finished?
                                                                             true)
                                                                        (error "flushed a non-2xx body"))}
                                                     :parser-error {:message nil}
                                                     : resp})]
                (values asst finished?)))

            (it "does not flush the parser for a non-2xx response"
                (fn []
                  (let [(asst finished?) (finalize {:status 403
                                                    :body "event: error\ndata: null"})]
                    (assert.is_false finished?)
                    (assert.are.equal "HTTP 403: event: error\ndata: null"
                                      asst.error-message))))
            (it "reports a response with no status as an HTTP error, not a crash"
                (fn []
                  (let [(asst finished?) (finalize {:body "x"})]
                    (assert.is_false finished?)
                    (assert.are.equal "HTTP ?: x" asst.error-message))))))

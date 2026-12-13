;; fen.util.http lets a transport omit :status; the Decisions parsers then
;; accept the response only when the body itself is a valid answer payload.
(local json (require :fen.util.json))
(local jev (require :fen.extensions.decide.jev))
(local openai (require :fen.extensions.decide.openai))

(local QUESTIONS
       {:a {:type :noul
            :instructions "Is the task finished?"
            :criteria {:true "Finished." :false "Work remains."}}})

(local ERROR-BODY (json.encode {:error {:message "No auth credentials found"
                                        :code 401}}))

(describe "decide parse-response without an HTTP status"
          (fn []
            (it "jev accepts a valid body and rejects an error body"
                (fn []
                  (let [answers (jev.parse-response {:body (json.encode {:answers {:a {:type :noul
                                                                                       :noul 0.9}}})}
                                                    QUESTIONS)]
                    (assert.are.same {:a {:type :noul :noul 0.9}} answers))
                  (let [(answers reason) (jev.parse-response {:body ERROR-BODY}
                                                             QUESTIONS)]
                    (assert.is_nil answers)
                    (assert.are.equal "no HTTP status and no valid response: No auth credentials found"
                                      reason))))
            (it "openai accepts a valid body and rejects an error body"
                (fn []
                  (let [answers (openai.parse-response {:body (json.encode {:answers [{:type "predicate"
                                                                                       :name "a"
                                                                                       :probability 0.9}]})}
                                                       QUESTIONS)]
                    (assert.are.same {:type :noul :noul 0.9} answers.a))
                  (let [(answers reason) (openai.parse-response {:body ERROR-BODY}
                                                                QUESTIONS)]
                    (assert.is_nil answers)
                    (assert.are.equal "no HTTP status and no valid response: No auth credentials found"
                                      reason))))))

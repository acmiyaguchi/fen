;; Bus events the web presenter deliberately ignores instead of rendering as raw `<type>: ...` rows.

(local test-api (require :fen.core.extensions.test_api))
(local events (require :fen.core.extensions.events))
(local state (require :fen.extensions.web.state))
(local web (require :fen.extensions.web))

(describe "web presenter bus events"
          (fn []
            (before_each (fn []
                           (test-api.reset!)
                           (set state.transcript [])
                           (set state.status-info {})
                           (web.register (test-api.make-runtime-api :web))))
            (after_each (fn [] (test-api.reset!)))
            (it "does not turn hosted web search activity into transcript rows"
                (fn []
                  (events.emit {:type :hosted-tool
                                :phase :start
                                :name "web_search"
                                :id "ws_1"})
                  (events.emit {:type :hosted-tool
                                :phase :end
                                :name "web_search"
                                :id "ws_1"
                                :status "completed"
                                :detail "latest Lua"})
                  (assert.are.equal 0 (length state.transcript))
                  (assert.is_nil state.status-info.running-label)))
            (it "keeps pure-backend JSON null sentinels in copied tool rows"
                (fn []
                  ;; Pure's null is a function; copy-event drops functions but not it (#694).
                  (let [pure-json ((. (require :fen.testing.json_backends)
                                      :load-json) :absent)
                        saved-json (. package.loaded :fen.util.json)
                        saved-ingest (. package.loaded
                                        :fen.extensions.web.ingest)]
                    (tset package.loaded :fen.util.json pure-json)
                    (tset package.loaded :fen.extensions.web.ingest nil)
                    (let [(ok? ingest) (pcall require
                                              :fen.extensions.web.ingest)]
                      (tset package.loaded :fen.util.json saved-json)
                      (tset package.loaded :fen.extensions.web.ingest
                            saved-ingest)
                      (assert ok? ingest)
                      (ingest.append-event {:type :tool-call
                                            :name :read
                                            :id :call_1
                                            :detail pure-json.null
                                            :callback (fn [])
                                            :arguments {}})
                      (let [row (. state.transcript 1)]
                        (assert.are.equal pure-json.null row.detail)
                        (assert.is_nil row.callback))))))
            (it "still records ordinary info rows"
                (fn []
                  (events.emit {:type :info :text "hello"})
                  (assert.are.equal 1 (length state.transcript))
                  (assert.are.equal "hello" (. state.transcript 1 :text))))))

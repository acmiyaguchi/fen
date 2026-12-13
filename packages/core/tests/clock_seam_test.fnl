;; Core timestamps and tool durations come from the fen.util.clock seam (#697),
;; so embedded hosts never need os.time for them.

(local testing (require :fen.testing))

(fn reload-core! []
  (testing.reload-module :fen.util.clock)
  {:types (testing.reload-module :fen.core.types)
   :tools (testing.reload-module :fen.core.tools)})

(describe "core clock seam"
          (fn []
            (after_each (fn []
                          (testing.restore-clock!)
                          (tset package.loaded :fen.core.types nil)
                          (tset package.loaded :fen.core.tools nil)))
            (it "stamps messages with the backend's wall clock"
                (fn []
                  (testing.stub-clock! {:now-ms (fn [] 1700000000123)
                                        :monotonic-ms (fn [] 0)
                                        :sleep-ms (fn [_] nil)})
                  (let [{: types} (reload-core!)]
                    (assert.are.equal 1700000000123 (types.now-ms))
                    (assert.are.equal 1700000000123
                                      (. (types.user-message "hi") :timestamp)))))
            (it "reports fractional tool duration from the monotonic clock"
                (fn []
                  (local now {:ms 1000})
                  (testing.stub-clock! {:now-ms (fn [] 1700000000000)
                                        :monotonic-ms (fn [] now.ms)
                                        :sleep-ms (fn [_] nil)})
                  (let [{: types : tools} (reload-core!)
                        reg [{:name :probe
                              :label "Probe"
                              :description ""
                              :parameters {}
                              :execute (fn [_]
                                         (set now.ms (+ now.ms 250))
                                         {:content [(types.text-block "ok")]})}]
                        out (tools.execute-call reg
                                                {:type :tool-call
                                                 :id "call-1"
                                                 :name :probe
                                                 :arguments {}}
                                                {})]
                    (assert.are.equal 0.25 out.duration-seconds))))))

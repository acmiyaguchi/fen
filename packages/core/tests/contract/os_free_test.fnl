;; Headless-path modules reach time and env only through the clock and path
;; seams: their functions run with global `os` removed (#698 groundwork).

(local h (require :fen.testing))
(local log-sink (require :fen.util.log.sink))

(local ENV {:FEN_LOG "debug" :AGENT_FENNEL_RETRY "0"})
(local NOW-MS 1445412470000)

; 2015-10-21T07:27:50Z

(local MODULES [:fen.util.time
                :fen.util.log
                :fen.util.wire
                :fen.util.id
                :fen.extensions.provider_shared.retry])

(fn without-os [thunk]
  (let [saved _G.os]
    (set _G.os nil)
    (let [(ok? res) (pcall thunk)]
      (set _G.os saved)
      (if ok? res (error res 0)))))

(fn load-all! []
  (collect [_ name (ipairs MODULES)]
    (values name (h.reload-module name))))

(fn drop-all! []
  (each [_ name (ipairs MODULES)]
    (tset package.loaded name nil)))

(describe "headless path without global os"
          (fn []
            (before_each (fn []
                           (h.stub-path-vfs! {:getenv (fn [name] (. ENV name))})
                           (h.stub-clock! {:now-ms (fn [] NOW-MS)
                                           :monotonic-ms (fn [] 0)
                                           :sleep-ms (fn [_] nil)})
                           (h.stub-random! {:bytes (fn [n] (string.rep "r" n))})
                           (set log-sink.level nil)))
            (after_each (fn []
                          (set log-sink.level nil)
                          (h.restore-log-fallback!)
                          (h.restore-path-vfs!)
                          (h.restore-clock!)
                          (h.restore-random!)
                          (drop-all!)))
            (it "removing os really breaks direct os access"
                (fn []
                  (assert.has_error (fn []
                                      (without-os #(os.time))))))
            (it "log reads FEN_LOG and stamps lines through the seams"
                (fn []
                  (let [lines []
                        mods (load-all!)
                        log (. mods :fen.util.log)]
                    (h.stub-log-fallback! #(table.insert lines $1))
                    (without-os (fn []
                                  (assert.is_true (log.enabled? :debug))
                                  (log.debug "hello")
                                  (assert.are.equal "2015-10-21T07:27:50Z"
                                                    (log.timestamp))))
                    (assert.are.same ["[debug] hello\n"] lines)
                    (assert.are.equal "2015-10-21T07:27:50Z"
                                      (. (log.list-recent) 1 :timestamp)))))
            (it "wire stamps normalized events from the clock seam"
                (fn []
                  (let [wire (. (load-all!) :fen.util.wire)
                        ev (without-os #(wire.normalize {:type :status
                                                         :text "hi"}))]
                    (assert.are.equal "2015-10-21T07:27:50Z" ev.timestamp))))
            (it "id derives uuidv7 time bits from the clock seam"
                (fn []
                  (let [id (. (load-all!) :fen.util.id)
                        u (without-os #(id.uuidv7))]
                    (assert.are.equal (string.format "%012x"
                                                     (* (// NOW-MS 1000) 1000))
                                      (.. (string.sub u 1 8)
                                          (string.sub u 10 13))))))
            (it "retry reads the env gate and HTTP-date delay through the seams"
                (fn []
                  (let [retry (. (load-all!)
                                 :fen.extensions.provider_shared.retry)]
                    (without-os (fn []
                                  (assert.are.equal 1
                                                    (. (retry.options :p {})
                                                       :max-attempts))
                                  ;; Retry-After is 10s after the stubbed clock.
                                  (assert.are.equal 10000
                                                    (retry.parse-retry-after {:Retry-After "Wed, 21 Oct 2015 07:28:00 GMT"})))))))))

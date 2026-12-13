;; Clock seam tests (#472): the public module dispatches through an injectable
;; backend, and the default backend wraps the fen_process native clock.

(local testing (require :fen.testing))

(describe "util.clock backend seam"
          (fn []
            (after_each (fn []
                          (testing.restore-clock!)))
            (it "dispatches monotonic-ms and sleep-ms through the injected backend"
                (fn []
                  (var sleeps [])
                  (testing.stub-clock! {:monotonic-ms (fn [] 4242)
                                        :sleep-ms (fn [ms]
                                                    (table.insert sleeps ms)
                                                    true)})
                  (let [clock (testing.reload-module :fen.util.clock)]
                    (assert.are.equal 4242 (clock.monotonic-ms))
                    (clock.sleep-ms 17)
                    (clock.sleep-ms 3)
                    (assert.are.same [17 3] sleeps))))
            (it "dispatches now-ms through the injected backend"
                (fn []
                  (testing.stub-clock! {:now-ms (fn [] 1700000000123)})
                  (let [clock (testing.reload-module :fen.util.clock)]
                    (assert.are.equal 1700000000123 (clock.now-ms)))))
            (it "uses the fen_process native backend by default"
                (fn []
                  (testing.restore-clock!)
                  (let [clock (testing.reload-module :fen.util.clock)
                        t0 (clock.monotonic-ms)]
                    (assert.is_true (>= t0 0))
                    (clock.sleep-ms 5)
                    (let [t1 (clock.monotonic-ms)]
                      (assert.is_true (>= t1 t0))))))
            (it "native now-ms is integer epoch milliseconds near os.time"
                (fn []
                  (testing.restore-clock!)
                  (let [clock (testing.reload-module :fen.util.clock)
                        ms (clock.now-ms)]
                    (assert.are.equal ms (math.floor ms))
                    (assert.is_true (< (math.abs (- ms (* (os.time) 1000)))
                                       2000)))))
            (it "fails at load naming a primitive the injected backend lacks"
                (fn []
                  (tset package.loaded :fen.util.clock.backend
                        {:monotonic-ms (fn [] 0) :sleep-ms (fn [_] nil)})
                  (tset package.loaded :fen.util.clock nil)
                  (let [(ok? err) (pcall require :fen.util.clock)]
                    (assert.is_false ok?)
                    (assert.are.equal "fen.util.clock: backend module fen.util.clock.backend lacks required function now-ms"
                                      err)
                    (assert.is_nil (. package.loaded :fen.util.clock)))))
            (it "native backend loads without its C modules and requires each on first use"
                (fn []
                  (let [saved {}
                        names [:fen_process :socket.core]]
                    (each [_ name (ipairs names)]
                      (tset saved name
                            [(. package.loaded name) (. package.preload name)])
                      (tset package.loaded name nil)
                      (tset package.preload name
                            #(error (.. name " unavailable (test)"))))
                    (tset package.loaded :fen.util.clock.backends.native nil)
                    (let [(ok? native) (pcall require
                                              :fen.util.clock.backends.native)
                          (now-ok? now-err) (when ok? (pcall native.now-ms))
                          (mono-ok? mono-err) (when ok?
                                                (pcall native.monotonic-ms))]
                      (each [_ name (ipairs names)]
                        (let [[loaded preload] (. saved name)]
                          (tset package.loaded name loaded)
                          (tset package.preload name preload)))
                      (tset package.loaded :fen.util.clock.backends.native nil)
                      (assert ok? native)
                      (assert.is_false now-ok?)
                      (assert.truthy (string.find now-err
                                                  "socket.core unavailable"))
                      (assert.is_false mono-ok?)
                      (assert.truthy (string.find mono-err
                                                  "fen_process unavailable"))))))
            (it "requiring the clock never pulls in the subprocess module"
                (fn []
                  (tset package.loaded :fen.util.process nil)
                  (testing.restore-clock!)
                  (testing.reload-module :fen.util.clock)
                  (assert.is_nil (. package.loaded :fen.util.process))))))

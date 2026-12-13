;; Protected-call seam tests (#696): fen.util.protect has xpcall semantics,
;; stays yield-transparent, and dispatches through an injectable backend.

(local testing (require :fen.testing))

(describe "util.protect"
          (fn []
            (after_each (fn []
                          (testing.restore-protect!)))
            (it "passes every return value through on success"
                (fn []
                  (let [protect (require :fen.util.protect)
                        r (table.pack (protect.call (fn [a b]
                                                      (values a nil b))
                                                    nil :x :y))]
                    (assert.are.equal 4 r.n)
                    (assert.are.same [true :x nil :y] [(table.unpack r 1 r.n)]))))
            (it "returns false and the handler result on error"
                (fn []
                  (let [protect (require :fen.util.protect)
                        seen []
                        (ok? result) (protect.call #(error {:code 7})
                                                   (fn [e]
                                                     (table.insert seen e)
                                                     :handled))]
                    (assert.is_false ok?)
                    (assert.are.equal :handled result)
                    (assert.are.same [{:code 7}] seen))))
            (it "defaults the handler to debug.traceback"
                (fn []
                  (let [protect (require :fen.util.protect)
                        (ok? result) (protect.call #(error "boom"))]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find result "boom" 1 true))
                    (assert.is_truthy (string.find result "stack traceback" 1
                                                   true)))))
            (it "lets a yield inside f pass through to the resumer"
                (fn []
                  (let [protect (require :fen.util.protect)
                        co (coroutine.create (fn []
                                               (protect.call (fn []
                                                               (let [a (coroutine.yield :first)
                                                                     b (coroutine.yield (.. :got-
                                                                                            a))]
                                                                 (values :done
                                                                         b))))))]
                    (assert.are.same [true :first] [(coroutine.resume co)])
                    (assert.are.same [true :got-one]
                                     [(coroutine.resume co :one)])
                    (assert.are.same [true true :done :two]
                                     [(coroutine.resume co :two)])
                    (assert.are.equal :dead (coroutine.status co)))))
            (it "dispatches through an injected backend, passing the handler through"
                (fn []
                  (let [calls []
                        protect (require :fen.util.protect)]
                    (testing.stub-protect! {:xpcall (fn [f handler ...]
                                                      (table.insert calls
                                                                    handler)
                                                      (xpcall f handler ...))})
                    ;; Rebuilt in place, so the captured table sees the host backend.
                    (assert.are.equal protect (require :fen.util.protect))
                    (assert.are.same [true 3]
                                     [(protect.call #(+ $1 $2) nil 1 2)])
                    (let [h (fn [e] e)]
                      (protect.call #(error :x) h)
                      (assert.are.same [debug.traceback h] calls)))))))

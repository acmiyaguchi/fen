;; Protected-call seam tests (#696): fen.util.protect has xpcall semantics,
;; stays yield-transparent, and dispatches through an injectable backend.

(local testing (require :fen.testing))
(local prop (require :fen.testing.prop))

(fn gen-pack [rng size pool]
  "A random pack of up to 4 values from pool, nils anywhere (trailing too)."
  (let [n (rng:int 0 (math.min 4 size))
        out {: n}]
    (for [i 1 n]
      (tset out i (. pool (rng:int 1 pool.n))))
    out))

(fn same-pack? [a b]
  (var same? (= a.n b.n))
  (for [i 1 a.n]
    (when (not (rawequal (. a i) (. b i)))
      (set same? false)))
  same?)

(fn gen-case [rng size]
  "f's args, the yields it makes and the resume values it gets back, then a
   return pack or a raised error value (string, table, nil, number); in-co?
   runs it inside a driver coroutine (yields only happen there)."
  (let [pool {:n 6 1 nil 2 false 3 1 4 :s 5 {:t 1} 6 nil}
        yields (fcollect [_ 1 (rng:int 0 (math.min 3 size))]
                 {:out (gen-pack rng size pool) :back (gen-pack rng size pool)})]
    {:args (gen-pack rng size pool)
     : yields
     :in-co? (= 1 (rng:int 0 1))
     :raise? (= 1 (rng:int 0 1))
     :err (. [(.. "err-" (rng:int 1 99))
              {:err (rng:int 1 99)}
              nil
              (rng:int 1 99)] (rng:int 1 4))
     :ret (gen-pack rng size pool)}))

(fn gen-nesting [rng size]
  {:depth (rng:int 0 (math.min 5 size))
   :yield-at (rng:int 0 5)
   :in-co? (= 1 (rng:int 0 1))})

(fn run-case [protect spec in-co?]
  "Run case through protect.call (inside a driver coroutine when in-co?);
   return the observed trace: args f saw, each yield out/resume back, the
   handler's error object, and protect.call's result pack."
  (let [trace {:yields [] :handler-errs []}
        f (fn [...]
            (set trace.args (table.pack ...))
            (when in-co?
              (each [_ y (ipairs spec.yields)]
                (table.insert trace.yields
                              (table.pack (coroutine.yield (table.unpack y.out
                                                                         1
                                                                         y.out.n))))))
            (if spec.raise?
                (error spec.err 0)
                (table.unpack spec.ret 1 spec.ret.n)))
        handler (fn [err]
                  (table.insert trace.handler-errs err)
                  err)
        call #(table.pack (protect.call f handler
                                        (table.unpack spec.args 1 spec.args.n)))]
    (if in-co?
        (let [co (coroutine.create call)
              outs []]
          (var r (table.pack (coroutine.resume co)))
          (var i 0)
          (while (and (. r 1) (not= (coroutine.status co) :dead))
            (set i (+ i 1))
            (table.insert outs (table.pack (table.unpack r 2 r.n)))
            (let [back (. spec.yields i :back)]
              (set r
                   (table.pack (coroutine.resume co
                                                 (table.unpack back 1 back.n))))))
          (assert (. r 1) (tostring (. r 2)))
          (set trace.outs outs)
          (set trace.result (. r 2)))
        (set trace.result (call)))
    trace))

(fn same-trace? [a b]
  (and (same-pack? a.args b.args) (same-pack? a.result b.result)
       (= (length a.yields) (length b.yields))
       (= (length (or a.outs [])) (length (or b.outs [])))
       (= (length a.handler-errs) (length b.handler-errs))
       (accumulate [ok? true i y (ipairs a.yields)]
         (and ok? (same-pack? y (. b.yields i))
              (same-pack? (. a.outs i) (. b.outs i))))
       (accumulate [ok? true i e (ipairs a.handler-errs)]
         (and ok? (rawequal e (. b.handler-errs i))))))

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
                      (assert.are.same [protect.traceback h] calls)))))
            (it "gives a custom handler the failed coroutine under a coroutine backend"
                (fn []
                  (let [protect (require :fen.util.protect)
                        seen []
                        handler (fn [...]
                                  (table.insert seen (table.pack ...))
                                  :handled)]
                    (protect.call #(error :x 0) handler)
                    (testing.stub-protect! (testing.coroutine-protect-backend))
                    (protect.call #(error :y 0) handler)
                    (assert.are.equal 1 (. seen 1 :n))
                    (assert.are.equal :x (. seen 1 1))
                    (assert.are.equal 2 (. seen 2 :n))
                    (assert.are.equal :y (. seen 2 1))
                    (assert.are.equal :thread (type (. seen 2 2)))
                    (assert.are.equal :dead (coroutine.status (. seen 2 2))))))

            (fn protect-uniquely-named-failure []
              (error "named boom"))

            (fn assert-named-traceback [protect]
              (let [marker {:cancel true}
                    (ok? tb) (protect.call #(do
                                              (protect-uniquely-named-failure)
                                              nil))
                    (ok2? passed) (protect.call #(error marker)
                                                #(if (= $1 marker) $1
                                                     (protect.traceback $1 $2)))]
                (assert.is_false ok?)
                (assert.is_truthy (string.find tb "named boom" 1 true))
                (assert.is_truthy (string.find tb
                                               "protect_uniquely_named_failure"
                                               1 true)
                                  tb)
                (assert.is_false ok2?)
                (assert.are.equal marker passed)))

            (it "default traceback reports the failing frame and passes error objects through, natively"
                (fn []
                  (assert-named-traceback (require :fen.util.protect))))
            (it "default traceback reports the failing frame and passes error objects through, coroutine backend"
                (fn []
                  (testing.stub-protect! (testing.coroutine-protect-backend))
                  (assert-named-traceback (require :fen.util.protect))))
            (it "property: native and coroutine backends are observationally equivalent"
                (fn []
                  (let [protect (require :fen.util.protect)]
                    (prop.check "protect backends equivalent" gen-case
                                (fn [spec]
                                  (testing.restore-protect!)
                                  (let [native (run-case protect spec
                                                         spec.in-co?)]
                                    (testing.stub-protect! (testing.coroutine-protect-backend))
                                    (same-trace? native
                                                 (run-case protect spec
                                                           spec.in-co?))))
                                {:n 300 :max-size 6}))))
            (it "property: nested protected calls keep the caller's logical coroutine"
                (fn []
                  (let [protect (require :fen.util.protect)]
                    (each [_ backend (ipairs [:native :coroutine])]
                      (if (= backend :native)
                          (testing.restore-protect!)
                          (testing.stub-protect! (testing.coroutine-protect-backend)))
                      (prop.check (.. "logical owner survives nesting, "
                                      backend)
                                  gen-nesting
                                  (fn [{: depth : yield-at : in-co?}]
                                    (let [seen []]
                                      (fn nest [level]
                                        (table.insert seen
                                                      (table.pack (protect.running)))
                                        (when (and in-co? (= level yield-at))
                                          (coroutine.yield level))
                                        (when (< level depth)
                                          (let [(ok? err) (protect.call #(nest (+ level
                                                                                  1)))]
                                            (assert ok? err))))

                                      (fn outer []
                                        (let [expected (table.pack (coroutine.running))]
                                          (nest 0)
                                          expected))

                                      (let [expected (if in-co?
                                                         (let [co (coroutine.create outer)]
                                                           (var r
                                                                (table.pack (coroutine.resume co)))
                                                           (while (and (. r 1)
                                                                       (not= (coroutine.status co)
                                                                             :dead))
                                                             (set r
                                                                  (table.pack (coroutine.resume co))))
                                                           (assert (. r 1)
                                                                   (tostring (. r
                                                                                2)))
                                                           (. r 2))
                                                         (outer))]
                                        (and (= (+ depth 1) (length seen))
                                             (accumulate [ok? true _ got (ipairs seen)]
                                               (and ok?
                                                    (same-pack? expected got)))))))
                                  {:n 100 :max-size 5})))))))

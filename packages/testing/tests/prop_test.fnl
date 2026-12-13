(local h (require :fen.testing))
(local prop (require :fen.testing.prop))

(fn draw [gen seed n]
  (let [rng (prop.rng seed)]
    (fcollect [i 1 n] (gen rng 20))))

(fn utf8-valid? [s]
  (not= nil (utf8.len s)))

(describe "fen.testing.prop rng"
          (fn []
            (it "is deterministic per seed"
                (fn []
                  (assert.are.same (draw (prop.int 0 1000) 42 50)
                                   (draw (prop.int 0 1000) 42 50))
                  (assert.are_not.same (draw (prop.int 0 1000) 42 50)
                                       (draw (prop.int 0 1000) 43 50))))
            (it "pins the xorshift32 sequence across hosts"
                (fn []
                  (let [r (prop.rng 1)]
                    (assert.are.same [270369 67634689 2647435461]
                                     [(r:next) (r:next) (r:next)]))))
            (it "respects int bounds and float range"
                (fn []
                  (prop.check "int in bounds" (prop.int -5 7)
                              (fn [x]
                                (and (math.type x) (<= -5 x) (<= x 7)))
                              {:n 500})
                  (let [r (prop.rng 9)]
                    (for [_ 1 500]
                      (let [f (r:float)]
                        (assert.is_true (and (<= 0 f) (< f 1))))))))))

(describe "fen.testing.prop generators"
          (fn []
            (it "produces bounded lists, byte strings, and valid UTF-8"
                (fn []
                  (prop.check "list max" (prop.list (prop.int 0 9) 4)
                              #(<= (length $) 4))
                  (prop.check "bytes are bytes" (prop.bytes)
                              #(= :string (type $)))
                  (prop.check "utf8 valid" (prop.utf8-string) utf8-valid?
                              {:n 300})))
            (it "covers the full byte range"
                (fn []
                  (let [seen {}
                        rng (prop.rng 7)]
                    (for [_ 1 5000]
                      (tset seen (string.byte (prop.byte-char rng)) true))
                    (assert.is_true (. seen 0))
                    (assert.is_true (. seen 255)))))
            (it "builds bounded JSON-like trees"
                (fn []
                  (let [leaf (prop.one-of [(prop.int -9 9)
                                           (prop.bool)
                                           (prop.string)
                                           (prop.constant :null)])
                        tree (prop.recursive leaf
                                             (fn [child]
                                               (prop.frequency [[1
                                                                 (prop.list child
                                                                            3)]
                                                                [1
                                                                 (prop.map (prop.string nil
                                                                                        3)
                                                                           child
                                                                           3)]]))
                                             2)]
                    (fn depth [v]
                      (if (= :table (type v))
                          (accumulate [d 1 _ x (pairs v)]
                            (math.max d (+ 1 (depth x))))
                          0))

                    (prop.check "tree depth" tree #(<= (depth $) 2)))))
            (it "maps with fmap and choose"
                (fn []
                  (prop.check "even" (prop.fmap #(* 2 $) (prop.int 0 50))
                              #(= 0 (% $ 2)))
                  (prop.check "choice" (prop.choose [:a :b])
                              #(or (= $ :a) (= $ :b)))))))

(describe "fen.testing.prop check"
          (fn []
            (after_each (fn [] (h.restore-getenv!)))
            (it "returns true for a true property"
                (fn []
                  (assert.is_true (prop.check "always" (prop.int 0 1) #true))))
            (it "reports name, seed, and case for a false property"
                (fn []
                  (let [(ok? err) (pcall prop.check "never small"
                                         (prop.int 0 10) #(> $ 100) {:seed 1234})]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find err "never small" 1 true))
                    (assert.is_truthy (string.find err "seed 1234" 1 true))
                    (assert.is_truthy (string.find err "case 1" 1 true)))))
            (it "reports errors raised by the property"
                (fn []
                  (let [(ok? err) (pcall prop.check "boom" (prop.int 0 1)
                                         #(error "kaboom"))]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find err "kaboom" 1 true)))))
            (it "reads FEN_PROP_SEED at check time"
                (fn []
                  (h.stub-getenv! (fn [name orig]
                                    (if (= name :FEN_PROP_SEED) "777"
                                        (orig name))))
                  (assert.are.equal 777
                                    (. (prop.run "env" (prop.int 0 1) #true)
                                       :seed))))
            (it "shrinks a failing list case"
                (fn []
                  (let [r (prop.run "short lists" (prop.list (prop.int 0 9))
                                    #(< (length $) 3)
                                    {:seed 5 :n 4 :max-size 30})]
                    (assert.is_false r.ok?)
                    (assert.is_true (>= (length r.value) 3))
                    (assert.is_true (< (length r.value) (length r.original))))))))

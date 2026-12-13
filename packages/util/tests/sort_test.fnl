;; fen.util.sort.stable! and json's deterministic key order do not depend on the
;; host's table.sort (#698). Rerun a failure with FEN_PROP_SEED.

(local prop (require :fen.testing.prop))
(local sorts (require :fen.testing.sorts))
(local sort (require :fen.util.sort))
(local json (require :fen.util.json))

(fn shuffle [rng xs]
  (let [out (icollect [_ x (ipairs xs)] x)]
    (for [i (length out) 2 -1]
      (let [j (rng:int 1 i)
            v (. out i)]
        (tset out i (. out j))
        (tset out j v)))
    out))

(fn by-k [a b] (< a.k b.k))

;; Few distinct keys, so most lists are full of ties.
(local tied-records (prop.list (fn [rng] {:k (rng:int 0 3)}) 40))

(fn same-elements? [xs ys]
  (and (= (length xs) (length ys))
       (accumulate [ok? true i x (ipairs xs)]
         (and ok? (rawequal x (. ys i))))))

(fn sorted-with [table-sort list lt]
  (sorts.with-table-sort table-sort
    #(sort.stable! (icollect [_ x (ipairs list)] x) lt)))

(describe "fen.util.sort.stable!"
          (fn []
            (it "property: matches a stable insertion sort under any table.sort"
                (fn []
                  (prop.check "stable! is the stable sort" tied-records
                              (fn [list]
                                (let [expected (icollect [_ x (ipairs list)] x)]
                                  (sorts.insertion! expected by-k)
                                  (and (same-elements? expected
                                                       (sorted-with table.sort
                                                                    list by-k))
                                       (same-elements? expected
                                                       (sorted-with sorts.tie-reversing!
                                                                    list by-k))
                                       (same-elements? expected
                                                       (sorted-with sorts.insertion!
                                                                    list by-k)))))
                              {:n 200})))
            (it "keeps tied elements in input order and returns the list"
                (fn []
                  (let [a {:k 1 :id :a}
                        b {:k 0 :id :b}
                        c {:k 1 :id :c}
                        list [a b c]]
                    (assert.are.equal list
                                      (sorts.with-table-sort sorts.tie-reversing!
                                        #(sort.stable! list by-k)))
                    (assert.are.same [:b :a :c]
                                     (icollect [_ x (ipairs list)] x.id)))))
            (it "property: the reference sorts are sorts and the order checker accepts a strict weak order"
                (fn []
                  (prop.check "reference sorts agree on keys" tied-records
                              (fn [list]
                                (let [ins (icollect [_ x (ipairs list)] x)
                                      rev (icollect [_ x (ipairs list)] x)]
                                  (sorts.insertion! ins by-k)
                                  (sorts.tie-reversing! rev by-k)
                                  (accumulate [ok? true i x (ipairs ins)]
                                    (and ok? (= x.k (. rev i :k))
                                         (or (= i 1)
                                             (<= (. ins (- i 1) :k) x.k)))))))
                  (prop.check "by-k is a strict weak order"
                              (prop.list (fn [rng] {:k (rng:int 0 2)}) 3)
                              (fn [[a b c]]
                                (or (not c)
                                    (sorts.strict-weak-order? by-k a b c))))
                  (assert.is_false (sorts.strict-weak-order? #(<= $1.k $2.k)
                                                             {:k 1} {:k 1}
                                                             {:k 1}))))))

;; Keys whose tostring collides across types or values.
(local KEYS [1 "1" 2 "2" "a" "b" true "true" 0.1 "0.1" 1.5 "1.5"])

(describe "fen.util.json.encode-deterministic"
          (fn []
            (it "property: key order ignores insertion order and the host's table.sort"
                (fn []
                  (prop.check "deterministic json keys"
                              (fn [rng size]
                                (let [keys (shuffle rng KEYS)]
                                  (fcollect [i 1 (rng:int 1 (length keys))]
                                    (. keys i))))
                              (fn [keys]
                                (let [build (fn [ks]
                                              (collect [_ k (ipairs ks)]
                                                (values k
                                                        (.. (type k) ":"
                                                            (tostring k)))))
                                      forward (build keys)
                                      backward (build (fcollect [i (length keys) 1 -1]
                                                        (. keys i)))
                                      expected (json.encode-deterministic forward)]
                                  (and (= expected
                                          (json.encode-deterministic backward))
                                       (= expected
                                          (sorts.with-table-sort sorts.tie-reversing!
                                            #(json.encode-deterministic backward)))
                                       (= expected
                                          (sorts.with-table-sort sorts.insertion!
                                            #(json.encode-deterministic forward))))))
                              {:n 200})))))

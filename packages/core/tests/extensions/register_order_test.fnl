;; Registry orderings do not depend on the host's table.sort (#698): the shared
;; register comparators are strict weak orders, and sorting with
;; fen.util.sort.stable! gives one result for any correct sort. Rerun a
;; failure with FEN_PROP_SEED.

(local prop (require :fen.testing.prop))
(local sorts (require :fen.testing.sorts))
(local sort (require :fen.util.sort))
(local contribution (require :fen.core.extensions.register.contribution))
(local tool (require :fen.core.extensions.register.tool))
(local extensions (require :fen.core.extensions.test_api))

;; Few values per field, so ties on every key are common.
(fn record [rng]
  (let [r {:order (prop.choose [nil 10 50 90]) :name (prop.choose [nil :x :y])}
        owner ((prop.choose [nil :a :b]) rng)]
    (set r.order (r.order rng))
    (set r.name (r.name rng))
    ;; Registry views carry :__owner; list copies carry :owner.
    (if (= 1 (rng:int 0 1))
        (set r.__owner owner)
        (set r.owner owner))
    r))

(local COMPARATORS
       {:by-order-50 (contribution.by-order 50)
        :by-order-100 (contribution.by-order 100)
        :by-owner-name contribution.by-owner-name})

(fn shuffle [rng xs]
  (let [out (icollect [_ x (ipairs xs)] x)]
    (for [i (length out) 2 -1]
      (let [j (rng:int 1 i)
            v (. out i)]
        (tset out i (. out j))
        (tset out j v)))
    out))

(fn sorted-with [table-sort list lt]
  (sorts.with-table-sort table-sort
    #(sort.stable! (icollect [_ x (ipairs list)] x) lt)))

(fn ids-of [list]
  (table.concat (icollect [_ r (ipairs list)] r.id) ","))

(fn equivalent-sequences? [lt xs ys]
  "Same length and tied under lt at every position."
  (and (= (length xs) (length ys))
       (accumulate [ok? true i x (ipairs xs)]
         (let [y (. ys i)]
           (and ok? (not (lt x y)) (not (lt y x)))))))

(describe "register comparators"
          (fn []
            (each [label lt (pairs COMPARATORS)]
              (it (.. "property: " label " is a strict weak order")
                  (fn []
                    (prop.check (.. label " strict weak order")
                                (fn [rng]
                                  [(record rng) (record rng) (record rng)])
                                (fn [[a b c]]
                                  (sorts.strict-weak-order? lt a b c))
                                {:n 300})))
              (it (.. "property: " label
                      " sorts alike under any table.sort and input permutation")
                  (fn []
                    (prop.check (.. label " deterministic")
                                (fn [rng size]
                                  (let [list (fcollect [i 1 (rng:int 0
                                                                     (+ size 2))]
                                               (doto (record rng) (tset :id i)))]
                                    {: list :shuffled (shuffle rng list)}))
                                (fn [{: list : shuffled}]
                                  (let [expected (icollect [_ x (ipairs list)]
                                                   x)]
                                    (sorts.insertion! expected lt)
                                    ;; Same input: the same elements in the same order.
                                    (and (= (ids-of expected)
                                            (ids-of (sorted-with table.sort
                                                                 list lt))
                                            (ids-of (sorted-with sorts.tie-reversing!
                                                                 list lt)))
                                         ;; Any input order: the same sequence up to ties.
                                         (equivalent-sequences? lt expected
                                                                (sorted-with sorts.tie-reversing!
                                                                             shuffled
                                                                             lt)))))
                                {:n 200}))))))

(describe "tool.merged"
          (fn []
            (before_each #(extensions.reset!))
            (after_each #(extensions.reset!))
            (it "orders equal-named tools by fold position under any table.sort"
                (fn []
                  (let [base [{:name :b :id 1}
                              {:name :a :id 2}
                              {:name :b :id 3}
                              {:name :c :id 4}
                              {:name :b :id 5}]
                        ids (fn []
                              (icollect [_ t (ipairs (tool.merged base))]
                                t.id))]
                    (assert.are.same [2 1 3 5 4] (ids))
                    (assert.are.same [2 1 3 5 4]
                                     (sorts.with-table-sort sorts.tie-reversing!
                                       ids)))))))

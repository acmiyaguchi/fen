;; Reference sorts and comparator checks for sort-determinism tests (#698).
;;
;; fen may run on hosts whose table.sort is not Lua's (Picotron installs a
;; merge sort), so tests compare fen's sorts against these references:
;; `insertion!` is a stable sort, `tie-reversing!` a correct sort that orders
;; tied elements the opposite way. Both have table.sort's signature. A sort
;; whose result is the same under both and under table.sort does not depend on
;; the host's algorithm.

(local M {})

(fn default-lt [a b] (< a b))

;; @doc fen.testing.sorts.insertion!
;; kind: function
;; signature: (insertion! list ?lt) -> nil
;; summary: Stable insertion sort with table.sort's signature: tied elements keep input order.
;; tags: testing sort determinism
(fn M.insertion! [list ?lt]
  (let [lt (or ?lt default-lt)]
    (for [i 2 (length list)]
      (let [v (. list i)]
        (var j (- i 1))
        (while (and (>= j 1) (lt v (. list j)))
          (tset list (+ j 1) (. list j))
          (set j (- j 1)))
        (tset list (+ j 1) v)))))

;; @doc fen.testing.sorts.tie-reversing!
;; kind: function
;; signature: (tie-reversing! list ?lt) -> nil
;; summary: Correct sort with table.sort's signature that puts tied elements in reverse input order, modelling a host sort that breaks ties differently from Lua's.
;; tags: testing sort determinism
(fn M.tie-reversing! [list ?lt]
  (let [lt (or ?lt default-lt)
        n (length list)]
    ;; Reverse, then sort stably: ties end up in reverse input order.
    (for [i 1 (// n 2)]
      (let [j (- (+ n 1) i)
            v (. list i)]
        (tset list i (. list j))
        (tset list j v)))
    (M.insertion! list lt)))

;; @doc fen.testing.sorts.with-table-sort
;; kind: function
;; signature: (with-table-sort sort f) -> any
;; summary: Call f with the global table.sort replaced by sort, restoring it afterwards even if f raises.
;; tags: testing sort determinism
(fn M.with-table-sort [sort f]
  (let [real table.sort]
    (set table.sort sort)
    (let [r (table.pack (pcall f))]
      (set table.sort real)
      (when (not (. r 1))
        (error (. r 2) 0))
      (table.unpack r 2 r.n))))

;; @doc fen.testing.sorts.strict-weak-order?
;; kind: function
;; signature: (strict-weak-order? lt a b c) -> (boolean ?string)
;; summary: Check lt on one triple in every arrangement: irreflexive, asymmetric, transitive, and with transitive incomparability (ties). Returns false and the broken law on failure.
;; tags: testing sort determinism property
(fn M.strict-weak-order? [lt a b c]
  (let [tie? (fn [x y]
               (and (not (lt x y)) (not (lt y x))))
        law (fn [x y z]
              (if (lt x x) :irreflexive (and (lt x y) (lt y x)) :asymmetric
                  (and (lt x y) (lt y z) (not (lt x z))) :transitive
                  (and (tie? x y) (tie? y z) (not (tie? x z)))
                  :incomparability-transitive))
        broken (or (law a b c) (law a c b) (law b a c) (law b c a) (law c a b)
                   (law c b a))]
    (if broken
        (values false broken)
        true)))

M

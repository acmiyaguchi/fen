;; Deterministic sorting (#698): the order never depends on the sort algorithm.
;;
;; Lua's table.sort is not stable, and embedded hosts may install a different
;; one (Picotron's is a merge sort), so a comparator that leaves two distinct
;; elements tied can order them differently per host. `stable!` breaks every
;; tie by input position, which turns any strict weak order into a strict
;; total order over the positions being sorted.

(local M {})

;; @doc fen.util.sort.stable!
;; kind: function
;; signature: (stable! list lt) -> list
;; summary: Sort list in place by the strict weak order lt, keeping input order among elements lt leaves tied, so every correct table.sort gives the same result.
;; tags: util sort determinism
(fn M.stable! [list lt]
  (let [n (length list)
        wrapped []]
    (for [i 1 n]
      (tset wrapped i {:v (. list i) : i}))
    (table.sort wrapped (fn [a b]
                          (if (lt a.v b.v) true
                              (lt b.v a.v) false
                              (< a.i b.i))))
    (for [i 1 n]
      (tset list i (. wrapped i :v)))
    list))

M

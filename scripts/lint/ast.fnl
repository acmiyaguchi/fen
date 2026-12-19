;; Shared Fennel AST helpers for scripts/lint rules: form heads, binding roots,
;; and the names a scoping form binds (for shadowing-aware walks).

(local fennel (require :fennel))

(local M {})

(set M.FUNCTION-HEADS {:fn true :lambda true "λ" true :hashfn true})
;; Forms whose first argument is a binding vector scoping over the body.
(set M.BINDING-HEADS {:let true
                      :each true
                      :for true
                      :icollect true
                      :collect true
                      :accumulate true
                      :faccumulate true
                      :fcollect true
                      :with-open true})

(fn M.head [form]
  (and (fennel.list? form) (fennel.sym? (. form 1)) (tostring (. form 1))))

(fn M.root-name [form]
  "Base binding a set/tset target refers to: `x`, `x.y`, `(. x k)` -> x."
  (if (fennel.sym? form) (string.match (tostring form) "^([^.:]+)")
      (= (M.head form) ".") (M.root-name (. form 2))))

(fn M.table-literal? [form]
  (and (= :table (type form)) (not (fennel.list? form))
       (not (fennel.sym? form)) (not (fennel.varg? form))))

(fn M.line-of [form fallback]
  (or (?. (fennel.ast-source form) :line) fallback))

(fn M.pattern-names [pat out]
  "Collect symbol names bound by a destructuring pattern into `out`."
  (if (fennel.sym? pat) (tset out (tostring pat) true) (= :table (type pat))
      (each [k v (pairs pat)]
        (when (fennel.sym? k)
          (tset out (tostring k) true))
        (M.pattern-names v out)))
  out)

(fn M.extend [shadowed names]
  (let [out (collect [k v (pairs shadowed)] (values k v))]
    (each [k (pairs names)]
      (tset out k true))
    out))

(fn M.binding-names [h form]
  "Names a scoping form binds for its body."
  (let [names {}]
    (if (. M.FUNCTION-HEADS h)
        (let [args (if (fennel.sym? (. form 2)) (. form 3) (. form 2))]
          (when (fennel.sequence? args)
            (M.pattern-names args names)))
        (. M.BINDING-HEADS h)
        (let [bindings (. form 2)]
          (when (fennel.sequence? bindings)
            (if (= h :let)
                (for [i 1 (length bindings) 2]
                  (M.pattern-names (. bindings i) names))
                ;; each/for/icollect…: every non-call binding before the iterator.
                (each [_ b (ipairs bindings)]
                  (when (not (fennel.list? b))
                    (M.pattern-names b names)))))))
    names))

(fn M.scoped [h form shadowed]
  "`shadowed` extended with what `form` (head `h`) binds, if it scopes."
  (if (or (. M.FUNCTION-HEADS h) (. M.BINDING-HEADS h))
      (M.extend shadowed (M.binding-names h form))
      shadowed))

M

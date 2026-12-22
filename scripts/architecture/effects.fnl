;; Check source forms without executing the module or expanding user macros.
;; Every callable helper has already passed the same check. Arguments and
;; let bindings are data only, even if the caller passes a function.
(local fennel (require :fennel))
(local language (fennel.scope))
(local operations {})
(each [_ op (ipairs [:if
                     :and
                     :or
                     :not
                     :=
                     :not=
                     :<
                     :>
                     :<=
                     :>=
                     :+
                     :-
                     :*
                     :/
                     :..
                     :length
                     :.
                     :tostring
                     :tonumber
                     :math.floor
                     :assert
                     :error
                     :values
                     :pick-values])]
  (tset operations op true))

(fn check [path source]
  (local helpers {})
  (var owner "<module>")

  (fn reject [form reason]
    (error (string.format "%s:%d %s: %s" path
                          (or (?. (fennel.ast-source form) :line) 1) owner
                          reason) 0))

  (fn binding [sym]
    (let [name (tostring sym)]
      (when (or (not (fennel.sym? sym)) (= name "_ENV")
                (not (name:match "^[%w_?%-]+$")) (. helpers name)
                (. operations name) (. language.specials name)
                (. language.macros name))
        (reject sym (.. "unsupported or shadowed binding " name)))
      name))

  (fn pattern [p]
    ;; A binding pattern could shadow a helper in the branch body.
    (if (fennel.sequence? p)
        (each [_ item (ipairs p)] (pattern item))
        (when (and (= (type p) :table)
                   (not (and (fennel.sym? p) (= (tostring p) "_"))))
          (reject p "case requires literal patterns or _"))))

  (fn expression [form locals]
    (if (fennel.sym? form)
        (let [name (tostring form)
              root (name:match "^([^.]+)")]
          (when (not (or (= name "nil") (. locals root) (. helpers name)))
            (reject form (.. "nonlocal read " name))))
        (fennel.list? form)
        (let [head (. form 1)
              op (and (fennel.sym? head) (tostring head))]
          (if (= op :let)
              (let [scope (collect [k v (pairs locals)] k v)
                    bindings (. form 2)]
                (when (not (fennel.sequence? bindings))
                  (reject form "expected let bindings"))
                (for [i 1 (length bindings) 2]
                  (expression (. bindings (+ i 1)) scope)
                  (tset scope (binding (. bindings i)) true))
                (for [i 3 (length form)] (expression (. form i) scope)))
              (= op :case)
              (do
                (expression (. form 2) locals)
                (for [i 3 (length form) 2]
                  (pattern (. form i))
                  (expression (. form (+ i 1)) locals)))
              (or (. operations op) (. helpers op))
              (for [i 2 (length form)] (expression (. form i) locals))
              (reject form (.. "unapproved call or form " (or op "<computed>")))))
        (fennel.varg? form)
        (reject form "variadic input")
        (= (type form) :table)
        (each [k v (pairs form)]
          (expression k locals)
          (expression v locals))))

  (each [_ form (fennel.parser source)]
    (if (and (fennel.list? form) (= "fn" (tostring (. form 1))))
        (let [name (binding (. form 2))
              args (. form 3)
              locals {}]
          (set owner name)
          (when (not (fennel.sequence? args))
            (reject form "expected named function"))
          (each [_ arg (ipairs args)] (tset locals (binding arg) true))
          (for [i 4 (length form)] (expression (. form i) locals))
          (tset helpers name true)
          (set owner "<module>"))
        (expression form {}))))

{: check}

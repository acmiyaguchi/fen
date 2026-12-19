;; Emit ordinary Fennel forms for a machine IR (fen.util.machine.ir): an
;; initializer, a deterministic step function and an enabled-actions probe.
;; The existing Fennel compiler then produces Lua 5.4, so there is no Lua
;; printer and no IR interpreter at run time.
;;
;; The caller supplies AST builders, so the same emitter serves the macro
;; (whose builders mint gensyms for every local it binds) and standalone
;; tooling:
;;   {: sym : list : sequence :name (fn [base] symbol)}
;;
;; Generated code reads one snapshot: every successor field is computed from
;; the unchanged pre-state, fields an action does not mention are copied, and
;; a fresh table is returned, so a step never mutates its argument.

(local M {})

(fn M.module [m b]
  (let [{: sym : list : sequence} b
        state (b.name :state)
        input (b.name :input)
        default (b.name :default)
        helpers {}
        dot (sym ".")]
    (fn expr [e vars]
      (case e.op
        :lit e.value
        :none (sym :nil)
        :some (expr e.arg vars)
        :state (list dot state e.field)
        :input (list dot input e.field)
        :var (or (. vars e.name) (error (.. "unbound " e.name)))
        :default (list default (expr (. e.args 1) vars)
                       (expr (. e.args 2) vars))
        :some? (list (sym :not=) (sym :nil) (expr (. e.args 1) vars))
        :call (list (. helpers e.name)
                    (table.unpack (icollect [_ a (ipairs e.args)] (expr a vars))))
        op (list (sym op)
                 (table.unpack (icollect [_ a (ipairs e.args)] (expr a vars))))))

    (fn guard [a]
      (list (sym :and) (list (sym "=") (list dot input :type) a.input)
            (expr a.guard {})))

    (fn successor [a]
      (let [given (collect [_ f (ipairs a.update)] f.field f.value)
            out {}]
        (each [_ f (ipairs m.state)]
          (tset out f.name
                (case (. given f.name)
                  v (expr v {})
                  _ (list dot state f.name))))
        out))

    (let [bindings [default
                    (list (sym :fn) (sequence (sym :v) (sym :d))
                          (list (sym :if) (list (sym "=") (sym :v) (sym :nil))
                                (sym :d) (sym :v)))]]
      (each [_ h (ipairs m.helpers)]
        (let [hs (b.name h.name)
              params (collect [_ p (ipairs h.params)] p.name (b.name p.name))]
          (table.insert bindings hs)
          (table.insert bindings
                        (list (sym :fn)
                              (sequence (table.unpack (icollect [_ p (ipairs h.params)]
                                                        (. params p.name))))
                              (expr h.body params)))
          (tset helpers h.name hs)))
      (let [params (collect [_ p (ipairs m.params)] p.name (b.name p.name))
            init-body [(sym :fn)
                       (sequence (table.unpack (icollect [_ p (ipairs m.params)]
                                                 (. params p.name))))]
            record {}]
        (each [i r (ipairs m.init.requires)]
          (table.insert init-body
                        (list (sym :assert) (expr r params)
                              (.. m.name ": init requirement " i " failed"))))
        (each [_ f (ipairs m.init.fields)]
          (tset record f.field (expr f.value params)))
        (table.insert init-body record)
        (let [initial (b.name :initial)
              step (b.name :step)
              enabled (b.name :enabled)
              out (b.name :out)
              dispatch [(sym :if)]]
          (each [_ a (ipairs m.actions)]
            (table.insert dispatch (guard a))
            (table.insert dispatch (successor a)))
          (table.insert dispatch
                        (list (sym :error)
                              (list (sym "..")
                                    (.. m.name ": no action accepts input ")
                                    (list (sym :tostring)
                                          (list dot input :type)))))
          (table.insert bindings initial)
          (table.insert bindings (list (table.unpack init-body)))
          (table.insert bindings step)
          (table.insert bindings
                        (list (sym :fn) (sequence state input)
                              (list (table.unpack dispatch))))
          (let [probe [(sym :let) (sequence out (sequence))]]
            (each [_ a (ipairs m.actions)]
              (table.insert probe
                            (list (sym :when) (guard a)
                                  (list (sym :table.insert) out a.name))))
            (table.insert probe out)
            (table.insert bindings enabled)
            (table.insert bindings
                          (list (sym :fn) (sequence state input)
                                (list (table.unpack probe)))))
          (list (sym :let) (sequence (table.unpack bindings))
                {:name m.name
                 :initial initial
                 :step step
                 :enabled enabled
                 :actions (sequence (table.unpack (icollect [_ a (ipairs m.actions)]
                                                    a.name)))}))))))

M

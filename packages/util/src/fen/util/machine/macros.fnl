;; (defmachine name statement...) — elaborate a restricted machine definition
;; at compile time and expand to a table {: name : initial : step : enabled
;; : actions}. See docs/executable-machines.md. Unexpanded forms are checked
;; against a closed set of operations first, so nothing inside them runs at
;; compile time.
;;
;; (machine-ir name statement...) expands to the normalized IR as a data
;; literal instead, so tests can compare the macro's view of a machine with
;; standalone tooling (scripts/machines/gen.fnl).

(local ir (require :fen.util.machine.ir))
(local emit (require :fen.util.machine.fennel))

(fn elaborate [name stmts]
  (let [checker (ir.new {: sym? : list? : sequence?})]
    (checker.elaborate name stmts)))

(fn defmachine [name ...]
  (emit.module (elaborate name [...]) {: sym : list : sequence :name gensym}))

(fn literal [x]
  (if (not= :table (type x)) x (not= nil (. x 1))
      (sequence (table.unpack (icollect [_ v (ipairs x)]
                                (literal v))))
      (collect [k v (pairs x)] k (literal v))))

(fn machine-ir [name ...]
  (literal (elaborate name [...])))

{: defmachine : machine-ir}

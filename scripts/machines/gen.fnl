;; Generate the Quint spec dir for a machine written with defmachine.
;;
;;   fennel scripts/machines/gen.fnl <machine.fnl> <domain.fnl> <out-dir>
;;
;; Writes <out-dir>/model.qnt, checks.tsv and verify.tsv, which
;; scripts/spec/check.fnl and verify.fnl run unchanged. Generated files are
;; temporary and never checked in; scripts/machines/check.fnl runs the whole
;; workflow, including mutants.

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl;./packages/util/src/?.fnl"))

(local proc (require :lib.proc))
(local ir (require :fen.util.machine.ir))
(local quint (require :fen.util.machine.quint))

(fn die [msg]
  (io.stderr:write (.. "machines/gen: " msg "\n"))
  (os.exit 1))

(fn read [path]
  (or (proc.read path) (die (.. "cannot read " path))))

(fn find-machine [source path]
  (var found nil)
  (each [ok form (fennel.parser source path)]
    (when (not ok) (die (.. "parse error in " path)))
    (when (and (fennel.list? form) (fennel.sym? (. form 1))
               (= :defmachine (tostring (. form 1))))
      (when found (die (.. path " defines more than one machine")))
      (set found form)))
  (or found (die (.. "no defmachine form in " path))))

(fn elaborate [path]
  (let [checker (ir.new {:sym? fennel.sym?
                         :list? fennel.list?
                         :sequence? fennel.sequence?})]
    (checker.elaborate-form (find-machine (read path) path))))

(fn main [args]
  (let [[machine-path domain-path out] args]
    (when (not out)
      (die "usage: gen.fnl <machine.fnl> <domain.fnl> <out-dir>"))
    (let [(ok m) (pcall elaborate machine-path)
          _ (when (not ok) (die (tostring m)))
          domains (fennel.dofile domain-path)
          (ok model) (pcall quint.model m domains machine-path)]
      (when (not ok) (die (tostring model)))
      (os.execute (.. "mkdir -p " (proc.q out)))
      (each [name text (pairs {:model.qnt model
                               :checks.tsv (quint.checks m)
                               :verify.tsv (quint.verify m
                                                         (or domains.steps 10))})]
        (let [f (assert (io.open (.. out "/" name) :w))]
          (f:write text)
          (f:close)))
      (print (.. "machines/gen: " m.name " -> " out " (" (length m.actions)
                 " actions, " (length m.invariants) " invariants)")))))

(main arg)

;; Check machines written with defmachine through the existing spec workflow.
;;
;;   fennel scripts/machines/check.fnl [spec/machines/<name> ...]
;;
;; Each dir holds machine.fnl (a defmachine module), domain.fnl (finite check
;; domains, see fen.util.machine.quint) and optionally mutants.tsv. For each:
;;   1. generate model.qnt, checks.tsv and verify.tsv into a temporary dir;
;;   2. simulate with scripts/spec/check.fnl (every invariant must hold);
;;   3. prove with scripts/spec/verify.fnl (induction and a bounded run);
;;   4. apply each mutant to the machine source, regenerate, and require the
;;      named invariant to be violated, or no invariant to be violated when
;;      the row says `survives` (an independent reference must catch it).
;; Generated files are removed afterwards and never checked in.
;;
;; Env: MACHINES_VERIFY=0 skips step 3; MACHINES_MUTANT_SAMPLES (default 2000);
;;      QUINT (default quint).

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl;./packages/util/src/?.fnl"))

(local proc (require :lib.proc))
(local {: env : q} proc)
(local ir (require :fen.util.machine.ir))
(local quint (require :fen.util.machine.quint))

(local QUINT (env :QUINT :quint))
(local SAMPLES (env :MACHINES_MUTANT_SAMPLES :2000))

(var failures 0)

(fn report [ok msg]
  (print (.. (if ok "ok   " "FAIL ") msg))
  (when (not ok) (set failures (+ failures 1))))

(fn find-machine [text path]
  (var found nil)
  (each [ok form (fennel.parser text path)]
    (assert ok (.. "parse error in " path))
    (when (and (fennel.list? form) (fennel.sym? (. form 1))
               (= :defmachine (tostring (. form 1))))
      (assert (not found) (.. path " defines more than one machine"))
      (set found form)))
  (or found (error (.. "no defmachine form in " path) 0)))

(fn elaborate [text path]
  (let [checker (ir.new {:sym? fennel.sym?
                         :list? fennel.list?
                         :sequence? fennel.sequence?})]
    (checker.elaborate-form (find-machine text path))))

(fn write [path text]
  (let [f (assert (io.open path :w))]
    (f:write text)
    (f:close)))

(fn generate [m domains source out]
  (os.execute (.. "mkdir -p " (q out)))
  (write (.. out :/model.qnt) (quint.model m domains source))
  (write (.. out :/checks.tsv) (quint.checks m))
  (write (.. out :/verify.tsv) (quint.verify m (or domains.steps 10))))

(fn loose-pattern [literal]
  "A Lua pattern matching literal with any run of whitespace where it has
   one, so reformatting the machine source does not break a mutant."
  (let [parts (icollect [word (string.gmatch literal "%S+")]
                (pick-values 1
                             (string.gsub word "[%^%$%(%)%%%.%[%]%*%+%-%?]"
                                          "%%%0")))]
    (table.concat parts "%s+")))

(fn replace-once [text from to]
  (let [pattern (loose-pattern from)
        (i j) (string.find text pattern)]
    (when (not i) (error (.. "mutant target not found: " from) 0))
    (when (string.find text pattern (+ j 1))
      (error (.. "mutant target is not unique: " from) 0))
    (.. (string.sub text 1 (- i 1)) to (string.sub text (+ j 1)))))

(fn mutants [dir]
  (let [rows []]
    (each [line (string.gmatch (or (proc.read (.. dir :/mutants.tsv)) "")
                               "[^\n]+")]
      (when (not (string.match line "^#"))
        (let [[from to expect why] (icollect [c (string.gmatch line "[^\t]+")]
                                     c)]
          (table.insert rows {: from : to : expect : why}))))
    rows))

(fn simulate [model invariant steps]
  "Run quint simulation; returns :violated, :holds or :error with output."
  (let [out (proc.output (.. (q QUINT) " run --invariant=" (q invariant)
                             " --max-samples=" SAMPLES " --max-steps=" steps " "
                             (q model) " 2>&1; echo \"exit=$?\""))]
    (values (if (string.find out "%[violation%]") :violated
                (and (string.find out "%[ok%]") (string.find out "exit=0$")) :holds
                :error) out)))

(fn check-dir [dir]
  (let [source (.. dir :/machine.fnl)
        text (or (proc.read source) (error (.. "cannot read " source) 0))
        domains (fennel.dofile (.. dir :/domain.fnl))
        steps (tostring (or domains.steps 10))
        work (proc.output "mktemp -d")
        out (.. work :/model)
        m (elaborate text source)]
    (generate m domains source out)
    (report true (.. dir ": generated " (length m.actions) " actions, "
                     (length m.invariants) " invariants"))
    (report (proc.ok? (.. "fennel scripts/spec/check.fnl " (q out)))
            (.. dir ": simulation of the generated model"))
    (when (not= (env :MACHINES_VERIFY :1) :0)
      (report (proc.ok? (.. "fennel scripts/spec/verify.fnl " (q out)))
              (.. dir ": Apalache obligations of the generated model")))
    (each [k row (ipairs (mutants dir))]
      (let [mdir (.. work :/mutant k)
            (ok err) (pcall #(generate (elaborate (replace-once text row.from
                                                                row.to)
                                                  source)
                                       domains source mdir))]
        (if (not ok)
            (report false (.. dir ": mutant " k " did not generate: "
                              (tostring err)))
            (let [inv (if (= row.expect :survives) :allInvariants row.expect)
                  (got output) (simulate (.. mdir :/model.qnt) inv steps)
                  want (if (= row.expect :survives) :holds :violated)]
              (report (= got want)
                      (.. dir ": mutant " k " (" row.why ") -> " inv " " got
                          (if (= got want) ""
                              (.. "; expected " want "\n" (proc.tail output 8)))))))))
    (os.execute (.. "rm -rf " (q work)))))

(let [dirs (if (< 0 (length arg)) arg
               (proc.lines "find spec/machines -name machine.fnl -exec dirname {} \\; | sort"))]
  (each [_ dir (ipairs dirs)]
    (let [(ok err) (pcall check-dir dir)]
      (when (not ok)
        (report false (.. dir ": " (tostring err))))))
  (print (.. "machines: " failures " failed"))
  (os.exit (if (= failures 0) 0 1)))

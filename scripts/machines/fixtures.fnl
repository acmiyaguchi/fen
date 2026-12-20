;; Run the handwritten machine fixtures against the compiled Fennel backend.
;;
;;   fennel scripts/machines/fixtures.fnl [case-file ...]
;;
;; With no arguments it runs the whole corpus (spec/machines/fixtures/cases)
;; and then two negative controls, each of which must fail:
;;   - a deliberately corrupted expectation (spec/machines/fixtures/negative);
;;   - the v1 steering mutant from spec/machines/turn/mutants.tsv, applied to
;;     the turn machine source the corpus compiles.
;; No solver is needed. See docs/machine-language.md#fixtures.

(local fennel (require :fennel))
(local src "./packages/util/src/?.fnl;./packages/util/src/?/init.fnl")
(set fennel.path (.. src ";" fennel.path ";./?.fnl"))
(set fennel.macro-path (.. src ";" fennel.macro-path))

(local runner (require :spec.machines.fixtures.runner))

(local backend runner.backends.compiled)
(local CORRUPTED :spec/machines/fixtures/negative/corrupted.fnl)
(local TURN :spec/machines/turn/machine.fnl)
(local TURN-MUTANTS :spec/machines/turn/mutants.tsv)

(var failures 0)

(fn report [ok msg]
  (print (.. (if ok "ok   " "FAIL ") msg))
  (when (not ok) (set failures (+ failures 1))))

(fn summary [r]
  (let [cats (icollect [k n (pairs r.categories)] (.. k "=" n))]
    (table.sort cats)
    (string.format "%d cases (%d in the Quint domain): %s" r.total r.quint
                   (table.concat cats " "))))

(let [files (if (< 0 (length arg)) [(table.unpack arg)] nil)
      r (runner.run backend files)]
  (each [_ f (ipairs r.failed)]
    (print f.report))
  (each [_ f (ipairs r.pending)]
    (print (.. "pending " f.id " (" f.path ")")))
  (each [_ c (ipairs r.fixed)]
    (report false (.. c.id " is marked pending but passes: " c.pending)))
  (report (and (< 0 r.total) (= 0 (length r.failed)))
          (.. "fixtures [" backend.name "]: " r.passed " passed, "
              (length r.failed) " failed, " (length r.pending) " pending; "
              (summary r)))
  (when (= 0 (length arg))
    (let [bad (runner.run backend [CORRUPTED])
          [f] bad.failed]
      (report (and f (= 1 (length bad.failed)) (= f.path :post.a))
              (.. "negative control: corrupted expectation fails at "
                  (or (?. f :path) "nothing"))))
    (let [row (runner.mutant-row TURN-MUTANTS :survives)
          mutant (runner.run backend nil
                             {:read (runner.edited-read TURN row.from row.to)})
          caught (icollect [_ f (ipairs mutant.failed)] f.id)
          refusals? (accumulate [ok true _ f (ipairs mutant.failed)]
                      (and ok (= f.path :post.refusals)))]
      (report (and (< 0 (length caught)) refusals?)
              (.. "negative control: turn mutant (" row.why ") caught by "
                  (table.concat caught ", "))))))

(print (.. "machine fixtures: " failures " failed"))
(os.exit (if (= failures 0) 0 1))

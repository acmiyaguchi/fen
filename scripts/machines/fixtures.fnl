;; Run the handwritten machine fixtures against the compiled Fennel backend and
;; the reference interpreter, then replay both against each other.
;;
;;   fennel scripts/machines/fixtures.fnl [--backend compiled|interpreter] [case-file ...]
;;
;; With no case files it runs the whole corpus (spec/machines/fixtures/cases)
;; on each selected backend, then negative controls, each of which must fail:
;;   - a deliberately corrupted expectation (spec/machines/fixtures/negative);
;;   - the v1 steering mutant from spec/machines/turn/mutants.tsv, applied to
;;     the turn machine source the corpus compiles.
;; With both backends it also runs the differential replay (corpus states and
;; the bounded turn exploration) and its two controls: an emitter-only
;; mutation the differential must report, and the steering mutant, a shared
;; source defect the differential must miss and the fixtures must catch.
;; No solver is needed. See docs/machine-language.md#reference-interpreter.

(local fennel (require :fennel))
(local src "./packages/util/src/?.fnl;./packages/util/src/?/init.fnl")
(set fennel.path (.. src ";" fennel.path ";./?.fnl"))
(set fennel.macro-path (.. src ";" fennel.macro-path))

(local runner (require :spec.machines.fixtures.runner))
(local differential (require :spec.machines.differential))
(local space (require :spec.machines.turn.space))

(local CORRUPTED :spec/machines/fixtures/negative/corrupted.fnl)
(local TURN :spec/machines/turn/machine.fnl)
(local TURN-MUTANTS :spec/machines/turn/mutants.tsv)
(local LIMITS [1 2 3 7])
(local CHOICES [:nil :none :auto :required])

(var failures 0)

(fn report [ok msg]
  (print (.. (if ok "ok   " "FAIL ") msg))
  (when (not ok) (set failures (+ failures 1))))

(fn summary [r]
  (let [cats (icollect [k n (pairs r.categories)] (.. k "=" n))]
    (table.sort cats)
    (string.format "%d cases (%d in the Quint domain): %s" r.total r.quint
                   (table.concat cats " "))))

(fn parse-args [argv]
  (let [out {:backends [] :files []}]
    (var i 1)
    (while (<= i (length argv))
      (let [a (. argv i)]
        (if (= a :--backend)
            (let [name (. argv (+ i 1))]
              (assert (. runner.backends name)
                      (.. "unknown backend " (tostring name)))
              (table.insert out.backends name)
              (set i (+ i 2)))
            (do
              (table.insert out.files a)
              (set i (+ i 1))))))
    (when (= 0 (length out.backends))
      (set out.backends [:compiled :interpreter]))
    out))

(fn turn-mutant []
  (let [row (runner.mutant-row TURN-MUTANTS :survives)]
    (values (runner.edited-read TURN row.from row.to) row)))

(fn check-malformed [backend r files]
  "Data the backend reports outside the declared types must be outside the
   Quint domain too."
  (let [in-domain {}]
    (each [_ file (ipairs (or files (runner.corpus)))]
      (each [_ c (ipairs (runner.load file))]
        (when c.quint-domain? (tset in-domain c.id true))))
    (let [wrong (icollect [_ m (ipairs r.malformed)]
                  (when (. in-domain m.id) (.. m.id " (" m.why ")")))]
      (report (= 0 (length wrong))
              (.. "fixtures [" backend.name "]: " (length r.malformed)
                  " cases outside the declared types, none in the Quint domain"
                  (if (< 0 (length wrong))
                      (.. "; in the domain: " (table.concat wrong ", "))
                      ""))))))

(fn run-backend [backend files full?]
  (let [r (runner.run backend files)]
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
    (when (< 0 (length r.malformed))
      (check-malformed backend r files))
    (when full?
      (let [bad (runner.run backend [CORRUPTED])
            [f] bad.failed]
        (report (and f (= 1 (length bad.failed)) (= f.path :post.a))
                (.. "negative control [" backend.name
                    "]: corrupted expectation fails at "
                    (or (?. f :path) "nothing"))))
      (let [(read row) (turn-mutant)
            mutant (runner.run backend nil {: read})
            caught (icollect [_ f (ipairs mutant.failed)] f.id)
            refusals? (accumulate [ok true _ f (ipairs mutant.failed)]
                        (and ok (= f.path :post.refusals)))]
        (report (and (< 0 (length caught)) refusals?)
                (.. "negative control [" backend.name "]: turn mutant ("
                    row.why ") caught by " (table.concat caught ", ")))))))

(fn explore [subject read]
  (differential.explore subject {:text (read TURN) :filename TURN}
                        (space.initials LIMITS CHOICES) (space.inputs)))

(fn run-differential []
  (let [compiled runner.backends.compiled
        corpus (differential.corpus compiled)
        turn (explore compiled runner.read-file)]
    (when corpus.mismatch (print corpus.mismatch.report))
    (report (not corpus.mismatch)
            (string.format "differential corpus [interpreter vs compiled]: %d machines, %d init argument lists, %d pre-states x %d inputs = %d transitions"
                           corpus.machines corpus.inits corpus.states
                           corpus.inputs corpus.transitions))
    (when turn.mismatch (print turn.mismatch.report))
    (report (not turn.mismatch)
            (string.format "differential turn exploration [interpreter vs compiled]: %d states x %d inputs = %d transitions (%d rejected), limits %s"
                           turn.states (length (space.inputs)) turn.transitions
                           turn.rejections (table.concat LIMITS ",")))
    ;; (a) A mutation of the emitted code alone: the differential reports it.
    (let [mutated (differential.emitted-backend :mutated-emitter {:<= :<})
          r (explore mutated runner.read-file)
          m r.mismatch]
      (report (and m m.at m.pre)
              (.. "negative control: emitter <= emitted as < is reported by the differential"
                  (if m (.. " at " m.path ", " m.at) " (silent)")))
      (when m (print m.report)))
    ;; (b) A shared source defect: the backends agree, the fixtures do not.
    (let [(read row) (turn-mutant)
          corpus (differential.corpus compiled {: read})
          turn (explore compiled read)]
      (report (not (or corpus.mismatch turn.mismatch))
              (.. "negative control: turn mutant (" row.why
                  ") is invisible to the differential; the fixtures catch it above")))))

(let [{: backends : files} (parse-args arg)
      full? (= 0 (length files))]
  (each [_ name (ipairs backends)]
    (run-backend (. runner.backends name) (if full? nil files) full?))
  (when (and full? (= 2 (length backends)))
    (run-differential)))

(print (.. "machine fixtures: " failures " failed"))
(os.exit (if (= failures 0) 0 1))

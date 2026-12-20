;; Run the Quint design models under spec/.
;;
;;   fennel scripts/spec/check.fnl [spec/<domain> | spec/core/<primitive> ...]
;;
;; Each spec/<domain>/ and spec/core/<primitive>/ holds model.qnt and checks.tsv.
;; A checks.tsv row is
;;   <main module> <TAB> <invariant> <TAB> holds|violated [<TAB> issues]
;; `holds`    - simulation must find no counterexample.
;; `violated` - simulation must find one: the row records a known design bug in
;;              the current code, and `issues` names the GitHub issue(s) for it
;;              (milestone `modeling`). When the bug is fixed, update the model
;;              and flip the row to `holds`.
;;
;; A spec dir may also ship:
;;   conform.sh     checks the model against the real code (table comparison or
;;                  trace replay). `conform.sh --negative` runs it against a
;;                  deliberately wrong model and must fail, so a broken harness
;;                  cannot report success.
;;   witnesses.qnt  module `witnesses`: deterministic `run` traces (quint test,
;;                  names ending in Test). Every issue a violated row names
;;                  needs a witness `w<issue>...Test` showing that issue's
;;                  counterexample, and a dir with fixed/proposed instances
;;                  needs `reach...Test` runs showing their interesting cases
;;                  are reachable (no vacuous pass).
;;   mutants.tsv    <file> <TAB> <sed expression> <TAB> <main> <TAB> <invariant>
;;                  <TAB> <description>: the model with that edit applied must
;;                  violate the invariant (the check is not vacuous).
;;
;; Every quint run is one job on SPEC_JOBS slots (default: online CPUs). The
;; `holds` rows of one main module share `quint run --invariants ...` (and are
;; re-run one by one only if that fails); each `violated` row needs its own
;; run, since simulation stops at the first counterexample. A `holds` group is
;; split into SPEC_SHARDS runs (default 1) of SAMPLES/SHARDS samples with seeds
;; SEED, SEED+1, ...: the same sample budget, split across processes (useful
;; only when there are idle cores). `holds` work is queued first; output is in
;; checks.tsv order.
;;
;; Simulation uses quint's Rust backend (SPEC_BACKEND, default rust; the
;; nixpkgs quint ships the evaluator, so nothing is downloaded). A dir with a
;; verify.tsv is a proof model whose holds rows verify-spec proves, so
;; check-spec only smoke-tests them with SPEC_PROOF_SAMPLES (default 2000).
;; A fix<issue> instance only shows that one fix flips its own rows, so its
;; holds rows also get SPEC_FIX_SAMPLES (default 2000); `fixed`, `current`,
;; and the design instances keep the full SPEC_SAMPLES, split over
;; SPEC_FIXED_SHARDS (default 2) seeds for fixed/proposed*.
;;
;; Env: QUINT (default quint), SPEC_SAMPLES, SPEC_STEPS, SPEC_SEED, SPEC_JOBS,
;;      SPEC_SHARDS, SPEC_FIXED_SHARDS, SPEC_BACKEND, SPEC_PROOF_SAMPLES,
;;      SPEC_FIX_SAMPLES, SPEC_TYPECHECK (1 typechecks every model first),
;;      SPEC_MUTANTS (1 runs mutants.tsv), SPEC_SIMULATE_VIOLATED (1 simulates
;;      witnessed violated rows too); `make check-spec-full` sets the last two
;;      and SPEC_SAMPLES=20000.

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl"))

(local proc (require :lib.proc))
(local {: env : q} proc)

(fn number-env [name default]
  "A numeric setting; a value that is not a number is an error, never a
   silent fallback to the default."
  (let [v (env name default)]
    (or (tonumber v) (do
                       (io.stderr:write (.. "error: " name "=" v
                                            " is not a number\n"))
                       (os.exit 2)))))

(local QUINT (env :QUINT :quint))
(local SAMPLES (number-env :SPEC_SAMPLES :10000))
(local STEPS (env :SPEC_STEPS :20))
(local SEED (env :SPEC_SEED :0x5eed))
(local JOBS (number-env :SPEC_JOBS (tostring (proc.cpu-count 4))))
(local SHARDS (number-env :SPEC_SHARDS :1))
(local FIXED-SHARDS (number-env :SPEC_FIXED_SHARDS :2))
(local BACKEND (env :SPEC_BACKEND :rust))
(local PROOF-SAMPLES (number-env :SPEC_PROOF_SAMPLES :2000))
(local FIX-SAMPLES (number-env :SPEC_FIX_SAMPLES :2000))
(number-env :SPEC_STEPS :20)
(number-env :SPEC_SEED :0x5eed)
(local MUTANTS? (= (env :SPEC_MUTANTS :0) :1))
;; A violated row whose invariant a witness in the same dir refutes
;; (`not(X::<invariant>)`) is already a deterministic counterexample, so the
;; fast gate does not search for it again.
(local SIMULATE-VIOLATED? (= (env :SPEC_SIMULATE_VIOLATED :0) :1))

(fn not-debug [l]
  (not (string.find l "^%[DEBUG%]")))

(fn violation? [log]
  (not= nil (string.find (.. "\n" log) "\n%[violation%]")))

(fn seed-label [shards]
  (if (= shards 1)
      (.. "seed " SEED)
      (.. "seeds " SEED "+0.." (- shards 1))))

(fn esc [s]
  (pick-values 1 (string.gsub s "[%^%$%(%)%%%.%[%]%*%+%-%?]" "%%%0")))

(fn fields [line]
  (icollect [f (string.gmatch (.. line "\t") "([^\t]*)\t")]
    f))

(fn tsv-rows [path]
  "Non-blank, non-comment rows of a TSV file as {:line n :cols [...]}."
  (let [rows []]
    (var n 0)
    (each [line (string.gmatch (.. (or (proc.read path) "") "\n") "([^\n]*)\n")]
      (set n (+ n 1))
      (when (and (not= line "") (not (string.find line "^#")))
        (table.insert rows {:line n :cols (fields line)})))
    rows))

(fn quint-run [model main inv-flag ?seed ?samples]
  (.. (q QUINT) " run --backend=" (q BACKEND) " --main=" (q main) " " inv-flag
      " --max-samples=" (or ?samples SAMPLES) " --max-steps=" (q STEPS)
      " --seed=" (q (or ?seed SEED)) " " (q model)))

;; ----- Jobs ---------------------------------------------------------------
;; Each job fills one result slot (a list of output lines, in report order).

(fn row-job [slot dir main inv expect issues ?seed ?samples]
  "One invariant, compared with its expectation."
  {:cmd (quint-run (.. dir :/model.qnt) main (.. "--invariant=" (q inv)) ?seed
                   ?samples)
   :done (fn [code log]
           (let [got (if (= code 0) :holds
                         (violation? log) :violated
                         :error)
                 tag (if (= issues "") "" (.. " " issues))]
             (if (= got expect)
                 (table.insert slot
                               (.. "ok   " dir " " main "." inv " (" got tag
                                   ") [samples " (or ?samples SAMPLES) ", seed "
                                   (or ?seed SEED) "]"))
                 (do
                   (table.insert slot
                                 (.. "FAIL " dir " " main "." inv ": expected "
                                     expect ", got " got
                                     (if (= issues "") "" (.. " (" issues ")"))))
                   (when (= got :error)
                     (table.insert slot (proc.tail log 15 not-debug)))))
             nil))})

(fn holds-jobs [slot dir main invs]
  "The holds invariants of one main, checked together in shards; on any
   failure each invariant re-runs alone on the first failing shard's seed."
  (let [proof? (proc.exists? (.. dir :/verify.tsv))
        budget (if (string.find main "^fix%d") FIX-SAMPLES
                   proof? PROOF-SAMPLES
                   SAMPLES)
        shards (if (and (or (= main :fixed) (string.find main "^proposed"))
                        (not proof?))
                   FIXED-SHARDS
                   SHARDS)
        per (math.ceil (/ budget shards))
        seed0 (math.tointeger (tonumber SEED))
        failed {}]
    (var left shards)
    (fcollect [k 0 (- shards 1)]
      {:cmd (quint-run (.. dir :/model.qnt) main
                       (.. "--invariants "
                           (table.concat (icollect [_ i (ipairs invs)] (q i))
                                         " "))
                       (tostring (+ seed0 k)) per)
       :done (fn [code]
               (when (not= code 0) (table.insert failed k))
               (set left (- left 1))
               (when (= left 0)
                 (if (= 0 (length failed))
                     (do
                       (each [_ i (ipairs invs)]
                         (table.insert slot
                                       (.. "ok   " dir " " main "." i
                                           " (holds) [samples " budget ", "
                                           (seed-label shards) "]")))
                       nil)
                     (let [bad (tostring (+ seed0
                                            (math.min (table.unpack failed))))]
                       ;; Re-run in parallel; each keeps its place in the slot.
                       (icollect [_ i (ipairs invs)]
                         (let [sub []]
                           (table.insert slot sub)
                           (row-job sub dir main i :holds "" bad per)))))))})))

(fn witness-job [slot dir]
  {:cmd (.. (q QUINT) " test --backend=" (q BACKEND)
            " --main=witnesses --match='Test$' " (q (.. dir :/witnesses.qnt)))
   :done (fn [code log]
           (local passed
                  (length (icollect [_ l (ipairs (proc.split-lines log))]
                            (when (string.find l "^ *ok ") l))))
           (if (and (= code 0) (< 0 passed))
               (table.insert slot
                             (.. "ok   " dir " witnesses: " passed " passed"))
               (= code 0)
               (table.insert slot
                             (.. "FAIL " dir
                                 " witnesses: no witness run matched 'Test$'"))
               (do
                 (table.insert slot (.. "FAIL " dir " witnesses"))
                 (table.insert slot
                               (proc.tail log 25
                                          #(and (not-debug $1)
                                                (not (string.find $1 "^ *ok ")))))))
           nil)})

(fn mutant-job [slot dir cols]
  "The model with one sed edit applied (on a copy of spec/) must violate the
   named invariant."
  (let [[file edit main inv desc] cols
        tmp (proc.mktemp-dir :fen-spec-mutant)
        target (.. tmp "/" dir "/" file)]
    {:cmd (.. "cp -R spec " (q (.. tmp :/spec)) " && sed -e " (q edit) " "
              (q (.. dir "/" file)) " > " (q target) " && if cmp -s "
              (q (.. dir "/" file)) " " (q target)
              "; then echo FEN-MUTANT-UNCHANGED; exit 0; fi; "
              (quint-run (.. tmp "/" dir :/model.qnt) main
                         (.. "--invariant=" (q inv))))
     :done (fn [_ log]
             (proc.rm-rf tmp)
             (if (string.find log "FEN-MUTANT-UNCHANGED" 1 true)
                 (table.insert slot
                               (.. "FAIL " dir " mutant \"" desc
                                   "\": the edit did not change " file))
                 (violation? log)
                 (table.insert slot
                               (.. "ok   " dir " mutant caught by " main "."
                                   inv ": " desc " [samples " SAMPLES ", seed "
                                   SEED "]"))
                 (do
                   (table.insert slot
                                 (.. "FAIL " dir " mutant survived (" main "."
                                     inv "): " desc " [samples " SAMPLES
                                     ", seed " SEED "]"))
                   (table.insert slot (proc.tail log 5 not-debug))))
             nil)}))

(fn conform-job [slot dir negative?]
  {:cmd (.. "QUINT=" (q QUINT) " sh " (q (.. dir :/conform.sh))
            (if negative? " --negative" ""))
   :done (fn [code log]
           (if negative?
               (if (= code 0)
                   (do
                     (table.insert slot
                                   (.. "FAIL " dir
                                       " conformance --negative passed: the harness cannot detect a wrong model"))
                     (table.insert slot (proc.tail log 5)))
                   (table.insert slot
                                 (.. "ok   " dir
                                     " conformance detects a wrong model")))
               (if (= code 0)
                   (let [ls (proc.split-lines log)]
                     (table.insert slot
                                   (.. "ok   " dir " conformance: "
                                       (or (. ls (length ls)) ""))))
                   (do
                     (table.insert slot (.. "FAIL " dir " conformance"))
                     (table.insert slot (proc.tail log 15)))))
           nil)})

(fn typecheck-job [slot dir]
  {:cmd (.. (q QUINT) " typecheck " (q (.. dir :/model.qnt)))
   :done (fn [code log]
           (if (= code 0)
               (table.insert slot (.. "ok   " dir " typecheck"))
               (do
                 (table.insert slot (.. "FAIL " dir ": typecheck"))
                 (table.insert slot (proc.tail log 1000000 not-debug))))
           nil)})

(fn coverage [dir rows witnesses]
  "Without quint: a witness for every issue a violated row names, and
   reachability runs wherever fixed/proposed instances exist."
  (let [issues {}
        missing []]
    (each [_ r (ipairs rows)]
      (when (= (. r.cols 3) :violated)
        (each [iss (string.gmatch (string.gsub (or (. r.cols 4) "") "[#,]" " ")
                                  "%S+")]
          (tset issues iss true))))
    (each [_ iss (ipairs (doto (icollect [k (pairs issues)] k)
                           (table.sort)))]
      (when (not (string.find witnesses (.. "run w" (esc iss) "[%w_]*Test")))
        (table.insert missing (.. " #" iss))))
    (let [needs-reach? (accumulate [x false _ r (ipairs rows)]
                         (or x (not= nil (string.find (. r.cols 1) "^fixed"))
                             (not= nil (string.find (. r.cols 1) "^proposed"))))]
      (if (< 0 (length missing))
          (.. "FAIL " dir " coverage: no witness for" (table.concat missing))
          (and needs-reach? (not (string.find witnesses "run reach[%w_]*Test")))
          (.. "FAIL " dir
              " coverage: fixed/proposed instances have no reach...Test runs")
          (.. "ok   " dir " coverage: every issue has a witness")))))

;; ----- Driver -------------------------------------------------------------

(fn spec-dirs [args]
  "The spec dirs to check. Discovery skips dirs without model.qnt and
   checks.tsv; a dir named explicitly must have both, so a typo cannot pass
   as zero checks."
  (let [explicit? (< 0 (length args))
        given (if explicit? args
                  (proc.lines "for d in spec/core/*/ spec/core/*/proofs/*/ spec/*/ spec/*/proofs/*/; do echo \"$d\"; done"))
        bad []
        dirs (icollect [_ d (ipairs given)]
               (let [dir (string.gsub d "/$" "")]
                 (if (and (proc.exists? (.. dir :/model.qnt))
                          (proc.exists? (.. dir :/checks.tsv)))
                     dir
                     (do
                       (when explicit? (table.insert bad dir))
                       nil))))]
    (values dirs bad)))

(fn plan [dir slots front back]
  "Append `dir`'s result slots to `slots` and its jobs to `front` (holds-class
   work, queued first) or `back` (violated rows). Returns the check count."
  (let [rows (tsv-rows (.. dir :/checks.tsv))
        ;; Commented-out runs neither cover an issue nor confirm a row.
        witnesses (string.gsub (or (proc.read (.. dir :/witnesses.qnt)) "")
                               "//[^\n]*" "")
        add-slot #(let [s []]
                    (table.insert slots s)
                    s)]
    (var total 0)
    (each [_ r (ipairs rows)]
      (let [[main inv expect issues] r.cols
            issues (or issues "")]
        (set total (+ total 1))
        (when (not= expect :holds)
          (let [slot (add-slot)]
            (if (and (not SIMULATE-VIOLATED?)
                     (string.find witnesses
                                  (.. "not%( *[%w_]+::" (esc inv) " *%)")))
                (table.insert slot
                              (.. "ok   " dir " " main "." inv " (violated "
                                  issues ", by witness)"))
                (table.insert back (row-job slot dir main inv expect issues)))))))
    (let [by-main {}]
      (each [_ r (ipairs rows)]
        (let [[main inv expect] r.cols]
          (when (= expect :holds)
            (when (not (. by-main main)) (tset by-main main []))
            (table.insert (. by-main main) inv))))
      (each [_ main (ipairs (doto (icollect [m (pairs by-main)] m)
                              (table.sort)))]
        (each [_ j (ipairs (holds-jobs (add-slot) dir main (. by-main main)))]
          (table.insert front j))))
    (when (proc.exists? (.. dir :/conform.sh))
      (set total (+ total 2))
      (table.insert front (conform-job (add-slot) dir false))
      (table.insert front (conform-job (add-slot) dir true)))
    (when (proc.exists? (.. dir :/witnesses.qnt))
      (set total (+ total 1))
      (table.insert front (witness-job (add-slot) dir)))
    (when MUTANTS?
      (each [_ r (ipairs (tsv-rows (.. dir :/mutants.tsv)))]
        (set total (+ total 1))
        (table.insert front (mutant-job (add-slot) dir r.cols))))
    (set total (+ total 1))
    (table.insert (add-slot) (coverage dir rows witnesses))
    total))

(fn main [args]
  (when (not (proc.ok? (.. "command -v " (q QUINT) " >/dev/null 2>&1")))
    (io.stderr:write "error: quint not found (use nix develop, or QUINT=...)\n")
    (os.exit 127))
  (local (found bad) (spec-dirs args))
  (var dirs found)
  (var fail 0)
  (var total 0)
  ;; The effective settings, so a log shows what a run actually used.
  (print (.. "spec settings: samples=" SAMPLES " steps=" STEPS " seed=" SEED
             " proof-samples=" PROOF-SAMPLES " fix-samples=" FIX-SAMPLES
             " shards=" SHARDS " fixed-shards=" FIXED-SHARDS " backend=" BACKEND
             " mutants=" (if MUTANTS? 1 0) " simulate-violated="
             (if SIMULATE-VIOLATED? 1 0) " replay-traces="
             (env :SPEC_REPLAY_TRACES "per-harness default") " jobs=" JOBS))
  (each [_ d (ipairs bad)]
    (print (.. "FAIL " d ": not a spec dir (needs model.qnt and checks.tsv)"))
    (set fail (+ fail 1)))
  ;; Optional typecheck pass, for a clean error; every run typechecks anyway.
  (when (= (env :SPEC_TYPECHECK :0) :1)
    (let [results (icollect [_ _ (ipairs dirs)] [])]
      (proc.pool! (icollect [i d (ipairs dirs)]
                    (typecheck-job (. results i) d)) JOBS)
      (set dirs (icollect [i d (ipairs dirs)]
                  (if (string.find (. results i 1) "^FAIL")
                      (do
                        (print (table.concat (. results i) "\n"))
                        (set fail (+ fail 1))
                        nil)
                      d)))))
  (let [slots []
        front []
        back []]
    (each [_ d (ipairs dirs)]
      (set total (+ total (plan d slots front back))))
    (each [_ j (ipairs back)]
      (table.insert front j))
    (proc.pool! front JOBS)

    (fn flatten [xs out]
      (each [_ x (ipairs xs)]
        (if (= (type x) :table) (flatten x out) (table.insert out x)))
      out)

    (each [_ slot (ipairs slots)]
      (each [_ text (ipairs (flatten slot []))]
        (when (not= text "")
          (io.write text (if (string.find text "\n$") "" "\n")))
        (each [l (string.gmatch text "[^\n]+")]
          (when (string.find l "^FAIL")
            (set fail (+ fail 1)))))))
  (print (.. "spec: " total " checks, " fail " failed"))
  (os.exit (if (= fail 0) 0 1)))

(main arg)

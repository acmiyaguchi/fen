;; The formal-core release checks as one command (#708).
;;
;;   make verify-formal-core        full release sequence, inside nix develop
;;   make verify-formal-core-fast   fast feedback, inside nix develop
;;   fennel scripts/spec/release.fnl [--fast]   (already inside nix develop)
;;
;; Runs each step as `make <target>` and records the revision, tool versions,
;; bounds, seeds and sample counts. It then reports three kinds of evidence
;; separately (see docs/verification.md):
;;
;;   model proofs        Apalache `inductive` obligations; TLC liveness over
;;                       the finite liveness instance (and its mutants)
;;   finite exploration  Apalache `bounded` obligations; quint simulation of
;;                       checks.tsv rows; witnesses; model mutants; coverage
;;   Fennel observations conformance replays (and their --negative runs);
;;                       Busted suites
;;
;; A step fails when it exits non-zero, prints a FAIL line, produces no
;; evidence lines at all, or exceeds its time budget (`timeout`, exit 124).
;; The verdict is FAIL if any step failed, INCOMPLETE if any step was skipped
;; (FEN_RELEASE_SKIP) or, in full mode, the tree is dirty; PASS otherwise.
;; Exit codes: 0 PASS, 1 FAIL, 2 INCOMPLETE.
;;
;; Env: MAKE (default make), FEN_RELEASE_OUT (log dir; default under TMPDIR),
;;      FEN_RELEASE_SKIP (space-separated step names to skip),
;;      FEN_RELEASE_STEP_TIMEOUT (seconds per step, default 14400),
;;      FEN_RELEASE_TOOLS (0 skips tool-version probes),
;;      FEN_RELEASE_ALLOW_DIRTY (1 lets a dirty tree pass),
;;      FEN_RELEASE_QUIET (1 does not stream step output).
;; SPEC_SEED, SPEC_STEPS and FEN_PROP_SEED pass through to the steps.

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl"))

(local proc (require :lib.proc))
(local {: env : q} proc)

(local MAKE (env :MAKE :make))
(local FAST? (= (. arg 1) :--fast))
(local STEP-TIMEOUT (env :FEN_RELEASE_STEP_TIMEOUT :14400))
(local SKIP (collect [s (string.gmatch (env :FEN_RELEASE_SKIP "") "%S+")]
              s
              true))

;; ----- Scope --------------------------------------------------------------
;; The spec dirs of the formal core. Directories with their own targets are
;; checked there and kept out of the general list, so nothing runs twice:
;; spec/core/reload (check-reload-spec, part of make check), the composition
;; pair (check-refinement), the loader (check-reload-proof), the holder (at
;; SPEC_SAMPLES=50000) and the TLC liveness model (check-liveness).

(local OWN-TARGET {:spec/core/reload true
                   :spec/core/reload/proofs/loader true
                   :spec/core/composition true
                   :spec/core/composition/proofs/progress true
                   :spec/core/tasks/proofs/holder true
                   :spec/core/tasks/proofs/liveness true})

(local HOLDER :spec/core/tasks/proofs/holder)
(local HOLDER-SAMPLES :50000)

(fn spec-dir? [d]
  (and (proc.exists? (.. d :/model.qnt)) (proc.exists? (.. d :/checks.tsv))))

(fn core-dirs []
  "spec/core/*, spec/core/*/proofs/*, the agent loop proof and the wire
   (steering) models, minus the dirs with their own targets."
  (icollect [_ d (ipairs (proc.lines "for d in spec/core/*/ spec/core/*/proofs/*/ spec/agent-loop/proofs/loop/ spec/wire/ spec/wire/proofs/*/; do echo \"$d\"; done"))]
    (let [dir (string.gsub d "/$" "")]
      (when (and (spec-dir? dir) (not (. OWN-TARGET dir)))
        dir))))

;; ----- Plan ---------------------------------------------------------------
;; kind: what the step's evidence lines are. :static and :tests need no ok
;; lines (:tests needs a run-tests summary); :spec, :verify and :liveness
;; need at least one ok/FAIL line.

(fn make-cmd [target ?vars]
  (.. (q MAKE) " " target
      (table.concat (icollect [k v (pairs (or ?vars {}))]
                      (.. " " k "=" (q v))))))

(fn plan []
  (let [core (table.concat (core-dirs) " ")]
    (if FAST?
        [{:name :static :kind :static :cmd (make-cmd :check-static)}
         {:name :test :kind :tests :cmd (make-cmd :test)}
         {:name :spec-fast
          :kind :spec
          :cmd (make-cmd :check-spec
                         {:SPECS (.. core " spec/core/reload "
                                     "spec/core/composition "
                                     "spec/core/composition/proofs/progress "
                                     HOLDER)})}]
        [;; make check = check-static test-all check-reload-spec
         {:name :static :kind :static :cmd (make-cmd :check-static)}
         {:name :test-all :kind :tests :cmd (make-cmd :test-all)}
         {:name :check-reload-spec
          :kind :spec
          :cmd (make-cmd :check-reload-spec)}
         {:name :check-refinement
          :kind :spec
          :cmd (make-cmd :check-refinement)}
         {:name :core-spec
          :kind :spec
          :cmd (make-cmd :check-spec-full {:SPECS core})}
         {:name :holder-spec
          :kind :spec
          :cmd (make-cmd :check-spec-full
                         {:SPECS HOLDER :SPEC_SAMPLES HOLDER-SAMPLES})}
         {:name :core-verify
          :kind :verify
          :cmd (make-cmd :verify-spec-deep {:SPECS (.. core " " HOLDER)})}
         {:name :check-liveness
          :kind :liveness
          :cmd (make-cmd :check-liveness)}
         {:name :check-reload-proof
          :kind :spec
          :cmd (make-cmd :check-reload-proof)}])))

;; ----- Classification -----------------------------------------------------

(fn result-line? [l]
  (or (string.find l "^ok ") (string.find l "^FAIL")))

(fn classify [kind l]
  "Evidence class of one ok/FAIL line from a step of `kind`."
  (if (or (string.find l "%[inductive%]") (= kind :liveness)) :proof
      (string.find l "%[bounded%]") :explore
      (= kind :verify) :proof
      (string.find l " conformance") :observe
      (string.find l " typecheck") :static
      (string.find l ": not a spec dir") :static
      :explore))

(fn evaluate [step code log]
  "Status, evidence lines by class, and notes for one finished step."
  (let [lines (proc.split-lines log)
        by {:proof [] :explore [] :observe [] :static []}
        notes []]
    (var fails 0)
    (var results 0)
    (each [_ l (ipairs lines)]
      (when (result-line? l)
        (set results (+ results 1))
        (when (string.find l "^FAIL") (set fails (+ fails 1)))
        (table.insert (. by (classify step.kind l)) l))
      (when (or (string.find l "^run%-tests: ")
                (string.find l "^spec settings: ")
                (string.find l "^verify settings: "))
        (table.insert notes l))
      (when (string.find l "^run%-tests: ")
        (let [clean? (not= nil (string.find l " 0 failures / 0 errors" 1 true))]
          (table.insert by.observe (.. (if clean? "ok   " "FAIL ") l))
          (when (not clean?) (set fails (+ fails 1))))))
    (let [tests? (accumulate [x false _ n (ipairs notes)]
                   (or x (not= nil (string.find n "^run%-tests: "))))
          no-evidence? (or (and (= step.kind :tests) (not tests?))
                           (and (or (= step.kind :spec) (= step.kind :verify)
                                    (= step.kind :liveness))
                                (= results 0)))
          status (if (= code 124) :TIMEOUT
                     (not= code 0) :FAIL
                     (< 0 fails) :FAIL
                     no-evidence? :FAIL
                     :PASS)]
      (when (and no-evidence? (= code 0))
        (table.insert notes "FAIL no evidence lines: the step checked nothing"))
      (when (and (= code 0) (< 0 fails))
        (table.insert notes "FAIL the step exited 0 but reported failures"))
      {: status : by : notes : fails : results})))

;; ----- Environment record -------------------------------------------------

(fn first-line [cmd]
  (let [ls (proc.lines (.. cmd " 2>&1"))]
    (or (. ls 1) "unavailable")))

(fn last-line [cmd]
  (let [ls (proc.lines (.. cmd " 2>&1"))]
    (or (. ls (length ls)) "unavailable")))

(fn flake-inputs []
  (let [(ok? cjson) (pcall require :cjson)
        text (proc.read :flake.lock)]
    (if (and ok? text)
        (let [(ok2? lock) (pcall cjson.decode text)]
          (if ok2?
              (icollect [_ name (ipairs [:nixpkgs :nixpkgs-unstable])]
                (let [node (?. lock :nodes name :locked)]
                  (when node
                    (.. name " " (tostring node.rev) " (lastModified "
                        (tostring node.lastModified) ")"))))
              ["flake.lock unreadable"]))
        ["flake.lock unavailable"])))

(fn tool-versions []
  (if (= (env :FEN_RELEASE_TOOLS :1) :0)
      ["tool probes skipped (FEN_RELEASE_TOOLS=0)"]
      (let [nix? (proc.ok? "command -v nix >/dev/null 2>&1")
            pinned #(if nix?
                        ;; stderr carries nix warnings (e.g. a dirty tree).
                        (let [v (proc.output (.. "nix eval --raw --inputs-from . nixpkgs#"
                                                 $1 ".version 2>/dev/null"))]
                          (if (= v "") "unavailable" v))
                        "unavailable (no nix)")]
        [(.. "quint " (first-line "quint --version"))
         (.. "apalache " (last-line "apalache-mc version"))
         (.. "lua " (first-line "lua -v"))
         (.. "fennel " (first-line "fennel --version"))
         (.. "busted " (first-line "busted --version"))
         (.. "TLC (tlaplus, check-liveness) " (pinned :tlaplus))
         (.. "JDK (check-liveness) " (pinned :jdk))])))

(fn header []
  (let [rev (first-line "git rev-parse HEAD")
        dirty (proc.output "git status --porcelain 2>/dev/null")]
    {: rev
     :dirty? (not= dirty "")
     :lines [(.. "revision: " rev
                 (if (not= dirty "") " (DIRTY working tree)" " (clean)"))
             (.. "describe: " (first-line "git describe --always --dirty"))
             (.. "date: " (os.date "!%Y-%m-%dT%H:%M:%SZ"))
             (.. "host: " (first-line "uname -sm") ", " (proc.cpu-count 1)
                 " CPUs")
             (.. "mode: " (if FAST? "fast feedback" "full release"))]}))

(fn settings-lines []
  [(.. "SPEC_SEED=" (env :SPEC_SEED "0x5eed (default)") " SPEC_STEPS="
       (env :SPEC_STEPS "20 (default)") " FEN_PROP_SEED="
       (env :FEN_PROP_SEED "24301 (default)"))
   (if FAST?
       "check-spec: 10000 samples per holds group (2000 for proof and fix<issue> instances), witnesses decide violated rows, conformance at per-harness trace counts"
       (.. "check-spec-full: 20000 samples per holds group (2000 for proof and fix<issue> instances), mutants and violated rows at 20000; "
           HOLDER " at SPEC_SAMPLES=" HOLDER-SAMPLES))
   "replay traces: per-harness defaults (tasks 1000, wire 300, refs 300, network 200, loader 100); composition 1000 in check-refinement"
   (.. "step timeout: " STEP-TIMEOUT "s")])

;; ----- Driver -------------------------------------------------------------

(fn run-step [out step]
  (let [log (.. out "/" step.name :.log)
        status-file (.. out "/" step.name :.status)
        quiet? (= (env :FEN_RELEASE_QUIET :0) :1)
        started (os.time)]
    (print (.. "\n== " step.name ": " step.cmd))
    (io.stdout:flush)
    (os.execute (.. "( timeout " (q STEP-TIMEOUT) " sh -c " (q step.cmd)
                    "; echo $? > " (q status-file) " ) 2>&1"
                    (if quiet? (.. " > " (q log)) (.. " | tee " (q log)))))
    (let [code (or (tonumber (string.match (or (proc.read status-file) "")
                                           "%d+")) 1)
          r (evaluate step code (or (proc.read log) ""))]
      (set r.took (- (os.time) started))
      (set r.code code)
      (print (.. "== " step.name ": " r.status " (exit " code ", " r.took "s)"))
      r)))

(fn section [out title rows key]
  (let [lines []]
    (each [_ row (ipairs rows)]
      (when row.r
        (each [_ l (ipairs (. row.r.by key))]
          (table.insert lines (.. "  [" row.step.name "] " l)))))
    (let [oks (length (icollect [_ l (ipairs lines)]
                        (when (string.find l "%] ok ") l)))
          fails (length (icollect [_ l (ipairs lines)]
                          (when (string.find l "%] FAIL") l)))]
      (out (.. "\n" title ": " oks " ok, " fails " FAIL"))
      (each [_ l (ipairs lines)]
        (out l)))))

(fn main []
  (let [h (header)
        short (string.sub h.rev 1 12)
        out-dir (env :FEN_RELEASE_OUT
                     (.. (env :TMPDIR :/tmp) "/fen-formal-core-" short "-"
                         (os.date "!%Y%m%dT%H%M%SZ")))
        steps (plan)
        rows []]
    (os.execute (.. "mkdir -p " (q out-dir)))
    (when (not (proc.ok? "command -v timeout >/dev/null 2>&1"))
      (io.stderr:write "error: timeout not found (use nix develop)\n")
      (os.exit 127))
    (let [tools (tool-versions)
          inputs (flake-inputs)]
      (each [_ step (ipairs steps)]
        (if (. SKIP step.name)
            (do
              (print (.. "\n== " step.name ": SKIPPED (FEN_RELEASE_SKIP)"))
              (table.insert rows {: step :skipped? true}))
            (table.insert rows {: step :r (run-step out-dir step)})))
      (let [summary []
            out #(table.insert summary $1)]
        (out "\n==== formal-core release summary ====")
        (each [_ l (ipairs h.lines)] (out l))
        (out (.. "logs: " out-dir))
        (out "tools:")
        (each [_ l (ipairs tools)] (out (.. "  " l)))
        (out "flake inputs:")
        (each [_ l (ipairs inputs)] (out (.. "  " l)))
        (out "bounds and seeds:")
        (each [_ l (ipairs (settings-lines))]
          (out (.. "  " l)))
        (each [_ row (ipairs rows)]
          (each [_ n (ipairs (or (?. row :r :notes) []))]
            (out (.. "  [" row.step.name "] " n))))
        (section out "Model proofs" rows :proof)
        (section out "Finite exploration" rows :explore)
        (section out "Fennel observations" rows :observe)
        (section out "Static and coverage checks" rows :static)
        (out "\nsteps:")
        (var failed 0)
        (var skipped 0)
        (each [_ row (ipairs rows)]
          (if row.skipped?
              (do
                (set skipped (+ skipped 1))
                (out (.. "  NOT RUN  " row.step.name ": " row.step.cmd)))
              (do
                (when (not= row.r.status :PASS) (set failed (+ failed 1)))
                (out (string.format "  %-8s %s (exit %d, %ds): %s" row.r.status
                                    row.step.name row.r.code row.r.took
                                    row.step.cmd)))))
        (let [dirty-block? (and h.dirty? (not FAST?)
                                (not= (env :FEN_RELEASE_ALLOW_DIRTY :0) :1))
              verdict (if (< 0 failed) :FAIL
                          (or (< 0 skipped) dirty-block?) :INCOMPLETE
                          :PASS)]
          (when dirty-block?
            (out "  dirty working tree: a release run needs a clean checkout"))
          (out (.. "\nverdict: " verdict
                   (if FAST? " (fast feedback; not a release result)" "")))
          (let [text (.. (table.concat summary "\n") "\n")]
            (io.write text)
            (let [f (io.open (.. out-dir :/summary.txt) :w)]
              (when f
                (f:write text)
                (f:close))))
          (os.exit (if (= verdict :PASS) 0
                       (= verdict :FAIL) 1
                       2)))))))

(main)

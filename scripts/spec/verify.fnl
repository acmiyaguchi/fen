;; Proof obligations for the Quint design models, checked with Apalache.
;;
;;   fennel scripts/spec/verify.fnl [spec/<domain> | spec/core/<primitive> ...]
;;
;; `make check-spec` simulates every checks.tsv row: sampled evidence. This
;; script checks only the obligations a spec dir declares in verify.tsv, each a
;; proof Apalache can finish:
;;
;;   <main[@step]> <TAB> <invariants> <TAB> <mode> <TAB> <steps> <TAB> <seconds> <TAB> <why>
;;
;;   mode bounded    no execution of up to <steps> steps violates <invariants>
;;                   (space-separated); `quint verify --max-steps`.
;;   mode inductive  <invariants> is one inductive invariant: it holds initially
;;                   and every step preserves it, so it holds at any depth;
;;                   `quint verify --inductive-invariant`.
;;   <seconds>       time budget; exceeding it is reported as `timeout`.
;;   <why>           why this bound (or why induction) is enough, e.g. the
;;                   length of the known counterexample it must cover.
;;   main@action     names the step action (default `step`).
;;
;; verify-deep.tsv, same format, holds the expensive obligations whose
;; evidence the cheaper checks already cover (sampled refinement monitors in
;; check-spec, the plain inductive invariants here); they run only with
;; SPEC_VERIFY_DEEP=1 (`make verify-spec-deep`).
;;
;; Each obligation reports one of: bounded-safe, inductive, counterexample,
;; unsupported (Apalache rejected the model), timeout, error. Only bounded-safe
;; and inductive pass. A row whose mode is neither bounded nor inductive, a
;; named dir that is not a spec dir, or named dirs with no obligations at all
;; fail. Time budgets need `timeout` (coreutils, in nix develop); without it
;; the script refuses to run rather than run unbudgeted.
;;
;; Obligations run on SPEC_VERIFY_JOBS slots (default 4), each with its own
;; Apalache server (a JVM with a 4 GB heap, plus Z3); a slot takes the next
;; obligation as soon as its previous one finishes.
;;
;; Env: QUINT, APALACHE (default apalache-mc), SPEC_VERIFY_JOBS, SPEC_VERIFY_DEEP,
;;      SPEC_VERIFY_PORT (first server port, default 18822).

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl"))

(local proc (require :lib.proc))
(local {: env : q} proc)

(local QUINT (env :QUINT :quint))
(local APALACHE (env :APALACHE :apalache-mc))
(local SLOTS (tonumber (env :SPEC_VERIFY_JOBS :4)))
(local PORT0 (tonumber (env :SPEC_VERIFY_PORT :18822)))
(local FILES (if (= (env :SPEC_VERIFY_DEEP :0) :1)
                 [:verify.tsv :verify-deep.tsv]
                 [:verify.tsv]))

(fn obligations [args]
  (let [dirs (if (< 0 (length args))
                 (icollect [_ d (ipairs args)]
                   (let [dir (string.gsub d "/$" "")]
                     (if (proc.exists? (.. dir :/model.qnt))
                         d
                         (do
                           (io.stderr:write (.. "error: " dir
                                                " is not a spec dir (no model.qnt)\n"))
                           (os.exit 2)))))
                 (proc.lines "for d in spec/core/*/ spec/core/*/proofs/*/ spec/*/ spec/*/proofs/*/; do echo \"$d\"; done"))
        out []]
    (each [_ d (ipairs dirs)]
      (let [dir (string.gsub d "/$" "")]
        (each [_ file (ipairs FILES)]
          (each [line (string.gmatch (.. (or (proc.read (.. dir "/" file)) "")
                                         "\n")
                                     "([^\n]*)\n")]
            (when (and (not= line "") (not (string.find line "^#")))
              (let [[main invs mode steps secs] (icollect [f (string.gmatch (.. line
                                                                                "\t")
                                                                            "([^\t]*)\t")]
                                                  f)]
                (table.insert out {: dir : main : invs : mode : steps : secs})))))))
    out))

(fn start-servers! [work]
  "One Apalache server per slot; returns their pids, or nil after reporting
   the first that does not come up."
  (let [pids (fcollect [k 0 (- SLOTS 1)]
               (let [port (+ PORT0 k)]
                 (proc.output (.. (q APALACHE) " server --port=" port
                                  " --out-dir=" (q (.. work :/apalache- port))
                                  " > " (q (.. work :/server- port :.log))
                                  " 2>&1 & echo $!"))))]
    (var ok true)
    (for [k 0 (- SLOTS 1) &until (not ok)]
      (let [port (+ PORT0 k)
            log (.. work :/server- port :.log)]
        (var tries 0)
        (while (and ok
                    (not (string.find (or (proc.read log) "")
                                      "server is running" 1 true)))
          (set tries (+ tries 1))
          (if (or (> tries 240)
                  (not (proc.ok? (.. "kill -0 " (. pids (+ k 1)) " 2>/dev/null"))))
              (do
                (io.stderr:write (.. "error: Apalache server on port " port
                                     " did not start\n"
                                     (proc.tail (or (proc.read log) "") 5)))
                (set ok false))
              (os.execute "sleep 0.5")))))
    (if ok pids (do
                  (each [_ pid (ipairs pids)]
                    (os.execute (.. "kill " pid " 2>/dev/null")))
                  nil))))

(fn obligation-job [results i ob timeout?]
  (let [(main step) (let [(m s) (string.match ob.main "^(.-)@(.+)$")]
                      (if m (values m s) (values ob.main :step)))
        known-mode? (or (= ob.mode :inductive) (= ob.mode :bounded))
        flags (if (= ob.mode :inductive)
                  (.. "--inductive-invariant=" (q ob.invs) " --max-steps=1")
                  (.. "--invariants "
                      (table.concat (icollect [inv (string.gmatch ob.invs "%S+")]
                                      (q inv))
                                    " ") " --max-steps="
                      (q ob.steps)))]
    (var started (os.time))
    {:cmd (fn [slot]
            (set started (os.time))
            (if (not known-mode?)
                "echo FEN-VERIFY-BAD-MODE; exit 2"
                (.. (if timeout? (.. "timeout " (q ob.secs) " ") "") (q QUINT)
                    " verify --server-endpoint=localhost:" (+ PORT0 slot -1)
                    " --main=" (q main) " --step=" (q step) " " flags " "
                    (q (.. ob.dir :/model.qnt)))))
     :done (fn [code res]
             (let [took (- (os.time) started)
                   got (if (not known-mode?)
                           (.. "bad mode " (q ob.mode))
                           (= code 0)
                           (if (= ob.mode :inductive) :inductive
                               (.. "bounded-safe (" ob.steps " steps)"))
                           (= code 124)
                           (.. "timeout (" ob.secs "s)")
                           (string.find (.. "\n" res) "\n%[violation%]")
                           :counterexample
                           (let [low (string.lower res)]
                             (or (string.find low "input error" 1 true)
                                 (string.find low "not supported" 1 true)
                                 (string.find low :unsupported 1 true)))
                           :unsupported
                           :error)
                   head (.. ob.dir " " main " [" ob.mode "]: " ob.invs " -> "
                            got " [" took "s]")]
               (tset results i
                     (if (or (= got :inductive)
                             (string.find got "^bounded%-safe"))
                         (.. "ok   " head "\n")
                         (.. "FAIL " head "\n"
                             (proc.tail res 30
                                        #(not (string.find $1 "^%[DEBUG%]"))))))
               nil))}))

(fn main [args]
  (each [_ tool (ipairs [QUINT APALACHE])]
    (when (not (proc.ok? (.. "command -v " (q tool) " >/dev/null 2>&1")))
      (io.stderr:write (.. "error: " tool
                           " not found (use nix develop, or QUINT=/APALACHE=...)\n"))
      (os.exit 127)))
  (when (not (proc.ok? "command -v timeout >/dev/null 2>&1"))
    (io.stderr:write "error: timeout not found; proof time budgets cannot be enforced (use nix develop)\n")
    (os.exit 127))
  (let [obs (obligations args)]
    (print (.. "verify settings: jobs=" SLOTS " deep="
               (if (= (length FILES) 2) 1 0) " files=" (table.concat FILES ",")))
    (when (= 0 (length obs))
      (print "verify: no obligations (no verify.tsv in the given dirs)")
      ;; Named dirs that declare nothing are a mistake, not a pass.
      (os.exit (if (< 0 (length args)) 1 0)))
    (let [work (proc.mktemp-dir :fen-spec-verify)
          servers (start-servers! work)
          results {}
          timeout? true]
      (let [(ok? err) (if servers
                          (pcall proc.pool!
                                 (icollect [i ob (ipairs obs)]
                                   (obligation-job results i ob timeout?))
                                 SLOTS)
                          true)]
        (each [_ pid (ipairs (or servers []))]
          (os.execute (.. "kill " pid " 2>/dev/null")))
        (proc.rm-rf work)
        (when (not ok?) (error err 0)))
      (var fail (if servers 0 1))
      (each [i _ (ipairs obs)]
        (let [r (. results i)]
          (if r
              (do
                (io.write r)
                (when (string.find r "^FAIL") (set fail (+ fail 1))))
              (set fail (+ fail 1)))))
      (let [missing (- (length obs) (length (icollect [_ r (pairs results)] r)))]
        (when (< 0 missing)
          (print (.. "error: " missing " obligation(s) produced no result"))))
      (print (.. "verify: " (length obs) " obligations, " fail " failed"))
      (os.exit (if (= fail 0) 0 1)))))

(main arg)

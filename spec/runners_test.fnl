;; Negative controls for the spec runners and the release command (#708):
;; a missing witness, a surviving mutant, a divergent replay, a timed-out
;; proof, an empty or skipped step must be reported as FAIL (or INCOMPLETE),
;; never as a pass. Quint, Apalache and make are shell stubs, so this needs
;; neither quint nor Apalache and runs in the default suite.
(local testing (require :fen.testing))
(local {: shellquote : make-tmpdir : rmtree : write-file} testing)

(local REPO (let [p (io.popen "pwd")
                  d (p:read :*l)]
              (p:close)
              d))

;; quint stub: `run` reports a violation iff the model contains MUTATED;
;; `test` passes every `run ...Test` in the file; `verify` sleeps when the
;; model contains SLOW, else succeeds.
(local FAKE-QUINT "#!/bin/sh
cmd=$1; shift
for a in \"$@\"; do model=$a; done
case $cmd in
  run) if grep -q MUTATED \"$model\"; then echo '[violation] Found an issue'; exit 1; fi
       echo '[ok] No violation found'; exit 0 ;;
  test) n=$(grep -c '^ *run [A-Za-z0-9_]*Test' \"$model\")
        grep -o '^ *run [A-Za-z0-9_]*Test' \"$model\" | sed 's/^ *run /    ok /'
        exit 0 ;;
  verify) if grep -q SLOW \"$model\"; then sleep 5; fi; exit 0 ;;
  typecheck) exit 0 ;;
esac
exit 3
")

(local FAKE-APALACHE "#!/bin/sh
echo 'The Apalache server is running on port'
exec sleep 60
")

;; make stub for the release driver: canned output per target and FAKE_MODE.
(local FAKE-MAKE "#!/bin/sh
target=$1
case \"$FAKE_MODE:$target\" in
  *:check-static) exit 0 ;;
  *:test) echo 'run-tests: 5 successes / 0 failures / 0 errors / 0 pending'; exit 0 ;;
  silent-fail:check-spec) echo 'ok   spec/x m.inv (holds)'; echo 'FAIL spec/x mutant survived'; exit 0 ;;
  empty:check-spec) echo 'spec settings: samples=1'; exit 0 ;;
  slow:check-spec) sleep 5; echo 'ok   spec/x m.inv (holds)'; exit 0 ;;
  *:check-spec) echo 'ok   spec/x m.inv (holds)'; echo 'ok   spec/x conformance: run-tests: 1 successes / 0 failures / 0 errors / 0 pending'; exit 0 ;;
esac
exit 9
")

(fn sh [cmd]
  "Exit code and combined output of `cmd`."
  (let [p (io.popen (.. cmd " 2>&1; echo \"EXIT:$?\"") :r)
        out (p:read :*a)]
    (p:close)
    (let [code (tonumber (string.match out "EXIT:(%d+)%s*$"))]
      (values code (string.gsub out "EXIT:%d+%s*$" "")))))

(fn sandbox [finally]
  "A temp root with scripts/ linked to the checkout and stub tools in bin/."
  (let [root (make-tmpdir)]
    (finally #(rmtree root))
    (os.execute (.. "ln -s " (shellquote (.. REPO :/scripts)) " "
                    (shellquote (.. root :/scripts))))
    (each [name body (pairs {:quint FAKE-QUINT
                             :apalache-mc FAKE-APALACHE
                             :make FAKE-MAKE})]
      (write-file (.. root :/bin/ name) body)
      (os.execute (.. "chmod +x " (shellquote (.. root :/bin/ name)))))
    root))

(fn spec-dir [root dir files]
  (each [name body (pairs files)]
    (write-file (.. root "/" dir "/" name) body)))

(fn run-in [root env script & args]
  (sh (.. "cd " (shellquote root) " && env QUINT="
          (shellquote (.. root :/bin/quint)) " APALACHE="
          (shellquote (.. root :/bin/apalache-mc)) " SPEC_JOBS=2 " env
          " fennel " script " "
          (table.concat (icollect [_ a (ipairs args)] (shellquote a)) " "))))

(fn has [out pat]
  (not= nil (string.find out pat 1 true)))

(local MODEL "module m { var x: int }\n")

(describe "spec runners report negative controls as FAIL #slow"
          (fn []
            (it "passes a well-formed dir (the stubs do not fail everything)"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/ok
                              {:model.qnt MODEL
                               :checks.tsv "m\tinv\tholds\n"
                               :witnesses.qnt "run reachTest = init\n"})
                    (let [(code out) (run-in root "" :scripts/spec/check.fnl
                                             :spec/ok)]
                      (assert (= code 0) out)
                      (assert (has out "spec settings: samples=10000") out)
                      (assert (has out "witnesses: 1 passed") out)))))
            (it "fails a violated row whose issue has no witness, even a commented-out one"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/nowit
                              {:model.qnt (.. MODEL "// MUTATED\n")
                               :checks.tsv "m\tinv\tviolated\t#123\n"
                               :witnesses.qnt "// run w123Test = not(m::inv)\nrun reachTest = init\n"})
                    (let [(code out) (run-in root "" :scripts/spec/check.fnl
                                             :spec/nowit)]
                      (assert (= code 1) out)
                      (assert (has out "coverage: no witness for #123") out)))))
            (it "fails a witness file with no runs"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/empty
                              {:model.qnt MODEL
                               :checks.tsv "m\tinv\tholds\n"
                               :witnesses.qnt "// nothing\n"})
                    (let [(code out) (run-in root "" :scripts/spec/check.fnl
                                             :spec/empty)]
                      (assert (= code 1) out)
                      (assert (has out "FAIL spec/empty witnesses") out)))))
            (it "fails a surviving mutant and an edit that changes nothing"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/mut
                              {:model.qnt MODEL
                               :checks.tsv "m\tinv\tholds\n"
                               :mutants.tsv (.. "model.qnt\ts|var x|MUTATED var x|\tm\tinv\tcaught\n"
                                                "model.qnt\ts|var x|var  x|\tm\tinv\tsurvives\n"
                                                "model.qnt\ts|nomatch|y|\tm\tinv\tno-op\n")})
                    (let [(code out) (run-in root
                                             "SPEC_MUTANTS=1 SPEC_SAMPLES=50000"
                                             :scripts/spec/check.fnl :spec/mut)]
                      (assert (= code 1) out)
                      (assert (has out
                                   "ok   spec/mut mutant caught by m.inv: caught [samples 50000, seed 0x5eed]")
                              out)
                      (assert (has out
                                   "FAIL spec/mut mutant survived (m.inv): survives [samples 50000")
                              out)
                      (assert (has out "the edit did not change model.qnt") out)))))
            (it "fails a divergent replay and a harness that cannot see a wrong model"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/div
                              {:model.qnt MODEL
                               :checks.tsv "m\tinv\tholds\n"
                               :conform.sh "echo 'replay diverged at step 3'; exit 1\n"})
                    (spec-dir root :spec/blind
                              {:model.qnt MODEL
                               :checks.tsv "m\tinv\tholds\n"
                               :conform.sh "echo ok; exit 0\n"})
                    (let [(code out) (run-in root "" :scripts/spec/check.fnl
                                             :spec/div :spec/blind)]
                      (assert (= code 1) out)
                      (assert (has out "FAIL spec/div conformance\n") out)
                      (assert (has out
                                   "FAIL spec/blind conformance --negative passed")
                              out)))))
            (it "fails a named dir that is not a spec dir and a non-numeric sample count"
                (fn []
                  (let [root (sandbox finally)]
                    (let [(code out) (run-in root "" :scripts/spec/check.fnl
                                             :spec/typo)]
                      (assert (= code 1) out)
                      (assert (has out "FAIL spec/typo: not a spec dir") out))
                    (let [(code out) (run-in root "SPEC_SAMPLES=50k"
                                             :scripts/spec/check.fnl :spec/typo)]
                      (assert (= code 2) out)
                      (assert (has out "SPEC_SAMPLES=50k is not a number") out)))))
            (it "fails a timed-out proof, an unknown mode and named dirs without obligations"
                (fn []
                  (let [root (sandbox finally)]
                    (spec-dir root :spec/slow
                              {:model.qnt (.. MODEL "// SLOW\n")
                               :checks.tsv "m\tinv\tholds\n"
                               :verify.tsv (.. "m\tinv\tinductive\t1\t1\tslow\n"
                                               "m\tinv\tinductve\t1\t1\ttypo\n")})
                    (spec-dir root :spec/noobs
                              {:model.qnt MODEL :checks.tsv "m\tinv\tholds\n"})
                    (let [(code out) (run-in root "SPEC_VERIFY_PORT=28822"
                                             :scripts/spec/verify.fnl :spec/slow)]
                      (assert (= code 1) out)
                      (assert (has out
                                   "FAIL spec/slow m [inductive]: inv -> timeout (1s)")
                              out)
                      (assert (has out
                                   "FAIL spec/slow m [inductve]: inv -> bad mode")
                              out))
                    (let [(code out) (run-in root "" :scripts/spec/verify.fnl
                                             :spec/noobs)]
                      (assert (= code 1) out))
                    (let [(code out) (run-in root "" :scripts/spec/verify.fnl
                                             :spec/typo)]
                      (assert (= code 2) out)))))))

(fn release [root env]
  (sh (.. "cd " (shellquote root) " && env MAKE="
          (shellquote (.. root :/bin/make))
          " FEN_RELEASE_TOOLS=0 FEN_RELEASE_QUIET=1 FEN_RELEASE_OUT="
          (shellquote (.. root :/out)) " " env
          " fennel scripts/spec/release.fnl --fast")))

(describe "release command verdicts #slow"
          (fn []
            (it "passes when every step passes and reports the evidence classes"
                (fn []
                  (let [root (sandbox finally)
                        (code out) (release root "")]
                    (assert (= code 0) out)
                    (assert (has out "verdict: PASS") out)
                    (assert (has out "Finite exploration: 1 ok, 0 FAIL") out)
                    (assert (has out "Fennel observations: 2 ok, 0 FAIL") out))))
            (it "fails a step that exits 0 but prints FAIL"
                (fn []
                  (let [root (sandbox finally)
                        (code out) (release root "FAKE_MODE=silent-fail")]
                    (assert (= code 1) out)
                    (assert (has out "verdict: FAIL") out)
                    (assert (has out "exited 0 but reported failures") out))))
            (it "fails a step that checked nothing"
                (fn []
                  (let [root (sandbox finally)
                        (code out) (release root "FAKE_MODE=empty")]
                    (assert (= code 1) out)
                    (assert (has out "no evidence lines") out))))
            (it "fails a step that exceeds its time budget"
                (fn []
                  (let [root (sandbox finally)
                        (code out) (release root
                                            "FAKE_MODE=slow FEN_RELEASE_STEP_TIMEOUT=1")]
                    (assert (= code 1) out)
                    (assert (has out "TIMEOUT  spec-fast") out))))
            (it "reports a skipped step as INCOMPLETE, not PASS"
                (fn []
                  (let [root (sandbox finally)
                        (code out) (release root "FEN_RELEASE_SKIP=spec-fast")]
                    (assert (= code 2) out)
                    (assert (has out "NOT RUN  spec-fast") out)
                    (assert (has out "verdict: INCOMPLETE") out))))))

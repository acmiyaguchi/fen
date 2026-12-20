;; The handwritten machine fixtures (#730) against the compiled Fennel
;; backend, and the negative controls that show the runner can fail: a
;; corrupted expectation, a backend that mutates caller-owned data, a wrong
;; diagnostic, and the v1 steering mutant applied to the shared turn source.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local runner (require :spec.machines.fixtures.runner))

(local compiled runner.backends.compiled)
(local CORRUPTED :spec/machines/fixtures/negative/corrupted.fnl)

(fn ids [failures]
  (let [out (icollect [_ f (ipairs failures)] f.id)]
    (table.sort out)
    out))

(fn reports [failures]
  (table.concat (icollect [_ f (ipairs failures)] f.report) "\n"))

(describe "machine fixtures on the compiled backend"
          (fn []
            (it "pass every case of the corpus"
                (fn []
                  (let [r (runner.run compiled)]
                    (assert.are.equal "" (reports r.failed))
                    (assert.are.same [] r.fixed)
                    (assert.are.equal r.total r.passed)
                    (assert.is_true (< 80 r.total))
                    (each [_ cat (ipairs [:initialization
                                          :updates
                                          :options
                                          :disabled
                                          :overlap
                                          :terminal
                                          :boundaries
                                          :steering
                                          :invalid])]
                      (assert.is_true (< 0 (or (. r.categories cat) 0)) cat))
                    (assert.is_true (< 0 r.quint)))))))

(describe "machine fixture negative controls"
          (fn []
            (it "fail a corrupted expectation with a first-difference report"
                (fn []
                  (let [r (runner.run compiled [CORRUPTED])
                        [f] r.failed]
                    (assert.are.equal 0 r.passed)
                    (assert.are.equal 1 (length r.failed))
                    (assert.are.equal :negative/corrupted-swap f.id)
                    (assert.are.equal :post.a f.path)
                    (assert.are.equal 1 f.expected)
                    (assert.are.equal 2 f.actual)
                    (assert.are.equal (table.concat ["FAIL negative/corrupted-swap [compiled] spec/machines/fixtures/negative/corrupted.fnl"
                                                     "  first difference at post.a"
                                                     "  expected: 1"
                                                     "  actual:   2"
                                                     "  pre:      {:a 1 :b 2 :steps 0}"
                                                     "  input:    {:type \"swap\"}"]
                                                    "\n")
                                      f.report))))
            (it "catch a backend that mutates the caller's pre-state"
                (fn []
                  (let [careless {:name :careless
                                  :prepare compiled.prepare
                                  :initial compiled.initial
                                  :transition (fn [m state input]
                                                (let [r (compiled.transition m
                                                                             state
                                                                             input)]
                                                  (set state.a 0)
                                                  r))}
                        r (runner.run careless [CORRUPTED])]
                    ;; post.a is still the first difference; fix the
                    ;; expectation and the mutation is what remains.
                    (assert.are.equal :post.a (. r.failed 1 :path))
                    (let [ok (runner.run careless
                                         [:spec/machines/fixtures/cases/updates.fnl])
                          [f] ok.failed]
                      (assert.are.equal :pre.a f.path)
                      (assert.are.equal 1 f.expected)
                      (assert.are.equal 0 f.actual)))))
            (it "fail a diagnostic at the wrong line"
                (fn []
                  (let [wrong {:name :wrong-line
                               :prepare (fn [src]
                                          (let [r (compiled.prepare src)]
                                            (when r.diagnostic
                                              (set r.diagnostic
                                                   (r.diagnostic:gsub "%.fnl:(%d+):"
                                                                      ".fnl:99:"
                                                                      1)))
                                            r))
                               :initial compiled.initial
                               :transition compiled.transition}
                        r (runner.run wrong
                                      [:spec/machines/fixtures/cases/invalid.fnl])]
                    (assert.are.equal 0 r.passed)
                    (assert.are.equal r.total (length r.failed))
                    (each [_ f (ipairs r.failed)]
                      (assert.are.equal :diagnostic f.path)))))
            (it "catch the v1 steering mutant in the shared turn source"
                (fn []
                  (let [row (runner.mutant-row :spec/machines/turn/mutants.tsv
                                               :survives)
                        read (runner.edited-read :spec/machines/turn/machine.fnl
                                                 row.from row.to)
                        r (runner.run compiled nil {: read})]
                    ;; Exactly the steered cases that carry a refusal fail,
                    ;; each at the refusal count.
                    (assert.are.same [:steering/steered-execute-forgives-refusal
                                      :steering/steered-poll-forgives-refusal
                                      :steering/steered-refusal-counts-from-zero]
                                     (ids r.failed))
                    (each [_ f (ipairs r.failed)]
                      (assert.are.equal :post.refusals f.path)
                      (assert.truthy (string.find f.report "steered%? true"))))))))

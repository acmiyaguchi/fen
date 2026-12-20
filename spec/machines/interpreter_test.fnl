;; The reference interpreter (#731): the fixture corpus on the interpreter
;; backend, its overlap and malformed-fixture reporting, and the differential
;; replay against compiled Fennel with both kinds of negative control.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local runner (require :spec.machines.fixtures.runner))
(local interp (require :spec.machines.interpreter))
(local differential (require :spec.machines.differential))
(local space (require :spec.machines.turn.space))

(local compiled runner.backends.compiled)
(local interpreter runner.backends.interpreter)
(local TURN :spec/machines/turn/machine.fnl)
(local MALFORMED :spec/machines/fixtures/negative/malformed.fnl)

(fn ids [failures]
  (let [out (icollect [_ f (ipairs failures)] f.id)]
    (table.sort out)
    out))

(fn reports [failures]
  (table.concat (icollect [_ f (ipairs failures)] f.report) "\n"))

(fn load-machine [path]
  (interp.load (assert (interp.parse (runner.read-file path) path))))

(fn turn-source [read]
  {:text ((or read runner.read-file) TURN) :filename TURN})

(fn explore [subject ?read]
  (differential.explore subject (turn-source ?read)
                        (space.initials [1 2 3 7] [:nil :none :auto :required])
                        (space.inputs)))

(fn steering-read []
  (let [row (runner.mutant-row :spec/machines/turn/mutants.tsv :survives)]
    (runner.edited-read TURN row.from row.to)))

(describe "machine fixtures on the reference interpreter"
          (fn []
            (it "pass every case of the corpus"
                (fn []
                  (let [r (runner.run interpreter)]
                    (assert.are.equal "" (reports r.failed))
                    (assert.are.same [] r.fixed)
                    (assert.are.equal r.total r.passed)
                    (assert.is_true (< 80 r.total)))))
            (it "never loads the emitter"
                (fn []
                  (let [saved {}
                        names [:fen.util.machine.fennel
                               :spec.machines.interpreter]]
                    (each [_ n (ipairs names)]
                      (tset saved n (. package.loaded n)))
                    (tset package.loaded :spec.machines.interpreter nil)
                    (tset package.loaded :fen.util.machine.fennel
                          (setmetatable {} {:__index #(error "emitter used")}))
                    (let [(ok r) (pcall #(runner.run (. (require :spec.machines.interpreter)
                                                        :backend)))]
                      (each [_ n (ipairs names)]
                        (tset package.loaded n (. saved n)))
                      (assert.is_true ok (tostring r))
                      (assert.are.equal r.total r.passed)))))
            (it "flags data outside the declared types only outside the Quint domain"
                (fn []
                  (let [r (runner.run interpreter)
                        in-domain {}]
                    (each [_ file (ipairs (runner.corpus))]
                      (each [_ c (ipairs (runner.load file))]
                        (when c.quint-domain? (tset in-domain c.id true))))
                    (assert.are.same [:boundaries/tutorial-float-amount-stored
                                      :boundaries/tutorial-missing-amount-raises
                                      :updates/undeclared-state-field-dropped]
                                     (ids r.malformed))
                    (each [_ m (ipairs r.malformed)]
                      (assert.is_nil (. in-domain m.id) m.id)))))
            (it "locates a failing case at the deciding action"
                (fn []
                  (let [r (runner.run interpreter
                                      [:spec/machines/fixtures/negative/corrupted.fnl])
                        [f] r.failed]
                    (assert.are.equal :post.a f.path)
                    (assert.are.equal :swap f.action)
                    (assert.are.equal "spec/machines/fixtures/machines/registers.fnl:14"
                                      f.at)
                    (assert.truthy (string.find f.report
                                                "  source:   spec/machines/fixtures/machines/registers.fnl:14 (action swap)"
                                                1 true))
                    (assert.truthy (string.find f.report
                                                "  pre:      {:a 1 :b 2 :steps 0}"
                                                1 true)))))))

(describe "interpreter analysis"
          (fn []
            (it "reports every enabled action apart from the first-match selection"
                (fn []
                  (let [h (load-machine :spec/machines/fixtures/machines/overlap.fnl)
                        r (interp.analyse h {:level 0 :last :none}
                                          {:type :hit :by 4})]
                    (assert.are.same [:low :any :high] r.enabled)
                    (assert.are.equal :low r.selected)
                    (assert.is_true r.overlap?)
                    (assert.is_false r.disabled?)
                    (assert.are.same {:level 4 :last :low} r.successor)
                    (assert.are.equal "spec/machines/fixtures/machines/overlap.fnl:12"
                                      r.at))))
            (it "reports a disabled input as a rejection, not an error"
                (fn []
                  (let [h (load-machine :spec/machines/tutorial/machine.fnl)
                        r (interp.analyse h {:count 3 :limit 3 :mode :stopped}
                                          {:type :add :by 1})]
                    (assert.are.same [] r.enabled)
                    (assert.is_true r.disabled?)
                    (assert.is_false r.overlap?)
                    (assert.is_nil r.successor)
                    (assert.is_nil r.raised)
                    (assert.is_nil (interp.shape-problem h
                                                         {:count 3
                                                          :limit 3
                                                          :mode :stopped}
                                                         {:type :add :by 1})))))
            (it "tells a malformed fixture from a disabled step"
                (fn []
                  (let [r (runner.run interpreter [MALFORMED])
                        by-id (collect [_ f (ipairs r.failed)] f.id f)]
                    (assert.are.equal 3 (length r.failed))
                    (let [f (. by-id :negative/missing-machine)]
                      (assert.are.equal :malformed f.kind)
                      (assert.are.equal :machine f.path))
                    (let [f (. by-id :negative/string-amount)]
                      (assert.are.equal :malformed f.kind)
                      (assert.truthy (string.find f.report
                                                  "kind:     malformed fixture (input field by is \"2\", not int)"
                                                  1 true)))
                    (let [f (. by-id :negative/disabled-expected-to-step)]
                      (assert.are.equal :mismatch f.kind)
                      (assert.are.equal "enabled[1]" f.path)
                      (assert.is_true f.disabled?)
                      (assert.truthy (string.find f.report
                                                  "step:     disabled (no action enabled)"
                                                  1 true))))
                  ;; The compiled backend cannot see the bad input type, but
                  ;; still classifies the unreadable machine.
                  (let [r (runner.run compiled [MALFORMED])
                        kinds (collect [_ f (ipairs r.failed)] f.id f.kind)]
                    (assert.are.same {:negative/missing-machine :malformed
                                      :negative/string-amount :mismatch
                                      :negative/disabled-expected-to-step :mismatch}
                                     kinds))))))

(describe "interpreter against compiled Fennel"
          (fn []
            (it "agrees on every corpus pre-state with every input of its machine"
                (fn []
                  (let [r (differential.corpus compiled)]
                    (assert.is_nil r.mismatch (?. r.mismatch :report))
                    (assert.are.equal 6 r.machines)
                    (assert.is_true (< 300 r.transitions))
                    (assert.is_true (< 10 r.inits)))))
            (it "agrees on the bounded turn exploration"
                (fn []
                  (let [r (explore compiled)]
                    (assert.is_nil r.mismatch (?. r.mismatch :report))
                    (assert.is_true (< 100 r.states))
                    (assert.are.equal (* r.states (length (space.inputs)))
                                      r.transitions)
                    (assert.is_true (< 0 r.rejections))
                    (assert.are.equal 0 r.overlaps))))
            (it "agrees with the emitter evaluated outside the macro"
                (fn []
                  (let [r (explore (differential.emitted-backend :emitted))]
                    (assert.is_nil r.mismatch (?. r.mismatch :report)))))))

(describe "differential negative controls"
          (fn []
            (it "report a backend-only emitter mutation with location and pre-state"
                (fn []
                  (let [mutated (differential.emitted-backend :mutated-emitter
                                                              {:<= :<})
                        m (. (explore mutated) :mismatch)]
                    (assert.is_table m)
                    (assert.are.equal "enabled[1]" m.path)
                    (assert.are.equal :refuse-cap m.reference)
                    (assert.is_nil m.subject)
                    (assert.are.equal "spec/machines/turn/machine.fnl:73" m.at)
                    (assert.are.same {:phase :refuse
                                      :remaining 0
                                      :disabled? true
                                      :refusals 1}
                                     m.pre)
                    (assert.are.equal (table.concat ["MISMATCH interpreter vs mutated-emitter"
                                                     "  first difference at enabled[1]"
                                                     "  interpreter: \"refuse-cap\""
                                                     "  mutated-emitter: absent"
                                                     "  source:   spec/machines/turn/machine.fnl:73 (action refuse-cap)"
                                                     "  pre:      {:disabled? true :phase \"refuse\" :refusals 1 :remaining 0}"
                                                     "  input:    {:type \"settled\"}"]
                                                    "\n")
                                      m.report)
                    ;; The fixtures see it too, through a backend-only path
                    ;; the source and the interpreter never take.
                    (let [r (runner.run mutated)]
                      (assert.is_true (< 0 (length r.failed)))))))
            (it "miss a shared source defect that the handwritten fixtures catch"
                (fn []
                  (let [read (steering-read)]
                    (assert.is_nil (. (differential.corpus compiled {: read})
                                      :mismatch))
                    (assert.is_nil (. (explore compiled read) :mismatch))
                    (each [_ backend (ipairs [compiled interpreter])]
                      (let [r (runner.run backend nil {: read})]
                        (assert.are.same [:steering/steered-execute-forgives-refusal
                                          :steering/steered-poll-forgives-refusal
                                          :steering/steered-refusal-counts-from-zero]
                                         (ids r.failed))
                        (each [_ f (ipairs r.failed)]
                          (assert.are.equal :post.refusals f.path)))))))))

;; What `make check-machines` does not cover: settlement of the shipped module,
;; refused inputs, and the summaries the composition model takes as constants.
(local machine (require :fen.core.batch.machine))

(local inputs {:launched {:type :launched :outcome :ok}
               :resumed {:type :resumed :index 1 :outcome :ok}
               :round {:type :round}
               :yielded {:type :yielded}
               :unwound {:type :unwound :unwind :cancel}})

(local accepted {:launch {:launched true}
                 :resume {:resumed true :round true}
                 :cancel {:resumed true :round true}
                 :yield {:yielded true :unwound true}
                 :commit {}})

(fn drive [state events]
  (accumulate [s state _ event (ipairs events)] (machine.step s event)))

(fn sweep [state outcome]
  (drive state [{:type :resumed :index 1 : outcome}
                {:type :resumed :index 2 : outcome}
                {:type :round}]))

(describe "batch machine"
          (fn []
            (it "settles a task by its own ending, else by the unwind reason"
                (fn []
                  (each [outcome [on-cancel on-error] (pairs {:ok [:result
                                                                   :result]
                                                              :failed [:failure
                                                                       :failure]
                                                              :nil [:nil-failure
                                                                    :nil-failure]
                                                              :cancelled [:cancelled
                                                                          :interrupted]
                                                              :abandoned [:cancelled
                                                                          :interrupted]
                                                              :pending [:cancelled
                                                                        :interrupted]})]
                    (assert.are.equal on-cancel
                                      (machine.settle outcome :cancel))
                    (assert.are.equal on-error (machine.settle outcome :error)))))
            (it "refuses every input its phase cannot produce"
                (fn []
                  (each [phase kinds (pairs accepted)]
                    (each [kind input (pairs inputs)]
                      (let [state (machine.initial 2 2)]
                        (set state.phase phase)
                        (assert.are.equal (= true (. kinds kind))
                                          (pcall machine.step state input)))))
                  (assert.has_error #(machine.initial 0 1))
                  (assert.has_error #(machine.initial 1 0))))
            (it "reaches the summaries used by spec/core/composition/model.qnt"
                (fn []
                  (let [launched (drive (machine.initial 2 2)
                                        [{:type :launched :outcome :suspended}
                                         {:type :launched :outcome :suspended}])
                        paused (sweep launched :suspended)
                        committed (sweep (machine.step paused {:type :yielded})
                                         :ok)
                        cancelled (sweep (machine.step paused
                                                       {:type :unwound
                                                        :unwind :cancel})
                                         :cancelled)]
                    (assert.are.same [:yield 2] [paused.phase paused.active])
                    (assert.are.same [:commit 2]
                                     [committed.phase committed.last])
                    (assert.are.same [:commit 0]
                                     [cancelled.phase cancelled.last]))))))

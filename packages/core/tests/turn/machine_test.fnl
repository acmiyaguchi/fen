(local machine (require :fen.core.turn.machine))

;; Enumerate short exchanges including the last permitted request. Track
;; allowances independently of machine state, from the inputs sent so far.
(fn explore [state budget disabled? refused?]
  (assert.are.equal :request state.phase)
  (assert.are.equal budget state.remaining)
  (let [before (collect [k v (pairs state)] k v)]
    (fn resume [next reset?]
      (if (= budget 1)
          (do
            (assert.are.equal :failed next.phase)
            (assert.is_true next.cap?))
          (explore next (- budget 1) disabled? (and disabled? (not reset?)))))

    (each [_ steered? (ipairs [false true])]
      (each [_ stop (ipairs [:stop :length :tool-use :aborted :error])]
        (each [_ calls? (ipairs [false true])]
          (let [cmd (machine.step state
                                  {:type :reply : stop : calls? : steered?})]
            (assert.are.same before state)
            (if (= stop :error)
                (do
                  (assert.are.equal :failed cmd.phase)
                  (assert.are.equal "unknown" cmd.error))
                (or (not calls?) (= stop :aborted))
                (do
                  (assert.are.equal :poll cmd.phase)
                  (assert.are.equal :done
                                    (. (machine.step cmd
                                                     {:type :polled
                                                      :injected? false})
                                       :phase))
                  (resume (machine.step cmd {:type :polled :injected? true})
                          true))
                (do
                  (assert.are.equal (if disabled? :refuse :execute) cmd.phase)
                  (let [next (machine.step cmd {:type :settled})]
                    (if (and disabled? refused? (not steered?))
                        (do
                          (assert.are.equal :failed next.phase)
                          (assert.is_nil next.cap?))
                        (resume next false)))))))))))

(describe "turn commands"
          (fn []
            (it "enumerates all two-request exchanges under both tool policies"
                (fn []
                  (each [_ choice (ipairs [:auto :none])]
                    (explore (machine.initial 2 choice) 2 (= choice :none)
                             false))))
            (it "rejects out-of-phase inputs and terminal reentry"
                (fn []
                  (each [_ phase (ipairs [:poll :execute :refuse :done :failed])]
                    (assert.has_error #(machine.step {: phase} {:type :reply})))))))

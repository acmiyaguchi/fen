(local wire (require :fen.util.wire))
(local ws (require :fen.util.wire_session))

;; spec/wire/table_test.fnl compares every (state, control) and (state,
;; event) pair with the Quint model; these tests cover what it does not.

(describe "fen.util.wire_session transitions"
          (fn []
            (it "covers exactly the wire control types"
                (fn []
                  (let [seen {}]
                    (each [_ c (ipairs ws.CONTROLS)]
                      (tset seen c true)
                      (assert.is_true (wire.control-type? c)))
                    (each [c _ (pairs wire.CONTROL-TYPES)]
                      (assert.is_true (. seen c) c)))))
            (it "names a reason for every rejection"
                (fn []
                  (each [_ state (ipairs ws.STATES)]
                    (each [_ control (ipairs ws.CONTROLS)]
                      (let [entry (ws.decide state control)]
                        (when (= entry.status :rejected)
                          (assert.is_string entry.reason
                                            (.. state " + " control))))))))
            (it "rejects unknown states and controls instead of throwing"
                (fn []
                  (assert.are.equal :rejected
                                    (. (ws.decide :ready :bogus) :status))
                  (assert.are.equal :rejected
                                    (. (ws.decide :bogus :prompt) :status))))
            (it "returns copies so callers cannot mutate the table"
                (fn []
                  (let [entry (ws.decide :ready :prompt)]
                    (set entry.next :done)
                    (assert.are.equal :running
                                      (. (ws.decide :ready :prompt) :next)))))))

(describe "fen.util.wire_session internal events"
          (fn []
            (it "marks exactly the exit statuses terminal"
                (fn []
                  (each [_ state (ipairs ws.STATES)]
                    (let [exit-status? (not= nil
                                             (wire.validate {:v wire.VERSION
                                                             :seq 1
                                                             :run "r"
                                                             :type :exit
                                                             :status state}
                                                            :event))]
                      (assert.are.equal exit-status? (ws.terminal? state) state)))))
            (it "names the lifecycle events that are not forwarded display events"
                (fn []
                  (each [_ t (ipairs [:ready
                                      :turn-started
                                      :turn-complete
                                      :control-ack
                                      :result
                                      :exit])]
                    (assert.is_true (ws.lifecycle-event? t))
                    (assert.is_true (wire.event-type? t)))
                  (assert.is_false (ws.lifecycle-event? :tool-call))))))

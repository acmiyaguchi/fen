;; Terminal states: no action is enabled for any input kind, so step raises
;; for each. The turn machine's done and failed phases accept nothing.
{:category :terminal
 :machine :spec/machines/turn/machine.fnl
 :cases [{:id :terminal/done-rejects-reply
          :quint-domain? true
          :pre {:phase :done :remaining 1 :disabled? false :refusals 0}
          :input {:type :reply :stop :stop :calls? false :steered? false}
          :enabled []
          :raises "turn-policy: no action accepts input reply"}
         {:id :terminal/done-rejects-polled
          :quint-domain? true
          :pre {:phase :done :remaining 1 :disabled? false :refusals 0}
          :input {:type :polled :injected? true}
          :enabled []
          :raises "turn-policy: no action accepts input polled"}
         {:id :terminal/done-rejects-settled
          :quint-domain? true
          :pre {:phase :done :remaining 1 :disabled? false :refusals 0}
          :input {:type :settled}
          :enabled []
          :raises "turn-policy: no action accepts input settled"}
         {:id :terminal/failed-rejects-reply
          :quint-domain? true
          :pre {:phase :failed
                :remaining 0
                :disabled? false
                :refusals 0
                :error "tool-call loop exceeded safety cap"
                :cap? true}
          :input {:type :reply :stop :error :calls? false :steered? false}
          :enabled []
          :raises "turn-policy: no action accepts input reply"}
         {:id :terminal/failed-rejects-polled
          :quint-domain? true
          :pre {:phase :failed
                :remaining 2
                :disabled? true
                :refusals 1
                :error "probe"}
          :input {:type :polled :injected? false}
          :enabled []
          :raises "turn-policy: no action accepts input polled"}
         {:id :terminal/failed-rejects-settled
          :quint-domain? true
          :pre {:phase :failed
                :remaining 2
                :disabled? true
                :refusals 2
                :error "probe"}
          :input {:type :settled}
          :enabled []
          :raises "turn-policy: no action accepts input settled"}]}

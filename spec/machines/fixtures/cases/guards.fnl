;; Guards and dispatch (docs/machine-language.md#guards-and-dispatch): an
;; action is enabled when the input's type is its kind and its guard is true.
;; enabled lists every enabled action in declaration order; step applies the
;; first and raises "<name>: no action accepts input <type>" when none is.
;; A disabled input is not a transition.
{:category :guards
 :cases [{:id :guards/tutorial-zero-add-disabled
          :category :disabled
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 0 :limit 3 :mode :counting}
          :input {:type :add :by 0}
          :enabled []
          :raises "capped-counter: no action accepts input add"}
         {:id :guards/tutorial-stopped-add-disabled
          :category :disabled
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 3 :limit 3 :mode :stopped :note "limit"}
          :input {:type :add :by 1}
          :enabled []
          :raises "capped-counter: no action accepts input add"}
         {:id :guards/tutorial-stopped-stop-disabled
          :category :disabled
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :stopped :note "manual"}
          :input {:type :stop :why "manual"}
          :enabled []
          :raises "capped-counter: no action accepts input stop"}
         {:id :guards/tutorial-counting-reset-disabled
          :category :disabled
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :counting}
          :input {:type :reset}
          :enabled []
          :raises "capped-counter: no action accepts input reset"}
         {:id :guards/tutorial-stopped-reset-enabled
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 3 :limit 3 :mode :stopped :note "limit"}
          :input {:type :reset}
          :enabled [:reset]
          :post {:count 0 :limit 3 :mode :counting}
          :absent [:note]}
         {:id :guards/overlap-three-enabled-first-wins
          :category :overlap
          :machine :spec/machines/fixtures/machines/overlap.fnl
          :quint-domain? true
          :pre {:level 10 :last :none}
          :input {:type :hit :by 4}
          :enabled [:low :any :high]
          :post {:level 14 :last :low}}
         {:id :guards/overlap-two-enabled-first-wins
          :category :overlap
          :machine :spec/machines/fixtures/machines/overlap.fnl
          :quint-domain? true
          :pre {:level 10 :last :low}
          :input {:type :hit :by 7}
          :enabled [:any :high]
          :post {:level 11 :last :any}}
         {:id :guards/overlap-low-and-any
          :category :overlap
          :machine :spec/machines/fixtures/machines/overlap.fnl
          :quint-domain? true
          :pre {:level 0 :last :none}
          :input {:type :hit :by 0}
          :enabled [:low :any]
          :post {:level 0 :last :low}}
         {:id :guards/overlap-single-match
          :category :overlap
          :machine :spec/machines/fixtures/machines/overlap.fnl
          :quint-domain? true
          :pre {:level 3 :last :any}
          :input {:type :hit :by -2}
          :enabled [:low]
          :post {:level 1 :last :low}}
         {:id :guards/turn-provider-error-only
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? false :refusals 0}
          :input {:type :reply :stop :error :calls? true :steered? false}
          :enabled [:reply-error]
          :post {:phase :failed
                 :remaining 2
                 :disabled? false
                 :refusals 0
                 :error "unknown"}}
         {:id :guards/turn-provider-error-keeps-reason
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? false :refusals 0}
          :input {:type :reply
                  :stop :error
                  :calls? false
                  :steered? false
                  :error "probe"}
          :enabled [:reply-error]
          :post {:phase :failed
                 :remaining 2
                 :disabled? false
                 :refusals 0
                 :error "probe"}}
         {:id :guards/turn-length-stop-with-calls-executes
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? false :refusals 0}
          :input {:type :reply :stop :length :calls? true :steered? false}
          :enabled [:reply-execute]
          :post {:phase :execute :remaining 1 :disabled? false :refusals 0}}
         {:id :guards/turn-aborted-calls-poll
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? true :refusals 0}
          :input {:type :reply :stop :aborted :calls? true :steered? false}
          :enabled [:reply-poll]
          :post {:phase :poll :remaining 1 :disabled? true :refusals 0}}]}

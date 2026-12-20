;; Numeric boundaries (docs/machine-language.md#numbers-and-check-domains).
;; A boundary is agreed when the compiled Lua step and the generated Quint
;; model must compute the same result there: every integer in the case, and
;; every intermediate sum or difference, lies inside the machine's domain.fnl
;; bounds (so inside Lua's integer range, where Lua and Quint integers
;; coincide). Those cases are :quint-domain? true. The cases outside it record
;; where Lua's behavior is real but not modeled: integer wraparound and
;; unchecked float or missing input fields.
{:category :boundaries
 :cases [{:id :boundaries/tutorial-add-below-room
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :counting}
          :input {:type :add :by 1}
          :enabled [:add-below]
          :post {:count 2 :limit 3 :mode :counting}}
         {:id :boundaries/tutorial-add-exact-room
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :counting}
          :input {:type :add :by 2}
          :enabled [:add-to-limit]
          :post {:count 3 :limit 3 :mode :stopped :note "limit"}}
         {:id :boundaries/tutorial-add-one-at-room-one
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 2 :limit 3 :mode :counting}
          :input {:type :add :by 1}
          :enabled [:add-to-limit]
          :post {:count 3 :limit 3 :mode :stopped :note "limit"}}
         {:id :boundaries/tutorial-smallest-limit-fills
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 0 :limit 1 :mode :counting}
          :input {:type :add :by 1}
          :enabled [:add-to-limit]
          :post {:count 1 :limit 1 :mode :stopped :note "limit"}}
         {:id :boundaries/tutorial-overshoot-clamps
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 0 :limit 3 :mode :counting}
          :input {:type :add :by 4}
          :enabled [:add-to-limit]
          :post {:count 3 :limit 3 :mode :stopped :note "limit"}}
         {:id :boundaries/turn-poll-continue-at-one
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :poll :remaining 1 :disabled? false :refusals 0}
          :input {:type :polled :injected? true}
          :enabled [:poll-continue]
          :post {:phase :request :remaining 1 :disabled? false :refusals 0}}
         {:id :boundaries/turn-poll-cap-at-zero
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :poll :remaining 0 :disabled? false :refusals 0}
          :input {:type :polled :injected? true}
          :enabled [:poll-cap]
          :post {:phase :failed
                 :remaining 0
                 :disabled? false
                 :refusals 0
                 :cap? true
                 :error "tool-call loop exceeded safety cap"}}
         {:id :boundaries/turn-last-request-spends-budget
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :request :remaining 1 :disabled? false :refusals 0}
          :input {:type :reply :stop :tool-use :calls? true :steered? false}
          :enabled [:reply-execute]
          :post {:phase :execute :remaining 0 :disabled? false :refusals 0}}
         {:id :boundaries/turn-execute-cap-at-zero
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :execute :remaining 0 :disabled? false :refusals 0}
          :input {:type :settled}
          :enabled [:execute-cap]
          :post {:phase :failed
                 :remaining 0
                 :disabled? false
                 :refusals 0
                 :cap? true
                 :error "tool-call loop exceeded safety cap"}}
         {:id :boundaries/turn-one-refusal-continues
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :refuse :remaining 1 :disabled? true :refusals 1}
          :input {:type :settled}
          :enabled [:refuse-continue]
          :post {:phase :request :remaining 1 :disabled? true :refusals 1}}
         {:id :boundaries/turn-one-refusal-at-zero-caps
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :refuse :remaining 0 :disabled? true :refusals 1}
          :input {:type :settled}
          :enabled [:refuse-cap]
          :post {:phase :failed
                 :remaining 0
                 :disabled? true
                 :refusals 1
                 :cap? true
                 :error "tool-call loop exceeded safety cap"}}
         {:id :boundaries/turn-two-refusals-fail
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :pre {:phase :refuse :remaining 1 :disabled? true :refusals 2}
          :input {:type :settled}
          :enabled [:refuse-repeated]
          :post {:phase :failed
                 :remaining 1
                 :disabled? true
                 :refusals 2
                 :error "model called tools while tool-choice is none"}}
         {:id :boundaries/registers-sum-wraps
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? false
          :why "Lua integers wrap on overflow; Quint integers are unbounded"
          :pre {:a 1 :b math.maxinteger :steps 0}
          :input {:type :shift}
          :enabled [:shift]
          :post {:a math.maxinteger :b math.mininteger :steps 0}}
         {:id :boundaries/tutorial-float-amount-stored
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? false
          :why "input types are not checked at run time; the model has integers only"
          :pre {:count 0 :limit 3 :mode :counting}
          :input {:type :add :by 1.5}
          :enabled [:add-below]
          :post {:count 1.5 :limit 3 :mode :counting}}
         {:id :boundaries/tutorial-missing-amount-raises
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? false
          :why "a missing input field is the caller's error, raised by Lua"
          :pre {:count 0 :limit 3 :mode :counting}
          :input {:type :add}
          :enabled :raises
          :raises true}]}

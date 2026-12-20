;; Initialization (docs/machine-language.md#initialization): the init record
;; sets every non-option field, an omitted option starts absent, and
;; `initial` checks each requires form in order, raising for the first false
;; one. :init lists parameter values in order; a missing trailing value is nil.
;; Every expectation is written from the reference, not captured from a run.
{:category :initialization
 :cases [{:id :init/registers-from-parameters
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? true
          :init [1 2]
          :post {:a 1 :b 2 :steps 0}}
         {:id :init/registers-requirement-at-boundary
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? true
          :init [2 2]
          :post {:a 2 :b 2 :steps 0}}
         {:id :init/registers-first-requirement-fails
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? true
          :init [3 2]
          :raises "registers: init requirement 1 failed"}
         {:id :init/registers-second-requirement-fails
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? true
          :init [1 100]
          :raises "registers: init requirement 2 failed"}
         {:id :init/registers-requirements-checked-in-order
          :machine :spec/machines/fixtures/machines/registers.fnl
          :quint-domain? true
          :init [101 100]
          :raises "registers: init requirement 1 failed"}
         {:id :init/options-omitted-options-start-absent
          :machine :spec/machines/fixtures/machines/options.fnl
          :quint-domain? true
          :init [0]
          :post {:count 0}
          :absent [:flag :note]}
         {:id :init/tutorial-from-limit
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :init [3]
          :post {:count 0 :limit 3 :mode :counting}
          :absent [:note]}
         {:id :init/tutorial-smallest-limit
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :init [1]
          :post {:count 0 :limit 1 :mode :counting}}
         {:id :init/tutorial-zero-limit-fails
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? false
          :why "limit 0 lies outside the domain.fnl limits [1 2 3]"
          :init [0]
          :raises "capped-counter: init requirement 1 failed"}
         {:id :init/turn-absent-tool-choice
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :init [3]
          :post {:phase :request :remaining 3 :disabled? false :refusals 0}
          :absent [:error :cap?]}
         {:id :init/turn-tool-choice-none
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :init [3 :none]
          :post {:phase :request :remaining 3 :disabled? true :refusals 0}}
         {:id :init/turn-tool-choice-auto
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? true
          :init [1 :auto]
          :post {:phase :request :remaining 1 :disabled? false :refusals 0}}
         {:id :init/turn-zero-limit-fails
          :machine :spec/machines/turn/machine.fnl
          :quint-domain? false
          :why "limit 0 lies outside the domain.fnl limits [1 2 3]"
          :init [0 :none]
          :raises "turn-policy: init requirement 1 failed"}
         {:id :init/zero-parameter-machine
          :source "(defmachine unit
  (state {:n int})
  (input :tick {})
  (init [] {:n 0})
  (action tick :tick true {:n (+ state.n 1)}))"
          :quint-domain? false
          :why "a zero-parameter init compiles and runs, but its generated model does not typecheck (QNT000)"
          :init []
          :post {:n 0}}]}

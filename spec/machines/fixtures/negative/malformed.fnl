;; Negative control: failing cases that tell a malformed fixture from a
;; disabled step. interpreter_test.fnl requires the runner to fail all three:
;; the first two with kind :malformed (an unreadable machine; an input whose
;; amount is a string), the third with kind :mismatch, because a disabled
;; step is a valid rejection and the expectation is what is wrong. It is not
;; part of the corpus.
{:category :negative
 :machine :spec/machines/tutorial/machine.fnl
 :cases [{:id :negative/missing-machine
          :machine :spec/machines/fixtures/machines/missing.fnl
          :quint-domain? true
          :pre {:a 1}
          :input {:type :go}
          :enabled [:go]
          :post {:a 1}}
         {:id :negative/string-amount
          :quint-domain? false
          :why "a string where the input declares an int"
          :pre {:count 0 :limit 3 :mode :counting}
          :input {:type :add :by "2"}
          :enabled [:add-below]
          :post {:count 2 :limit 3 :mode :counting}}
         {:id :negative/disabled-expected-to-step
          :quint-domain? true
          :pre {:count 3 :limit 3 :mode :stopped :note "limit"}
          :input {:type :add :by 1}
          :enabled [:add-below]
          :post {:count 4 :limit 3 :mode :stopped :note "limit"}}]}

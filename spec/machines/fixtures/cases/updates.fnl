;; Snapshot updates (docs/machine-language.md#updates and #caller-owned-data):
;; every right-hand side reads the pre-state, omitted fields are copied, `{}`
;; copies every field, and step returns a fresh table holding exactly the
;; declared fields. The runner also checks that the pre-state and input
;; tables it passed in are unchanged, for every transition case.
{:category :updates
 :machine :spec/machines/fixtures/machines/registers.fnl
 :cases [{:id :updates/swap-reads-the-pre-state
          :quint-domain? true
          :pre {:a 1 :b 2 :steps 0}
          :input {:type :swap}
          :enabled [:swap]
          :post {:a 2 :b 1 :steps 1}}
         {:id :updates/sum-uses-the-old-value
          ;; b is the old a plus the old b (2 + 3), not the new a plus b.
          :quint-domain? true
          :pre {:a 2 :b 3 :steps 4}
          :input {:type :shift}
          :enabled [:shift]
          :post {:a 3 :b 5 :steps 4}}
         {:id :updates/empty-record-copies-every-field
          :quint-domain? true
          :pre {:a 7 :b 9 :steps 2}
          :input {:type :keep}
          :enabled [:keep]
          :post {:a 7 :b 9 :steps 2}}
         {:id :updates/undeclared-state-field-dropped
          :quint-domain? false
          :why "a model state has exactly the declared fields"
          :pre {:a 1 :b 2 :steps 0 :extra "caller"}
          :input {:type :swap}
          :enabled [:swap]
          :post {:a 2 :b 1 :steps 1}
          :absent [:extra]}
         {:id :updates/undeclared-input-field-ignored
          :quint-domain? false
          :why "a model input has exactly the declared fields"
          :pre {:a 1 :b 2 :steps 0}
          :input {:type :swap :a 99}
          :enabled [:swap]
          :post {:a 2 :b 1 :steps 1}}
         {:id :updates/unknown-input-type-is-disabled
          :quint-domain? false
          :why "INPUTS holds declared input kinds only"
          :pre {:a 1 :b 2 :steps 0}
          :input {:type :bogus}
          :enabled []
          :raises "registers: no action accepts input bogus"}]}

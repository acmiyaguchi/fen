;; Negative control: a deliberately wrong expectation. The swap below writes
;; the pre-state back unchanged, which contradicts the reference (an update
;; reads the pre-state, so a and b exchange). fixtures_test.fnl and
;; scripts/machines/fixtures.fnl require the runner to fail this case and
;; report post.a as the first difference. It is not part of the corpus.
{:category :negative
 :machine :spec/machines/fixtures/machines/registers.fnl
 :cases [{:id :negative/corrupted-swap
          :quint-domain? true
          :pre {:a 1 :b 2 :steps 0}
          :input {:type :swap}
          :enabled [:swap]
          :post {:a 1 :b 2 :steps 1}}]}

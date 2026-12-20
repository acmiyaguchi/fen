;; Optional values (docs/machine-language.md#optional-values): absent (nil)
;; and false are different present-or-absent values. A field an update names
;; takes the written value, absent included; only omitted fields are kept.
;; :absent lists fields the successor must not hold.
{:category :options
 :machine :spec/machines/fixtures/machines/options.fnl
 :cases [{:id :options/absent-input-writes-absent
          :quint-domain? true
          :pre {:count 0}
          :input {:type :mark}
          :enabled [:mark]
          :post {:count 0}
          :absent [:flag :note]}
         {:id :options/false-is-stored-as-present
          :quint-domain? true
          :pre {:count 0}
          :input {:type :mark :flag false}
          :enabled [:mark]
          :post {:count 0 :flag false}}
         {:id :options/false-replaced-by-true
          :quint-domain? true
          :pre {:count 0 :flag false}
          :input {:type :mark :flag true}
          :enabled [:mark]
          :post {:count 0 :flag true}}
         {:id :options/named-field-overwritten-by-absent
          ;; mark names flag, so an absent input clears it; note is omitted
          ;; and keeps its value.
          :quint-domain? true
          :pre {:count 0 :flag false :note "kept"}
          :input {:type :mark}
          :enabled [:mark]
          :post {:count 0 :note "kept"}
          :absent [:flag]}
         {:id :options/empty-string-is-present
          :quint-domain? true
          :pre {:count 1}
          :input {:type :annotate :text ""}
          :enabled [:annotate]
          :post {:count 1 :note ""}}
         {:id :options/nil-clears-present-values
          :quint-domain? true
          :pre {:count 2 :flag false :note "n"}
          :input {:type :clear}
          :enabled [:clear]
          :post {:count 2}
          :absent [:flag :note]}
         {:id :options/some-false-is-present
          :quint-domain? true
          :pre {:count 0 :flag false}
          :input {:type :count-present}
          :enabled [:count-present]
          :post {:count 1 :flag false}}
         {:id :options/some-absent-is-not-present
          :quint-domain? true
          :pre {:count 0}
          :input {:type :count-present}
          :enabled []
          :raises "options: no action accepts input count-present"}
         {:id :options/default-of-absent-is-the-fallback
          :quint-domain? true
          :pre {:count 0}
          :input {:type :count-true}
          :enabled [:count-true]
          :post {:count 1}
          :absent [:flag]}
         {:id :options/default-of-false-is-false
          :quint-domain? true
          :pre {:count 0 :flag false}
          :input {:type :count-true}
          :enabled []
          :raises "options: no action accepts input count-true"}
         {:id :options/default-of-true-is-true
          :quint-domain? true
          :pre {:count 4 :flag true}
          :input {:type :count-true}
          :enabled [:count-true]
          :post {:count 5 :flag true}}
         {:id :options/tutorial-absent-reason-leaves-note-absent
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :counting}
          :input {:type :stop}
          :enabled [:stop]
          :post {:count 1 :limit 3 :mode :stopped}
          :absent [:note]}
         {:id :options/tutorial-reset-clears-note
          :machine :spec/machines/tutorial/machine.fnl
          :quint-domain? true
          :pre {:count 1 :limit 3 :mode :stopped :note "manual"}
          :input {:type :reset}
          :enabled [:reset]
          :post {:count 0 :limit 3 :mode :counting}
          :absent [:note]}]}

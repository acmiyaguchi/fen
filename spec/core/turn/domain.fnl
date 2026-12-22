;; Finite domain for lemma-check. Limits up to three reach the cap on the
;; first, second and third request; no guard looks at a larger budget.
{:params {:limit [1 2 3] :tool-choice [:none :auto]}
 :state {:remaining [0 3] :refusals [0 2] :error ["probe"]}
 :input {:error ["probe"]}}

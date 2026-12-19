;; Finite domain for checking the generated turn-policy model. Budgets up to
;; three cover a cap on the first, second and third request; induction over
;; STATES then extends the invariants to any depth within these bounds.
{:params {:limit [1 2 3] :tool-choice [:none :auto]}
 :state {:remaining [0 3] :refusals [0 2] :error ["probe"]}
 :input {:error ["probe"]}
 :steps 12}

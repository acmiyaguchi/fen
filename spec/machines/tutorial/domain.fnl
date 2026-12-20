;; Finite domain for checking the generated capped-counter model. Limits up to
;; three exercise the boundary at the first, second and third add; inputs up
;; to four overshoot every limit. The note also ranges over "limit", the
;; literal the machine stores; "manual" is the one free stop reason.
{:params {:limit [1 2 3]}
 :state {:count [0 3] :limit [1 3] :note ["manual"]}
 :input {:by [0 4] :why ["manual"]}
 :steps 8}

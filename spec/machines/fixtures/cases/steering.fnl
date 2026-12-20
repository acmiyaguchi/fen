;; Steering reset in the turn policy (spec/machines/turn/machine.fnl): a
;; steered reply forgives earlier refusals (`carried` returns 0), and a new
;; request after a poll or an execution starts with no refusals. The v1
;; steering mutant in spec/machines/turn/mutants.tsv breaks the first rule;
;; these cases are written from the intended policy, so they catch it.
{:category :steering
 :machine :spec/machines/turn/machine.fnl
 :cases [{:id :steering/steered-poll-forgives-refusal
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? true :refusals 1}
          :input {:type :reply :stop :stop :calls? false :steered? true}
          :enabled [:reply-poll]
          :post {:phase :poll :remaining 1 :disabled? true :refusals 0}}
         {:id :steering/unsteered-poll-keeps-refusal
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? true :refusals 1}
          :input {:type :reply :stop :stop :calls? false :steered? false}
          :enabled [:reply-poll]
          :post {:phase :poll :remaining 1 :disabled? true :refusals 1}}
         {:id :steering/steered-refusal-counts-from-zero
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? true :refusals 1}
          :input {:type :reply :stop :tool-use :calls? true :steered? true}
          :enabled [:reply-refuse]
          :post {:phase :refuse :remaining 1 :disabled? true :refusals 1}}
         {:id :steering/unsteered-refusal-accumulates
          :quint-domain? true
          :pre {:phase :request :remaining 2 :disabled? true :refusals 1}
          :input {:type :reply :stop :tool-use :calls? true :steered? false}
          :enabled [:reply-refuse]
          :post {:phase :refuse :remaining 1 :disabled? true :refusals 2}}
         {:id :steering/steered-execute-forgives-refusal
          :quint-domain? true
          :pre {:phase :request :remaining 3 :disabled? false :refusals 1}
          :input {:type :reply :stop :tool-use :calls? true :steered? true}
          :enabled [:reply-execute]
          :post {:phase :execute :remaining 2 :disabled? false :refusals 0}}
         {:id :steering/poll-continue-resets-refusals
          :quint-domain? true
          :pre {:phase :poll :remaining 1 :disabled? true :refusals 1}
          :input {:type :polled :injected? true}
          :enabled [:poll-continue]
          :post {:phase :request :remaining 1 :disabled? true :refusals 0}}
         {:id :steering/execute-continue-resets-refusals
          :quint-domain? true
          :pre {:phase :execute :remaining 2 :disabled? false :refusals 1}
          :input {:type :settled}
          :enabled [:execute-continue]
          :post {:phase :request :remaining 2 :disabled? false :refusals 0}}]}

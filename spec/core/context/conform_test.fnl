(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local observations (require :spec.core.observations))
(local context (require :fen.core.context))
(local tokens (require :fen.core.tokens))
(local types (require :fen.core.types))
(local provider {})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(fn provider.complete [_api _model request]
  (set provider.sent request.messages)
  (types.assistant-message {:content [(types.text-block "ok")]
                            :stop-reason :stop}))

;; Observe the real agent's projection with identity host conversion. Each
;; step appends its own prompt, which is outside the history being checked.
(fn project [history]
  (let [a (agent.make-agent {:model :test})]
    (set a.messages (icollect [_ m (ipairs history)] m))
    (set provider.sent nil)
    (agent.step a "probe")
    (let [prompt (table.remove provider.sent)]
      (assert (= prompt (. a.messages (+ 1 (length history)))))
      provider.sent)))

(fn message [role stop empty?]
  {: role :stop-reason stop :content (if empty? [] [(types.text-block "x")])})

(fn same-sequence [expected actual]
  (assert.are.equal (length expected) (length actual))
  (each [i m (ipairs expected)]
    (assert (= m (. actual i)) (.. "message identity differs at " i))))

(fn check-history [h]
  (let [view (project h)
        expected (icollect [_ m (ipairs h)]
                   (when (context.message-visible? m) m))]
    (same-sequence expected view)
    (same-sequence view (project view))
    (for [cut 0 (length h)]
      (let [left (project (icollect [i m (ipairs h)] (when (<= i cut) m)))
            right (project (icollect [i m (ipairs h)] (when (> i cut) m)))]
        (each [_ m (ipairs right)] (table.insert left m))
        (same-sequence view left)))))

(fn enumerate [history]
  (check-history history)
  (var count 1)
  (when (< (length history) 4)
    (each [_ [role stop empty?] (ipairs [[:user :stop false]
                                         [:tool-result :stop false]
                                         [:assistant :stop false]
                                         [:assistant :error false]
                                         [:assistant :aborted true]
                                         [:assistant :aborted false]])]
      (table.insert history (message role stop empty?))
      (set count (+ count (enumerate history)))
      (table.remove history)))
  count)

(describe "provider history projection"
          (fn []
            (it "agrees with Quint and token eligibility on all 18 input classes"
                (fn []
                  (let [checks {}]
                    (each [_ role (ipairs [:user :assistant :tool-result])]
                      (each [_ stop (ipairs [:stop :error :aborted])]
                        (each [_ empty? (ipairs [true false])]
                          (let [m (message role stop empty?)
                                visible? (context.message-visible? m)
                                observed (or visible?
                                             (and (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT)
                                                     "1")
                                                  (= stop :aborted) empty?))
                                claim (string.format "visible({pos:0,role:%q,stop:%q,empty:%s}) == %s"
                                                     role stop empty? observed)]
                            (assert.are.equal visible?
                                              (> (tokens.message-tokens m) 0))
                            (same-sequence (if visible? [m] []) (project [m]))
                            (tset checks claim role)))))
                    (observations.verify checks "spec/core/context/model.qnt"
                                         :contextLaws finally))))
            (it "preserves order, identity, idempotence and every split through length four"
                (fn []
                  (assert.are.equal 1555 (enumerate []))))))

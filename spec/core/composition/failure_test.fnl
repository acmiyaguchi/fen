;; Drive a real mailbox turn through a failing parallel-safe tool and a parent
;; yield that throws a non-cancellation error.
(local types (require :fen.core.types))
(local tasks (require :fen.core.tasks))
(local submit (require :fen.core.turn.submit))
(local provider {:replies []})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(fn provider.complete []
  (assert (table.remove provider.replies 1) "unexpected provider request"))

(fn calls [specs]
  (types.assistant-message {:stop-reason :tool-use
                            :content (icollect [i spec (ipairs specs)]
                                       (let [id (tostring i)]
                                         (set spec.id id)
                                         (types.tool-call-block id :work spec)))}))

(fn run-turn [replies arm?]
  (tasks.reset!)
  (set provider.replies replies)
  (local seen {:execute [] :appended [] :done []})
  (var owner nil)
  (var armed? false)

  (fn execute [args _ctx yield!]
    (table.insert seen.execute [args.id (. (tasks.holder) :hid)])
    (when arm? (set armed? true))
    (for [_ 1 args.yields] (yield!))
    (table.insert seen.done args.id)
    (when args.fail? (error "tool boom"))
    {:content [(types.text-block (.. "ok-" args.id))]})

  (fn observe [ev]
    (when (= ev.type :message-appended)
      (table.insert seen.appended (. (tasks.holder) :hid))))

  (local tool {:name :work
               :label :work
               :description "test"
               :parameters {:type :object :properties {}}
               :parallel-safe? true
               :parallel-cap 2
               : execute})
  (local state {:mailbox? true
                :agent (agent.make-agent {:model :test
                                          :tools [tool]
                                          :on-event observe})})

  (fn body [a text cancelled?]
    (set owner (. (tasks.holder) :hid))
    ;; Once a child runs, the next parent yield fails without a cancel.
    (agent.step a text #(if armed? (error "parent boom") (cancelled?))))

  (tasks.offer! "go")
  (submit.start-queued! state body)
  (let [h (tasks.holder)]
    (assert.are.equal :turn h.kind)
    (var r nil)
    (var steps 0)
    (while (not (?. r :done?))
      (set steps (+ steps 1))
      (assert (< steps 100) "turn did not finish")
      (let [(ok? v done?) (tasks.resume-current!)]
        (set r {: ok? : v : done?})))
    {:agent state.agent : seen : owner :hid h.hid :result r}))

(fn summary [messages]
  (icollect [_ m (ipairs messages)]
    [m.role (or m.tool-call-id m.stop-reason :-) (if m.is-error? :error :ok)]))

(fn text [m] (. m.content 1 :text))

(fn has [s needle]
  (assert (string.find s needle 1 true) (.. "missing " needle " in " s)))

(fn owned-and-released! [run ids]
  (assert.are.equal run.hid run.owner)
  (assert.are.same (icollect [_ id (ipairs ids)] [id run.hid]) run.seen.execute)
  (each [_ hid (ipairs run.seen.appended)]
    (assert.are.equal run.hid hid))
  (assert.are.equal (length run.agent.messages) (length run.seen.appended))
  (assert.are.equal :none (. (tasks.holder) :kind))
  (assert.is_nil (tasks.current-job))
  (assert.are.same [] provider.replies))

(describe "mailbox turn failure exits #spec"
          (fn []
            (it "answers a failed parallel child in call order and closes ok"
                (fn []
                  (finally tasks.reset!)
                  (let [run (run-turn [(calls [{:yields 2}
                                               {:yields 1 :fail? true}])
                                       (types.assistant-message {:stop-reason :stop
                                                                 :content [(types.text-block "done")]})]
                                      false)
                        ms run.agent.messages]
                    (assert.is_true run.result.ok?)
                    (assert.are.same ["2" "1"] run.seen.done)
                    (assert.are.same [[:user :- :ok]
                                      [:assistant :tool-use :ok]
                                      [:tool-result "1" :ok]
                                      [:tool-result "2" :error]
                                      [:assistant :stop :ok]]
                                     (summary ms))
                    (assert.are.equal "ok-1" (text (. ms 3)))
                    (has (text (. ms 4)) "error: tool work failed")
                    (has (text (. ms 4)) "tool boom")
                    (assert.are.equal :ok run.agent.outcome.status)
                    (owned-and-released! run ["1" "2"]))))
            (it "pairs the batch on a non-cancel parent yield error and releases"
                (fn []
                  (finally tasks.reset!)
                  (let [run (run-turn [(calls [{:yields 1} {:yields 2}])] true)
                        ms run.agent.messages]
                    (assert.is_false run.result.ok?)
                    (has (tostring run.result.v) "parent boom")
                    (assert.are.same ["1"] run.seen.done)
                    (assert.are.same [[:user :- :ok]
                                      [:assistant :tool-use :ok]
                                      [:tool-result "1" :ok]
                                      [:tool-result "2" :error]]
                                     (summary ms))
                    (assert.are.equal "ok-1" (text (. ms 3)))
                    (has (text (. ms 4)) "error: tool call interrupted:")
                    (has (text (. ms 4)) "parent boom")
                    (assert.are.equal :error run.agent.outcome.status)
                    (owned-and-released! run ["1" "2"]))))))

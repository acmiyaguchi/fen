;; `@path` image references: expansion rules, and delivery through every path
;; a line takes to become a UserMessage (idle submit, steering, follow-up, a
;; start delayed behind an exclusive job).

(local prompt-images (require :fen.interactive.prompt_images))
(local images (require :fen.testing.images))
(local image-util (require :fen.util.image))
(local h (require :fen.testing))
(local types (require :fen.core.types))

(local IMG (types.image-block "image/png" images.PNG-BASE64))

(fn write-file [p bytes]
  (let [f (assert (io.open p :wb))]
    (f:write bytes)
    (f:close)
    p))

(var dir nil)

(fn expand [text ?opts]
  (let [opts (or ?opts {})]
    (when (= opts.cwd nil) (set opts.cwd #dir))
    (prompt-images.expand text opts)))

(describe "fen.interactive.prompt_images.expand"
          (fn []
            (before_each (fn []
                           (set dir (h.make-tmpdir))
                           (write-file (.. dir "/shot.png") images.PNG)
                           (write-file (.. dir "/with space.png") images.PNG)
                           (write-file (.. dir "/fake.png") "not an image")))
            (after_each (fn [] (h.rmtree dir)))
            (it "attaches @path after the unchanged prompt text"
                (fn []
                  (let [text "what is @shot.png showing?"]
                    (assert.are.same [(types.text-block text) IMG]
                                     (expand text)))))
            (it "attaches @{path with spaces} and absolute paths"
                (fn []
                  (let [text (.. "compare @{with space.png} and @" dir
                                 "/shot.png")]
                    (assert.are.same [(types.text-block text) IMG IMG]
                                     (expand text)))))
            (it "expands ~ against HOME"
                (fn []
                  (h.stub-getenv! (fn [name orig]
                                    (if (= name :HOME) dir (orig name))))
                  (let [(ok? out) (pcall expand "see @~/shot.png")]
                    (h.restore-getenv!)
                    (assert.is_true ok? out)
                    (assert.are.same [(types.text-block "see @~/shot.png") IMG]
                                     out))))
            (it "resolves relative paths against the given cwd, not the process cwd"
                (fn []
                  (assert.are.same "@shot.png" (expand "@shot.png" {:cwd #"/"}))
                  (assert.are.equal 2 (length (expand "@shot.png")))))
            (it "allows trailing sentence punctuation on a bare reference"
                (fn []
                  (assert.are.same [(types.text-block "look at @shot.png.")
                                    IMG]
                                   (expand "look at @shot.png."))))
            (it "leaves @user in prose, missing files, non-images, and emails literal"
                (fn []
                  (each [_ text (ipairs ["ask @user about it"
                                         "@missing.png please"
                                         "@fake.png is text"
                                         "mail me@shot.png"
                                         "@{unclosed shot.png"])]
                    (let [(content notes) (expand text)]
                      (assert.are.equal text content)
                      (assert.are.same [] notes)))))
            (it "keeps two images in reference order"
                (fn []
                  (write-file (.. dir "/b.jpg")
                              (.. images.JPEG-HEAD (string.rep "x" 10)))
                  (let [out (expand "@b.jpg then @shot.png")]
                    (assert.are.same [:text :image :image]
                                     (icollect [_ b (ipairs out)] b.type))
                    (assert.are.equal "image/jpeg" (. out 2 :mime-type))
                    (assert.are.equal "image/png" (. out 3 :mime-type)))))
            (it "keeps an oversize reference literal and says so in the text and notes"
                (fn []
                  (write-file (.. dir "/big.png")
                              (.. images.PNG
                                  (string.rep "\000" image-util.MAX-BYTES)))
                  (let [(content notes) (expand "@big.png and @shot.png")]
                    (assert.are.equal 1 (length notes))
                    (assert.is_truthy (string.find (. notes 1)
                                                   "image not attached" 1 true))
                    (assert.is_truthy (string.find (. notes 1)
                                                   "3.75 MB image cap" 1 true))
                    (assert.are.same [:text :image]
                                     (icollect [_ b (ipairs content)] b.type))
                    (assert.are.equal (.. "@big.png and @shot.png\n\n"
                                          (. notes 1))
                                      (. content 1 :text)))
                  (let [(content notes) (expand "only @big.png")]
                    (assert.are.equal :string (type content))
                    (assert.are.equal (.. "only @big.png\n\n" (. notes 1))
                                      content))))
            (it "yields while encoding through the yield fn"
                (fn []
                  (write-file (.. dir "/mid.png")
                              (.. images.PNG (string.rep "\000" 100000)))
                  (var yields 0)
                  (expand "@mid.png" {:yield-fn #(set yields (+ yields 1))})
                  (assert.is_true (> yields 0))))))

;; Delivery: a real agent on the mock provider with the host hook installed.

(local tasks (require :fen.core.tasks))
(local hold (require :fen.testing.tasks))
(local turn-submit (require :fen.core.turn_submit))
(local agent-mod (require :fen.core.agent))
(local mock (require :fen.extensions.provider_mock.mock_provider))
(local test-api (require :fen.core.extensions.test_api))
(local register-registry (require :fen.core.extensions.register))

(var saved-lifecycle nil)

(fn make-state [script rec]
  (let [interactive (require :fen.interactive)
        agent (agent-mod.make-agent {:provider-name :mock
                                     :model "mock"
                                     :api-key :test
                                     :user-content interactive.user-content
                                     :get-steering (fn []
                                                     (let [(_ items) (tasks.take! :steering)]
                                                       items))
                                     :get-follow-up (fn []
                                                      (let [(_ items) (tasks.take! :follow-up)]
                                                        items))
                                     :provider-options {:mock-script script
                                                        :mock-record rec}})]
    {: agent :mailbox? true :busy? false :turn-id 0}))

(fn run-turn! [st]
  (while (not= :dead (coroutine.status st.turn))
    (let [(ok? err) (coroutine.resume st.turn)]
      (assert.is_true ok? err)))
  (set st.busy? false))

(fn user-messages [agent]
  (icollect [_ m (ipairs agent.messages)]
    (when (= m.role :user) m)))

(describe "@path delivery through the host :user-content hook"
          (fn []
            (before_each (fn []
                           (set dir (h.make-tmpdir))
                           (write-file (.. dir "/shot.png") images.PNG)
                           (tasks.reset!)
                           (test-api.reset!)
                           (let [p {}]
                             (each [k v (pairs mock)] (tset p k v))
                             (set p.name :mock)
                             (register-registry.register :provider p :test))
                           ;; The hook resolves relative references against the session cwd.
                           (let [lifecycle (require :fen.session.lifecycle)]
                             (set saved-lifecycle
                                  {:mod lifecycle :cwd lifecycle.cwd})
                             (set lifecycle.cwd #dir))))
            (after_each (fn []
                          (set saved-lifecycle.mod.cwd saved-lifecycle.cwd)
                          (tasks.reset!)
                          (h.rmtree dir)))
            (it "idle submit attaches the image and the provider sees it"
                (fn []
                  (let [rec []
                        st (make-state ["ok"] rec)
                        r (turn-submit.submit! st "what is @shot.png?" {}
                                               agent-mod.step (fn [_] nil))]
                    (assert.is_true r.started)
                    (run-turn! st)
                    (assert.are.same [(types.text-block "what is @shot.png?")
                                      IMG]
                                     (. (user-messages st.agent) 1 :content))
                    (assert.are.same [(types.text-block "what is @shot.png?")
                                      IMG]
                                     (. rec 1 :context :messages 1 :content)))))
            (it "steering and follow-up lines attach images when injected"
                (fn []
                  (let [rec []
                        st (make-state ["one" "two" "three"] rec)]
                    (turn-submit.submit! st "start" {} agent-mod.step
                                         (fn [_] nil))
                    ;; First resume runs to the yield after :llm-start.
                    (coroutine.resume st.turn)
                    (assert.is_true (. (turn-submit.submit! st
                                                            "steer @shot.png"
                                                            {:when-busy :steering}
                                                            agent-mod.step
                                                            (fn [_] nil))
                                       :ok))
                    (assert.is_true (. (turn-submit.submit! st
                                                            "later @{shot.png}"
                                                            {:when-busy :follow-up}
                                                            agent-mod.step
                                                            (fn [_] nil))
                                       :ok))
                    (run-turn! st)
                    (let [users (user-messages st.agent)]
                      (assert.are.equal 3 (length users))
                      (assert.are.equal "start" (. users 1 :content))
                      (assert.are.same [(types.text-block "steer @shot.png")
                                        IMG]
                                       (. users 2 :content))
                      (assert.are.same [(types.text-block "later @{shot.png}")
                                        IMG]
                                       (. users 3 :content))))))
            (it "a start delayed behind an exclusive job attaches the image"
                (fn []
                  (let [rec []
                        st (make-state ["ok"] rec)
                        job (hold.hold-exclusive! (fn [] (coroutine.yield)))
                        r (turn-submit.start! st "@shot.png" agent-mod.step)]
                    (assert.is_true r.start-pending?)
                    (coroutine.resume job)
                    (coroutine.resume job)
                    (assert.is_true (. (turn-submit.start-queued! st
                                                                  agent-mod.step)
                                       :ok))
                    (run-turn! st)
                    (assert.are.same [(types.text-block "@shot.png") IMG]
                                     (. (user-messages st.agent) 1 :content)))))
            (it "an oversize reference stays literal and the user sees an :info note"
                (fn []
                  (write-file (.. dir "/big.png")
                              (.. images.PNG
                                  (string.rep "\000" image-util.MAX-BYTES)))
                  (let [events (require :fen.core.extensions.events)
                        seen []
                        rec []
                        st (make-state ["ok"] rec)]
                    (events.on :info #(table.insert seen $1)
                               :prompt-images-test)
                    (turn-submit.submit! st "@big.png" {} agent-mod.step
                                         (fn [_] nil))
                    (run-turn! st)
                    (events.unregister-by-owner :prompt-images-test)
                    (let [content (. (user-messages st.agent) 1 :content)]
                      (assert.are.equal :string (type content))
                      (assert.is_truthy (string.find content
                                                     "@big.png\n\n[image not attached: "
                                                     1 true)))
                    (assert.are.equal 1 (length seen))
                    (assert.is_truthy (string.find (. seen 1 :text)
                                                   "3.75 MB image cap" 1 true)))))))

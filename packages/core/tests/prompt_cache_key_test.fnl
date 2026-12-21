;; #710: who owns the session-derived prompt cache key?
;; agent.build-options reads session_backend.info on every request unless the
;; caller's provider options already carry :prompt-cache-key. These cases
;; complement the rotation, absent-session and override cases in agent_test.
;; Like agent_test, the fake fen.core.llm relies on Busted's default
;; --auto-insulate, which restores package.loaded after each test file.

(local types (require :fen.core.types))
(local session-backend (require :fen.core.extensions.register.session_backend))
(local ext-state (require :fen.core.extensions.state))

(local calls [])

(tset package.loaded :fen.core.llm
      {:complete (fn [api model _context options]
                   (table.insert calls options)
                   (types.assistant-message {: api
                                             :provider :test
                                             : model
                                             :content [(types.text-block "ok")]
                                             :stop-reason :stop}))})

(local agent-mod (require :fen.core.agent))

(fn make [?key]
  (agent-mod.make-agent {:model "mock"
                         :api-key :test
                         :provider-options (when ?key {:prompt-cache-key ?key})}))

(fn key-of-step [agent]
  (agent-mod.step agent "hi")
  (. calls (length calls) :prompt-cache-key))

(describe "core.agent prompt cache key ownership (#710)"
          (fn []
            (var saved nil)
            (before_each (fn []
                           (set saved
                                [ext-state.session.info
                                 ext-state.session.handle])
                           (while (> (length calls) 0) (table.remove calls))
                           (session-backend.set-info! nil)))
            (after_each (fn []
                          (session-backend.set-info! (. saved 1) (. saved 2))))
            (it "keeps an explicit key across session rotation"
                (fn []
                  (let [agent (make "explicit")]
                    (each [_ id (ipairs ["a" "b"])]
                      (session-backend.set-info! {:id id})
                      (assert.are.equal "explicit" (key-of-step agent))))))
            (it "keeps two explicitly keyed hosts apart when their requests alternate"
                (fn []
                  (let [a (make "host-a")
                        b (make "host-b")]
                    (session-backend.set-info! {:id "active"})
                    (assert.are.same ["host-a" "host-b" "host-a" "host-b"]
                                     [(key-of-step a)
                                      (key-of-step b)
                                      (key-of-step a)
                                      (key-of-step b)]))))
            (it "gives same-VM agents without a key the one active session id"
                (fn []
                  ;; The fallback is process-wide: a side agent built without
                  ;; its own key is attributed to the active session.
                  (let [a (make)
                        b (make)]
                    (session-backend.set-info! {:id "A"})
                    (assert.are.same ["A" "A"]
                                     [(key-of-step a) (key-of-step b)])
                    (session-backend.set-info! {:id "B"})
                    (assert.are.same ["B" "B"]
                                     [(key-of-step a) (key-of-step b)]))))
            (it "illustrates the stale attribution of a construction-time capture"
                (fn []
                  ;; Agent-level illustration, not a host constructor test:
                  ;; copying the id once keeps A after /new, and /continue
                  ;; back to A hides the bug.
                  (session-backend.set-info! {:id "A"})
                  (let [captured (make (. (session-backend.info) :id))
                        live (make)]
                    (assert.are.equal "A" (key-of-step live))
                    (session-backend.set-info! {:id "B"})
                    (assert.are.equal "A" (key-of-step captured))
                    (assert.are.equal "B" (key-of-step live))
                    (session-backend.set-info! {:id "A"})
                    (assert.are.equal "A" (key-of-step live))
                    (assert.are.equal "A" (key-of-step captured)))))))

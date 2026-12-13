;; Capstone host contract: boot the core in an env-less VM with every relevant
;; backend supplied through package.loaded, then complete a tool-using turn.
(local h (require :fen.testing))
(local types (require :fen.core.types))
(local extensions (require :fen.core.extensions.test_api))
(local register (require :fen.core.extensions.register))
(local session-backend (require :fen.core.extensions.register.session_backend))
(local tool-registry (require :fen.core.extensions.register.tool))

(fn event-types [events]
  (let [out []]
    (each [_ event (ipairs events)]
      (when (not= event.type :message-appended)
        (table.insert out event.type)))
    out))

(fn run-in-host-coroutine [f]
  "Drive f to completion the way a host scheduler would, resuming on yield."
  (let [co (coroutine.create f)]
    (var r (table.pack (coroutine.resume co)))
    (while (and (. r 1) (not= (coroutine.status co) :dead))
      (set r (table.pack (coroutine.resume co))))
    (assert (. r 1) (tostring (. r 2)))
    (table.unpack r 2 r.n)))

(fn host-provider-explodes [message]
  "A uniquely named frame, so traceback tests can tell the failing stack."
  (error message))

(fn assert-failing-frame [err]
  "The crash traceback reports the provider's own failing frame."
  (assert.is_truthy (string.find (tostring err) "provider exploded" 1 true))
  (assert.is_truthy (string.find (tostring err) "stack traceback" 1 true))
  (assert.is_truthy (string.find (tostring err) "host_provider_explodes" 1 true)
                    (tostring err)))

(fn session-spec []
  {:name :host-memory
   :open (fn [] {:id "opened"})
   :open-existing (fn [] {:id "existing"})
   :append (fn [] nil)
   :close (fn [] nil)
   :load (fn [] [])
   :find (fn [] nil)
   :list (fn [] [])
   :latest (fn [] nil)})

(describe "embedding host headless boot"
          (fn []
            (local original-getenv os.getenv)
            (local original-popen io.popen)
            (local original-fen-http (. package.loaded :fen_http))
            (local original-fen-http-preload (. package.preload :fen_http))
            (before_each (fn []
                           (extensions.reset!)
                           (h.stub-path-vfs! {:getenv (fn [name]
                                                        (if (= name :HOME)
                                                            "/host"
                                                            (= name
                                                               :XDG_CONFIG_HOME)
                                                            "/host/config"
                                                            nil))
                                              :stat (fn [_] nil)
                                              :list-dir (fn [_] [])
                                              :pwd-physical (fn [_] "/host")})
                           (h.stub-clock! {:monotonic-ms (fn [] 100)
                                           :now-ms (fn [] 1700000000100)
                                           :sleep-ms (fn [_] nil)})
                           (h.stub-process! {:setenv (fn []
                                                       (values true nil nil))})
                           (h.stub-random! {:bytes (fn [n] (string.rep "r" n))})
                           (h.stub-checksum! {:file-fingerprint (fn [_] nil)
                                              :module-path (fn [_] nil)
                                              :module-fingerprint (fn [_]
                                                                    {:fingerprint "host-etag"})})
                           (h.stub-storage! {:read (fn [_] nil)
                                             :write! (fn [] nil)})
                           (h.stub-discover-enumeration! {:enumerate (fn [] [])})
                           (tset package.loaded :fen.util.text nil)
                           (tset package.loaded :fen.core.agent nil)))
            (after_each (fn []
                          (set os.getenv original-getenv)
                          (set io.popen original-popen)
                          (tset package.loaded :fen_http original-fen-http)
                          (tset package.preload :fen_http
                                original-fen-http-preload)
                          (session-backend.set-info! nil)
                          (extensions.reset!)
                          (h.restore-http!)
                          (h.restore-path-vfs!)
                          (h.restore-clock!)
                          (h.restore-process!)
                          (h.restore-random!)
                          (h.restore-checksum!)
                          (h.restore-storage!)
                          (h.restore-discover-enumeration!)
                          (h.restore-protect!)
                          (tset package.loaded :fen.core.agent nil)))

            (fn run-host-turn! [?opts]
              "Register a provider, tool, and session backend through the runtime API,
       poison direct env/popen access, and run one tool-using agent.step turn.
       ?opts: :coop? drives the turn in a host coroutine; :in-protect? runs a
       blocking turn inside a main-thread protected call; :cancel? cancels it at
       its first checked yield; :before-tool registers that hook;
       :provider-error makes the provider throw it; :allow-env? skips
       the env/popen poison (error reporting resolves the state dir through the
       path frontend events captured before this file's VFS stub)."
              (local opts (or ?opts {}))
              (local provider-calls [])
              (local tool-calls [])
              (local events [])
              (let [api (extensions.make-runtime-api :host)
                    _ (api.register :session-backend (session-spec))
                    _ (api.register :tool
                                    {:name :host_echo
                                     :description "host echo"
                                     :parameters {:type :object
                                                  :properties {:value {:type :string}}
                                                  :required [:value]}
                                     :execute (fn [args ctx]
                                                (table.insert tool-calls
                                                              {:args args
                                                               :ctx ctx})
                                                {:content [(types.text-block (.. "echo:"
                                                                                 args.value))]
                                                 :is-error? false})})
                    _ (when opts.before-tool
                        (api.register :hook {:before-tool opts.before-tool}))
                    _ (api.register :provider
                                    {:name :host-provider
                                     :api :host
                                     :complete (fn [model context options]
                                                 (table.insert provider-calls
                                                               {:model model
                                                                :context context
                                                                :options options})
                                                 (when opts.provider-error
                                                   (host-provider-explodes opts.provider-error))
                                                 (if (= (length provider-calls)
                                                        1)
                                                     (types.assistant-message {:api :host
                                                                               :provider :host-provider
                                                                               :model model
                                                                               :content [(types.tool-call-block "host-call"
                                                                                                                :host_echo
                                                                                                                {:value "ok"})]
                                                                               :stop-reason :tool-use})
                                                     (types.assistant-message {:api :host
                                                                               :provider :host-provider
                                                                               :model model
                                                                               :content [(types.text-block "host reply")]
                                                                               :stop-reason :stop})))})]
                (when (not opts.allow-env?)
                  (set os.getenv (fn [_] (error "unexpected os.getenv")))
                  (set io.popen (fn [_] (error "unexpected io.popen"))))
                (let [agent-mod (require :fen.core.agent)
                      _ (session-backend.set-active! :host-memory)
                      _ (session-backend.set-info! {:id "host-session"})
                      agent (agent-mod.make-agent {:provider-name :host-provider
                                                   :model "host-model"
                                                   :api-key "unused"
                                                   :tools (tool-registry.merged [])
                                                   :on-event (fn [event]
                                                               (table.insert events
                                                                             event))})
                      cancel-fn (when opts.cancel? #true)
                      (reply outcome) (if opts.coop?
                                          (run-in-host-coroutine #(agent-mod.step agent
                                                                                  "hello"
                                                                                  cancel-fn))
                                          opts.in-protect?
                                          (let [protect (require :fen.util.protect)
                                                r (table.pack (protect.call #(agent-mod.step agent
                                                                                             "hello"
                                                                                             cancel-fn)))]
                                            (assert (. r 1) (. r 2))
                                            (table.unpack r 2 r.n))
                                          (agent-mod.step agent "hello"
                                                          cancel-fn))]
                  {: reply
                   : outcome
                   : provider-calls
                   : tool-calls
                   : events
                   : agent})))

            (it "needs no OS environment, popen, or filesystem for boot plus one complete turn"
                (fn []
                  (let [{: reply
                         : provider-calls
                         : tool-calls
                         : events
                         : agent} (run-host-turn!)]
                    (assert.are.equal "host reply" reply)
                    (assert.are.equal 2 (length provider-calls))
                    (assert.are.equal "host-session"
                                      (. provider-calls 1 :options
                                         :prompt-cache-key))
                    (assert.are.equal 1 (length tool-calls))
                    (assert.are.equal "ok" (. tool-calls 1 :args :value))
                    (assert.are.same [:llm-start
                                      :llm-end
                                      :tool-call
                                      :tool-result
                                      :llm-start
                                      :llm-end
                                      :assistant-text]
                                     (event-types events))
                    (assert.are.equal :user (. agent.messages 1 :role))
                    (assert.are.equal :tool-result (. agent.messages 3 :role))
                    (assert.are.equal "host-call"
                                      (. agent.messages 3 :tool-call-id))
                    (assert.are.equal :assistant (. agent.messages 4 :role)))))
            (it "boots and completes a turn with no HTTP injection and no native transport"
                (fn []
                  ;; A host whose providers do not use fen.util.http injects no HTTP
                  ;; backend and may not ship fen_http at all; boot must never load it.
                  (var load-attempted? false)
                  (h.restore-http!)
                  (tset package.loaded :fen_http nil)
                  ;; Record the attempt too, so a caller that pcalls the require cannot hide it.
                  (tset package.preload :fen_http
                        (fn []
                          (set load-attempted? true)
                          (error "unexpected fen_http load")))
                  (let [{: reply : provider-calls} (run-host-turn!)]
                    (assert.are.equal "host reply" reply)
                    (assert.are.equal 2 (length provider-calls))
                    (assert.is_false load-attempted?)
                    (assert.is_nil (. package.loaded :fen_http)))))
            (it "reports the provider's failing frame in a crash traceback"
                (fn []
                  (let [(ok? err) (pcall run-host-turn!
                                         {:coop? true
                                          :provider-error "provider exploded"})]
                    (assert.is_false ok?)
                    (assert-failing-frame err))))
            (describe "with a coroutine-based protect backend and no xpcall global"
                      (fn []
                        (local original-xpcall _G.xpcall)
                        (local calls {:n 0 :yields 0})
                        (before_each (fn []
                                       (set calls.n 0)
                                       (set calls.yields 0)
                                       (h.stub-protect! (h.coroutine-protect-backend calls))))
                        (after_each (fn []
                                      (set _G.xpcall original-xpcall)))

                        (fn try-without-xpcall! [opts]
                          ;; Only fen's own code loses xpcall: a cold require
                          ;; compiles Fennel, and the compiler needs the global
                          ;; (see fen.util.protect), so loads get it back.
                          (let [original-require _G.require
                                poison (fn []
                                         (error "unexpected global xpcall"))]
                            (set _G.require
                                 (fn [name]
                                   (if (not= nil (. package.loaded name))
                                       (original-require name)
                                       (do
                                         (set _G.xpcall original-xpcall)
                                         (let [r (table.pack (pcall original-require
                                                                    name))]
                                           (set _G.xpcall poison)
                                           (if (. r 1)
                                               (table.unpack r 2 r.n)
                                               (error (. r 2) 0)))))))
                            (set _G.xpcall poison)
                            (let [(ok? result) (pcall run-host-turn! opts)]
                              (set _G.xpcall original-xpcall)
                              (set _G.require original-require)
                              (values ok? result))))

                        (fn run-without-xpcall! [opts]
                          (let [(ok? result) (try-without-xpcall! opts)]
                            (assert ok? (tostring result))
                            result))

                        (it "drives a cooperative tool-using turn to completion"
                            (fn []
                              (let [{: reply
                                     : provider-calls
                                     : tool-calls
                                     : events} (run-without-xpcall! {:coop? true})]
                                (assert.are.equal "host reply" reply)
                                (assert.are.equal 2 (length provider-calls))
                                (assert.are.equal 1 (length tool-calls))
                                (assert.are.same [:llm-start
                                                  :llm-end
                                                  :tool-call
                                                  :tool-result
                                                  :llm-start
                                                  :llm-end
                                                  :assistant-text]
                                                 (event-types events))
                                (assert.is_true (> calls.n 0))
                                ;; The turn's yields crossed the backend's coroutine.
                                (assert.is_true (> calls.yields 0)))))
                        (it "keeps a blocking turn blocking inside a main-thread protected call"
                            (fn []
                              ;; The protect child is a coroutine, but the logical caller is main.
                              (let [{: reply : tool-calls} (run-without-xpcall! {:in-protect? true})]
                                (assert.are.equal "host reply" reply)
                                (assert.are.equal 1 (length tool-calls))
                                (assert.are.equal 0 calls.yields))))
                        (it "surfaces a before-tool hook error as before"
                            (fn []
                              (let [{: reply : tool-calls : agent} (run-without-xpcall! {:coop? true
                                                                                         :allow-env? true
                                                                                         :before-tool (fn [_]
                                                                                                        (error "hook exploded"))})
                                    tool-result (. agent.messages 3)]
                                (assert.are.equal "host reply" reply)
                                (assert.are.equal 0 (length tool-calls))
                                (assert.are.equal :tool-result tool-result.role)
                                (assert.is_true tool-result.is-error?)
                                (let [text (. tool-result.content 1 :text)]
                                  (assert.is_truthy (string.find text
                                                                 "policy hook failed"
                                                                 1 true))
                                  (assert.is_truthy (string.find text
                                                                 "hook exploded"
                                                                 1 true))))))
                        (it "re-raises a provider crash through the turn boundary"
                            (fn []
                              (let [(ok? err) (try-without-xpcall! {:coop? true
                                                                    :provider-error "provider exploded"})]
                                (assert.is_false ok?)
                                (assert-failing-frame err))))
                        (it "still cancels a cooperative turn with the cancel marker"
                            (fn []
                              (let [{: outcome : events} (run-without-xpcall! {:coop? true
                                                                               :cancel? true})]
                                (assert.are.equal :cancelled outcome.status)
                                (assert.are.equal :cancelled
                                                  (. events (length events)
                                                     :type)))))))))

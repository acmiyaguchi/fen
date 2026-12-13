;; Capstone host contract: boot the core in an env-less VM with every relevant
;; backend supplied through package.loaded, then complete a tool-using turn.
(local h (require :fen.testing))
(local extensions (require :fen.core.extensions.test_api))
(local register (require :fen.core.extensions.register))
(local session-backend (require :fen.core.extensions.register.session_backend))
(local json (require :fen.util.json))
(local minimal-host (require :fen.testing.minimal_host))
(local sorts (require :fen.testing.sorts))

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

;; Whole seconds, distinct from the busted-side clock stub, so a timestamp
;; proves which clock stamped it.
(local HOST-NOW-MS 1800000000000)

(fn sse [events]
  (table.concat (icollect [_ ev (ipairs events)]
                  (.. "event: " ev.type "\ndata: " (json.encode ev) "\n\n"))))

(fn sse-reply [block stop-reason]
  "An Anthropic Messages stream with one content block."
  (let [delta (if (= block.type :tool_use)
                  {:type :input_json_delta
                   :partial_json (json.encode block.input)}
                  {:type :text_delta :text block.text})
        start (collect [k v (pairs block)]
                (values k (if (= k :input) {}
                              (= k :text) ""
                              v)))]
    (sse [{:type :message_start
           :message {:usage {:input_tokens 1 :output_tokens 0}}}
          {:type :content_block_start :index 0 :content_block start}
          {:type :content_block_delta :index 0 : delta}
          {:type :content_block_stop :index 0}
          {:type :message_delta
           :delta {:stop_reason stop-reason}
           :usage {:output_tokens 1}}
          {:type :message_stop}])))

(fn split-at [body cuts]
  "Split body before each cut position (sorted, 1-based)."
  (let [out []]
    (var start 1)
    (each [_ c (ipairs cuts)]
      (when (and (> c start) (<= c (length body)))
        (table.insert out (string.sub body start (- c 1)))
        (set start c)))
    (table.insert out (string.sub body start))
    out))

(fn scripted-http [responses]
  "An HTTP backend that replays `responses` ({:chunks :status? :headers?}),
   one per request, streaming each chunk to on-chunk like a transport that
   may have no status line. Returns (backend requests)."
  (let [requests []]
    (values {:request (fn [opts]
                        (table.insert requests opts)
                        (let [r (assert (. responses (length requests))
                                        "unscripted HTTP request")]
                          (each [_ chunk (ipairs r.chunks)]
                            (when opts.on-chunk (opts.on-chunk chunk)))
                          {:status r.status
                           :headers (or r.headers {})
                           :body (table.concat r.chunks)}))}
            requests)))

(fn host-backends [?overrides]
  "Every seam backend an embedded host injects, as plain tables."
  (let [backends {:fen.util.path.backend {:getenv (fn [name]
                                                    (if (= name :HOME) "/host"
                                                        nil))
                                          :stat (fn [_] nil)
                                          :list-dir (fn [_] [])
                                          :pwd-physical (fn [_] "/host")}
                  :fen.util.clock.backend {:monotonic-ms (fn [] 100)
                                           :now-ms (fn [] HOST-NOW-MS)
                                           :sleep-ms (fn [_] nil)}
                  :fen.util.process.backend {:setenv (fn []
                                                       (values true nil nil))}
                  :fen.util.random.backend {:bytes (fn [n] (string.rep "r" n))}
                  :fen.util.checksum.backend {:file-fingerprint (fn [_] nil)
                                              :module-path (fn [_] nil)
                                              :module-fingerprint (fn [_]
                                                                    {:fingerprint "host-etag"})}
                  :fen.core.storage.backend {:read (fn [_] nil)
                                             :write! (fn [] nil)}
                  :fen.core.extensions.loader.discover.backend {:enumerate (fn []
                                                                             [])}
                  :fen.util.protect.backend (h.coroutine-protect-backend)}]
    (each [k v (pairs (or ?overrides {}))]
      (tset backends k v))
    backends))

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
       path frontend events captured before this file's VFS stub);
       :anthropic? talks to the registered Anthropic adapter instead of the
       fake provider; :user-content is the agent's hook; :tool-error makes the
       tool throw it; :require loads fen modules (a minimal-host require, which
       also skips the poison: that environment has no os or io.popen at all)."
              (local opts (or ?opts {}))
              (local req (or opts.require require))
              (local types (req :fen.core.types))
              (local extensions (req :fen.core.extensions.test_api))
              (local session-backend
                     (req :fen.core.extensions.register.session_backend))
              (local tool-registry (req :fen.core.extensions.register.tool))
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
                                                (when opts.tool-error
                                                  (error opts.tool-error))
                                                (table.insert tool-calls
                                                              {:args args
                                                               :ctx ctx})
                                                {:content [(types.text-block (.. "echo:"
                                                                                 args.value))]
                                                 :is-error? false})})
                    _ (when opts.before-tool
                        (api.register :hook {:before-tool opts.before-tool}))
                    _ (when opts.anthropic?
                        ((. (req :fen.extensions.provider_anthropic) :register) api))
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
                (when (not (or opts.allow-env? opts.require))
                  (set os.getenv (fn [_] (error "unexpected os.getenv")))
                  (set io.popen (fn [_] (error "unexpected io.popen"))))
                (let [agent-mod (req :fen.core.agent)
                      _ (session-backend.set-active! :host-memory)
                      _ (session-backend.set-info! {:id "host-session"})
                      agent (agent-mod.make-agent {:provider-name (if opts.anthropic?
                                                                      :anthropic
                                                                      :host-provider)
                                                   :model (if opts.anthropic?
                                                              :claude-haiku-5-5
                                                              "host-model")
                                                   :api-key "unused"
                                                   :user-content opts.user-content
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
                                          (let [protect (req :fen.util.protect)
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
                                                     :type)))))))
            (describe "under the minimal embedded-host surface"
                      (fn []
                        (fn run-minimal! [?opts ?backends ?table-sort]
                          (minimal-host.run {:backends (host-backends ?backends)
                                             :table-sort ?table-sort}
                                            (fn [req]
                                              (let [opts (collect [k v (pairs (or ?opts
                                                                                  {}))]
                                                           k
                                                           v)]
                                                (set opts.require req)
                                                (let [result (run-host-turn! opts)]
                                                  (set result.json-backend
                                                       (. (req :fen.util.json)
                                                          :backend-name))
                                                  result)))))

                        (fn assert-clean! [{: violations : misses}]
                          (assert.are.same [] violations)
                          ;; cjson is the only module fen asks for beyond its own.
                          (assert.are.same [:cjson] misses))

                        (it "records every forbidden access and leaves the real host untouched"
                            (fn []
                              (let [real {:io _G.io
                                          :os _G.os
                                          :package _G.package
                                          :xpcall _G.xpcall
                                          :path package.path}
                                    probes ["return os.time()"
                                            "return io.open('/x')"
                                            "return io.stdout"
                                            "return package.path"
                                            "return package.searchers"
                                            "package.path = 'x'"
                                            "return xpcall(print, print)"
                                            "return table.move"
                                            "fen_global = 1"
                                            "return require('cjson')"]
                                    {: violations : misses : stderr} (minimal-host.run {}
                                                                                       (fn [_
                                                                                            env]
                                                                                         (each [_ src (ipairs probes)]
                                                                                           (assert.is_false (pcall (load src
                                                                                                                         src
                                                                                                                         :t
                                                                                                                         env))
                                                                                                            src))
                                                                                         (env.io.stderr:write "x")))]
                                (assert.are.equal 9 (length violations))
                                (assert.are.same [:cjson] misses)
                                (assert.are.same ["x"] stderr)
                                (assert.are.equal real.io _G.io)
                                (assert.are.equal real.os _G.os)
                                (assert.are.equal real.package _G.package)
                                (assert.are.equal real.xpcall _G.xpcall)
                                (assert.are.equal real.path package.path)
                                (assert.is_nil (rawget _G :fen_global)))))
                        (it "completes a cooperative tool-using turn on fresh modules"
                            (fn []
                              (let [stats {}
                                    result (run-minimal! {:coop? true}
                                                         {:fen.util.protect.backend (h.coroutine-protect-backend stats)})
                                    {: reply
                                     : provider-calls
                                     : tool-calls
                                     : events
                                     : agent
                                     : json-backend} result.value]
                                (assert-clean! result)
                                ;; Fresh modules: the agent loaded inside, not from the busted cache.
                                (assert.is_truthy (accumulate [seen? false _ name (ipairs result.loads)]
                                                    (or seen?
                                                        (= name :fen.core.agent))))
                                (assert.are.equal :pure json-backend)
                                (assert.is_true (> stats.n 0))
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
                                ;; types stamps messages from the injected clock.
                                (each [_ m (ipairs agent.messages)]
                                  (assert.are.equal HOST-NOW-MS m.timestamp)))))

                        (fn advancing-clock [sleeps]
                          "Monotonic time moves on each read so cooperative backoff ends;
                           sleep-ms records, since a cooperative turn must never block."
                          (var t 0)
                          {:monotonic-ms (fn []
                                           (set t (+ t 250))
                                           t)
                           :now-ms (fn [] HOST-NOW-MS)
                           :sleep-ms (fn [ms] (table.insert sleeps ms))})

                        (it "streams the Anthropic adapter over a status-less transport through retries"
                            (fn []
                              (let [sleeps []
                                    retry-at (os.date "!%a, %d %b %Y %H:%M:%S GMT"
                                                      (+ (// HOST-NOW-MS 1000)
                                                         7))
                                    (http requests) (scripted-http [{:status 429
                                                                     :headers {:Retry-After retry-at}
                                                                     :chunks [(json.encode {:type :error
                                                                                            :error {:type :rate_limit_error
                                                                                                    :message "slow down"}})]}
                                                                    {:chunks [(json.encode {:type :error
                                                                                            :error {:type :overloaded_error
                                                                                                    :message "busy"}})]}
                                                                    {:chunks (split-at (sse-reply {:type :tool_use
                                                                                                   :id "toolu_1"
                                                                                                   :name :host_echo
                                                                                                   :input {:value "ok"}}
                                                                                                  :tool_use)
                                                                                       [7
                                                                                        40
                                                                                        41
                                                                                        200])}
                                                                    {:chunks [(sse-reply {:type :text
                                                                                          :text "host reply"}
                                                                                         :end_turn)]}])
                                    result (run-minimal! {:coop? true
                                                          :anthropic? true}
                                                         {:fen.util.http.backend http
                                                          :fen.util.clock.backend (advancing-clock sleeps)})
                                    {: reply : tool-calls : events : agent} result.value
                                    retries (icollect [_ ev (ipairs events)]
                                              (when (= ev.type :provider-retry)
                                                ev))]
                                (assert-clean! result)
                                (assert.are.equal "host reply" reply)
                                (assert.are.equal 4 (length requests))
                                (assert.are.equal 1 (length tool-calls))
                                (assert.are.equal "ok"
                                                  (. tool-calls 1 :args :value))
                                ;; 429 waits out the HTTP-date Retry-After on the injected clock;
                                ;; the status-less overloaded envelope is classified and retried.
                                (assert.are.equal 2 (length retries))
                                (assert.are.equal 7000 (. retries 1 :delay-ms))
                                (assert.are.equal "HTTP 429"
                                                  (. retries 1 :reason))
                                (assert.are.equal "HTTP 529"
                                                  (. retries 2 :reason))
                                (assert.are.same [] sleeps)
                                (assert.are.equal HOST-NOW-MS
                                                  (. agent.messages
                                                     (length agent.messages)
                                                     :timestamp)))))
                        (it "sleeps out a Retry-After through the clock seam on a blocking turn"
                            (fn []
                              (let [sleeps []
                                    retry-at (os.date "!%a, %d %b %Y %H:%M:%S GMT"
                                                      (+ (// HOST-NOW-MS 1000)
                                                         7))
                                    (http requests) (scripted-http [{:status 429
                                                                     :headers {:Retry-After retry-at}
                                                                     :chunks ["{}"]}
                                                                    {:chunks [(json.encode {:content [{:type :tool_use
                                                                                                       :id "toolu_1"
                                                                                                       :name :host_echo
                                                                                                       :input {:value "ok"}}]
                                                                                            :stop_reason :tool_use})]}
                                                                    {:chunks [(json.encode {:content [{:type :text
                                                                                                       :text "host reply"}]
                                                                                            :stop_reason :end_turn})]}])
                                    result (run-minimal! {:anthropic? true}
                                                         {:fen.util.http.backend http
                                                          :fen.util.clock.backend (advancing-clock sleeps)})]
                                (assert-clean! result)
                                (assert.are.equal "host reply"
                                                  result.value.reply)
                                (assert.are.equal 3 (length requests))
                                (assert.are.same [7000] sleeps))))
                        (it "property: a streamed reply matches the full host for any chunking and status line"
                            (fn []
                              (local prop (require :fen.testing.prop))

                              (fn outcome [{: reply : agent}]
                                (let [last (. agent.messages
                                              (length agent.messages))]
                                  {: reply :stop-reason last.stop-reason}))

                              (fn responses [{: body : cuts : status}]
                                [{:chunks (split-at body cuts) : status}])

                              (prop.check "minimal host matches full host"
                                          (fn [rng size]
                                            (let [body (sse-reply {:type :text
                                                                   :text ((prop.utf8-string 40) rng
                                                                                                size)}
                                                                  :end_turn)
                                                  cuts (fcollect [_ 1 (rng:int 0
                                                                               8)]
                                                         (rng:int 1
                                                                  (+ 1
                                                                     (length body))))]
                                              (table.sort cuts)
                                              {: body
                                               : cuts
                                               :status ((prop.choose [:none
                                                                      200]) rng)}))
                                          (fn [drawn]
                                            (let [c (collect [k v (pairs drawn)]
                                                      (values k
                                                              (if (= v :none)
                                                                  nil
                                                                  v)))
                                                  minimal (run-minimal! {:coop? true
                                                                         :anthropic? true}
                                                                        {:fen.util.http.backend (scripted-http (responses c))})
                                                  _ (do
                                                      (extensions.reset!)
                                                      (h.stub-http! (. (scripted-http (responses c))
                                                                       :request)))
                                                  full (run-host-turn! {:coop? true
                                                                        :anthropic? true})]
                                              (and (= 0
                                                      (length minimal.violations))
                                                   (= :stop
                                                      (. (outcome full)
                                                         :stop-reason))
                                                   (= (. (outcome full) :reply)
                                                      (. (outcome minimal.value)
                                                         :reply))
                                                   (= (. (outcome full)
                                                         :stop-reason)
                                                      (. (outcome minimal.value)
                                                         :stop-reason)))))
                                          {:n 40})))
                        (it "sends the same requests when the host's table.sort orders ties differently"
                            (fn []
                              (fn turn [table-sort]
                                (let [(http requests) (scripted-http [{:chunks [(sse-reply {:type :tool_use
                                                                                            :id "toolu_1"
                                                                                            :name :host_echo
                                                                                            :input {:value "ok"}}
                                                                                           :tool_use)]}
                                                                      {:chunks [(sse-reply {:type :text
                                                                                            :text "host reply"}
                                                                                           :end_turn)]}])
                                      result (run-minimal! {:coop? true
                                                            :anthropic? true}
                                                           {:fen.util.http.backend http}
                                                           table-sort)]
                                  (assert-clean! result)
                                  {:reply result.value.reply
                                   :bodies (icollect [_ r (ipairs requests)]
                                             r.body)}))

                              (let [native (turn nil)]
                                (assert.are.equal "host reply" native.reply)
                                (assert.are.equal 2 (length native.bodies))
                                (assert.are.same native
                                                 (turn sorts.tie-reversing!))
                                (assert.are.same native (turn sorts.insertion!)))))
                        (it "logs a failed user-content hook and reports a failing tool"
                            (fn []
                              (let [result (run-minimal! {:coop? true
                                                          :user-content (fn [_]
                                                                          (error "hook exploded"))
                                                          :tool-error "tool exploded"})
                                    {: reply : agent} result.value
                                    tool-result (. agent.messages 3)]
                                (assert-clean! result)
                                (assert.are.equal "host reply" reply)
                                (assert.are.equal "hello"
                                                  (. agent.messages 1 :content))
                                (assert.is_true tool-result.is-error?)
                                (assert.is_truthy (string.find (. tool-result.content
                                                                  1 :text)
                                                               "tool exploded" 1
                                                               true))
                                (assert.is_truthy (string.find (table.concat result.stderr)
                                                               "[warn] agent: user-content hook failed"
                                                               1 true)))))))))

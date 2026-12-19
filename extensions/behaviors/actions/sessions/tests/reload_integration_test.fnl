;; End-to-end /reload wiring with real parts at every seam: the /reload command
;; registered by the real loader from the sessions manifest, the one scheduler's
;; exclusive job, runtime recovery, reload-core! restricted to one temp core
;; module, and the real extension loader re-registering a temp fixture extension
;; (two reload-modules, a command and event subscribers) before the holder
;; releases. Only host edges are fake: the agent constructor, model providers,
;; settings, the discovery enumeration (two specs) and the loop tick that
;; resumes the job. Quint trace replay of the phases lives in spec/core/reload;
;; this file checks that the production pieces compose.

(local fennel (require :fennel))
(local h (require :fen.testing))
(local test-api (require :fen.testing.api))
(local tasks (require :fen.core.tasks))
(local ext-state (require :fen.core.extensions.state))
(local checksum (require :fen.util.checksum))
(local default-checksum (require :fen.util.checksum.backends.default))
(local lifecycle (require :fen.core.extensions.loader.reloadable))
(local reload-loader (require :fen.core.extensions.loader.reload))
(local command-registry (require :fen.core.extensions.register.command))
(local run-state (require :fen.interactive.run_state))
(local turn-submit (require :fen.core.turn.submit))

(local EXT :zz_reload_it)
(local CORE :fen.zz_reload_it_core)
(local HELPER :fen.extensions.zz_reload_it.helper)
(local ENTRY :fen.extensions.zz_reload_it)
(local JOURNAL :zz_reload_it.journal)
(local SWAPPED [:fen.core.extensions.loader
                :fen.core.extensions.loader.discover
                :fen.core.extensions.loader.discover.backend
                :fen.core.settings
                CORE
                HELPER
                ENTRY
                JOURNAL])

(fn core-source [v]
  (.. "{:version " v "}\n"))

;; Each execution of the helper bumps journal.helper-runs, so a forced re-run
;; of an unchanged-looking module is observable.
(fn helper-source [v]
  (.. "(local journal (require :zz_reload_it.journal))\n"
      "(set journal.helper-runs (+ journal.helper-runs 1))\n" "{:version " v
      " :tag (fn [] \"helper-v" v "\")}\n"))

;; The entry resolves helper.tag and core.version at call time, so in-place
;; reloads of either module must reach the registered command (freshness).
(local ENTRY-SOURCE "(local helper (require :fen.extensions.zz_reload_it.helper))
(local core (require :fen.zz_reload_it_core))
(local journal (require :zz_reload_it.journal))
{:register (fn [api]
             (set journal.registrations (+ journal.registrations 1))
             (api.register :command
                           {:name :zzprobe
                            :description \"reload integration probe\"
                            :handler (fn [_args _state]
                                       (table.insert journal.probes
                                                     (.. (helper.tag) \"/core-v\"
                                                         core.version)))})
             (each [_ kind (ipairs [:assistant-text :info :cancelled :error])]
               (api.on kind (fn [ev]
                              (table.insert journal.events
                                            {:type ev.type
                                             :text (or ev.text ev.error)})))))}
")

(fn discovered-specs [dir]
  [{:name :sessions
    :dir "embedded:fen.extensions.sessions.manifest"
    :manifest-path "embedded:fen.extensions.sessions.manifest"
    :manifest (require :fen.extensions.sessions.manifest)
    :source :first-party
    :first-party? true}
   {:name EXT
    :dir dir
    :manifest {:name EXT :entry-module ENTRY :reload-modules [HELPER ENTRY]}
    :source :explicit
    :explicit? true
    :first-party? false}])

(fn install! [finally]
  (let [dir (h.make-tmpdir)
        files {CORE (.. dir "/fen/zz_reload_it_core.fnl")
               HELPER (.. dir "/fen/extensions/zz_reload_it/helper.fnl")
               ENTRY (.. dir "/fen/extensions/zz_reload_it/init.fnl")}
        saved {:snapshot (h.package-loaded-snapshot SWAPPED)
               :fennel-path fennel.path
               :reloadable lifecycle.core-reloadable?
               :fingerprint checksum.module-fingerprint
               :fps ext-state.reload-fingerprints
               :failures ext-state.reload-core-failures}
        journal {:registrations 0 :helper-runs 0 :probes [] :events []}
        env {: dir : files : journal}]
    (finally (fn []
               (test-api.reset!)
               (tasks.reset!)
               (h.restore-log-fallback!)
               (set fennel.path saved.fennel-path)
               (set lifecycle.core-reloadable? saved.reloadable)
               (set checksum.module-fingerprint saved.fingerprint)
               (set ext-state.reload-fingerprints saved.fps)
               (set ext-state.reload-core-failures saved.failures)
               (h.restore-package-loaded! saved.snapshot)
               (h.rmtree dir)))
    (test-api.reset!)
    (tasks.reset!)
    (h.stub-log-fallback! (fn [_] nil))
    (set ext-state.reload-fingerprints {})
    (set ext-state.reload-core-failures {})
    (h.write-file (. files CORE) (core-source 0))
    (h.write-file (. files HELPER) (helper-source 0))
    (h.write-file (. files ENTRY) ENTRY-SOURCE)
    (set fennel.path (.. dir "/?.fnl;" dir "/?/init.fnl;" fennel.path))
    (each [_ m (ipairs [CORE HELPER ENTRY])]
      (tset package.loaded m nil))
    (tset package.loaded JOURNAL journal)
    ;; Restrict the real core pass to the one fixture module.
    (set lifecycle.core-reloadable? #(= $1 CORE))
    ;; The default backend searches package.path only; resolve fixtures and
    ;; Fennel-searched extension sources the way a flat overlay would.
    (set checksum.module-fingerprint
         (fn [m]
           (let [file (. files m)]
             (if file
                 (default-checksum.file-fingerprint file)
                 (or (saved.fingerprint m)
                     (let [p (package.searchpath m fennel.path)]
                       (when p (default-checksum.file-fingerprint p))))))))
    (tset package.loaded :fen.core.settings {:load (fn [] {:extensions {}})})
    (h.stub-discover-enumeration! {:enumerate (fn [_ _] (discovered-specs dir))})
    (set env.loader (h.reload-module :fen.core.extensions.loader))
    (set env.core (require CORE))
    env))

(fn boot! [env]
  "Build the real run-state and bootstrap it as fen.interactive.run! does."
  (let [messages [{:role :user :content "keep this turn"}
                  {:role :assistant :content "and this reply"}]
        agent {:messages messages :built 0}
        built []
        state (run-state.make {:opts {:extension-paths []}
                               :on-event (fn [] nil)
                               : agent
                               :session {:id :zz-session}
                               :flush (fn [] nil)
                               :make-agent-from-opts (fn [_opts
                                                          _on-event
                                                          _extra]
                                                       (let [a {:messages []
                                                                :built (+ (length built)
                                                                          1)}]
                                                         (table.insert built a)
                                                         a))
                               :session-lifecycle {}
                               :extension-loader env.loader
                               :models-mod {:register-providers! (fn [] 0)}
                               :reload-modules (fn [?yield ?opts]
                                                 (reload-loader.reload-core! ?yield
                                                                             ?opts))
                               :agent-extra {}
                               :update-queue-status (fn [] nil)
                               :submit-user-turn! (fn [] nil)})]
    (state.load-extensions state.opts {:interactive? true})
    (reload-loader.snapshot-core!)
    (tasks.attach! true)
    (set env.state state)
    (set env.agent agent)
    (set env.messages messages)
    (set env.messages-copy [(. messages 1) (. messages 2)])
    (set env.built built)
    (set env.helper (require HELPER))
    (assert.are.equal 1 env.journal.registrations)
    (assert.are.equal 1 env.journal.helper-runs)
    (assert.are.equal 0 env.core.version)
    env))

(fn edit-v1! [env]
  (h.write-file (. env.files CORE) (core-source 1))
  (h.write-file (. env.files HELPER) (helper-source 1)))

(fn tick! [state]
  "One fen.interactive on-tick for the registered job."
  (let [(ok? value done?) (tasks.resume-current! state.turn)]
    (assert ok? (tostring value))
    (when done? (turn-submit.drop! state))
    done?))

(fn drain! [state]
  (var n 0)
  (while state.turn
    (tick! state)
    (set n (+ n 1))
    (assert (< n 500) "reload job did not finish")))

(fn dispatch-reload! [env args]
  (command-registry.dispatch (.. "/reload" args) env.state)
  (assert.is_true env.state.busy?)
  (assert.are.equal :exclusive (. (tasks.holder) :kind)))

(fn probe! [env]
  (command-registry.dispatch "/zzprobe" env.state)
  (. env.journal.probes (length env.journal.probes)))

(fn events-matching [env kind ?needle]
  (let [out []]
    (each [_ ev (ipairs env.journal.events)]
      (when (and (= ev.type kind)
                 (or (= ?needle nil)
                     (string.find (tostring ev.text) ?needle 1 true)))
        (table.insert out ev)))
    out))

(fn summary-text [env needle]
  "The single assistant-text event containing needle."
  (let [found (events-matching env :assistant-text needle)]
    (assert.are.equal 1 (length found) (fennel.view env.journal.events))
    (. found 1 :text)))

(fn has-tool? [name]
  (accumulate [found? false _ t (ipairs ext-state.tools-extra)]
    (or found? (= t.name name))))

(fn assert-released! [env]
  (assert.are.equal :none (. (tasks.holder) :kind))
  (assert.is_false env.state.busy?)
  (assert.is_nil env.state.turn)
  (assert.are.equal 0 (. (tasks.snapshot) :jobs)))

(fn assert-messages-kept! [env]
  (assert.are.equal env.messages env.state.agent.messages)
  (assert.are.same env.messages-copy env.state.agent.messages))

(fn assert-fresh! [env helper-version]
  "Core v1 and helper-version are live through the same module tables, the
   registered command resolves them, the owners' registrations are back and
   no error was reported."
  (assert.are.equal env.core (. package.loaded CORE))
  (assert.are.equal env.helper (. package.loaded HELPER))
  (assert.are.equal 1 env.core.version "core module version")
  (assert.are.equal helper-version env.helper.version "helper module version")
  (assert.are.equal (.. "helper-v" helper-version "/core-v1") (probe! env))
  (assert.are.equal EXT (?. ext-state.commands-extra :zzprobe :__owner))
  (assert.are.equal :sessions (?. ext-state.commands-extra :reload :__owner))
  (assert.are.equal :loaded (?. ext-state.extensions EXT :status))
  (assert.are.equal :loaded (?. ext-state.extensions :sessions :status))
  (assert.is_nil (next ext-state.reload-core-failures))
  (assert.are.same [] (events-matching env :error)))

(describe "/reload end to end through the real scheduler, recovery and loader"
          (fn []
            (it "a cancel before recovery leaves old code, registries and messages; the next /reload applies all of it"
                (fn []
                  (let [env (boot! (install! finally))]
                    (edit-v1! env)
                    (table.insert ext-state.tools-extra {:name :zz-stale})
                    (let [probe-entry (. ext-state.commands-extra :zzprobe)]
                      (dispatch-reload! env " --recover registries")
                      (assert.is_false (tick! env.state)) ; parked at :reload-start
                      (assert.is_true (tasks.cancel-current!))
                      (drain! env.state)
                      (assert-released! env)
                      ;; Nothing changed: no recovery, no swap, no rebuild.
                      (assert.is_true (has-tool? :zz-stale))
                      (assert.are.equal probe-entry
                                        (. ext-state.commands-extra :zzprobe))
                      (assert.are.equal 1 env.journal.registrations)
                      (assert.are.equal 1 env.journal.helper-runs)
                      (assert.are.equal 0 env.core.version)
                      (assert.are.equal 0 env.helper.version)
                      (assert.are.equal "helper-v0/core-v0" (probe! env))
                      (assert.are.equal env.agent env.state.agent)
                      (assert.are.equal 0 (length env.built))
                      (assert-messages-kept! env)
                      (assert.are.equal 1
                                        (length (events-matching env :cancelled)))
                      (assert.are.equal 1
                                        (length (events-matching env
                                                                 :assistant-text
                                                                 "cancelled before any module was reloaded")))
                      ;; The cancelled run committed no fingerprint, so the
                      ;; next plain /reload still sees both edits.
                      (dispatch-reload! env "")
                      (drain! env.state)
                      (assert-released! env)
                      (assert-fresh! env 1)
                      (assert.are.equal 2 env.journal.registrations)
                      (assert.are.equal 2 env.journal.helper-runs)
                      (assert.are.equal 1 (length env.built))
                      (assert.are.equal (. env.built 1) env.state.agent)
                      (assert-messages-kept! env)
                      (let [summaries (events-matching env :assistant-text
                                                       "/reload core")]
                        (assert.are.equal 1 (length summaries))
                        (assert.truthy (string.find (. summaries 1 :text)
                                                    "core 1/1 changed, 1 reloaded; ext 1/2 changed; msgs 2"
                                                    1 true))
                        (assert.truthy (string.find (. summaries 1 :text)
                                                    (.. EXT " (1/2 changed): "
                                                        HELPER)
                                                    1 true)))))))
            (it "a cancel after recovery began finishes the reload with fresh registries, kept messages and a released holder"
                (fn []
                  (let [env (boot! (install! finally))
                        ui ext-state.ui
                        session ext-state.session]
                    (edit-v1! env)
                    (table.insert ext-state.tools-extra {:name :zz-stale})
                    (dispatch-reload! env " --recover registries")
                    (assert.is_false (tick! env.state)) ; parked at :reload-start
                    ;; Advance to the core pass's yield after the module swap
                    ;; (the compiler may yield first).
                    (var ticks 0)
                    (while (= 0 env.core.version)
                      (assert.is_false (tick! env.state))
                      (set ticks (+ ticks 1))
                      (assert (< ticks 50) "core module never swapped"))
                    ;; Mid-flight: recovery cleared the buckets and the core
                    ;; module swapped, but no extension has re-registered.
                    (assert.is_false (has-tool? :zz-stale))
                    (assert.is_nil (. ext-state.commands-extra :zzprobe))
                    (assert.is_nil (. ext-state.commands-extra :reload))
                    (assert.are.equal 1 env.core.version)
                    (assert.are.equal 0 env.helper.version)
                    (assert.is_true (tasks.cancel-current!))
                    ;; The cancel is late, so the job runs on. The forced
                    ;; extension pass re-runs the helper even though recovery
                    ;; cleared its fingerprint baseline, and yields per module:
                    ;; the first tick that shows helper v1 is parked before the
                    ;; entry re-registers.
                    (var ext-ticks 0)
                    (while (= 0 env.helper.version)
                      (assert.is_false (tick! env.state))
                      (set ext-ticks (+ ext-ticks 1))
                      (assert (< ext-ticks 200) "helper never reloaded"))
                    (assert.are.equal env.helper (. package.loaded HELPER))
                    (assert.are.equal 2 env.journal.helper-runs)
                    (assert.are.equal 1 env.journal.registrations)
                    (assert.is_nil (. ext-state.commands-extra :zzprobe))
                    (assert.is_not_nil env.state.turn)
                    (drain! env.state)
                    (assert-released! env)
                    (assert-fresh! env 1)
                    (assert.is_false (has-tool? :zz-stale))
                    (assert.are.equal 2 env.journal.registrations)
                    (assert.are.equal 2 env.journal.helper-runs)
                    (assert.are.equal ui ext-state.ui)
                    (assert.are.equal session ext-state.session)
                    (assert.are.equal (. env.built 1) env.state.agent)
                    (assert-messages-kept! env)
                    ;; The subscriber re-registered after recovery reports the
                    ;; outcome once, and nothing reports a cancellation.
                    (assert.are.same [] (events-matching env :cancelled))
                    (assert.are.equal 1
                                      (length (events-matching env :info
                                                               "cancel arrived after modules began swapping"))
                                      "late-cancel notice")
                    (let [text (summary-text env "recovery> reset")]
                      (assert.truthy (string.find text "msgs 2" 1 true))
                      ;; Recovery cleared the baselines, so "changed" counts no
                      ;; module although each was re-run; only the core pass
                      ;; also reports a reloaded count.
                      (assert.truthy (string.find text
                                                  "core 0/1 changed, 1 reloaded; ext 0/2 changed"
                                                  1 true)
                                     text))
                    ;; Recovery committed the fingerprints of the code now
                    ;; running: a later /reload re-runs nothing yet still
                    ;; re-registers each owner once.
                    (dispatch-reload! env "")
                    (drain! env.state)
                    (assert-released! env)
                    (assert-fresh! env 1)
                    (assert.are.equal 3 env.journal.registrations)
                    (assert.are.equal 2 env.journal.helper-runs)
                    (assert-messages-kept! env)
                    (summary-text env
                                  "/reload core 0/1 changed, 0 reloaded; ext 0/2 changed")
                    ;; Retry: the next edit is measured against that baseline,
                    ;; so a plain /reload applies it.
                    (h.write-file (. env.files HELPER) (helper-source 2))
                    (dispatch-reload! env "")
                    (drain! env.state)
                    (assert-released! env)
                    (assert-fresh! env 2)
                    (assert.are.equal 4 env.journal.registrations)
                    (assert.are.equal 3 env.journal.helper-runs)
                    (assert-messages-kept! env)
                    (let [text (summary-text env
                                             "/reload core 0/1 changed, 0 reloaded; ext 1/2 changed")]
                      (assert.truthy (string.find text
                                                  (.. EXT " (1/2 changed): "
                                                      HELPER)
                                                  1 true)
                                     text)))))))

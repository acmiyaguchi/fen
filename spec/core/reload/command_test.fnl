;; Drive the real /reload command through command.qnt's scenarios: every model
;; step (request, Ctrl-C, phase advance) is replayed against the command
;; registry, the tasks scheduler's exclusive job and cancel-current!, the real
;; runtime-recovery.recover!, reload-core! over two temporary core modules,
;; and the extension loader's contribution transaction over one temporary
;; extension. After every step the model's variables are compared with what the
;; code shows; after every trace a follow-up /reload without injected failures
;; shows that whatever the model calls old (or dirty) is retried.
;;
;; Instrumentation (not behavior): recover!, the compiler batch, the
;; reload-modules/load-extensions run-state hooks and the agent factory are
;; wrapped so the test regains control at each model phase (a probe yield of
;; the job's own coroutine) and can inject the model's errors. Discovery is
;; narrowed to the temporary extension and a stand-in entry that registers the
;; real sessions commands (so recovery re-registers /reload as it would);
;; model providers and the agent are stand-ins. --negative (via
;; FEN_SPEC_CONFORM_CORRUPT=1) replays command.qnt's commandBefore instance.
(local fennel (require :fennel))
(local testing (require :fen.testing))
(local test-api (require :fen.testing.api))
(local json (require :fen.util.json))
(local checksum (require :fen.util.checksum))
(local default-checksum (require :fen.util.checksum.backends.default))
(local state (require :fen.core.extensions.state))
(local compiler (require :fen.core.extensions.loader.compiler))
(local lifecycle (require :fen.core.extensions.loader.reloadable))
(local reload (require :fen.core.extensions.loader.reload))
(local loader (require :fen.core.extensions.loader))
(local recovery (require :fen.core.runtime_recovery))
(local tasks (require :fen.core.tasks))
(local command-registry (require :fen.core.extensions.register.command))
(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

;; model.qnt's program counter.
(local IDLE 0)
(local PRE 1)
(local REC 2)
(local START 3)
(local CORE1 4)
(local CORE2 5)
(local AFTERCORE 6)
(local EXT 7)
(local AFTEREXT 8)
(local REBUILD 9)
(local DONE 10)

;; Mirrors command.qnt's scenarios: recovery, the pc a Ctrl-C arrives at, and
;; the injected error of each phase. :ext :exec is the model's extension
;; error; the code has two shapes of it, replayed separately (EXT-VARIANTS).
(fn scenario [rec cancel-at e1 e2 ext rebuild]
  {: rec : cancel-at : e1 : e2 : ext : rebuild})

(local CASES {:ok (scenario false nil :none :none :none :none)
              :okRecover (scenario true nil :none :none :none :none)
              :cancelPre (scenario false PRE :none :none :none :none)
              :cancelPreRecover (scenario true PRE :none :none :none :none)
              :cancelRec (scenario true REC :none :none :none :none)
              :cancelStart (scenario true START :none :none :none :none)
              :cancelCore1 (scenario false CORE1 :none :none :none :none)
              :cancelCore2 (scenario false CORE2 :none :none :none :none)
              :cancelAfterCore (scenario false AFTERCORE :none :none :none
                                         :none)
              :cancelExt (scenario true EXT :none :none :none :none)
              :cancelAfterExt (scenario false AFTEREXT :none :none :none :none)
              :cancelRebuild (scenario false REBUILD :none :none :none :none)
              :cancelDone (scenario false DONE :none :none :none :none)
              :failFirst (scenario false nil :exec :none :none :none)
              :failSecond (scenario false nil :none :exec :none :none)
              :failBoth (scenario false nil :exec :exec :none :none)
              :compileError (scenario false nil :compile :none :none :none)
              :compileErrorRecover (scenario true nil :compile :none :none
                                             :none)
              :failExt (scenario false nil :none :none :exec :none)
              :failExtRecover (scenario true nil :none :none :exec :none)
              :raiseRebuild (scenario false nil :none :none :none :raise)
              :raiseRebuildRecover (scenario true nil :none :none :none :raise)
              :cancelCore2FailSecond (scenario false CORE2 :exec :exec :none
                                               :none)
              :cancelCore1Compile (scenario true CORE1 :compile :none :exec
                                            :none)
              :cancelExtFailExt (scenario false EXT :none :none :exec :none)
              :cancelRebuildRaise (scenario true REBUILD :none :exec :none
                                            :raise)})

;; The extension's error as the code can produce it: its module raises while
;; executing, or its register fn raises after one of its two registrations,
;; once its module was already swapped (model.qnt still restores both).
(local EXT-VARIANTS [:module :register])

(local A :fen.spec.reloadcmd.a)
(local B :fen.spec.reloadcmd.b)
(local EXT-MOD :fen.spec.reloadcmd.ext)
(local EXT-NAME :spec-reloadcmd-ext)
;; The /reload command's owner, discovered like the extension so that the
;; real loader re-registers it after recovery, as the sessions extension is.
(local SESSIONS-MOD :fen.spec.reloadcmd.sessions)
(local SESSIONS-NAME :sessions)
(local CMD1 :spec-reloadcmd-one)
(local CMD2 :spec-reloadcmd-two)
(local PROBE {:probe :reload-command-test})

;; ---- model state ----

(local VARS [:pc
             :holder
             :recover
             :cancelReq
             :c1
             :c2
             :ext
             :regv
             :registries
             :dirty
             :outcome])

(fn var-of [st name]
  "The model variable `name`, whatever module path the ITF key carries."
  (let [suffix (.. "::reload::" name)]
    (var v nil)
    (each [k x (pairs st)]
      (when (= (string.sub k (- (length suffix))) suffix)
        (set v x)))
    (assert (not= nil v) (.. "ITF state lacks " suffix))
    (if (and (= (type v) :table) (. v "#bigint")) (tonumber (. v "#bigint")) v)))

;; ---- temporary modules and instrumentation ----

(fn core-source [version tag]
  (.. "(when (. _G.FEN_SPEC_RELOAD_CMD_FAIL " (fennel.view tag) ")\n"
      "  (error \"injected failure " tag "\"))\n" "{:version " version "}\n"))

(local sessions-source
       (.. "(local session (require :fen.extensions.sessions.commands.session))\n"
           "{:register (fn [api] (session.register (_G.FEN_SPEC_RELOAD_CMD_API api)))}\n"))

(fn ext-source [version]
  ;; Its handler resolves the module table at call time, as reloadable
  ;; extension code does, so it runs whatever the table now holds.
  (.. "(local fail _G.FEN_SPEC_RELOAD_CMD_FAIL)\n"
      "(when fail.ext-module (error \"injected extension module failure\"))\n"
      "(local M {:version " version "})\n" "(fn M.register [api]\n"
      "  (api.register :command {:name " (fennel.view CMD1) " :version " version
      "\n" "                         :handler (fn [] M.version)})\n"
      "  (when fail.ext-register\n"
      "    (error \"injected extension register failure\"))\n"
      "  (api.register :command {:name " (fennel.view CMD2) " :version " version
      "\n" "                         :handler (fn [] M.version)}))\n" "M\n"))

(fn loader-discover []
  "The discover module table the loader calls through (its upvalue), so a test
   that replaced package.loaded's copy cannot detach the stub."
  (var found nil)
  (var i 1)
  (while (not found)
    (let [(name value) (debug.getupvalue loader.load! i)]
      (assert name "loader.load! has no discover upvalue")
      (when (= name :discover) (set found value))
      (set i (+ i 1))))
  found)

(fn probe! [env pos]
  "Suspend the reload job's coroutine at a model phase."
  (set env.pos pos)
  (coroutine.yield PROBE))

(fn install! [finally]
  (let [dir (testing.make-tmpdir)
        files {A (.. dir "/fen/spec/reloadcmd/a.fnl")
               B (.. dir "/fen/spec/reloadcmd/b.fnl")
               EXT-MOD (.. dir "/fen/spec/reloadcmd/ext.fnl")}
        sessions-file (.. dir "/fen/spec/reloadcmd/sessions.fnl")
        discover (loader-discover)
        saved {:fennel-path fennel.path
               :reloadable lifecycle.core-reloadable?
               :fingerprint checksum.module-fingerprint
               :compile compiler.compile!
               :recover recovery.recover!
               :discover discover.discover
               :fps state.reload-fingerprints
               :failures state.reload-core-failures}
        env {: dir : files :fail {}}]
    (finally (fn []
               (set fennel.path saved.fennel-path)
               (set lifecycle.core-reloadable? saved.reloadable)
               (set checksum.module-fingerprint saved.fingerprint)
               (set compiler.compile! saved.compile)
               (set recovery.recover! saved.recover)
               (set discover.discover saved.discover)
               (set state.reload-fingerprints saved.fps)
               (set state.reload-core-failures saved.failures)
               (set _G.FEN_SPEC_RELOAD_CMD_FAIL nil)
               (set _G.FEN_SPEC_RELOAD_CMD_API nil)
               (each [m (pairs files)] (tset package.loaded m nil))
               (tset package.loaded SESSIONS-MOD nil)
               (tasks.reset!)
               (test-api.reset!)
               (testing.rmtree dir)))
    (set fennel.path (.. dir "/?.fnl;" fennel.path))
    (set _G.FEN_SPEC_RELOAD_CMD_FAIL env.fail)
    ;; The sessions entry registers /reload through the loader's api, with emits
    ;; recorded for the outcome.
    (set _G.FEN_SPEC_RELOAD_CMD_API
         (fn [real]
           (setmetatable {:emit (fn [ev]
                                  (table.insert env.events ev)
                                  (real.emit ev))}
                         {:__index real})))
    (testing.write-file sessions-file sessions-source)
    (set lifecycle.core-reloadable? #(or (= $1 A) (= $1 B)))
    (set checksum.module-fingerprint
         #(let [file (if (= $1 SESSIONS-MOD) sessions-file (. files $1))]
            (when file (default-checksum.file-fingerprint file))))
    (set discover.discover
         (fn [_paths _yield]
           [{:name SESSIONS-NAME
             :source :user
             :explicit? true
             :first-party? true
             :dir dir
             :manifest {:name SESSIONS-NAME :entry-module SESSIONS-MOD}}
            {:name EXT-NAME
             :source :user
             :explicit? true
             :first-party? false
             :dir dir
             :manifest {:name EXT-NAME :entry-module EXT-MOD}}]))
    (set recovery.recover! (fn [scope]
                             (probe! env :rec)
                             (let [(result err) (saved.recover scope)]
                               (set env.recoveries (+ env.recoveries 1))
                               (values result err))))
    (set compiler.compile!
         (fn [candidates ?yield]
           (probe! env :compile)
           (if env.compile-fail?
               {:status :failed :error "injected compile failure"}
               (saved.compile candidates ?yield))))
    env))

(fn run-state [env]
  "The run-state fields /reload uses: the real core pass and extension loader
   behind probes, stand-in providers and agent factory."
  {:busy? false
   :agent {:messages [{:role :user}]}
   :opts {}
   :on-event (fn [] nil)
   :agent-extra {}
   :reload-modules (fn [yield! opts]
                     (probe! env :core-enter)
                     (let [(n failures summary) (reload.reload-core! (fn [p]
                                                                       (set env.pos
                                                                            (.. "core:"
                                                                                (tostring p.module)))
                                                                       (yield! p))
                                                                     opts)]
                       (set env.core-count n)
                       (set env.pos :core-exit)
                       (values n failures summary)))
   :load-extensions (fn [opts mode]
                      (if mode.only-names
                          (do
                            (probe! env :rebuild)
                            (let [r (loader.load! opts mode)]
                              (set env.pos :tui-exit)
                              r))
                          (let [inner mode.yield
                                m (collect [k v (pairs mode)] k v)]
                            (probe! env :ext-enter)
                            (set m.yield
                                 (fn [p]
                                   (set env.pos
                                        (.. "ext:" (tostring p.phase) ":"
                                            (tostring (or p.module p.name))))
                                   (inner p)))
                            (let [r (loader.load! opts m)]
                              (set env.ext-summary r)
                              (set env.pos :ext-exit)
                              r))))
   :reload-model-providers (fn []
                             (set env.pos :providers)
                             0)
   :make-agent-from-opts (fn []
                           (when env.raise-rebuild?
                             (error "injected rebuild failure"))
                           (let [agent {:messages [] :rebuilt? true}]
                             (probe! env :done)
                             agent))})

(fn clear-injections! [env]
  (each [k (pairs env.fail)] (tset env.fail k nil))
  (set env.compile-fail? false)
  (set env.raise-rebuild? false))

(fn reset! [env]
  "Fresh scheduler and registries; version 0 of every module loaded and
   committed, the extension registered; version 1 on disk."
  (tasks.reset!)
  (test-api.reset!)
  (set state.reload-fingerprints {})
  (set state.reload-core-failures {})
  (clear-injections! env)
  (each [m file (pairs env.files)]
    (testing.write-file file
                        (if (= m EXT-MOD) (ext-source 0)
                            (core-source 0 (if (= m A) :a :b))))
    (tset package.loaded m nil))
  (tset package.loaded SESSIONS-MOD nil)
  (set env.events [])
  (set env.a (require A))
  (set env.b (require B))
  (reload.snapshot-core!)
  (loader.load! {} {:interactive? true})
  (assert.are.equal 0 (. state.commands-extra CMD1 :version))
  (assert (. state.commands-extra :reload) "/reload not registered")
  (each [m file (pairs env.files)]
    (testing.write-file file
                        (if (= m EXT-MOD) (ext-source 1)
                            (core-source 1 (if (= m A) :a :b)))))
  (set env.state (run-state env))
  (set env.co nil)
  (set env.hid nil)
  (set env.pos nil)
  (set env.raised nil)
  (set env.recoveries 0)
  (set env.cancels 0)
  (set env.core-count nil)
  (set env.ext-summary nil))

;; ---- abstraction: where the job is, and what the code shows ----

(fn at? [pc pos recover?]
  "Whether the job suspended at `pos` is at model pc `pc`. Without recovery
   there is no recover! call: REC and START are the same point."
  (if (= pc PRE) (or (= pos :dispatched) (= pos :start-yield))
      (= pc REC) (= pos (if recover? :rec :core-enter))
      (= pc START) (= pos :core-enter)
      (= pc CORE1) (= pos :compile)
      (= pc CORE2) (= pos (.. "core:" A))
      (= pc AFTERCORE) (= pos :core-exit)
      (= pc EXT) (= pos :ext-enter)
      (= pc AFTEREXT) (= pos :ext-exit)
      (= pc REBUILD) (= pos :rebuild)
      (= pc DONE) (= pos :done)
      (= pc IDLE) (= pos :dead)
      false))

(fn internal? [pos]
  "Suspensions inside one model step: the second module's swap, the extension
   pass's own yields, and the rebuild's yields after the TUI and providers."
  (or (= pos (.. "core:" B)) (= (string.sub pos 1 4) "ext:") (= pos :tui-exit)
      (= pos :providers)))

(fn resume-one! [env where]
  (let [before env.pos
        (ok? v) (coroutine.resume env.co)]
    (if (not ok?)
        (do
          (set env.raised (tostring v))
          (set env.pos :dead))
        (= :dead (coroutine.status env.co))
        (set env.pos :dead)
        (not= v PROBE)
        ;; A real cooperative yield. The first is :reload-start; every later
        ;; one must follow a fresh label (a wrapper's yield, or the hook that
        ;; returned just before one of perform-reload!'s own), so a yield the
        ;; abstraction does not know about fails instead of shifting phases.
        (if (= before :dispatched) (set env.pos :start-yield)
            (= before env.pos)
            (error (.. where ": unlabelled yield after " (tostring before))))))
  env.pos)

(fn drive-to! [env prev target recover? where]
  "Resume the job until it is at model pc `target`; every suspension on the
   way must belong to `prev`, `target`, or the step's internals."
  (var guard 0)
  (while (not (at? target env.pos recover?))
    (set guard (+ guard 1))
    (assert (< guard 50) (.. where ": job never reached pc " target))
    (assert (not= env.pos :dead)
            (.. where ": job ended (" (tostring env.raised)
                ") while the model is at pc " target))
    (let [pos (resume-one! env where)]
      (assert (or (at? target pos recover?) (at? prev pos recover?)
                  (internal? pos))
              (.. where ": job reached " pos " stepping the model from pc "
                  prev " to pc " target)))))

(fn record-version [name]
  (?. state.commands-extra name :version))

(fn module-version [m]
  (let [v (. package.loaded m)]
    (when (= (type v) :table) v.version)))

(fn committed? [env m]
  (= (. state.reload-fingerprints (.. "module:" m))
     (. (default-checksum.file-fingerprint (. env.files m)) :fingerprint)))

(fn summary-text [env]
  (var text nil)
  (each [_ ev (ipairs env.events)]
    (when (and (= ev.type :assistant-text)
               (string.find (.. "\n" ev.text) "\n/reload"))
      (set text ev.text)))
  text)

(fn emitted? [env typ pattern]
  (var found false)
  (each [_ ev (ipairs env.events)]
    (when (and (= ev.type typ)
               (or (not pattern)
                   (string.find (or ev.text ev.error "") pattern 1 true)))
      (set found true)))
  found)

(fn observed-outcome [env]
  (let [text (summary-text env)]
    (if (not env.co) ""
        env.raised :raised
        (emitted? env :cancelled) :cancelled
        (not text) ""
        (string.find (.. "\n" text) "\n/reload %(errors%)") :failed
        :ok)))

(fn ext-status []
  (?. state.extensions EXT-NAME :status))

(fn observed-dirty [env]
  "A failure recorded for retry: a core failure record (an executed module
   that raised, or every module a failed compiler batch withheld), or the
   extension left :stale/:error."
  (or (not= nil (next state.reload-core-failures))
      (let [s (ext-status)] (and (not= s nil) (not= s :loaded)))))

(fn check! [env st where]
  (let [pc (var-of st :pc)
        recover? (var-of st :recover)
        c1 (var-of st :c1)
        c2 (var-of st :c2)
        ext (var-of st :ext)
        regv (var-of st :regv)
        r1 (record-version CMD1)
        r2 (record-version CMD2)
        h (tasks.holder)]
    (assert (at? pc (or env.pos :dead) recover?)
            (.. where ": job at " (tostring env.pos) ", model pc " pc))
    ;; Holder: held by this job exactly while the model's job runs.
    (assert.are.equal (var-of st :holder) (= h.kind :exclusive)
                      (.. where " holder"))
    (when (var-of st :holder)
      (assert.are.equal env.hid h.hid (.. where " holder id")))
    (assert.are.equal (var-of st :cancelReq)
                      (and (not= nil env.hid) (tasks.cancel-requested? env.hid))
                      (.. where " cancelReq"))
    (assert.are.equal (var-of st :outcome) (observed-outcome env)
                      (.. where " outcome"))
    ;; Core modules swap in place: the export tables keep their identity.
    (assert.are.equal env.a (. package.loaded A) (.. where " a identity"))
    (assert.are.equal env.b (. package.loaded B) (.. where " b identity"))
    (assert.are.equal c1 env.a.version (.. where " c1"))
    (assert.are.equal c2 env.b.version (.. where " c2"))
    ;; A core fingerprint is committed exactly for a swapped module.
    (assert.are.equal (= c1 1) (committed? env A) (.. where " fingerprint a"))
    (assert.are.equal (= c2 1) (committed? env B) (.. where " fingerprint b"))
    ;; The extension's modules: the table its registrations resolve through.
    ;; Absent only after recovery dropped and could not reload it.
    (let [v (module-version EXT-MOD)
          served (?. state.commands-extra CMD1 :handler)]
      (assert (or (not= v nil) recover?) (.. where " extension module lost"))
      (assert.are.equal ext (or v 0)
                        (.. where " ext (status " (tostring (ext-status)) ": "
                            (tostring (?. state.extensions EXT-NAME :error)) ")"))
      ;; The registrations run the model's module version: handlers resolve
      ;; the module table at call time, so a table swapped under rolled-back
      ;; registrations would show here.
      (when served
        (assert.are.equal ext (served) (.. where " served version"))))
    ;; Its registrations move together (contrib transaction): both or none.
    (assert.are.equal r1 r2 (.. where " partial registration"))
    (assert.are.equal regv (or r1 0) (.. where " regv"))
    (assert.are.equal (var-of st :registries) (if r1 :live :cleared)
                      (.. where " registries"))
    (assert.are.equal (var-of st :dirty) (observed-dirty env)
                      (.. where " dirty"))))

;; ---- replay ----

(fn request! [env recover? where]
  (command-registry.dispatch (if recover? "/reload --recover registries"
                                 "/reload")
                             env.state)
  (assert.is_true env.state.busy? (.. where " busy"))
  (set env.co env.state.turn)
  (assert.are.equal :suspended (coroutine.status env.co) where)
  (set env.hid (. (tasks.holder) :hid))
  (set env.pos :dispatched)
  ;; Both PRE points are exercised: a recovering reload is cancelled at its
  ;; :reload-start yield, a plain one before its first resume.
  (when recover?
    (resume-one! env where)))

(fn inject! [env sc pc variant]
  (if (= pc CORE1)
      (do
        (set env.compile-fail? (= sc.e1 :compile))
        (tset env.fail :a (= sc.e1 :exec)))
      (= pc CORE2)
      (tset env.fail :b (= sc.e2 :exec))
      (= pc EXT)
      (do
        (tset env.fail :ext-module (and (= sc.ext :exec) (= variant :module)))
        (tset env.fail :ext-register
              (and (= sc.ext :exec) (= variant :register))))
      (= pc REBUILD)
      (set env.raise-rebuild? (= sc.rebuild :raise))))

(fn retry! [env action last where]
  "A follow-up /reload with no injected failure and no edit: whatever the
   model left old is reloaded (a failure is retried, a cancelled edit lands),
   and nothing the model calls new is reloaded again."
  (clear-injections! env)
  (set env.state.busy? false)
  (set env.state.turn nil)
  (set env.events [])
  (set env.raised nil)
  (command-registry.dispatch "/reload" env.state)
  (set env.co env.state.turn)
  (assert env.co
          (.. where " retry: /reload did not start (holder "
              (tostring (. (tasks.holder) :kind)) ", /reload registered: "
              (tostring (not= nil (. state.commands-extra :reload))) ")"))
  (set env.pos :dispatched)
  (var guard 0)
  (while (not= env.pos :dead)
    (set guard (+ guard 1))
    (assert (< guard 50) (.. where " retry never finished"))
    (resume-one! env where))
  (assert.is_nil env.raised (.. where " retry raised"))
  (assert.are.equal :none (. (tasks.holder) :kind) (.. where " retry holder"))
  (assert.are.equal :ok (observed-outcome env) (.. where " retry outcome"))
  (assert.are.equal (if (and (= 1 (var-of last :c1)) (= 1 (var-of last :c2)))
                        0
                        2) env.core-count
                    (.. where " retry core count"))
  (assert.are.equal 1 env.a.version (.. where " retry a"))
  (assert.are.equal 1 env.b.version (.. where " retry b"))
  ;; Only the extension the model left old is reloaded again.
  (assert.are.equal (if (= 1 (var-of last :ext)) 0 1) env.ext-summary.changed
                    (.. where " retry ext changed"))
  (assert.are.equal 1 (module-version EXT-MOD) (.. where " retry ext"))
  (assert.are.equal 1 (record-version CMD1) (.. where " retry reg"))
  (assert.are.equal 1 (record-version CMD2) (.. where " retry reg 2"))
  (assert.are.equal :loaded (ext-status) (.. where " retry status"))
  (assert.is_nil (next state.reload-core-failures) (.. where " retry record")))

(fn replay [env path variant ?corrupt-state]
  "Replay one trace; ?corrupt-state edits the decoded states first."
  (reset! env)
  (let [states (. (json.decode (testing.read-file! path)) :states)
        action (. states 2 "mbt::actionTaken")
        sc (assert (. CASES action)
                   (.. path ": unknown scenario " (tostring action)))
        tag (.. action "/" variant)]
    (when ?corrupt-state (?corrupt-state states))
    (each [i st (ipairs states)]
      (let [where (string.format "%s step %d" tag (- i 1))]
        (when (> i 1)
          (assert.are.equal action (. st "mbt::actionTaken") where)
          (let [prev (. states (- i 1))
                ppc (var-of prev :pc)
                npc (var-of st :pc)
                recover? (var-of st :recover)]
            (if (= ppc IDLE)
                (do
                  (assert.are.equal sc.rec recover? where)
                  (request! env recover? where))
                (and (= ppc npc) (var-of st :cancelReq)
                     (not (var-of prev :cancelReq)))
                (do
                  (assert.are.equal sc.cancel-at ppc where)
                  (assert.is_true (tasks.cancel-current!) where)
                  (set env.cancels (+ env.cancels 1)))
                (do
                  (inject! env sc ppc variant)
                  (drive-to! env ppc npc recover? where)))))
        (check! env st where)))
    (let [last (. states (length states))
          where (.. tag " end")
          outcome (var-of last :outcome)]
      (assert.are.equal IDLE (var-of last :pc) where)
      ;; recover! ran exactly when the reload got past its cancel point.
      (assert.are.equal (if (and sc.rec (not= outcome :cancelled)) 1 0)
                        env.recoveries (.. where " recoveries"))
      ;; A cancel that came too late is reported, not silently dropped.
      (assert.are.equal (and (> env.cancels 0)
                             (or (= outcome :ok) (= outcome :failed)))
                        (emitted? env :info
                                  "cancel arrived after modules began swapping")
                        (.. where " late-cancel notice"))
      (when (= outcome :raised)
        (assert (string.find env.raised "injected rebuild failure" 1 true)
                (.. where " raised " env.raised)))
      (retry! env action last where))
    action))

(fn traces [finally main steps]
  (testing.quint-traces {:cwd "spec/core/reload"
                         :model "command.qnt"
                         : main
                         :init :start
                         :mbt true
                         :samples 1
                         :samples-env false
                         :max-steps 20
                         :runs (icollect [_ s (ipairs steps)] {:step s})}
                        finally))

(fn case-names []
  (doto (icollect [name (pairs CASES)] name)
    (table.sort)))

(fn fails? [f]
  (let [(ok? err) (pcall f)]
    (values (not ok?) (tostring err))))

(describe "/reload command refinement #slow #spec"
          (fn []
            (it "runs every command.qnt scenario through the real /reload as the model does"
                (fn []
                  (let [env (install! finally)
                        names (case-names)
                        paths (traces finally
                                      (if corrupt? :commandBefore :command)
                                      names)
                        seen {}]
                    (assert.are.equal (length names) (length paths))
                    (each [_ path (ipairs paths)]
                      (let [action (replay env path (. EXT-VARIANTS 1))]
                        (tset seen action true)
                        ;; Both shapes of the code's extension error.
                        (when (= :exec (. CASES action :ext))
                          (for [i 2 (length EXT-VARIANTS)]
                            (replay env path (. EXT-VARIANTS i))))))
                    (each [_ name (ipairs names)]
                      (assert (. seen name) (.. "missing scenario " name))))))
            (it "catches a wrong model and a corrupted state (negative controls)"
                (fn []
                  (let [env (install! finally)
                        before (traces finally :commandBefore
                                       [:cancelPreRecover
                                        :cancelAfterCore
                                        :cancelAfterExt])
                        [fail-first] (traces finally :command [:failFirst])]
                    ;; model.qnt's `before` instance: cancel honored after
                    ;; recover! and after the swaps. The code does neither.
                    (assert.are.equal 3 (length before))
                    (each [_ path (ipairs before)]
                      (let [(caught? err) (fails? #(replay env path :module))]
                        (assert caught?
                                (.. path
                                    " replayed although the code does not cancel there"))
                        (assert (or (string.find err "job reached" 1 true)
                                    (string.find err "registries" 1 true))
                                err)))
                    ;; The current model with one state corrupted: the first
                    ;; module's failed swap claimed to have happened.
                    (let [(caught? err) (fails? #(replay env fail-first :module
                                                         (fn [states]
                                                           (each [_ st (ipairs states)]
                                                             (when (= CORE2
                                                                      (var-of st
                                                                              :pc))
                                                               (each [k (pairs st)]
                                                                 (when (string.find k
                                                                                    "::reload::c1$")
                                                                   (tset st k
                                                                         {"#bigint" "1"}))))))))]
                      (assert caught? "a corrupted c1 replayed")
                      (assert (string.find err "c1" 1 true) err)))))))

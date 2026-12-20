;; Drive the real /reload through random traces of the loader model
;; (model.qnt, instance `main`: two core modules, two owners of a helper and
;; an entry, any set of first-party owners, source edits at any time) and
;; compare every loader record with the model after each step the code can
;; pause at: module versions, fingerprints (as a version, missing or the
;; retry sentinel), core failure records, each owner module's registration,
;; owner status, holder, cancel request and outcome. After each trace the job
;; finishes and a clean /reload must leave a fresh start of the sources.
;;
;; Instrumentation (not behavior), as in ../../command_test.fnl: probe yields
;; around recover!, the core pass, the extension pass and the agent factory;
;; a compiler stub that reads and compiles the overlay sources in-process, as
;; the worker does, and gives a compiled output to the modules the trace runs
;; through the compiler; and a probe after the owner pass's observation in
;; clear-reload-modules!, where the model's stepPlan ends. The code does not
;; pause between some model steps (an owner's fast path, its register fn);
;; none of those steps reads a source, so the replay runs the code ahead to
;; the next pause, with the trace's later injections, and an edit the trace
;; makes in between lands with the same effect.
;; Traces come from the model's `step` and from conform.qnt's `quietStep`,
;; whose reloads mostly finish. conform.qnt's `scenarios` add one trace per
;; named scenario (helper edit, failed owner beside a committed one, clean
;; retry, edit during a reload) with checks of shallow rollback and the
;; recorded mix, and two seeded loader faults (a stale fingerprint, a lost
;; registration) must fail at the step they corrupt; FEN_SPEC_LOADER_SEED
;; replays one unguarded. --negative (FEN_SPEC_CONFORM_CORRUPT=1) replays
;; traces of a model whose failed owner keeps its swapped modules.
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
(local negative? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

;; ---- the model instance ----

(local IDLE 0)
(local PRE 1)
(local REC 2)
(local START 3)
(local CORE1 4)
(local AFTERCORE 6)
(local EXT 7)
(local AFTEREXT 8)
(local REBUILD 9)
(local DONE 10)
(local PLAN 0)
(local MODS 1)
(local NONE -1)
(local SENT 2)
(local NC 2)
(local NO 2)
(local NM 2)

(fn omod [o i] (+ NC (* o NM) i))

(local ALL (fcollect [m 0 (- (+ NC (* NO NM)) 1)]
             m))

(fn module-name [m]
  (if (< m NC)
      (.. :fen.spec.loaderconf.c m)
      (let [o (// (- m NC) NM)
            i (% (- m NC) NM)]
        (.. :fen.spec.loaderconf.o o (if (= i (- NM 1)) :e (.. :h i))))))

(fn owner-name [o] (.. :spec-loaderconf-o o))
(fn command-name [o i] (.. :spec-loaderconf-o o "-" i))

(local SESSIONS-MOD :fen.spec.loaderconf.sessions)
(local SESSIONS-NAME :sessions)
(local PROBE {:probe :loader-conform-test})

;; ---- ITF ----

(fn itf [x]
  (if (not= (type x) :table) x (. x "#bigint") (tonumber (. x "#bigint"))
      (. x "#map") (collect [_ [k v] (ipairs (. x "#map"))]
                    (itf k)
                    (itf v)) (. x "#set")
      (collect [_ v (ipairs (. x "#set"))]
        (itf v)
        true) (. x "#tup") (icollect [_ v (ipairs (. x "#tup"))]
                                  (itf v))
      (collect [k v (pairs x)] k (itf v))))

;; conform.qnt's scenarios wrap edit and request.
(local ACTION-ALIASES {:flip :edit :req :request})

(fn decode-state [raw]
  "The model's variables by name, the action taken and its nondet picks."
  (let [action (. raw "mbt::actionTaken")
        st {:action (or (. ACTION-ALIASES action) action) :picks {}}]
    (each [k v (pairs raw)]
      (let [name (string.match k "::([^:]+)$")]
        (when (and name (not (string.find k "^mbt::")))
          (tset st name (itf v)))))
    (each [k v (pairs (or (. raw "mbt::nondetPicks") {}))]
      (when (= v.tag :Some)
        (tset st.picks k (itf v.value))))
    st))

;; ---- temporary modules ----

(fn plain-source [m v]
  ;; Each run of the body counts itself outside its table, a side effect a
  ;; shallow rollback does not undo.
  (.. "(local runs _G.FEN_SPEC_LOADERCONF_RUNS)\n" "(tset runs " m
      " (+ 1 (or (. runs " m ") 0)))\n" "(when (. _G.FEN_SPEC_LOADERCONF_FAIL "
      m ")\n" "  (error \"injected failure " m "\"))\n" "{:version " v "}\n"))

(fn entry-source [o v]
  ;; The register fn resolves its helper at call time and registers one
  ;; command per owner module, carrying the version it was registered
  ;; against; an injected register failure comes after both registrations.
  (let [m (omod o (- NM 1))]
    (.. "(local fail _G.FEN_SPEC_LOADERCONF_FAIL)\n" "(when (. fail " m ")\n"
        "  (error \"injected failure " m "\"))\n" "(local M {:version " v "})\n"
        "(fn M.register [api]\n"
        (table.concat (fcollect [i 0 (- NM 2)]
                        (.. "  (let [h (require "
                            (fennel.view (module-name (omod o i))) ")]\n"
                            "    (api.register :command {:name "
                            (fennel.view (command-name o i))
                            " :version h.version :handler (fn [] h.version)}))\n")))
        "  (api.register :command {:name "
        (fennel.view (command-name o (- NM 1)))
        " :version M.version :handler (fn [] M.version)})\n" "  (when (. fail "
        (fennel.view (.. :reg o)) ")\n"
        "    (error \"injected register failure\")))\n" "M\n")))

(fn source [m v]
  (if (and (>= m NC) (= (% (- m NC) NM) (- NM 1)))
      (entry-source (// (- m NC) NM) v)
      (plain-source m v)))

(local sessions-source
       (.. "(local session (require :fen.extensions.sessions.commands.session))\n"
           "{:register (fn [api] (session.register (_G.FEN_SPEC_LOADERCONF_API api)))}\n"))

(fn read-file [path]
  (let [f (assert (io.open path :rb))
        text (f:read "*a")]
    (f:close)
    text))

(fn loader-discover []
  "The discover module table the loader calls through (its upvalue)."
  (var found nil)
  (var i 1)
  (while (not found)
    (let [(name value) (debug.getupvalue loader.load! i)]
      (assert name "loader.load! has no discover upvalue")
      (when (= name :discover) (set found value))
      (set i (+ i 1))))
  found)

(fn probe! [env pos]
  "Suspend the reload job's coroutine at a model step boundary."
  (set env.pos pos)
  (coroutine.yield PROBE))

(fn install! [finally]
  (let [dir (testing.make-tmpdir)
        files (collect [_ m (ipairs ALL)]
                m
                (let [(rel) (string.gsub (module-name m) "%." "/")]
                  (.. dir "/" rel ".fnl")))
        by-name (collect [_ m (ipairs ALL)] (module-name m) m)
        sessions-file (.. dir "/fen/spec/loaderconf/sessions.fnl")
        discover (loader-discover)
        saved {:fennel-path fennel.path
               :reloadable lifecycle.core-reloadable?
               :fingerprint checksum.module-fingerprint
               :compile compiler.compile!
               :recover recovery.recover!
               :discover discover.discover
               :clear reload.clear-reload-modules!
               :change-summary reload.change-summary
               :fps state.reload-fingerprints
               :failures state.reload-core-failures}
        env {: dir : files : by-name :fail {} :first {} :via {} :runs {}}]
    (finally (fn []
               (set fennel.path saved.fennel-path)
               (set lifecycle.core-reloadable? saved.reloadable)
               (set checksum.module-fingerprint saved.fingerprint)
               (set compiler.compile! saved.compile)
               (set recovery.recover! saved.recover)
               (set discover.discover saved.discover)
               (set reload.clear-reload-modules! saved.clear)
               (set reload.change-summary saved.change-summary)
               (set state.reload-fingerprints saved.fps)
               (set state.reload-core-failures saved.failures)
               (set _G.FEN_SPEC_LOADERCONF_FAIL nil)
               (set _G.FEN_SPEC_LOADERCONF_RUNS nil)
               (set _G.FEN_SPEC_LOADERCONF_API nil)
               (each [_ m (ipairs ALL)]
                 (tset package.loaded (module-name m) nil))
               (tset package.loaded SESSIONS-MOD nil)
               (tasks.reset!)
               (test-api.reset!)
               (testing.rmtree dir)))
    (set fennel.path (.. dir "/?.fnl;" fennel.path))
    (set _G.FEN_SPEC_LOADERCONF_FAIL env.fail)
    (set _G.FEN_SPEC_LOADERCONF_RUNS env.runs)
    (set _G.FEN_SPEC_LOADERCONF_API
         (fn [real]
           (setmetatable {:emit (fn [ev]
                                  (table.insert env.events ev)
                                  (real.emit ev))}
                         {:__index real})))
    (testing.write-file sessions-file sessions-source)
    (set lifecycle.core-reloadable?
         #(let [m (. by-name $1)] (and (not= m nil) (< m NC))))
    (set checksum.module-fingerprint
         #(let [m (. by-name $1)
                file (if (= $1 SESSIONS-MOD) sessions-file (. files m))]
            (when file (default-checksum.file-fingerprint file))))
    (set discover.discover (fn [_paths _yield]
                             (let [specs [{:name SESSIONS-NAME
                                           :source :user
                                           :explicit? true
                                           :first-party? true
                                           :dir dir
                                           :manifest {:name SESSIONS-NAME
                                                      :entry-module SESSIONS-MOD}}]]
                               (for [o 0 (- NO 1)]
                                 (let [first? (= true (. env.first o))]
                                   (table.insert specs
                                                 {:name (owner-name o)
                                                  :source (if first?
                                                              :first-party
                                                              :user)
                                                  :explicit? true
                                                  :first-party? first?
                                                  :dir dir
                                                  :manifest {:name (owner-name o)
                                                             :entry-module (module-name (omod o
                                                                                              (- NM
                                                                                                 1)))
                                                             :reload-modules (fcollect [i 0 (- NM
                                                                                               1)]
                                                                               (module-name (omod o
                                                                                                  i)))}})))
                               specs)))
    (set recovery.recover! (fn [scope]
                             (probe! env :rec)
                             (saved.recover scope)))
    ;; The worker reads each candidate and compiles it; the stub does the
    ;; same in-process, for the modules the trace runs compiled.
    (set compiler.compile!
         (fn [_candidates _yield]
           (probe! env :compile)
           (if env.compile-fail?
               {:status :failed :error "injected compile failure"}
               (not env.compile?)
               {:status :ok :outputs {} :duration-ms 0}
               (let [outputs {}]
                 (for [m 0 (- NC 1)]
                   (let [path (. files m)
                         text (read-file path)]
                     (when (. env.via m)
                       (tset outputs (module-name m)
                             {:module (module-name m)
                              : path
                              :lua (fennel.compileString text {:filename path})
                              :source text}))))
                 (probe! env :compiled)
                 {:status :ok : outputs :duration-ms 0}))))
    ;; The owner pass observes its modules in clear-reload-modules!; pause
    ;; right after that observation, before any module runs.
    (set reload.clear-reload-modules!
         (fn [manifest fallback ?yield ?opts]
           (set env.planning manifest.name)
           (let [(summary err) (saved.clear manifest fallback ?yield ?opts)]
             (values summary err))))
    (set reload.change-summary (fn [mods]
                                 (let [summary (saved.change-summary mods)
                                       owner env.planning]
                                   (set env.planning nil)
                                   (when owner
                                     (probe! env (.. "plan:" owner)))
                                   summary)))
    env))

(fn seed! [env p]
  "A seeded loader fault for the negative controls, applied once at the
   extension pass's yield right after the faulty commit: a stale fingerprint
   puts back the module's fingerprint from before the request; a lost
   registration drops the owner's helper command."
  (let [seed env.seed]
    (when (and seed (not seed.applied?))
      (case seed.kind
        :stale-fingerprint (when (and (= p.phase :extension-module)
                                      (= p.module (module-name seed.module)))
                             (let [key (.. "module:" (module-name seed.module))]
                               (tset state.reload-fingerprints key
                                     (. env.fps-before key))
                               (set seed.applied? true)))
        :lost-registration
        (when (and (= p.phase :extension) (= p.name (owner-name seed.owner)))
          (tset state.commands-extra (command-name seed.owner 0) nil)
          (set seed.applied? true))
        _ (error (.. "unknown seed " (tostring seed.kind)))))))

(fn run-state [env]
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
                                   (seed! env p)
                                   (set env.pos
                                        (.. "ext:" (tostring p.phase) ":"
                                            (tostring (or p.module p.name))))
                                   (inner p)))
                            (let [r (loader.load! opts m)]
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
  (each [k (pairs env.via)] (tset env.via k nil))
  (set env.compile? false)
  (set env.compile-fail? false)
  (set env.raise-rebuild? false))

(fn write-version! [env m v]
  (testing.write-file (. env.files m) (source m v)))

(fn reset! [env st]
  "Fresh scheduler and registries, every module at its initial version,
   loaded, committed and registered."
  (tasks.reset!)
  (test-api.reset!)
  (set state.reload-fingerprints {})
  (set state.reload-core-failures {})
  (clear-injections! env)
  (each [k (pairs env.first)] (tset env.first k nil))
  (each [o (pairs st.first)] (tset env.first o true))
  (each [_ m (ipairs ALL)]
    (write-version! env m (. st.disk m))
    (tset package.loaded (module-name m) nil))
  (tset package.loaded SESSIONS-MOD nil)
  (each [k (pairs env.runs)] (tset env.runs k nil))
  (set env.seed nil)
  (set env.events [])
  (set env.tables (fcollect [m 0 (- NC 1)] (require (module-name m))))
  (reload.snapshot-core!)
  (loader.load! {} {:interactive? true})
  (set env.otables
       (collect [_ m (ipairs ALL)]
         (when (>= m NC)
           (values m (. package.loaded (module-name m))))))
  (assert (. state.commands-extra :reload) "/reload not registered")
  (set env.state (run-state env))
  (set env.co nil)
  (set env.hid nil)
  (set env.pos nil)
  (set env.raised nil)
  (set env.planning nil))

;; ---- what the code shows ----

(fn module-version [m]
  (let [v (. package.loaded (module-name m))]
    (when (= (type v) :table) v.version)))

(fn fp-version [m]
  (let [fp (. (or state.reload-fingerprints {}) (.. "module:" (module-name m)))]
    (if (= fp nil) NONE
        (= fp reload.RETRY-FINGERPRINT) SENT
        (= fp (source m 0)) 0
        (= fp (source m 1)) 1
        (error (.. (module-name m) ": unknown fingerprint " (tostring fp))))))

(fn reg-version [m]
  (let [o (// (- m NC) NM)
        i (% (- m NC) NM)]
    (or (?. state.commands-extra (command-name o i) :version) NONE)))

(fn summary-text [env]
  (var text nil)
  (each [_ ev (ipairs env.events)]
    (when (and (= ev.type :assistant-text)
               (string.find (.. "\n" ev.text) "\n/reload"))
      (set text ev.text)))
  text)

(fn observed-outcome [env]
  (let [text (summary-text env)
        cancelled? (accumulate [c false _ ev (ipairs env.events)]
                     (or c (= ev.type :cancelled)))]
    (if (not env.co) ""
        env.raised :raised
        cancelled? :cancelled
        (not text) ""
        (string.find (.. "\n" text) "\n/reload %(errors%)") :failed
        :ok)))

(fn owner-status [o]
  (?. state.extensions (owner-name o) :status))

(fn owner-reached? [st o]
  "Whether this reload's extension pass has reached owner o."
  (or (> st.pc EXT) (and (= st.pc EXT) (<= o st.oi)) (= st.pc IDLE)))

(fn check! [env st where]
  (let [h (tasks.holder)]
    (assert.are.equal st.holder (= h.kind :exclusive) (.. where " holder"))
    (assert.are.equal st.cancelReq
                      (and (not= nil env.hid) (tasks.cancel-requested? env.hid))
                      (.. where " cancelReq"))
    (assert.are.equal st.outcome (observed-outcome env)
                      (.. where " outcome (" (tostring env.raised) ")"))
    (for [m 0 (- NC 1)]
      (assert.are.equal (. env.tables (+ m 1))
                        (. package.loaded (module-name m))
                        (.. where " identity " m))
      (assert.are.equal (. st.coreFail m)
                        (not= nil
                              (. state.reload-core-failures (module-name m)))
                        (.. where " coreFail " m)))
    (each [_ m (ipairs ALL)]
      (when (>= m NC)
        (assert.are.equal (. env.otables m) (. package.loaded (module-name m))
                          (.. where " identity " m)))
      (assert.are.equal (. st.loaded m) (module-version m)
                        (.. where " loaded " m))
      (assert.are.equal (. st.fp m) (fp-version m) (.. where " fp " m))
      (when (>= m NC)
        (assert.are.equal (. st.regs m) (reg-version m) (.. where " regs " m))))
    (for [o 0 (- NO 1)]
      (let [status (owner-status o)]
        ;; Recovery empties the owner records; the model keeps the old
        ;; status until the owner records again.
        (if (= status nil)
            (assert (and st.recover
                         (not (and (owner-reached? st o) (not= st.pc EXT))))
                    (.. where " owner " o " has no record"))
            (assert.are.equal (. st.ostat o) status (.. where " ostat " o)))))))

;; ---- where the code pauses ----

(fn expected-positions [states]
  "The code position of every model state, or false inside a step the code
   does not pause in."
  (var start nil)
  (icollect [i st (ipairs states)]
    (do
      (when (= st.action :stepPlan) (set start st.mi))
      (if (= st.pc IDLE) :dead (= st.pc PRE) :pre (= st.pc REC)
          (if st.recover :rec :core-enter) (= st.pc START) :core-enter
          (= st.pc CORE1) (if (> st.ci 0) (.. "core:" (module-name (- st.ci 1)))
                             st.srcRead :compiled
                             :compile)
          (= st.pc AFTERCORE) :core-exit (= st.pc EXT)
          (if (= st.osub PLAN)
              (if (= st.oi 0) :ext-enter
                  (.. "ext:extension:" (owner-name (- st.oi 1))))
              (and (= st.osub MODS) st.snapTaken)
              (if (= st.mi start) (.. "plan:" (owner-name st.oi))
                  (.. "ext:extension-module:"
                      (module-name (omod st.oi (- st.mi 1)))))
              false) (= st.pc AFTEREXT) :ext-exit (= st.pc REBUILD)
          :rebuild (= st.pc DONE) :done (error (.. "unknown pc " st.pc))))))

(fn at? [env pos]
  (if (= pos :pre) (or (= env.pos :dispatched) (= env.pos :start-yield))
      (= env.pos pos)))

(fn internal? [env pos target]
  "Pauses inside one replayed segment: the stand-in sessions owner, the
   rebuild's own yields, a reload-start yield, and core-pass yields that end
   in :core-exit (the last module's, or every one on the skip path)."
  (or (= pos :start-yield) (= pos :tui-exit) (= pos :providers)
      (= pos (.. "plan:" SESSIONS-NAME))
      (= pos (.. "ext:extension:" SESSIONS-NAME))
      (= pos (.. "ext:extension-module:" SESSIONS-MOD))
      (and (= target :core-exit) (= (string.sub pos 1 5) "core:")
           (or env.skip? (= pos (.. "core:" (module-name (- NC 1))))))))

(fn resume-one! [env where]
  (let [before env.pos
        (ok? v) (coroutine.resume env.co)]
    (if (not ok?) (do
                    (set env.raised (tostring v))
                    (set env.pos :dead))
        (= :dead (coroutine.status env.co)) (set env.pos :dead)
        (not= v PROBE) (if (= before :dispatched) (set env.pos :start-yield)
                           (= before env.pos)
                           (error (.. where ": unlabelled yield after "
                                      (tostring before))))))
  env.pos)

(fn drive-to! [env target where]
  (var guard 0)
  (while (not (at? env target))
    (set guard (+ guard 1))
    (assert (< guard 60) (.. where ": job never reached " target))
    (assert (not= env.pos :dead)
            (.. where ": job ended (" (tostring env.raised) ") before " target))
    (let [pos (resume-one! env where)]
      (assert (or (at? env target) (internal? env pos target))
              (.. where ": job reached " pos " on the way to " target)))))

;; ---- injections ----

(fn newly-failed? [prev st]
  (and (= true (. st.ownerFailed prev.oi))
       (not= true (. prev.ownerFailed prev.oi))))

(fn compiled-modules [states i]
  "The core modules this pass runs compiled: the picks of its later steps."
  (let [via {}]
    (var j (+ i 1))
    (while (and (<= j (length states)) (= (. states j :pc) CORE1)
                (not= (. states j :action) :request))
      (let [st (. states j)
            prev (. states (- j 1))]
        (when (or (= st.action :stepCoreOk) (= st.action :stepCoreFail))
          (tset via prev.ci st.picks.v)))
      (set j (+ j 1)))
    ;; The last module's step leaves CORE1.
    (let [st (. states j)
          prev (. states (- j 1))]
      (when (and st (or (= st.action :stepCoreOk) (= st.action :stepCoreFail)))
        (tset via prev.ci st.picks.v)))
    via))

(fn inject! [env states i]
  "Set what transition i (states[i-1] -> states[i]) injects."
  (let [st (. states i)
        prev (. states (- i 1))
        a st.action]
    (case a
      :stepCompile (do
                     (set env.compile? true)
                     (each [m v (pairs (compiled-modules states i))]
                       (tset env.via m v)))
      :stepCompileFail (set env.compile-fail? true)
      :stepCoreSkip (set env.skip? true)
      :stepCoreFail (tset env.fail prev.ci true)
      :stepMod (when (newly-failed? prev st)
                 (tset env.fail (omod prev.oi prev.mi) true))
      :stepRegister (when (newly-failed? prev st)
                      (tset env.fail (.. :reg prev.oi) true))
      :stepRebuild (when (= st.outcome :raised)
                     (set env.raise-rebuild? true)))))

(local STEP-NOT-DRIVEN {:edit true :request true :cancel true})

;; ---- replay ----

(fn request! [env st where]
  (set env.state.busy? false)
  (set env.state.turn nil)
  (set env.events [])
  (set env.raised nil)
  (command-registry.dispatch (.. "/reload" (if st.force " --all" "")
                                 (if st.recover " --recover registries" ""))
                             env.state)
  (assert.is_true env.state.busy? (.. where " busy"))
  (set env.co env.state.turn)
  (set env.fps-before (collect [k v (pairs (or state.reload-fingerprints {}))]
                        k
                        v))
  (assert.are.equal :suspended (coroutine.status env.co) where)
  (set env.hid (. (tasks.holder) :hid))
  (set env.pos :dispatched))

(fn finish! [env where]
  "Run a job the trace left unfinished to its end without injections."
  (clear-injections! env)
  (var guard 0)
  (while (and env.co (not= env.pos :dead))
    (set guard (+ guard 1))
    (assert (< guard 80) (.. where " never finished"))
    (resume-one! env where)))

(fn converges! [env where]
  "A clean /reload without edits leaves a fresh start of the sources."
  (finish! env where)
  (request! env {:force false :recover false} (.. where " clean"))
  (finish! env (.. where " clean"))
  (assert.is_nil env.raised (.. where " clean reload raised"))
  (assert.are.equal :ok (observed-outcome env) (.. where " clean outcome"))
  (assert.are.equal :none (. (tasks.holder) :kind) (.. where " clean holder"))
  (each [_ m (ipairs ALL)]
    (let [disk (if (= (read-file (. env.files m)) (source m 0)) 0 1)]
      (assert.are.equal disk (module-version m) (.. where " clean loaded " m))
      (assert.are.equal disk (fp-version m) (.. where " clean fp " m))
      (when (>= m NC)
        (assert.are.equal disk (reg-version m) (.. where " clean regs " m)))))
  (for [o 0 (- NO 1)]
    (assert.are.equal :loaded (owner-status o) (.. where " clean ostat " o)))
  (assert.is_nil (next state.reload-core-failures) (.. where " clean record")))

;; ---- coverage ----

(local CASES [:core-run-compiled
              :core-run-required
              :compiled-source-changed
              :core-skip
              :core-failure
              :compile-failure
              :owner-fast-path
              :owner-module-pass
              :module-failure
              :register-failure
              :first-party-raise
              :third-party-failure
              :recovery
              :cancelled
              :rebuild-raise
              :done-ok
              :done-failed
              :edit-during-reload
              :retry-sentinel-committed])

(fn cases-of [prev st]
  "The coverage cases transition prev -> st exercises."
  (let [out []
        add #(table.insert out $1)
        a st.action]
    (when (or (= a :stepCoreOk) (= a :stepCoreFail))
      (add (if st.picks.v :core-run-compiled :core-run-required))
      (when (and st.picks.v (= a :stepCoreOk)
                 (not= (. st.src prev.ci) (. st.disk prev.ci)))
        (add :compiled-source-changed)))
    (case a
      :stepCoreSkip (add :core-skip)
      :stepCoreFail (add :core-failure)
      :stepCompileFail (add :compile-failure)
      :stepPlan (add (if st.snapTaken :owner-module-pass :owner-fast-path))
      :stepRecover (when st.recover (add :recovery))
      :stepCancelled (add :cancelled)
      :edit (when (not= st.pc IDLE) (add :edit-during-reload))
      :stepPassEnd (when (= st.outcome :raised) (add :first-party-raise))
      :stepRebuild (when (= st.outcome :raised) (add :rebuild-raise))
      :stepDone (add (if (= st.outcome :ok) :done-ok :done-failed)))
    (when (newly-failed? prev st)
      (add (if (= a :stepMod) :module-failure :register-failure))
      (when (not (. st.first prev.oi)) (add :third-party-failure)))
    (when (and (or (= a :stepCoreOk) (= a :stepMod))
               (accumulate [sent false _ m (ipairs ALL)]
                 (or sent (and (= SENT (. st.fp m)) (not= SENT (. prev.fp m))))))
      (add :retry-sentinel-committed))
    out))

(fn read-states [path]
  (icollect [_ raw (ipairs (. (json.decode (testing.read-file! path)) :states))]
    (decode-state raw)))

(fn replay [env path seen ?opts]
  "Replay one trace. ?opts: :tag names it in failures, :seed seeds a loader
   fault, :finish (fn [env states]) runs before the clean convergence."
  (let [opts (or ?opts {})
        states (read-states path)
        expected (expected-positions states)
        tag (or opts.tag (string.match path "[^/]*$"))]
    (reset! env (. states 1))
    (set env.seed opts.seed)
    (check! env (. states 1) (.. tag " step 0"))
    ;; The index of the state the code has run ahead to, if any.
    (var ahead nil)
    (for [i 2 (length states)]
      (let [st (. states i)
            prev (. states (- i 1))
            where (string.format "%s step %d %s" tag (- i 1) st.action)]
        (each [_ c (ipairs (cases-of prev st))]
          (tset seen c true))
        (case st.action
          :edit (write-version! env st.picks.m st.picks.v)
          :request (request! env st where)
          :cancel (assert.is_true (tasks.cancel-current!) where)
          _ (when (not (and ahead (<= i ahead)))
              (set env.skip? false)
              (inject! env states i)
              (if (. expected i)
                  (drive-to! env (. expected i) where)
                  ;; Run ahead to the next pause, with the injections of the
                  ;; steps on the way.
                  (do
                    (var j (+ i 1))
                    (while (and (<= j (length states)) (not (. expected j)))
                      (when (not (. STEP-NOT-DRIVEN (. states j :action)))
                        (inject! env states j))
                      (set j (+ j 1)))
                    (when (<= j (length states))
                      (when (not (. STEP-NOT-DRIVEN (. states j :action)))
                        (inject! env states j))
                      (drive-to! env (. expected j) where)
                      (set ahead j))))
              (clear-injections! env)))
        (when (and (. expected i) (not (and ahead (< i ahead))))
          (check! env st where))))
    (when opts.finish (opts.finish env states))
    (converges! env (.. tag " end"))))

(fn model-dir [finally]
  "The loader model's directory, or for --negative a copy whose failed owner
   keeps its swapped modules."
  (if (not negative?)
      "spec/core/reload/proofs/loader"
      (let [dir (testing.make-tmpdir)
            loader-dir (.. dir "/reload/proofs/loader")
            text (read-file "spec/core/reload/proofs/loader/model.qnt")
            (mutated n) (string.gsub text
                                     "if %(snapTaken and mine%.contains%(m%)%) snapLoaded%.get%(m%) else loaded%.get%(m%)"
                                     "loaded.get(m)")]
        (assert (= n 1) "negative mutation did not apply")
        (finally #(testing.rmtree dir))
        (os.execute (.. "mkdir -p " (testing.shellquote loader-dir)))
        (testing.write-file (.. dir "/reload/model.qnt")
                            (read-file "spec/core/reload/model.qnt"))
        (testing.write-file (.. loader-dir "/model.qnt") mutated)
        (testing.write-file (.. loader-dir "/conform.qnt")
                            (read-file "spec/core/reload/proofs/loader/conform.qnt"))
        loader-dir)))

;; ---- named scenarios and seeded faults ----

(local H0 (omod 0 0))
(local H1 (omod 1 0))

(fn first-reload-end [states]
  "The model state after the first reload's last step."
  (var found nil)
  (each [i st (ipairs states) &until found]
    (when (and (> i 1) (= st.pc IDLE) (not= st.outcome ""))
      (set found st)))
  found)

(fn all-fresh? [st]
  (accumulate [ok true _ m (ipairs ALL)]
    (and ok (= (. st.loaded m) (. st.disk m)))))

;; Each scenario of conform.qnt's `scenarios` module, with what its trace
;; must show beyond the step-by-step comparison: the model side keeps the
;; scenario from going vacuous, the code side checks what the model cannot
;; express (a module body's side effects outside its table).
(local SCENARIOS
       [{:name :helperEdit
         :finish (fn [env states]
                   (let [s0 (. states 1)
                         st (. states (length states))]
                     (assert.are.equal :ok st.outcome)
                     (assert (not= (. s0.regs H0) (. st.regs H0))
                             "owner 0 re-registered against its new helper")
                     (assert.are.equal 2 (. env.runs H0)
                                       "owner 0's helper re-ran")
                     (assert.are.equal 1 (. env.runs H1)
                                       "owner 1 took the fast path")))}
        {:name :mixedOwners
         :finish (fn [env states]
                   (let [s0 (. states 1)
                         st (. states (length states))]
                     ;; A recorded mix, not a global rollback.
                     (assert.are.equal :failed st.outcome)
                     (assert.are.equal :stale (. st.ostat 0))
                     (assert.are.equal :loaded (. st.ostat 1))
                     (assert (not= (. st.disk H0) (. st.loaded H0))
                             "owner 0's helper rolled back")
                     (assert.are.equal (. s0.loaded H0) (. st.loaded H0))
                     (assert.are.equal (. s0.regs H0) (. st.regs H0))
                     (assert.are.equal (. st.disk H1) (. st.loaded H1))
                     (assert (not= (. s0.loaded H1) (. st.loaded H1))
                             "owner 1 committed its new helper")
                     (assert.are.equal (. st.disk H1) (. st.regs H1))
                     ;; Shallow: the table and its fields are back, the
                     ;; failed attempt's body ran and its side effect stays.
                     (assert.are.equal (. env.otables H0)
                                       (. package.loaded (module-name H0)))
                     (assert.are.equal (. s0.loaded H0) (module-version H0))
                     (assert.are.equal 2 (. env.runs H0)
                                       "the failed attempt ran owner 0's helper")))}
        {:name :cleanRetry
         :finish (fn [env states]
                   (let [mid (first-reload-end states)
                         st (. states (length states))]
                     (assert.are.equal :failed mid.outcome)
                     (assert.are.equal :ok st.outcome)
                     (assert (all-fresh? st) "retry left a fresh start")
                     (assert.are.equal :loaded (. st.ostat 0))
                     (assert.are.equal 3 (. env.runs H0)
                                       "the retry re-ran owner 0's helper")))}
        {:name :editDuringReload
         :finish (fn [_env states]
                   (let [mid (first-reload-end states)
                         st (. states (length states))]
                     (assert.are.equal :ok mid.outcome)
                     (assert.are.equal SENT (. mid.fp H1)
                                       "the edited helper kept the sentinel")
                     (assert.are.equal (. mid.disk H1) (. mid.loaded H1))
                     (assert.are.equal :ok st.outcome)
                     (assert.are.equal (. st.disk H1) (. st.fp H1)
                                       "the retry committed its fingerprint")))}])

;; Seeded loader faults on the helperEdit trace. Each must fail the replay at
;; the step it corrupts, named by the model step and the record compared.
(local SEEDS {:stale-fingerprint {:seed {:kind :stale-fingerprint :module H0}
                                  :field (.. " fp " H0)
                                  :at (fn [prev st]
                                        (and (= st.action :stepMod)
                                             (= prev.oi 0) (= prev.mi 0)))}
              :lost-registration {:seed {:kind :lost-registration :owner 0}
                                  :field (.. " regs " H0)
                                  :at (fn [prev st]
                                        (and (= st.action :stepRegister)
                                             (= prev.oi 0)))}})

(local SEED-NAMES [:stale-fingerprint :lost-registration])

(local seed-env (os.getenv :FEN_SPEC_LOADER_SEED))

(fn scenario-traces [finally names]
  "One trace per named scenario, by name."
  (let [paths (testing.quint-traces {:cwd (model-dir finally)
                                     :model "conform.qnt"
                                     :main :scenarios
                                     :init :start
                                     :mbt true
                                     :samples 1
                                     :samples-env false
                                     :max-steps 80
                                     :runs (icollect [_ n (ipairs names)]
                                             {:step n})}
                                    finally)
        by-name {}]
    (each [_ path (ipairs paths)]
      (let [i (tonumber (string.match path "run(%d+)_[^/]*$"))]
        (assert (and i (. names i)) (.. "unexpected trace " path))
        (tset by-name (. names i) path)))
    (each [_ n (ipairs names)]
      (assert (. by-name n) (.. "no trace for " n)))
    by-name))

(fn first-divergent-where [path at]
  "The replay's name for the first step `at` matches."
  (let [states (read-states path)]
    (var found nil)
    (for [i 2 (length states) &until found]
      (let [st (. states i)]
        (when (at (. states (- i 1)) st)
          (set found (string.format "helperEdit step %d %s" (- i 1) st.action)))))
    (assert found "the seeded step is not in the trace")
    found))

(fn seed-of [name]
  (let [s (. SEEDS name)]
    (assert s (.. "unknown FEN_SPEC_LOADER_SEED " name))
    (collect [k v (pairs s.seed)] k v)))

(fn replay-random [finally]
  (let [env (install! finally)
        seen {}
        paths (testing.quint-traces {:cwd (model-dir finally)
                                     :init :init
                                     :mbt true
                                     :samples 40
                                     :max-steps 80
                                     :runs [{:model "model.qnt"
                                             :main :main
                                             :step :step}
                                            {:model "conform.qnt"
                                             :main :conform
                                             :step :quietStep}]}
                                    finally)]
    (each [_ path (ipairs paths)]
      (replay env path seen))
    (each [_ c (ipairs CASES)]
      (assert (. seen c) (.. "no trace exercised " c)))))

(fn replay-scenarios [finally]
  (let [env (install! finally)
        names (icollect [_ sc (ipairs SCENARIOS)] sc.name)
        paths (scenario-traces finally names)]
    (each [_ sc (ipairs SCENARIOS)]
      (replay env (. paths sc.name) {} {:tag sc.name :finish sc.finish}))))

(fn reject-seeds [finally]
  (let [env (install! finally)
        path (. (scenario-traces finally [:helperEdit]) :helperEdit)]
    (each [_ name (ipairs SEED-NAMES)]
      (let [where (first-divergent-where path (. SEEDS name :at))
            seed (seed-of name)
            (ok? err) (pcall replay env path {} {:tag :helperEdit : seed})
            err (tostring err)]
        (assert seed.applied? (.. name ": the seed never applied"))
        (assert (not ok?) (.. name ": the seeded replay passed"))
        (assert (string.find err (.. where (. SEEDS name :field)) 1 true)
                (.. name ": expected a failure at " where (. SEEDS name :field)
                    ", got: " err))))))

(fn cleanups [f]
  "Run (f finally*), where finally* stacks cleanups: busted keeps only the
   last fn given to `finally`, and install!, model-dir and quint-traces each
   register one. They run in reverse order."
  (let [fns []]
    (finally #(for [i (length fns) 1 -1] ((. fns i))))
    (f #(table.insert fns $1))))

(describe "/reload loader model conformance #slow #spec"
          (fn []
            (if seed-env
                ;; FEN_SPEC_LOADER_SEED=<seed> reproduces a negative control
                ;; unguarded: the replay must fail at the seeded step.
                (it (.. "replays helperEdit with the seeded " seed-env)
                    (fn []
                      (cleanups (fn [finally]
                                  (let [env (install! finally)
                                        path (. (scenario-traces finally
                                                                 [:helperEdit])
                                                :helperEdit)]
                                    (replay env path {}
                                            {:tag :helperEdit
                                             :seed (seed-of seed-env)}))))))
                (do
                  (it "replays random loader-model traces through the real /reload"
                      #(cleanups replay-random))
                  (it "replays the named loader scenarios through the real /reload"
                      #(cleanups replay-scenarios))
                  (it "rejects a seeded stale fingerprint and a lost registration at the step they corrupt"
                      #(cleanups reject-seeds))))))

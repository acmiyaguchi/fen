;; Macro freshness through the real core reload pass (#726), on both of its
;; paths: the one-shot compiler worker and the in-process require fallback.
;;
;; A disposable consumer imports two macros: `base` expands to a literal in
;; the macro module, and `answer` to a value from a helper the macro module
;; requires at compile time. After each reload the installed module must match
;; a fresh process compiling the same files.
;;
;; The worker is `fen eval` from $FEN_BIN when set (the packaged binary, whose
;; launcher puts FEN_DEV_PATH on Fennel's macro path); otherwise a stand-in
;; that runs the same worker code under the fennel CLI with that macro path.
;; The fallback is the same pass when no fen executable is known; its
;; require goes through a copy of the launcher's dev-path searcher, which
;; compiles the source with the running Fennel and no compile cache.
(local fennel (require :fennel))
(local testing (require :fen.testing))
(local state (require :fen.core.extensions.state))
(local binary (require :fen.core.binary))
(local process (require :fen.util.process))
(local macro-deps (require :fen.util.macro_deps))
(local compiler (require :fen.core.extensions.loader.compiler))
(local reload (require :fen.core.extensions.loader.reload))

(local CONSUMER
       "(import-macros {: answer : base} :mrmacros)\n{:answer (answer) :base (base)}\n")

(fn macros-source [base]
  (.. "(local helper (require :mrhelper))\n" "(fn answer [] (helper.value))\n"
      "(fn base [] " base ")\n" "{: answer : base}\n"))

(fn helper-source [value]
  (.. "{:value (fn [] " value ")}\n"))

(local STAND-IN "(local fennel (require :fennel))
(each [root (string.gmatch (or (os.getenv :FEN_DEV_PATH) \"\") \"[^:]+\")]
  (set fennel.macro-path (.. root \"/?.fnl;\" fennel.macro-path)))
(local code (. arg 2))
(set _G.arg (fcollect [i 3 (length arg)] (. arg i)))
((assert (load code)))
")

;; Run in a new process: no module or macro cache from this one.
(local FRESH "local m = require('fennel').dofile(arg[1])
io.write(tostring(m.base), ',', tostring(m.answer))")

(fn dev-path-searcher [dir]
  "fen.c's dev_path_fennel_searcher, for modules in `dir`: read the source,
   compileString it, load the chunk. The test runner's own Fennel searcher
   caches compiled Lua by macro fingerprint, which would hide a stale
   fennel.macro-loaded entry."
  (fn [name]
    (case (package.searchpath name (.. dir "/?.fnl"))
      file (let [f (assert (io.open file :rb))
                 src (f:read :*a)]
             (f:close)
             (values (assert (load (fennel.compile-string src {:filename file})
                                   (.. "@" file) :t)) file)))))

(fn forget-test-macros! []
  (each [_ name (ipairs [:mrmacros :mrhelper])]
    (tset fennel.macro-loaded name nil)))

(fn setup! [dir]
  (testing.write-file (.. dir "/mrconsumer.fnl") CONSUMER)
  (testing.write-file (.. dir "/mrmacros.fnl") (macros-source 10))
  (testing.write-file (.. dir "/mrhelper.fnl") (helper-source 1))
  (testing.write-file (.. dir "/fen-stand-in.fnl") STAND-IN)
  (testing.write-file (.. dir "/fen-stand-in")
                      (.. "#!/bin/sh\nexec fennel "
                          (testing.shellquote (.. dir "/fen-stand-in.fnl"))
                          " \"$@\"\n"))
  (os.execute (.. "chmod +x " (testing.shellquote (.. dir "/fen-stand-in")))))

(fn worker-bin [dir]
  (or (os.getenv :FEN_BIN) (.. dir "/fen-stand-in")))

(fn fresh [dir]
  "base,answer from a fresh process compiling the consumer."
  (let [cmd (.. (testing.shellquote (worker-bin dir)) " eval "
                (testing.shellquote FRESH) " "
                (testing.shellquote (.. dir "/mrconsumer.fnl")) " 2>&1")
        pipe (io.popen cmd :r)
        out (pipe:read :*a)]
    (pipe:close)
    out))

(fn installed []
  (let [m (. package.loaded :mrconsumer)]
    (.. (tostring m.base) "," (tostring m.answer))))

(fn fingerprint []
  (. state.reload-fingerprints :module:mrconsumer))

(each [_ mode (ipairs [:worker :fallback])]
  (describe (.. "loader.reload macro freshness: " mode)
            (fn []
              (var dir nil)
              (var saved nil)
              (var searcher nil)

              (fn reload! [?yield]
                (let [(n failures summary) (reload.reload-core! ?yield)
                      compile (. summary.diagnostics 1)]
                  ;; Tell the paths apart: the worker compiled the module, or
                  ;; there was no executable and require compiled it.
                  (when (> n 0)
                    (assert.are.equal (if (= mode :worker) :ok :unsupported)
                                      compile.status))
                  (values n failures summary)))

              (fn baseline! []
                (let [m (require :mrconsumer)
                      (n failures summary) (reload!)]
                  (assert.are.same [] failures)
                  (assert.are.equal 0 n)
                  (assert.are.equal 0 summary.changed)
                  (assert.are.equal "10,1" (installed))
                  m))

              (before_each (fn []
                             (set dir (testing.make-tmpdir))
                             (setup! dir)
                             (set saved
                                  {:path package.path
                                   :fennel-path fennel.path
                                   :macro-path fennel.macro-path
                                   :dev-path (os.getenv :FEN_DEV_PATH)
                                   :binary binary.path
                                   :core-modules reload.core-modules
                                   :compile compiler.compile!
                                   :source-current? compiler.source-current?
                                   :extend macro-deps.extend
                                   :forget! macro-deps.forget!
                                   :fingerprints state.reload-fingerprints
                                   :failures state.reload-core-failures})
                             (set package.path (.. dir "/?.lua;" package.path))
                             (set fennel.path (.. dir "/?.fnl;" fennel.path))
                             (set fennel.macro-path
                                  (.. dir "/?.fnl;" fennel.macro-path))
                             ;; The worker inherits FEN_DEV_PATH, and the
                             ;; consumer is a dev-overlay source on both paths.
                             (process.setenv! :FEN_DEV_PATH dir)
                             (set binary.path
                                  (if (= mode :worker)
                                      (let [bin (worker-bin dir)]
                                        (fn [] bin))
                                      (fn [] nil)))
                             (set searcher (dev-path-searcher dir))
                             (table.insert package.searchers 2 searcher)
                             (set reload.core-modules (fn [] [:mrconsumer]))
                             (set state.reload-fingerprints {})
                             (set state.reload-core-failures {})
                             (forget-test-macros!)))
              (after_each (fn []
                            (each [i f (ipairs package.searchers)]
                              (when (= f searcher)
                                (table.remove package.searchers i)))
                            (set package.path saved.path)
                            (set fennel.path saved.fennel-path)
                            (set fennel.macro-path saved.macro-path)
                            (process.setenv! :FEN_DEV_PATH saved.dev-path)
                            (set binary.path saved.binary)
                            (set reload.core-modules saved.core-modules)
                            (set compiler.compile! saved.compile)
                            (set compiler.source-current? saved.source-current?)
                            (set macro-deps.extend saved.extend)
                            (set macro-deps.forget! saved.forget!)
                            (set state.reload-fingerprints saved.fingerprints)
                            (set state.reload-core-failures saved.failures)
                            (tset package.loaded :mrconsumer nil)
                            (forget-test-macros!)
                            (testing.rmtree dir)))

              (fn edit! [name text]
                (testing.write-file (.. dir "/" name ".fnl") text))

              (fn assert-fresh! []
                (assert.are.equal (fresh dir) (installed)))

              (fn assert-quiet! []
                "The next reload has nothing to do."
                (let [(n failures summary) (reload!)]
                  (assert.are.same [] failures)
                  (assert.are.equal 0 summary.changed)
                  (assert.are.equal 0 n)))

              (it "does nothing when nothing changed"
                  (fn []
                    (baseline!)
                    (assert-fresh!)
                    (assert-quiet!)
                    (assert-fresh!)))
              (it "recompiles the consumer when only its macro module changed"
                  (fn []
                    (let [m (baseline!)]
                      (edit! :mrmacros (macros-source 20))
                      (let [(n failures summary) (reload!)]
                        (assert.are.same [] failures)
                        (assert.are.equal 1 summary.changed)
                        (assert.are.equal 1 n))
                      (assert.are.equal m (. package.loaded :mrconsumer))
                      (assert.are.equal "20,1" (installed))
                      (assert-fresh!)
                      (assert-quiet!))))
              (it "recompiles the consumer when only a compile-time helper changed"
                  (fn []
                    (baseline!)
                    (edit! :mrhelper (helper-source 2))
                    (let [(n failures summary) (reload!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 summary.changed)
                      (assert.are.equal 1 n))
                    (assert.are.equal "10,2" (installed))
                    (assert-fresh!)
                    (assert-quiet!)))
              (it "keeps the working module when expansion fails, then retries the repair"
                  (fn []
                    (baseline!)
                    ;; The macro module loads, then its expansion raises.
                    (edit! :mrmacros
                           (macros-source "(error \"broken base macro\")"))
                    (let [(n failures) (reload!)]
                      (assert.are.equal 0 n)
                      (assert.are.equal 1 (length failures))
                      (assert.truthy (string.find (. failures 1)
                                                  "broken base macro" 1 true)
                                     (. failures 1)))
                    (assert.are.equal "10,1" (installed))
                    ;; Revert to the exact baseline text: no fingerprint moved
                    ;; since the last commit, and the consumer is untouched.
                    (edit! :mrmacros (macros-source 10))
                    (let [(n failures) (reload!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 n))
                    (assert.are.equal "10,1" (installed))
                    (assert-fresh!)
                    (assert-quiet!)
                    ;; A real repair applies too.
                    (edit! :mrmacros
                           (macros-source "(error \"broken base macro\")"))
                    (reload!)
                    (edit! :mrmacros (macros-source 30))
                    (let [(n failures) (reload!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 n))
                    (assert.are.equal "30,1" (installed))
                    (assert-fresh!)
                    (assert-quiet!)))
              ;; Negative controls: each fix stubbed out reproduces the stale
              ;; expansion the tests above reject.
              (it "would miss a macro-only edit without the macro fingerprint fold"
                  (fn []
                    (set macro-deps.extend (fn [fp] fp))
                    (baseline!)
                    (edit! :mrmacros (macros-source 20))
                    (let [(n _ summary) (reload!)]
                      (assert.are.equal 0 summary.changed)
                      (assert.are.equal 0 n))
                    (assert.are.equal "10,1" (installed))
                    (assert.are_not.equal (fresh dir) (installed))))
              (when (= mode :fallback)
                (it "would install the cached expansion without dropping macro modules"
                    (fn []
                      (set macro-deps.forget! (fn [_] nil))
                      (baseline!)
                      (edit! :mrmacros (macros-source 20))
                      (let [(n failures) (reload!)]
                        (assert.are.same [] failures)
                        (assert.are.equal 1 n))
                      (assert.are.equal "10,1" (installed))
                      (assert.are_not.equal (fresh dir) (installed)))))
              (when (= mode :worker)
                (fn edit-around-worker! [name during after]
                  "Edit `name` to `during` before the worker reads it and to
                   `after` once the batch returns, before the module runs."
                  (let [original saved.compile]
                    (set compiler.compile!
                         (fn [candidates ?yield]
                           (set compiler.compile! original)
                           (edit! name during)
                           (let [batch (original candidates ?yield)]
                             (edit! name after)
                             batch)))))

                (fn assert-retried! [expected]
                  "The pass ran a stale expansion and must not commit its
                   observation; the next reload recompiles to `expected`."
                  (assert.are.equal reload.RETRY-FINGERPRINT (fingerprint))
                  (let [(n failures) (reload!)]
                    (assert.are.same [] failures)
                    (assert.are.equal 1 n))
                  (assert.are.equal expected (installed))
                  (assert-fresh!)
                  (assert-quiet!))

                (it "retries when the macro changes after the worker read it"
                    (fn []
                      (baseline!)
                      (edit! :mrmacros (macros-source 20))
                      (edit-around-worker! :mrmacros (macros-source 20)
                                           (macros-source 30))
                      (let [(n failures) (reload!)]
                        (assert.are.same [] failures)
                        (assert.are.equal 1 n))
                      (assert.are.equal "20,1" (installed))
                      (assert-retried! "30,1")))
                (it "retries when the macro is edited and reverted around the worker read"
                    (fn []
                      ;; Observed 20, the worker reads 25, the file says 20
                      ;; again at commit: same fingerprint, stale expansion.
                      (baseline!)
                      (edit! :mrmacros (macros-source 20))
                      (edit-around-worker! :mrmacros (macros-source 25)
                                           (macros-source 20))
                      (reload!)
                      (assert.are.equal "25,1" (installed))
                      (assert-retried! "20,1")))
                (it "retries when a compile-time helper is edited and reverted around the worker read"
                    (fn []
                      (baseline!)
                      (edit! :mrhelper (helper-source 2))
                      (edit-around-worker! :mrhelper (helper-source 3)
                                           (helper-source 2))
                      (reload!)
                      (assert.are.equal "10,3" (installed))
                      (assert-retried! "10,2")))
                (it "would commit the stale expansion if only the consumer source were checked"
                    (fn []
                      (set compiler.source-current?
                           (fn [output]
                             (let [f (io.open output.path :rb)
                                   now (f:read :*a)]
                               (f:close)
                               (= now output.source))))
                      (baseline!)
                      (edit! :mrmacros (macros-source 20))
                      (edit-around-worker! :mrmacros (macros-source 25)
                                           (macros-source 20))
                      (reload!)
                      (assert.are_not.equal reload.RETRY-FINGERPRINT
                                            (fingerprint))
                      (let [(n) (reload!)]
                        (assert.are.equal 0 n))
                      (assert.are.equal "25,1" (installed))
                      (assert.are_not.equal (fresh dir) (installed))))))))

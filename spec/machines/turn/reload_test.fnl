;; /reload with a defmachine module (#717), through the real core reload pass
;; (fen.core.extensions.loader.reload) on its in-process require path.
;;
;; A private copy of the machine library stands in for fen.util.machine, so
;; the test can edit the macro without touching the real one.
;;
;; The last case records a known gap rather than desired behavior: reload
;; fingerprints each loaded module's own source, and macro modules are not
;; loaded modules, so a macro-only edit is invisible to it. Fennel also caches
;; macro modules in fennel.macro-loaded, so even a forced in-process reload
;; keeps the old expansion. A worker compile runs in a fresh process and has
;; no such cache, but it is still only started when some module changed.
(local fennel (require :fennel))
(local testing (require :fen.testing))
(local state (require :fen.core.extensions.state))
(local reload-loader (require :fen.core.extensions.loader.reload))

(local LIB [:ir :fennel :macros])

(fn machine-source [bound]
  (.. "(import-macros {: defmachine} :pilotmach.macros)\n"
      "(defmachine counter\n" "  (state {:n int})\n" "  (input :tick {})\n"
      "  (init [] {:n 0})\n" "  (action tick :tick " bound
      " {:n (+ state.n 1)}))\n"))

(fn run [m]
  "Steps the machine accepts from its initial state, and its rejection."
  (var s (m.initial))
  (var n 0)
  (var rejection nil)
  (while (not rejection)
    (case (pcall m.step s {:type :tick})
      (true t) (do
                 (set s t)
                 (set n (+ n 1)))
      (false err) (set rejection (tostring err))))
  (values n rejection))

(describe "reloading a defmachine module"
          (fn []
            (var dir nil)
            (var saved nil)

            (fn write-lib! [edit]
              (os.execute (.. "mkdir -p "
                              (testing.shellquote (.. dir "/pilotmach"))))
              (each [_ name (ipairs LIB)]
                (let [text (string.gsub (testing.read-file! (.. "packages/util/src/fen/util/machine/"
                                                                name ".fnl"))
                                        "fen%.util%.machine%." "pilotmach.")]
                  (testing.write-file (.. dir "/pilotmach/" name ".fnl")
                                      (pick-values 1 (edit name text))))))

            ;; The test runner's compile cache (scripts/test/fennel_compile_cache.lua)
            ;; keys generated Lua on macro sources but compiles a miss with whatever
            ;; fennel.macro-loaded holds, so a stale macro would be stored under the
            ;; new key. Compile without it while the macro changes under us.

            (fn uncached-dofile [filename opts ...]
              (if (and opts opts.env)
                  ;; Macro modules: the cache bypasses these itself.
                  (saved.dofile filename opts ...)
                  (let [o (collect [k v (pairs (or opts {}))]
                            k
                            v)]
                    (set o.filename filename)
                    ((fennel.load-code (fennel.compile-string (testing.read-file! filename)
                                                              o)
                                       nil (.. "@" filename)) ...))))

            (fn forget-macros! []
              (each [k (pairs fennel.macro-loaded)]
                (when (string.match k "^pilotmach")
                  (tset fennel.macro-loaded k nil))))

            (before_each (fn []
                           (set dir (testing.make-tmpdir))
                           (set saved
                                {:path package.path
                                 :fennel-path fennel.path
                                 :macro-path fennel.macro-path
                                 :core-modules reload-loader.core-modules
                                 :fingerprints state.reload-fingerprints
                                 :failures state.reload-core-failures
                                 :dofile fennel.dofile})
                           (set fennel.dofile uncached-dofile)
                           (write-lib! (fn [_ text] text))
                           (testing.write-file (.. dir "/pilotmod.fnl")
                                               (machine-source "(< state.n 3)"))
                           (set package.path (.. dir "/?.lua;" package.path))
                           (set fennel.path (.. dir "/?.fnl;" fennel.path))
                           (set fennel.macro-path
                                (.. dir "/?.fnl;" fennel.macro-path))
                           (set reload-loader.core-modules (fn [] [:pilotmod]))
                           (set state.reload-fingerprints {})
                           (set state.reload-core-failures {})))
            (after_each (fn []
                          (set fennel.dofile saved.dofile)
                          (set package.path saved.path)
                          (set fennel.path saved.fennel-path)
                          (set fennel.macro-path saved.macro-path)
                          (set reload-loader.core-modules saved.core-modules)
                          (set state.reload-fingerprints saved.fingerprints)
                          (set state.reload-core-failures saved.failures)
                          (tset package.loaded :pilotmod nil)
                          (forget-macros!)
                          (testing.rmtree dir)))

            (fn baseline! []
              (let [m (require :pilotmod)
                    (n failures summary) (reload-loader.reload-core!)]
                (assert.are.equal 0 n)
                (assert.are.same [] failures)
                (assert.are.equal 0 summary.changed)
                (assert.are.equal 3 (run m))
                m))

            (it "applies an edited machine source to the same module table"
                (fn []
                  (let [m (baseline!)]
                    (testing.write-file (.. dir "/pilotmod.fnl")
                                        (machine-source "(< state.n 5)"))
                    (let [(n failures summary) (reload-loader.reload-core!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 summary.changed)
                      (assert.are.equal 1 n)
                      (assert.are.equal m (. package.loaded :pilotmod))
                      (assert.are.equal 5 (run m))))))
            (it "keeps the last working machine when expansion fails, then retries"
                (fn []
                  (let [m (baseline!)]
                    (testing.write-file (.. dir "/pilotmod.fnl")
                                        (machine-source "(os.exit 1)"))
                    (let [(n failures) (reload-loader.reload-core!)]
                      (assert.are.equal 0 n)
                      (assert.are.equal 1 (length failures))
                      (assert.truthy (string.find (. failures 1)
                                                  "operation os.exit is not allowed")
                                     (. failures 1))
                      (assert.are.equal m (. package.loaded :pilotmod))
                      (assert.are.equal 3 (run m)))
                    (testing.write-file (.. dir "/pilotmod.fnl")
                                        (machine-source "(< state.n 4)"))
                    (let [(n failures) (reload-loader.reload-core!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 n)
                      (assert.are.equal 4 (run m))))))
            (it "does not see a macro-only edit (known gap: restart, or invalidate and force)"
                (fn []
                  (let [m (baseline!)
                        (_ old-rejection) (run m)]
                    (write-lib! (fn [name text]
                                  (if (= name :fennel)
                                      (string.gsub text
                                                   "no action accepts input"
                                                   "rejected input")
                                      text)))
                    ;; Unseen: nothing the reload pass fingerprints changed.
                    (let [(n failures summary) (reload-loader.reload-core!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 0 summary.changed)
                      (assert.are.equal 0 n)
                      (assert.are.equal old-rejection (select 2 (run m))))
                    ;; A forced in-process reload recompiles with the cached macro.
                    (reload-loader.reload-core! nil {:force? true})
                    (assert.are.equal old-rejection (select 2 (run m)))
                    ;; Dropping the macro cache first applies the edit.
                    (forget-macros!)
                    (let [(n failures) (reload-loader.reload-core! nil
                                                                   {:force? true})]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 n)
                      (let [(_ rejection) (run m)]
                        (assert.truthy (string.find rejection
                                                    "counter: rejected input tick")
                                       rejection))))))))

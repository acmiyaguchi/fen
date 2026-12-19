;; /reload with a defmachine module (#717), through the real core reload pass
;; (fen.core.extensions.loader.reload) on its in-process require path.
;;
;; A private copy of the machine library stands in for fen.util.machine, so
;; the test can edit the macro without touching the real one. A macro-only
;; edit changes no loaded module's file, so reload folds imported macro
;; modules into each importer's fingerprint (fen.util.macro_deps) and drops
;; them from fennel.macro-loaded before recompiling.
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
                                 :failures state.reload-core-failures})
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
            (it "recompiles a machine whose macro library changed"
                (fn []
                  (let [m (baseline!)
                        (_ old-rejection) (run m)]
                    (write-lib! (fn [name text]
                                  (if (= name :fennel)
                                      (string.gsub text
                                                   "no action accepts input"
                                                   "rejected input")
                                      text)))
                    (let [(n failures summary) (reload-loader.reload-core!)
                          (_ rejection) (run m)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 summary.changed)
                      (assert.are.equal 1 n)
                      (assert.are.equal m (. package.loaded :pilotmod))
                      (assert.are_not.equal old-rejection rejection)
                      (assert.truthy (string.find rejection
                                                  "counter: rejected input tick")
                                     rejection))
                    ;; Nothing changed since: the next reload is a no-op.
                    (let [(n failures summary) (reload-loader.reload-core!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 0 summary.changed)
                      (assert.are.equal 0 n)))))
            (it "sees an edit to a module the macro requires at compile time"
                (fn []
                  (let [m (baseline!)]
                    ;; ir.fnl is reached only through the macro module's require.
                    (write-lib! (fn [name text]
                                  (if (= name :ir)
                                      (string.gsub text
                                                   "only integers are supported"
                                                   "only whole numbers are supported")
                                      text)))
                    (let [(_n failures summary) (reload-loader.reload-core!)]
                      (assert.are.same [] failures)
                      (assert.are.equal 1 summary.changed))
                    (assert.are.equal 3 (run m)))))))

;; Reload fingerprints include imported Fennel macro modules (fen.util.macro_deps).
(local fennel (require :fennel))
(local testing (require :fen.testing))
(local checksum (require :fen.util.checksum))
(local macro-deps (require :fen.util.macro_deps))

(describe "fen.util.macro_deps"
          (fn []
            (var dir nil)
            (var saved-macro-path nil)
            (before_each (fn []
                           (set dir (testing.make-tmpdir))
                           (set saved-macro-path fennel.macro-path)
                           (set fennel.macro-path
                                (.. dir "/?.fnl;" fennel.macro-path))
                           (testing.write-file (.. dir "/depmacros.fnl")
                                               "(local helper (require :dephelper))\n(fn twice [x] (helper.double x))\n{: twice}\n")
                           (testing.write-file (.. dir "/dephelper.fnl")
                                               "{:double (fn [x] `(* 2 ,x))}\n")))
            (after_each (fn []
                          (set fennel.macro-path saved-macro-path)
                          (testing.rmtree dir)))

            (fn fp [name text]
              (let [path (.. dir "/" name)]
                (testing.write-file path text)
                (checksum.file-fingerprint path)))

            (it "leaves a module without macro imports unchanged"
                (fn []
                  (let [plain (fp :plain.fnl "(fn f [] 1)\n{: f}\n")]
                    (assert.are.equal plain (macro-deps.extend plain))
                    (assert.is_nil (macro-deps.extend nil)))))
            (it "folds the macro module and its compile-time requires in"
                (fn []
                  (let [user (fp :user.fnl
                                 "(import-macros {: twice} :depmacros)\n(twice 3)\n")
                        extended (macro-deps.extend user)]
                    (assert.are.same [:dephelper :depmacros] extended.macros)
                    (assert.are.equal user.path extended.path)
                    (assert.truthy (string.find extended.fingerprint
                                                "(local helper" 1 true))
                    (assert.truthy (string.find extended.fingerprint
                                                "`(* 2 ,x)" 1 true)))))
            (it "changes the fingerprint when only a macro dependency changes"
                (fn []
                  (let [text "(import-macros {: twice} :depmacros)\n(twice 3)\n"
                        before (macro-deps.extend (fp :user.fnl text))]
                    (testing.write-file (.. dir "/dephelper.fnl")
                                        "{:double (fn [x] `(+ ,x ,x))}\n")
                    (let [after (macro-deps.extend (fp :user.fnl text))]
                      (assert.are_not.equal before.fingerprint
                                            after.fingerprint)))))
            (it "ignores unresolved and unparsable imports"
                (fn []
                  (let [missing (fp :missing.fnl
                                    "(import-macros {: x} :no.such.macros)\n")
                        broken (fp :broken.fnl
                                   "(import-macros {: x} :depmacros\n")]
                    (assert.are.equal missing (macro-deps.extend missing))
                    (assert.are.equal broken (macro-deps.extend broken)))))
            (it "forgets cached macro modules"
                (fn []
                  (tset fennel.macro-loaded :depmacros {:stale true})
                  (macro-deps.forget! [:depmacros])
                  (assert.is_nil (. fennel.macro-loaded :depmacros))))))

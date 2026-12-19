;; Exercise the real reload loader rather than a test-side imitation of it.
(local state (require :fen.core.extensions.state))
(local testing (require :fen.testing))

(local reload-loader (require :fen.core.extensions.loader.reload))

(describe "loader.reload extension modules"
          (fn []
            (local mods [:fen.test.reload-a
                         :fen.test.reload-b
                         :fen.test.reload-c])
            (local original-change-summary reload-loader.change-summary)

            (fn install! []
              (each [_ modname (ipairs mods)]
                (tset package.loaded modname {:generation 0})
                (tset package.preload modname (fn [] {:generation 1}))))

            (fn cleanup! []
              (set reload-loader.change-summary original-change-summary)
              (each [_ modname (ipairs mods)]
                (tset package.loaded modname nil)
                (tset package.preload modname nil)))

            (after_each cleanup!)
            (it "keeps every declared module cached when none changed"
                (fn []
                  (install!)
                  (set reload-loader.change-summary
                       (fn [_] {:checked 3 :changed 0 :changed-modules []}))
                  (reload-loader.clear-reload-modules! {:reload-modules mods}
                                                       [])
                  (each [_ modname (ipairs mods)]
                    (assert.are.equal 0 (. package.loaded modname :generation)))))
            (it "forces every eligible module for explicit registry recovery"
                (fn []
                  (install!)
                  (set reload-loader.change-summary
                       (fn [_] {:checked 3 :changed 0 :changed-modules []}))
                  (reload-loader.clear-reload-modules! {:reload-modules mods}
                                                       [] nil {:force? true})
                  (each [_ modname (ipairs mods)]
                    (assert.are.equal 1 (. package.loaded modname :generation)))))
            (it "yields after each reloaded module"
                (fn []
                  (install!)
                  (set reload-loader.change-summary
                       (fn [_]
                         {:checked 3
                          :changed 1
                          :changed-modules [:fen.test.reload-a]}))
                  (let [progress []]
                    (reload-loader.clear-reload-modules! {:reload-modules mods}
                                                         []
                                                         (fn [item]
                                                           (table.insert progress
                                                                         item.module)))
                    (assert.are.same mods progress))))
            (it "reloads from the first changed module through its consumers"
                (fn []
                  (install!)
                  (set reload-loader.change-summary
                       (fn [_]
                         {:checked 3
                          :changed 1
                          :changed-modules [:fen.test.reload-b]}))
                  (reload-loader.clear-reload-modules! {:reload-modules mods}
                                                       [])
                  (assert.are.equal 0
                                    (. package.loaded :fen.test.reload-a
                                       :generation))
                  (assert.are.equal 1
                                    (. package.loaded :fen.test.reload-b
                                       :generation))
                  (assert.are.equal 1
                                    (. package.loaded :fen.test.reload-c
                                       :generation))))))

(describe "loader.reload extension module fingerprints"
          (fn []
            (local modname :fen.test.reload-fp)
            (local key (.. "module:" modname))
            (local checksum (require :fen.util.checksum))
            (local original-module-fingerprint checksum.module-fingerprint)
            (var source "old")
            (before_each (fn []
                           (set source "old")
                           (set state.reload-fingerprints {key "old"})
                           (set checksum.module-fingerprint
                                (fn [name]
                                  (when (= name modname)
                                    {:path "fp.fnl"
                                     :size (length source)
                                     :fingerprint source})))
                           (tset package.loaded modname {:generation 0})))
            (after_each (fn []
                          (set checksum.module-fingerprint
                               original-module-fingerprint)
                          (tset package.loaded modname nil)
                          (tset package.preload modname nil)
                          (set state.reload-fingerprints {})))
            (it "commits the observed fingerprint when the source held still"
                (fn []
                  (set source "new")
                  (tset package.preload modname (fn [] {:generation 1}))
                  (let [(_summary err) (reload-loader.clear-reload-modules! {:reload-modules [modname]}
                                                                            [])]
                    (assert.is_nil err)
                    (assert.are.equal 1 (. package.loaded modname :generation))
                    (assert.are.equal "new" (. state.reload-fingerprints key)))))
            (it "commits the retry fingerprint when the source changes while the module runs"
                (fn []
                  (set source "new")
                  (tset package.preload modname
                        (fn []
                          (set source "newer")
                          {:generation 1}))
                  (let [(_summary err) (reload-loader.clear-reload-modules! {:reload-modules [modname]}
                                                                            [])]
                    (assert.is_nil err)
                    (assert.are.equal reload-loader.RETRY-FINGERPRINT
                                      (. state.reload-fingerprints key)))
                  ;; An edit back to the observed "new": the module ran "newer",
                  ;; so the next reload must still re-run it.
                  (set source "new")
                  (tset package.preload modname (fn [] {:generation 2}))
                  (reload-loader.clear-reload-modules! {:reload-modules [modname]}
                                                       [])
                  (assert.are.equal 2 (. package.loaded modname :generation))
                  (assert.are.equal "new" (. state.reload-fingerprints key))))))

(describe "loader.reload incremental core reload"
          (fn []
            (local modname "fen.zz_incremental_reload_test")
            (local consumer "fen.zz_incremental_reload_consumer_test")
            (local checksum (require :fen.util.checksum))
            (local original-core-modules reload-loader.core-modules)
            (local original-module-fingerprint checksum.module-fingerprint)
            (local compiler (require :fen.core.extensions.loader.compiler))
            (local original-compile compiler.compile!)
            (var source "old")
            (var generation 0)
            (var fail? false)

            (fn install! []
              (set source "old")
              (set generation 0)
              (set fail? false)
              (set state.reload-fingerprints {(.. "module:" modname) "old"})
              (set state.reload-core-failures {})
              (set reload-loader.core-modules (fn [] [modname]))
              (set checksum.module-fingerprint
                   (fn [name]
                     (when (= name modname)
                       {:path "fake.fnl"
                        :size (length source)
                        :fingerprint source})))
              (set compiler.compile! original-compile)
              (tset package.loaded modname {:generation generation})
              (tset package.preload modname
                    (fn []
                      (when fail? (error "broken source"))
                      (set generation (+ generation 1))
                      {:generation generation})))

            (fn cleanup! []
              (set reload-loader.core-modules original-core-modules)
              (set checksum.module-fingerprint original-module-fingerprint)
              (set compiler.compile! original-compile)
              (tset package.loaded modname nil)
              (tset package.preload modname nil)
              (tset package.loaded consumer nil)
              (tset package.preload consumer nil)
              (set state.reload-fingerprints {})
              (set state.reload-core-failures {}))

            (before_each install!)
            (after_each cleanup!)
            (it "checks but does not require unchanged modules"
                (fn []
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 0 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 1 summary.checked)
                    (assert.are.equal 0 summary.changed)
                    (assert.are.equal 0 summary.reloaded)
                    (assert.are.equal 0 (. package.loaded modname :generation)))))
            (it "invalidates model caches on the unchanged-fingerprint fast path"
                (fn []
                  (let [models-mod (require :fen.core.llm.models)
                        original-invalidate models-mod.invalidate-caches!]
                    (var calls 0)
                    (set models-mod.invalidate-caches!
                         (fn [] (set calls (+ calls 1))))
                    (let [(n failures summary) (reload-loader.reload-core!)]
                      (set models-mod.invalidate-caches! original-invalidate)
                      (assert.are.equal 0 n)
                      (assert.are.same [] failures)
                      (assert.are.equal 0 summary.changed)
                      (assert.are.equal 1 calls)))))
            (it "yields after every checked core module"
                (fn []
                  (set reload-loader.core-modules (fn [] [modname consumer]))
                  (tset package.loaded consumer {:generation 0})
                  (tset package.preload consumer (fn [] {:generation 1}))
                  (let [seen []]
                    (reload-loader.reload-core! (fn [progress]
                                                  (table.insert seen
                                                                progress.module)))
                    (assert.are.same [modname consumer] seen))))
            (it "reloads and commits a changed module"
                (fn []
                  (set source "new")
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 1 summary.changed)
                    (assert.are.equal 1 summary.reloaded)
                    (assert.are.equal 1 (. package.loaded modname :generation))
                    (assert.are.equal "new"
                                      (. state.reload-fingerprints
                                         (.. "module:" modname))))))
            (it "commits the retry fingerprint when the source changes while the module runs"
                (fn []
                  ;; Observed "new", but "newer" is on disk once the module ran:
                  ;; committing "new" would let an edit back to "new" go unseen.
                  (set source "new")
                  (tset package.preload modname
                        (fn []
                          (set source "newer")
                          {:generation 1}))
                  (let [(n failures) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal reload-loader.RETRY-FINGERPRINT
                                      (. state.reload-fingerprints
                                         (.. "module:" modname))))
                  (set source "new")
                  (tset package.preload modname (fn [] {:generation 2}))
                  (let [(n failures) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 2 (. package.loaded modname :generation))
                    (assert.are.equal "new"
                                      (. state.reload-fingerprints
                                         (.. "module:" modname))))))
            (it "reloads unchanged consumers when one core dependency changes"
                (fn []
                  (var consumer-generation 0)
                  (set source "new")
                  (set reload-loader.core-modules (fn [] [modname consumer]))
                  (set checksum.module-fingerprint
                       (fn [name]
                         (if (= name modname)
                             {:path "dependency.fnl"
                              :size (length source)
                              :fingerprint source}
                             {:path "consumer.fnl" :size 3 :fingerprint "old"})))
                  (tset state.reload-fingerprints (.. "module:" consumer) "old")
                  (tset package.loaded consumer {:generation 0})
                  (tset package.preload consumer
                        (fn []
                          (set consumer-generation (+ consumer-generation 1))
                          {:generation consumer-generation}))
                  (let [(_n failures summary) (reload-loader.reload-core!)]
                    (assert.are.same [] failures)
                    (assert.are.equal 1 summary.changed)
                    (assert.are.equal 2 summary.reloaded)
                    (assert.are.equal 1 (. package.loaded consumer :generation)))))
            (it "does not apply any modules when the compiler batch fails"
                (fn []
                  (set source "new")
                  (set compiler.compile!
                       (fn [_ _]
                         {:status :failed :error "bad Fennel" :duration-ms 7}))
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 0 n)
                    (assert.are.equal 1 (length failures))
                    (assert.are.equal 0 (. package.loaded modname :generation))
                    (assert.are.equal "old"
                                      (. state.reload-fingerprints
                                         (.. "module:" modname)))
                    (assert.are.equal :failed (. summary.diagnostics 1 :status)))))

            (fn fail-compile-once! []
              (var calls 0)
              (set compiler.compile!
                   (fn [_ _]
                     (set calls (+ calls 1))
                     (if (= calls 1)
                         {:status :failed :error "bad Fennel" :duration-ms 7}
                         {:status :ok :outputs {} :duration-ms 0}))))

            (it "retries a failed forced compile on the next ordinary reload"
                (fn []
                  (fail-compile-once!)
                  (let [(n failures _summary) (reload-loader.reload-core! nil
                                                                          {:force? true})]
                    (assert.are.equal 0 n)
                    (assert.are.equal 1 (length failures))
                    (assert.is_true (. state.reload-core-failures modname)))
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 0 summary.changed)
                    (assert.are.equal 1 (. package.loaded modname :generation))
                    (assert.is_nil (next state.reload-core-failures)))
                  ;; The retry cleared the record: the next reload is the fast path.
                  (let [(n failures) (reload-loader.reload-core!)]
                    (assert.are.equal 0 n)
                    (assert.are.same [] failures))))
            (it "retries a failed forced compile after recovery cleared fingerprints"
                (fn []
                  ;; runtime-recovery clears reload-fingerprints, so neither the
                  ;; forced pass nor the retry has a baseline to detect a change.
                  (set state.reload-fingerprints {})
                  (fail-compile-once!)
                  (let [(n failures) (reload-loader.reload-core! nil
                                                                 {:force? true})]
                    (assert.are.equal 0 n)
                    (assert.are.equal 1 (length failures))
                    (assert.is_nil (. state.reload-fingerprints
                                      (.. "module:" modname))))
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 0 summary.changed)
                    (assert.are.equal 1 (. package.loaded modname :generation))
                    (assert.are.equal "old"
                                      (. state.reload-fingerprints
                                         (.. "module:" modname)))
                    (assert.is_nil (next state.reload-core-failures)))))
            (it "drops failure records for modules that are no longer loaded"
                (fn []
                  (set state.reload-core-failures
                       {:fen.zz_incremental_reload_gone_test true})
                  (let [(n failures) (reload-loader.reload-core!)]
                    (assert.are.equal 0 n)
                    (assert.are.same [] failures)
                    (assert.is_nil (next state.reload-core-failures)))))
            (it "keeps the successful fingerprint after a failed require so retry works"
                (fn []
                  (set source "broken")
                  (set fail? true)
                  (let [(_n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 (length failures))
                    (assert.are.equal 1 summary.failed)
                    (assert.are.equal "old"
                                      (. state.reload-fingerprints
                                         (.. "module:" modname))))
                  (set fail? false)
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 1 summary.changed))))
            (it "supports a forced reload of unchanged modules"
                (fn []
                  (let [(n failures summary) (reload-loader.reload-core! nil
                                                                         {:force? true})]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 0 summary.changed)
                    (assert.are.equal 1 summary.reloaded)
                    (assert.are.equal 1 (. package.loaded modname :generation)))))
            (it "retries a failed forced reload on the next ordinary reload"
                (fn []
                  (set fail? true)
                  (let [(_n failures _summary) (reload-loader.reload-core! nil
                                                                           {:force? true})]
                    (assert.are.equal 1 (length failures)))
                  (set fail? false)
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 1 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 1 summary.reloaded)
                    (assert.are.equal 1 (. package.loaded modname :generation)))))))

(describe "loader.reload dev-overlay gate seam (#468)"
          (fn []
            (local modname "fen.zz_dev_overlay_gate_test")
            (local checksum (require :fen.util.checksum))
            (local compiler (require :fen.core.extensions.loader.compiler))
            (local original-module-fingerprint checksum.module-fingerprint)
            (local original-compile compiler.compile!)

            (fn run-with [dev-getenv source-path]
              "Inject a path VFS backend whose getenv drives the FEN_DEV_PATH gate, run
       one reload-core! for a changed module, and return the candidate paths the
       compiler was asked to build."
              (var candidate-paths [])
              (testing.stub-path-vfs! {:getenv (fn [name] (dev-getenv name))
                                       :stat (fn [_] nil)
                                       :list-dir (fn [_] [])
                                       :pwd-physical (fn [_] nil)})
              (require :fen.util.path)
              (let [reload (testing.reload-module :fen.core.extensions.loader.reload)]
                (set checksum.module-fingerprint
                     (fn [name]
                       (when (= name modname)
                         {:path source-path :size 3 :fingerprint "new"})))
                (set compiler.compile!
                     (fn [candidates _]
                       (each [_ c (ipairs candidates)]
                         (table.insert candidate-paths c.path))
                       {:status :ok :outputs {}}))
                (set reload.core-modules (fn [] [modname]))
                (set state.reload-fingerprints {(.. "module:" modname) "old"})
                (set state.reload-core-failures {})
                (tset package.loaded modname {:generation 0})
                (tset package.preload modname (fn [] {:generation 1}))
                (reload.reload-core!)
                (tset package.loaded modname nil)
                (tset package.preload modname nil))
              candidate-paths)

            (after_each (fn []
                          (testing.restore-path-vfs!)
                          (require :fen.util.path)
                          (testing.reload-module :fen.core.extensions.loader.reload)
                          (set checksum.module-fingerprint
                               original-module-fingerprint)
                          (set compiler.compile! original-compile)
                          (set state.reload-fingerprints {})
                          (set state.reload-core-failures {})))
            (it "discovers overlay candidates from a host-injected getenv with no OS env"
                (fn []
                  (let [paths (run-with (fn [name]
                                          (if (= name :FEN_DEV_PATH) "/vm/src"
                                              nil))
                                        "/vm/src/mod.fnl")]
                    (assert.are.same ["/vm/src/mod.fnl"] paths))))
            (it "discovers nothing when the injected gate yields no dev path"
                (fn []
                  (let [paths (run-with (fn [_] nil) "/vm/src/mod.fnl")]
                    (assert.are.same [] paths))))
            (it "commits the retry fingerprint when a compiled module's source changed before the compile"
                (fn []
                  ;; The pass observes "new"; an edit lands before the worker
                  ;; reads the file and another puts "new" back before the
                  ;; module runs. The module runs the compiled "mid", so a
                  ;; commit of the observed "new" would hide the edit.
                  (let [dir (testing.make-tmpdir)
                        file (testing.write-file (.. dir "/mod.fnl") "new")]
                    (testing.stub-path-vfs! {:getenv (fn [name]
                                                       (when (= name
                                                                :FEN_DEV_PATH)
                                                         dir))
                                             :stat (fn [_] nil)
                                             :list-dir (fn [_] [])
                                             :pwd-physical (fn [_] nil)})
                    (require :fen.util.path)
                    (let [reload (testing.reload-module :fen.core.extensions.loader.reload)
                          read #(let [f (io.open file :rb)
                                      text (f:read "*a")]
                                  (f:close)
                                  text)]
                      (set checksum.module-fingerprint
                           (fn [name]
                             (when (= name modname)
                               (let [text (read)]
                                 {:path file
                                  :size (length text)
                                  :fingerprint text}))))
                      (set compiler.compile!
                           (fn [_ _]
                             (testing.write-file file "mid")
                             (let [compiled (read)]
                               (testing.write-file file "new")
                               {:status :ok
                                :outputs {modname {:module modname
                                                   :path file
                                                   :lua "return {generation = 1}"
                                                   :source compiled}}})))
                      (set reload.core-modules (fn [] [modname]))
                      (set state.reload-fingerprints
                           {(.. "module:" modname) "old"})
                      (set state.reload-core-failures {})
                      (tset package.loaded modname {:generation 0})
                      (let [(n failures) (reload.reload-core!)]
                        (assert.are.same [] failures)
                        (assert.are.equal 1 n)
                        (assert.are.equal 1
                                          (. package.loaded modname :generation))
                        (assert.are.equal reload.RETRY-FINGERPRINT
                                          (. state.reload-fingerprints
                                             (.. "module:" modname))))
                      (tset package.loaded modname nil)
                      (testing.rmtree dir)))))))

(describe "loader.reload fingerprint provider seam (#468)"
          (fn []
            (local modname "fen.zz_fp_provider_test")
            (local checksum (require :fen.util.checksum))
            (local original-module-fingerprint checksum.module-fingerprint)
            (local original-core-modules reload-loader.core-modules)

            (fn setup [fp-fn]
              (set reload-loader.core-modules (fn [] [modname]))
              (set checksum.module-fingerprint
                   (fn [name] (when (= name modname) (fp-fn))))
              (set state.reload-core-failures {})
              (tset package.loaded modname {:generation 0})
              (tset package.preload modname (fn [] {:generation 1})))

            (after_each (fn []
                          (set reload-loader.core-modules original-core-modules)
                          (set checksum.module-fingerprint
                               original-module-fingerprint)
                          (tset package.loaded modname nil)
                          (tset package.preload modname nil)
                          (set state.reload-fingerprints {})
                          (set state.reload-core-failures {})))
            (it "forces reload-all every time when the module has no fingerprint (nil)"
                (fn []
                  ;; The pre-#468 default: a module invisible to searchpath resolves to
                  ;; nil, so reload-all is forced and the unchanged module reloads anyway.
                  (setup (fn [] nil))
                  (set state.reload-fingerprints {})
                  (reload-loader.reload-core!)
                  (assert.are.equal 1 (. package.loaded modname :generation))))
            (it "uses the unchanged fast path when a provider supplies a stable version"
                (fn []
                  (setup (fn [] {:fingerprint "v1"}))
                  (set state.reload-fingerprints {(.. "module:" modname) "v1"})
                  (let [(n failures summary) (reload-loader.reload-core!)]
                    (assert.are.equal 0 n)
                    (assert.are.same [] failures)
                    (assert.are.equal 0 summary.changed)
                    (assert.are.equal 0 summary.reloaded)
                    (assert.are.equal 0 (. package.loaded modname :generation)))))))

(describe "loader.reload core-modules derivation"
          (fn []
            (it "derives loaded fen.* modules, excluding extensions and persistent identity"
                (fn []
                  ;; Inject one fake per exclusion class plus one includable fake, so the
                  ;; predicate is exercised even in a test process that never loads them.
                  (tset package.loaded "fen.main" {})
                  (tset package.loaded "fen.extensions.fake_ext" {})
                  (tset package.loaded "fen.zz_fake_core" {})
                  (require :fen.util.log.sink)
                  (let [mods (reload-loader.core-modules)
                        has? (fn [name]
                               (var found false)
                               (each [_ m (ipairs mods)]
                                 (when (= m name) (set found true)))
                               found)]
                    (tset package.loaded "fen.main" nil)
                    (tset package.loaded "fen.extensions.fake_ext" nil)
                    (tset package.loaded "fen.zz_fake_core" nil)
                    (assert.is_true (has? "fen.core.extensions.events"))
                    (assert.is_true (has? "fen.util.checksum"))
                    (assert.is_true (has? "fen.zz_fake_core"))
                    (assert.is_false (has? "fen.main"))
                    (assert.is_false (has? "fen.core.extensions.state"))
                    (assert.is_false (has? "fen.util.log.sink"))
                    (assert.is_false (has? "fen.extensions.fake_ext")))))))

;; Regression: a stale in-tree dist/ build under a first-party root must not
;; shadow the source manifest. Startup only required the entry module, so it
;; worked; /reload walked the stale manifest's reload-modules and failed on a
;; module deleted from source.

(local h (require :fen.testing))
(local test-api (require :fen.core.extensions.test_api))
(local ext-state (require :fen.core.extensions.state))

(local PROBE-MODULES [:probe.distprobe :probe.distprobe.gone])
(local SWAPPED-MODULES [:fen.core.extensions.loader
                        :fen.core.extensions.loader.discover
                        :fen.core.extensions.loader.discover.backend
                        :fen.core.extensions.loader.discover.backends.posix
                        :fen.core.settings])

(fn dist-path? [p]
  (not= nil (string.find (tostring p) "/dist/" 1 true)))

(describe "first-party discovery ignores stale dist/ builds"
          (fn []
            (var tmp nil)
            (var root nil)
            (var snapshot nil)
            (var fingerprints nil)
            (var loader nil)
            (before_each (fn []
                           (let [names []]
                             (each [_ n (ipairs SWAPPED-MODULES)]
                               (table.insert names n))
                             (each [_ n (ipairs PROBE-MODULES)]
                               (table.insert names n))
                             (set snapshot (h.package-loaded-snapshot names)))
                           (set fingerprints ext-state.reload-fingerprints)
                           (set ext-state.reload-fingerprints {})
                           (set tmp (h.make-tmpdir))
                           (set root (.. tmp "/extensions"))
                           (let [src (.. root "/behaviors/distprobe")]
                             (h.write-file (.. src "/manifest.fnl")
                                           "{:name :distprobe :enabled-by-default true :entry-module :probe.distprobe :reload-modules [:probe.distprobe]}\n")
                             ;; The stale build still lists a module deleted from source.
                             (h.write-file (.. src
                                               "/dist/fen/extensions/distprobe/manifest.lua")
                                           "return { name = 'distprobe', ['enabled-by-default'] = true, ['entry-module'] = 'probe.distprobe', ['reload-modules'] = { 'probe.distprobe.gone', 'probe.distprobe' } }\n"))
                           (h.stub-getenv! (fn [name orig]
                                             (if (= name :XDG_CONFIG_HOME)
                                                 (.. tmp "/xdg")
                                                 (= name :FEN_EXTENSIONS_PATH)
                                                 nil
                                                 (= name
                                                    :FEN_FIRST_PARTY_EXTENSIONS_PATH)
                                                 root
                                                 (orig name))))
                           (h.stub-log-fallback! (fn [_] nil))
                           (h.restore-discover-enumeration!)
                           (tset package.loaded :fen.core.settings
                                 {:load (fn [] {:extensions {}})})
                           (tset package.preload :probe.distprobe
                                 (fn []
                                   {:register (fn [api]
                                                (api.register :command
                                                              {:name :distprobe
                                                               :handler (fn []
                                                                          nil)}))}))
                           (test-api.reset!)
                           (set loader
                                (h.reload-module :fen.core.extensions.loader))))
            (after_each (fn []
                          (each [_ n (ipairs PROBE-MODULES)]
                            (tset package.preload n nil)
                            (tset package.loaded n nil))
                          (test-api.reset!)
                          (h.restore-getenv!)
                          (h.restore-log-fallback!)
                          (h.restore-discover-enumeration!)
                          (set ext-state.reload-fingerprints fingerprints)
                          (h.restore-package-loaded! snapshot)
                          (when tmp (h.rmtree tmp))))
            (it "startup and /reload both resolve the source manifest"
                (fn []
                  (let [mode {:interactive? false
                              :only-names {:distprobe true}}
                        source-manifest (.. root
                                            "/behaviors/distprobe/manifest.fnl")]
                    (loader.load! {:extension-paths []} mode)
                    (let [rec (. ext-state.extensions :distprobe)]
                      (assert.are.equal :loaded rec.status)
                      (assert.are.equal source-manifest rec.path)
                      (each [_ v (ipairs rec.versions)]
                        (assert.is_false (dist-path? v.path) v.path)))
                    (let [(ok? err) (pcall #(loader.load! {:extension-paths []}
                                                          {:interactive? false
                                                           :reload? true
                                                           :only-names {:distprobe true}}))
                          rec (. ext-state.extensions :distprobe)]
                      (assert.is_true ok? (tostring err))
                      (assert.are.equal :loaded rec.status)
                      (assert.are.equal source-manifest rec.path)))))))

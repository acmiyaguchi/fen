;; The loader's entry re-require (load-module-spec!) recompiles the entry
;; outside reload's module pass, so it must drop the entry's macro closure
;; from fennel.macro-loaded too (#726): a load after an unload, and a forced
;; recovery of an entry in reload-exclude, must expand with the macro on disk.

(local fennel (require :fennel))
(local h (require :fen.testing))
(local test-api (require :fen.testing.api))
(local ext-state (require :fen.core.extensions.state))

(local ENTRY :mxentry)
(local SWAPPED-MODULES [:fen.core.extensions.loader
                        :fen.core.extensions.loader.reload
                        :fen.core.extensions.loader.discover
                        :fen.core.extensions.loader.discover.backend
                        :fen.core.settings
                        ENTRY])

(fn macros-source [gen]
  (.. "(fn gen [] " gen ")\n{: gen}\n"))

(local ENTRY-SOURCE "(import-macros {: gen} :mxmacros)
{:register (fn [api]
             (api.register :command {:name (.. \"mx-\" (gen)) :handler (fn [] nil)}))}
")

(fn uncached-searcher [dir]
  "Like the launcher's dev-path searcher: compile with the running Fennel and
   no compile cache, which would hide a stale fennel.macro-loaded entry."
  (fn [name]
    (case (package.searchpath name (.. dir "/?.fnl"))
      file (let [f (assert (io.open file :rb))
                 src (f:read :*a)]
             (f:close)
             (values (assert (load (fennel.compile-string src {:filename file})
                                   (.. "@" file) :t)) file)))))

(fn owner-of [command-name]
  (?. ext-state.commands-extra command-name :__owner))

(describe "loader entry re-require with imported macros"
          (fn []
            (var dir nil)
            (var saved nil)
            (var searcher nil)
            (var loader nil)
            (var exclude? false)

            (fn specs []
              [{:name :mx
                :dir "probe:mx"
                :source :user
                :manifest {:name :mx
                           :enabled-by-default true
                           :entry-module ENTRY
                           :reload-modules [ENTRY]
                           :reload-exclude (if exclude? [ENTRY] [])}}])

            (before_each (fn []
                           (set dir (h.make-tmpdir))
                           (set exclude? false)
                           (h.write-file (.. dir "/mxentry.fnl") ENTRY-SOURCE)
                           (h.write-file (.. dir "/mxmacros.fnl")
                                         (macros-source 1))
                           (set saved
                                {:snapshot (h.package-loaded-snapshot SWAPPED-MODULES)
                                 :fingerprints ext-state.reload-fingerprints
                                 :path package.path
                                 :fennel-path fennel.path
                                 :macro-path fennel.macro-path})
                           ;; The checksum backend resolves sources via package.path.
                           (set package.path (.. dir "/?.lua;" package.path))
                           (set fennel.path (.. dir "/?.fnl;" fennel.path))
                           (set fennel.macro-path
                                (.. dir "/?.fnl;" fennel.macro-path))
                           (set searcher (uncached-searcher dir))
                           (table.insert package.searchers 2 searcher)
                           (tset fennel.macro-loaded :mxmacros nil)
                           (set ext-state.reload-fingerprints {})
                           (test-api.reset!)
                           (h.stub-discover-enumeration! {:enumerate (fn [_ _]
                                                                       (specs))})
                           (tset package.loaded :fen.core.settings
                                 {:load (fn [] {:extensions {}})})
                           (h.reload-module :fen.core.extensions.loader.reload)
                           (set loader
                                (h.reload-module :fen.core.extensions.loader))))
            (after_each (fn []
                          (each [i f (ipairs package.searchers)]
                            (when (= f searcher)
                              (table.remove package.searchers i)))
                          (set package.path saved.path)
                          (set fennel.path saved.fennel-path)
                          (set fennel.macro-path saved.macro-path)
                          (tset fennel.macro-loaded :mxmacros nil)
                          (test-api.reset!)
                          (set ext-state.reload-fingerprints saved.fingerprints)
                          (h.restore-package-loaded! saved.snapshot)
                          (h.rmtree dir)))

            (fn load! [?mode]
              (loader.load! {:extension-paths []}
                            (collect [k v (pairs (or ?mode {}))
                                      &into {:interactive? false}]
                              k
                              v)))

            (it "expands with the edited macro when an unloaded extension loads again"
                (fn []
                  (load!)
                  (assert.are.equal :mx (owner-of :mx-1))
                  ;; Unload, edit the macro, then load it again (not a reload).
                  (test-api.reset!)
                  (tset package.loaded ENTRY nil)
                  (h.write-file (.. dir "/mxmacros.fnl") (macros-source 2))
                  (load!)
                  (assert.is_nil (owner-of :mx-1))
                  (assert.are.equal :mx (owner-of :mx-2))))
            (it "expands with the edited macro on a forced recovery of an excluded entry"
                (fn []
                  (set exclude? true)
                  (load!)
                  (assert.are.equal :mx (owner-of :mx-1))
                  (h.write-file (.. dir "/mxmacros.fnl") (macros-source 2))
                  (load! {:reload? true :force? true})
                  (assert.is_nil (owner-of :mx-1))
                  (assert.are.equal :mx (owner-of :mx-2))))))

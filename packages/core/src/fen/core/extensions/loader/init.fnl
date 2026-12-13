;; Extension loader orchestration; manifest/discover/reload mechanics live in siblings.
;; First-party extensions come from the embedded manifest registry, never disk walking.

(local state (require :fen.core.extensions.state))
(local register-registry (require :fen.core.extensions.register))
(local events (require :fen.core.extensions.events))
(local ext-api (require :fen.core.extensions.loader.api))
(local log (require :fen.util.log))
(local clock (require :fen.util.clock))
(local manifest-mod (require :fen.core.extensions.loader.manifest))
(local discover (require :fen.core.extensions.loader.discover))
(local reload (require :fen.core.extensions.loader.reload))
(local rocks (require :fen.core.extensions.rocks))
(local contrib (require :fen.core.extensions.contrib))

(local M {})

(fn loaded-specs []
  "Loaded specs by name. state never reloads, so a process that /reloads onto
   this code keeps a table from before the field existed: create it lazily."
  (when (= nil state.loaded-specs)
    (set state.loaded-specs {}))
  state.loaded-specs)

(fn record-spec-status! [spec status extra]
  (let [rec {:manifest spec.manifest
             :status status
             :path (or spec.entry-path spec.manifest-path spec.dir)
             :source spec.source
             :version-count (or spec.version-count 1)
             :versions (or spec.versions [])
             :first-party? (or spec.first-party? false)
             :enabled-by spec.enabled-by}]
    (each [k v (pairs (or extra {}))]
      (tset rec k v))
    (tset state.extensions spec.name rec)))

(fn actionable-error [spec err]
  (let [missing (rocks.parse-missing-module err)]
    (if missing
        (rocks.missing-module-message spec missing)
        err)))

(fn record-spec-error! [spec err]
  ;; Tear down partial registrations so a failed extension leaves nothing half-active.
  (register-registry.unregister-by-owner spec.name)
  (let [display-err (actionable-error spec err)]
    (record-spec-status! spec :error {:error (tostring display-err)})
    (log.warn (.. "extension " spec.name " failed: " (tostring display-err)))))

;; A reload stages the owner's new contribution set (contrib.begin!) and swaps it
;; in only on success. On failure the previous version stays serving, marked
;; :stale, and the pass continues with the next owner (#624, #625).
(fn fail-staged! [spec token err]
  (contrib.rollback! token)
  (if (and token.old (. state.extensions spec.name))
      (let [display-err (actionable-error spec err)
            prior (. state.extensions spec.name)]
        (record-spec-status! spec :stale
                             {:error (tostring display-err)
                              :stale-since (or prior.stale-since (clock.now-s))})
        (log.warn (.. "extension " spec.name
                      " reload failed; keeping the previous version (stale): "
                      (tostring display-err))))
      (record-spec-error! spec err)))

(fn entry-shape-error [entry]
  "Describe why a loaded entry has no register fn. `require` caches `true` for
   a module that returned nil, so booleans read as \"returned nothing\"."
  (let [want "a register function or {:register fn}"]
    (case (type entry)
      (where (or :nil :boolean)) (.. "entry returned nothing; it must return "
                                     want)
      :table (.. "entry table has no :register function; it must return " want)
      t (.. "entry must return " want ", got " t))))

(fn try-register-entry! [spec entry]
  "Validate the loaded entry shape and call its register fn under pcall.
   Returns (true nil) on success or (false err) on failure."
  (let [register (manifest-mod.entry-register entry)]
    (if (not (= (type register) :function))
        (values false (entry-shape-error entry))
        (let [api (ext-api.make-api spec.name spec.manifest
                                    {:privileged? spec.first-party?})
              api-with-load (doto api
                              (tset :load
                                    (fn [sibling]
                                      (M.load-sibling spec sibling))))
              (ok? reg-err) (pcall register api-with-load)]
          (if ok? (values true nil) (values false reg-err))))))

(fn load-module-spec! [spec opts]
  "Module-shaped extension: stage a fresh contribution set, require the entry
   module (reloading `:reload-modules` on /reload) and run its register fn.
   Success commits the set and the fingerprints; any failure restores the
   previous version, marked :stale, and returns (false err) instead of raising."
  (let [entry-module (manifest-mod.entry-module-of spec.manifest)
        token (contrib.begin! spec.name)]
    (when (and (or (not opts.reload?) opts.force?)
               (. package.loaded entry-module))
      (tset package.loaded entry-module nil))
    (let [(changes module-err) (if opts.reload?
                                   (reload.clear-reload-modules! spec.manifest
                                                                 [entry-module]
                                                                 opts.yield
                                                                 {:force? opts.force?})
                                   (reload.change-summary (manifest-mod.reload-modules spec.manifest
                                                                                       [entry-module])))]
      (if module-err
          (do
            (fail-staged! spec token module-err)
            (values false (actionable-error spec module-err) changes))
          (let [(ok? entry-or-err) (pcall require entry-module)]
            (if ok?
                (let [(reg-ok? reg-err) (try-register-entry! spec entry-or-err)]
                  (if reg-ok?
                      (do
                        (contrib.commit! token)
                        (reload.commit-summary! changes)
                        (record-spec-status! spec :loaded {})
                        (tset (loaded-specs) spec.name spec)
                        (events.emit {:type :extension-loaded :name spec.name})
                        (values true nil changes))
                      (do
                        (fail-staged! spec token reg-err)
                        (values false (actionable-error spec reg-err) changes))))
                (do
                  (fail-staged! spec token entry-or-err)
                  (values false (actionable-error spec entry-or-err) changes))))))))

(fn load-path-spec! [spec _opts]
  "Path-shaped extension: dofile the entry, call its register fn with the api.
   Staged like load-module-spec!."
  (let [token (contrib.begin! spec.name)
        changes (reload.change-summary (manifest-mod.reload-modules spec.manifest
                                                                    []))
        entry-path (or spec.entry-path
                       (let [manifest-entry (manifest-mod.entry-of spec.manifest)]
                         (if manifest-entry
                             (.. spec.dir "/" manifest-entry)
                             (manifest-mod.entry-path-for-dir spec.dir))))]
    (if (not entry-path)
        (let [err (.. "no entry: set :entry-module or :entry, or place "
                      "init.{fnl,lua} in " spec.dir)]
          (fail-staged! spec token err)
          (values false err changes))
        (do
          (when (reload.file-changed?! entry-path)
            (set changes.checked (+ changes.checked 1))
            (set changes.changed (+ changes.changed 1))
            (table.insert changes.changed-modules entry-path))
          (let [(entry load-err) (manifest-mod.load-file entry-path)]
            (if load-err
                (do
                  (fail-staged! spec token load-err)
                  (values false (actionable-error spec load-err) changes))
                (let [(reg-ok? reg-err) (try-register-entry! spec entry)]
                  (if reg-ok?
                      (do
                        (contrib.commit! token)
                        (reload.commit-summary! changes)
                        (record-spec-status! spec :loaded {})
                        (tset (loaded-specs) spec.name spec)
                        (events.emit {:type :extension-loaded :name spec.name})
                        (values true nil changes))
                      (do
                        (fail-staged! spec token reg-err)
                        (values false (actionable-error spec reg-err) changes))))))))))

(fn presenter-match? [spec opts]
  "True when the spec has no presenter, or its presenter matches opts."
  (let [p (manifest-mod.presenter-of spec.manifest)]
    (or (not p) (= p (or opts.presenter :tui)))))

(fn admissible? [spec opts]
  "Gate that decides whether to even consider the spec at this run mode.
   Disabled specs still pass through so the loader records them with
   :disabled status; load-spec-with-status! is the one that short-circuits
   them before invoking the entry."
  (and (or (not (manifest-mod.interactive-only? spec.manifest))
           opts.interactive?) (presenter-match? spec opts)))

(fn load-spec! [spec opts]
  (if (manifest-mod.entry-module-of spec.manifest)
      (load-module-spec! spec opts)
      (load-path-spec! spec opts)))

(fn load-spec-with-status! [spec opts ext-settings]
  "Run admissibility checks, then load. Returns a summary entry suitable for
   the global summary list. A spec disabled on reload drops its prior
   owner-tagged contributions."
  (let [(enabled? by) (manifest-mod.enabled? spec
                                             (?. ext-settings spec.name
                                                 :enabled))]
    (set spec.enabled-by by)
    (if (not enabled?)
        (do
          (register-registry.unregister-by-owner spec.name)
          (tset (loaded-specs) spec.name nil)
          (record-spec-status! spec :disabled {})
          {:name spec.name
           :status :disabled
           :checked 0
           :changed 0
           :changed-modules []
           :source spec.source
           :version-count (or spec.version-count 1)
           :versions (or spec.versions [])
           :first-party? spec.first-party?})
        (let [declared-missing (manifest-mod.missing-requires-modules spec.manifest)]
          (if (> (length declared-missing) 0)
              (let [err (rocks.missing-modules-message spec declared-missing)]
                (record-spec-error! spec err)
                {:name spec.name
                 :status :error
                 :error (tostring err)
                 :checked 0
                 :changed 0
                 :changed-modules []
                 :source spec.source
                 :version-count (or spec.version-count 1)
                 :versions (or spec.versions [])
                 :first-party? spec.first-party?})
              (let [(ok? err changes) (load-spec! spec opts)]
                {:name spec.name
                 :status (if ok? :loaded :error)
                 :error (if (not ok?) (tostring err))
                 :checked (or (?. changes :checked) 0)
                 :changed (or (?. changes :changed) 0)
                 :changed-modules (or (?. changes :changed-modules) [])
                 :source spec.source
                 :version-count (or spec.version-count 1)
                 :versions (or spec.versions [])
                 :first-party? spec.first-party?}))))))

(fn first-party-failure-message [failures]
  (let [parts []]
    (each [_ f (ipairs failures)]
      (table.insert parts (.. (tostring f.name) ": " (tostring f.error))))
    (.. "first-party extension load failed: " (table.concat parts "; "))))

(fn M.load-sibling [spec sibling]
  "Load a sibling file relative to spec.dir. Used by `(api.load :name)` from
   path-shaped extensions to import sibling helpers without a global namespace.
   Looks for <dir>/<sibling>.fnl then <dir>/<sibling>.lua."
  (let [base (.. spec.dir "/" (tostring sibling))
        candidates [(.. base ".fnl") (.. base ".lua") base]
        path-mod (require :fen.util.path)]
    (var found nil)
    (each [_ candidate (ipairs candidates)]
      (when (and (not found) (path-mod.file-exists? candidate))
        (set found candidate)))
    (if (not found)
        (error (.. "extension " spec.name ": cannot load sibling "
                   (tostring sibling)))
        (let [(value err) (manifest-mod.load-file found)]
          (if err (error err) value)))))

(fn skip-name? [name skip]
  (let [key (tostring name)]
    (or (= true (. (or skip {}) name)) (= true (. (or skip {}) key)))))

(fn include-name? [name only]
  (if (not only)
      true
      (let [key (tostring name)]
        (or (= true (. only name)) (= true (. only key))))))

(fn M.load! [opts ?mode]
  "Discover and load every admissible extension. First-party extensions
   fail-fast: a load error raises after the pass collecting all failures."
  (let [mode (or ?mode {})
        opts (or opts {})
        discover-opts {:interactive? (if (= mode.interactive? nil)
                                         true
                                         mode.interactive?)
                       :presenter (or opts.presenter :tui)
                       :reload? mode.reload?}
        yield! mode.yield
        specs (discover.discover (or opts.extension-paths []) yield!)
        ;; Read at load time so /reload follows settings.json edits.
        ext-settings (. ((. (require :fen.core.settings) :load)) :extensions)
        summaries []
        first-party-failures []
        skip-names mode.skip-names
        only-names mode.only-names]
    (each [_ spec (ipairs specs)]
      (when (and (admissible? spec discover-opts)
                 (include-name? spec.name only-names)
                 (not (skip-name? spec.name skip-names)))
        (let [summary (load-spec-with-status! spec discover-opts ext-settings)]
          (table.insert summaries summary)
          (when (and (= spec.source :first-party) (= summary.status :error))
            (table.insert first-party-failures
                          {:name spec.name :error summary.error}))
          (when yield!
            (yield! {:phase :extension :name spec.name :status summary.status})))))
    (when (> (length first-party-failures) 0)
      (error (first-party-failure-message first-party-failures)))
    (M.summarize summaries)))

;; @doc fen.core.extensions.loader.summarize
;; kind: function
;; signature: (summarize items) -> ExtensionLoadSummary
;; summary: Fold per-extension load entries into aggregate loaded/changed/failed counters plus the original extension list.
;; tags: extensions loader diagnostics
(fn M.summarize [items]
  (let [summary {:extensions [] :loaded 0 :changed 0 :failed 0}]
    (each [_ item (ipairs (or items []))]
      (table.insert summary.extensions item)
      (when (= item.status :loaded)
        (set summary.loaded (+ summary.loaded 1)))
      (when (> (or item.changed 0) 0)
        (set summary.changed (+ summary.changed 1)))
      (when (not= item.status :loaded)
        (set summary.failed (+ summary.failed 1))))
    summary))

;; @doc fen.core.extensions.loader.reload-extension!
;; kind: function
;; signature: (reload-extension! name) -> ok?, err
;; summary: Reload a previously loaded extension by name using its retained spec and interactive TUI reload mode.
;; tags: extensions loader reload
(fn M.reload-extension! [name]
  (let [spec (. (loaded-specs) name)]
    (if spec
        (let [opts {:interactive? true :presenter :tui :reload? true}]
          (let [(ok? err _changes) (load-spec! spec opts)]
            (values ok? err)))
        (values false (.. "extension not loaded: " (tostring name))))))

M

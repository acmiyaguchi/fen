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
(fn begin-staged! [spec]
  "contrib.begin! plus the owner's current :stale-since, captured before
   make-api replaces the owner's record, so a repeated register failure keeps
   the first stale time like a repeated module failure."
  (doto (contrib.begin! spec.name)
    (tset :stale-since (?. state.extensions spec.name :stale-since))))

(fn fail-staged! [spec token err]
  (contrib.rollback! token)
  (if (and token.old (. state.extensions spec.name))
      (let [display-err (actionable-error spec err)]
        (record-spec-status! spec :stale
                             {:error (tostring display-err)
                              :stale-since (or token.stale-since (clock.now-s))})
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

;; A module-shaped reload swaps the owner's modules before its register fn
;; runs, so rolling back the contribution set alone would leave the restored
;; registrations resolving swapped tables (spec/core/reload/model.qnt
;; regMatchesModule). A failed reload also puts back what the pass may have
;; swapped: package.loaded values, the contents of tables reloaded in place,
;; and the fingerprints it committed. Only the owner's manifest modules (minus
;; :reload-exclude, which the pass never runs) and its entry are covered;
;; modules they newly required stay loaded.

(fn list-has? [xs x]
  (accumulate [found? false _ v (ipairs (or xs [])) &until found?]
    (= v x)))

(fn raw-copy [t]
  (let [out {}]
    (var k (next t))
    (while (not= k nil)
      (tset out k (rawget t k))
      (set k (next t k)))
    out))

(fn restore-raw! [t contents]
  (var k (next t))
  (while (not= k nil)
    (let [following (next t k)]
      (rawset t k nil)
      (set k following)))
  (each [k v (pairs contents)]
    (rawset t k v)))

(fn module-snapshot [manifest entry-module drop-entry?]
  "What a failed reload restores: each non-excluded reload module and a
   dropped entry (package.loaded value plus raw table contents), and the prior
   fingerprint of every reload module, excluded ones too, since the module
   pass commits theirs as well. Fingerprint keys follow reload.fnl's
   `module:<name>`."
  (let [mods (manifest-mod.reload-modules manifest [entry-module])
        excluded (manifest-mod.reload-exclude manifest)
        fps (or state.reload-fingerprints {})
        loaded []
        fingerprints []
        protected {}]
    (fn protect! [m]
      (when (not (. protected m))
        (tset protected m true)
        (let [v (. package.loaded m)]
          (table.insert loaded
                        {:name m
                         :value v
                         :contents (when (= (type v) :table) (raw-copy v))}))))

    (each [_ m (ipairs mods)]
      (let [protected? (not (list-has? excluded m))
            key (.. "module:" (tostring m))]
        (when protected? (protect! m))
        (table.insert fingerprints
                      {: key
                       :value (. fps key)
                       :retry? (and protected? (not= nil (. package.loaded m)))})))
    (when drop-entry? (protect! entry-module))
    {: loaded : fingerprints}))

(fn restore-modules! [snapshot]
  (each [_ rec (ipairs snapshot.loaded)]
    (when rec.contents
      (restore-raw! rec.value rec.contents))
    (tset package.loaded rec.name rec.value))
  (let [fps state.reload-fingerprints]
    (when fps
      (each [_ rec (ipairs snapshot.fingerprints)]
        (tset fps rec.key (if (and (= nil rec.value) rec.retry?)
                              ;; Recovery cleared this baseline: retry the
                              ;; module restored to its old code next time.
                              reload.RETRY-FINGERPRINT
                              rec.value))))))

(fn reload-pending? [summary]
  (or (> summary.changed 0) (> (length (or summary.unresolved-modules [])) 0)))

(fn load-module-spec! [spec opts]
  "Module-shaped extension: stage a fresh contribution set, require the entry
   module (reloading `:reload-modules` on /reload) and run its register fn.
   Success commits the set and the fingerprints; any failure restores the
   previous version (contributions and swapped modules), marked :stale, and
   returns (false err) instead of raising."
  (let [entry-module (manifest-mod.entry-module-of spec.manifest)
        token (begin-staged! spec)
        mods (manifest-mod.reload-modules spec.manifest [entry-module])
        ;; A first load re-requires the entry; a forced reload re-requires an
        ;; entry the module pass will not reload in place. Dropped just before
        ;; the require, so a module failure never loses the entry's identity.
        drop-entry? (or (not opts.reload?)
                        (and opts.force?
                             (or (not (list-has? mods entry-module))
                                 (list-has? (manifest-mod.reload-exclude spec.manifest)
                                            entry-module))))
        ;; Unchanged fast path: one fingerprint probe, no snapshot, no module
        ;; pass. Its commit matches what the pass commits when nothing reloads.
        probe (when (and opts.reload? (not opts.force?))
                (reload.change-summary mods))
        snapshot (when (and opts.reload?
                            (or opts.force? (reload-pending? probe)))
                   (module-snapshot spec.manifest entry-module drop-entry?))
        (changes module-err) (if (not opts.reload?)
                                 (reload.change-summary mods)
                                 snapshot
                                 (reload.clear-reload-modules! spec.manifest
                                                               [entry-module]
                                                               opts.yield
                                                               {:force? opts.force?})
                                 (do
                                   (reload.commit-summary! probe)
                                   (values probe nil)))]
    (fn fail! [err]
      (when snapshot
        (restore-modules! snapshot))
      (fail-staged! spec token err)
      (values false (actionable-error spec err) changes))

    (if module-err
        (fail! module-err)
        (do
          (when drop-entry?
            ;; This require recompiles outside the module pass, so it must
            ;; drop cached macro modules itself: a first load after an
            ;; unload, or a forced reload of an excluded entry, would
            ;; otherwise expand with a stale fennel.macro-loaded entry.
            (reload.forget-macros! changes)
            (tset package.loaded entry-module nil))
          (let [(ok? entry-or-err) (pcall require entry-module)]
            (if ok?
                (let [(reg-ok? reg-err) (try-register-entry! spec entry-or-err)]
                  (if reg-ok?
                      (do
                        (contrib.commit! token)
                        ;; A reload's module pass already committed every
                        ;; fingerprint, a reloaded module's after it ran;
                        ;; committing the pass's observations again would
                        ;; replace the retry sentinel of a module whose source
                        ;; changed before it ran.
                        (when (not opts.reload?)
                          (reload.commit-summary! changes))
                        (record-spec-status! spec :loaded {})
                        (tset (loaded-specs) spec.name spec)
                        (events.emit {:type :extension-loaded :name spec.name})
                        (values true nil changes))
                      (fail! reg-err)))
                (fail! entry-or-err)))))))

(fn load-path-spec! [spec _opts]
  "Path-shaped extension: dofile the entry, call its register fn with the api.
   Staged like load-module-spec!."
  (let [token (begin-staged! spec)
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
        ;; Per-spec load mode: the admissibility view plus the reload controls
        ;; a recovery needs to reach every module (force? re-runs unchanged
        ;; modules; yield paces the pass module by module).
        load-opts {:interactive? discover-opts.interactive?
                   :presenter discover-opts.presenter
                   :reload? discover-opts.reload?
                   :force? (= mode.force? true)
                   :yield yield!}
        specs (discover.discover (or opts.extension-paths []) yield!)
        ;; Read at load time so /reload follows settings.json edits.
        ext-settings (. ((. (require :fen.core.settings) :load)) :extensions)
        summaries []
        first-party-failures []
        skip-names mode.skip-names
        only-names mode.only-names]
    ;; Rank every discovered owner in discovery (priority) order before any
    ;; loads, so an owner first loaded later (enabled, or reached by a scoped
    ;; pass) folds in its discovery slot, as a fresh start would place it.
    (contrib.reserve-order! (icollect [_ spec (ipairs specs)]
                              spec.name))
    (each [_ spec (ipairs specs)]
      (when (and (admissible? spec discover-opts)
                 (include-name? spec.name only-names)
                 (not (skip-name? spec.name skip-names)))
        (let [summary (load-spec-with-status! spec load-opts ext-settings)]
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

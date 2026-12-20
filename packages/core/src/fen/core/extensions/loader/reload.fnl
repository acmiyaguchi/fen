;; Per-module fingerprint tracking for extension reload; fingerprints live on
;; core.extensions.state so they survive a /reload of this module.

(local state (require :fen.core.extensions.state))
(local checksum (require :fen.util.checksum))
(local macro-deps (require :fen.util.macro_deps))
(local flat (require :fen.core.extensions.loader.flat))
(local manifest-mod (require :fen.core.extensions.loader.manifest))
(local compiler (require :fen.core.extensions.loader.compiler))
(local clock (require :fen.util.clock))
(local path (require :fen.util.path))
(local reloadable (require :fen.core.extensions.loader.reloadable))

(local M {})

(fn list-has? [xs x]
  (var found false)
  (each [_ v (ipairs (or xs []))]
    (when (= v x) (set found true)))
  found)

(fn fp-cache []
  (when (not state.reload-fingerprints)
    (set state.reload-fingerprints {}))
  state.reload-fingerprints)

(fn fingerprint-change [key fp]
  "Compare a fingerprint with the last successful snapshot without mutating it."
  (if (not fp)
      (values false false)
      (let [old (. (fp-cache) key)]
        (values (and old (not= old fp.fingerprint)) true))))

(fn commit-fingerprint! [key fp]
  (when fp
    (tset (fp-cache) key fp.fingerprint)))

(fn changed-fingerprint?! [key fp]
  (let [(changed? _resolved?) (fingerprint-change key fp)]
    (commit-fingerprint! key fp)
    changed?))

(fn module-fingerprint [modname]
  "Flat first-party extensions load through a custom searcher, so the checksum
   backend cannot find their source; fall back to the flat source path."
  ;; Imported macro modules are part of a module's source: an edit to one
  ;; must change the fingerprint of every module compiled with it.
  (macro-deps.extend (or (checksum.module-fingerprint modname)
                         (let [source (flat.source-path modname)]
                           (when source
                             (checksum.file-fingerprint source))))))

(fn module-observation [modname]
  (let [key (.. "module:" (tostring modname))
        fp (module-fingerprint modname)
        (changed? resolved?) (fingerprint-change key fp)]
    {:key key :fingerprint fp :changed? changed? :resolved? resolved?}))

(fn module-change [modname]
  (let [observation (module-observation modname)]
    (commit-fingerprint! observation.key observation.fingerprint)
    (values observation.changed? observation.resolved?)))

(fn commit-observation! [summary modname]
  (let [observation (?. summary :observations modname)]
    (when observation
      (commit-fingerprint! observation.key observation.fingerprint))))

;; @doc fen.core.extensions.loader.reload.RETRY-FINGERPRINT
;; kind: value
;; signature: RETRY-FINGERPRINT : string
;; summary: Fingerprint committed for a module whose source may not be the one that ran; it never equals a real fingerprint, so the next reload re-runs the module.
;; tags: extensions loader reload fingerprint
(set M.RETRY-FINGERPRINT "fen:reload-retry")

(fn commit-reloaded! [observation modname ?compiled]
  "Commit the fingerprint of a module that just reloaded. A pass observes a
   module before running it, so an edit in between would commit a
   fingerprint for source that did not run; then a later edit back to the
   observed source would go unseen (spec/core/reload/proofs/loader
   staleDetected). Commit the observation only when the source that ran is
   the source on disk now and that source still has the observed
   fingerprint, and the retry sentinel otherwise. A module run through
   require read its source just now; a compiled module ran the text the
   compiler worker read, possibly several yields earlier, expanded with the
   macro module texts it read then (compiler.source-current? checks both)."
  (when (and observation observation.fingerprint)
    (let [ran-current? (or (= nil ?compiled)
                           (compiler.source-current? ?compiled))
          now (module-fingerprint modname)]
      (tset (fp-cache) observation.key
            (if (and ran-current? now
                     (= now.fingerprint observation.fingerprint.fingerprint))
                observation.fingerprint.fingerprint
                M.RETRY-FINGERPRINT)))))

;; @doc fen.core.extensions.loader.reload.file-changed?!
;; kind: function
;; signature: (file-changed?! file-path) -> boolean
;; summary: Update and compare the cached fingerprint for a path-shaped extension file, returning true only after a prior baseline changed.
;; tags: extensions loader reload fingerprint
(fn M.file-changed?! [file-path]
  (changed-fingerprint?! (.. "file:" (tostring file-path))
                         (checksum.file-fingerprint file-path)))

(fn M.change-summary [mods]
  "Probe each module for a fingerprint change without committing it (#625).
   Returns the summary the caller folds into the per-extension reload report;
   `commit-summary!` (or a successful module reload) commits a fingerprint."
  (let [summary {:checked 0
                 :changed 0
                 :changed-modules []
                 :unresolved-modules []
                 :observations {}}]
    (each [_ modname (ipairs (or mods []))]
      (set summary.checked (+ summary.checked 1))
      (let [observation (module-observation modname)
            changed? observation.changed?
            resolved? observation.resolved?]
        (tset summary.observations modname observation)
        (when changed?
          (set summary.changed (+ summary.changed 1))
          (table.insert summary.changed-modules modname))
        ;; No source fingerprint = no unchanged fast path (package.preload extensions).
        (when (not resolved?)
          (table.insert summary.unresolved-modules modname))))
    summary))

;; @doc fen.core.extensions.loader.reload.commit-summary!
;; kind: function
;; signature: (commit-summary! summary) -> nil
;; summary: Commit every fingerprint a change-summary observed; called after the modules it describes loaded successfully.
;; tags: extensions loader reload fingerprint
(fn M.commit-summary! [summary]
  (each [modname _ (pairs (or (?. summary :observations) {}))]
    (commit-observation! summary modname)))

;; @doc fen.core.extensions.loader.reload.forget-macros!
;; kind: function
;; signature: (forget-macros! summary) -> nil
;; summary: Drop from fennel.macro-loaded the macro closure of every module a change-summary observed; call before recompiling them in process outside the module pass.
;; tags: extensions loader reload fennel macros
(fn M.forget-macros! [summary]
  (each [_ observation (pairs (or (?. summary :observations) {}))]
    (macro-deps.forget! (?. observation :fingerprint :macros))))

(fn install-in-place! [modname old new]
  (let [installed (if (and (= (type old) :table) (= (type new) :table))
                      (do
                        (each [k _ (pairs old)] (tset old k nil))
                        (each [k v (pairs new)] (tset old k v))
                        old)
                      new)]
    (tset package.loaded modname installed)))

(fn reload-module-in-place! [modname ?observation]
  "Re-run modname through require, preserving table identity on success.
   Fennel caches macro modules in fennel.macro-loaded, so drop the module's
   macro closure first: the compile must expand with the macro sources on
   disk now, whether or not this pass saw them change (a failed expansion
   can leave an edited macro cached after the edit is reverted)."
  (macro-deps.forget! (?. ?observation :fingerprint :macros))
  (let [old (. package.loaded modname)]
    (tset package.loaded modname nil)
    (let [(ok? new) (pcall require modname)]
      (if (not ok?)
          (do
            (tset package.loaded modname old)
            (values false new))
          (do
            (install-in-place! modname old new)
            (values true nil))))))

(fn reload-compiled-module-in-place! [modname compiled]
  "Execute worker-produced Lua with require's loader arguments and preserve
   the same export-table identity contract as the normal require path."
  (let [old (. package.loaded modname)
        (chunk load-err) (_G.load compiled.lua (.. "@" compiled.path) :t)]
    (if (not chunk)
        (values false load-err :lua-load)
        (do
          (tset package.loaded modname nil)
          (let [(ok? new) (pcall chunk modname compiled.path)]
            (if (not ok?)
                (do
                  (tset package.loaded modname old)
                  (values false new :execution))
                (do
                  ;; Match require's `true` sentinel for loaders that return nil.
                  (install-in-place! modname old
                                     (or new (. package.loaded modname) true))
                  (values true nil nil))))))))

(fn dev-overlay-fnl? [file-path]
  (and (= (type file-path) :string) (= (string.sub file-path -4) ".fnl")
       ;; FEN_DEV_PATH is read via the injectable fen.util.path VFS backend, not os.getenv.
       (let [roots (string.gmatch (or (path.getenv :FEN_DEV_PATH) "") "[^:]+")]
         (var found? false)
         (each [root roots]
           (when (= (string.sub file-path 1 (+ (length root) 1)) (.. root "/"))
             (set found? true)))
         found?)))

(fn M.clear-reload-modules! [manifest fallback ?yield ?opts]
  "Reload manifest.reload-modules (or `fallback`) from the first changed
   module onward, skipping reload-exclude. `:force?` is reserved for an
   explicit registry recovery, which needs known extension bootstrap paths to
   re-run even when files did not change.
   Returns (summary nil) or (summary err) at the first module that fails; that
   module is restored and later ones are not run. A fingerprint is committed
   only for a module that is unchanged or reloaded successfully, so a failed
   module is retried by the next reload (#625)."
  (let [mods (manifest-mod.reload-modules manifest fallback)
        excluded (manifest-mod.reload-exclude manifest)
        summary (M.change-summary mods)
        changed {}
        force? (= (?. ?opts :force?) true)]
    (each [_ modname (ipairs summary.changed-modules)]
      (tset changed modname true))
    (each [_ modname (ipairs (or summary.unresolved-modules []))]
      (tset changed modname true))
    (when force?
      (each [_ modname (ipairs mods)]
        (tset changed modname true)))
    ;; Manifests list dependencies before consumers: reload from the first changed
    ;; module onward so downstream captures refresh in declaration order.
    (var reload? false)
    (var failure nil)
    (each [_ modname (ipairs mods) &until failure]
      (when (. changed modname) (set reload? true))
      (if (and reload? (not (list-has? excluded modname)))
          (let [observation (?. summary :observations modname)
                (ok? err) (reload-module-in-place! modname observation)]
            (if ok?
                (commit-reloaded! observation modname)
                (set failure (.. "reload " (tostring modname) ": "
                                 (tostring err))))
            (when (and ?yield (not failure))
              (?yield {:phase :extension-module :module modname})))
          (commit-observation! summary modname)))
    (values summary failure)))

(fn M.core-modules []
  "Derive the reloadable core set from package.loaded instead of a hand-kept
   list: every loaded `fen.*` module except `fen.extensions.*` and the
   persistent-identity modules, sorted for deterministic reload order."
  (let [out []]
    (each [modname (pairs package.loaded)]
      (when (reloadable.core-reloadable? modname)
        (table.insert out modname)))
    (table.sort out)
    out))

;; @doc fen.core.extensions.loader.reload.snapshot-core!
;; kind: function
;; signature: (snapshot-core!) -> nil
;; summary: Baseline fingerprints for the currently-loaded core modules so the first /reload after startup reports only real changes.
;; tags: extensions loader reload fingerprint
(fn M.snapshot-core! []
  (each [_ m (ipairs (M.core-modules))]
    (module-change m)))

;; @doc fen.core.extensions.loader.reload.reload-core!
;; kind: function
;; signature: (reload-core! ?yield ?opts) -> (ok-count [failure] ReloadCoreSummary)
;; summary: Skip recompilation when no core source changed; otherwise reload all currently-loaded core modules in place to refresh captured dependencies, yielding periodically and returning counts plus failures.
;; tags: extensions loader reload
(fn M.reload-core! [?yield ?opts]
  ;; Runs on every /reload, including the fast path, so config/model caches never go stale.
  (let [models (require :fen.core.llm.models)]
    (models.invalidate-caches!))
  (var reload-count 0)
  (var processed-count 0)
  (let [failures []
        changed-modules []
        mods (M.core-modules)
        observations []
        prior-failures (or state.reload-core-failures {})
        diagnostics []]
    (set state.reload-core-failures prior-failures)
    ;; A failure record is only cleared by reloading its module, so drop records
    ;; for modules no longer loaded: they could never clear and would force
    ;; reload-all forever. (Clearing fields during `pairs` is allowed in Lua.)
    (each [m _ (pairs prior-failures)]
      (when (not (list-has? mods m))
        (tset prior-failures m nil)))
    ;; If anything changed, reload the complete core set: modules that capture
    ;; dependency functions would otherwise keep stale consumers.
    (each [_ m (ipairs mods)]
      (let [observation (module-observation m)]
        (table.insert observations {:module m :observation observation})
        (when observation.changed?
          (table.insert changed-modules m))))
    (let [reload-all? (or (?. ?opts :force?) (not= nil (next prior-failures))
                          (> (length changed-modules) 0)
                          (accumulate [unresolved? false _ item (ipairs observations)]
                            (or unresolved? (not item.observation.resolved?))))
          candidates []]
      ;; Only concrete .fnl paths under FEN_DEV_PATH use the compiler batch.
      (when reload-all?
        (each [_ item (ipairs observations)]
          (let [fp item.observation.fingerprint]
            (when (and fp (dev-overlay-fnl? fp.path))
              (table.insert candidates {:module item.module :path fp.path})))))
      (let [source-start (clock.monotonic-ms)
            batch (compiler.compile! candidates ?yield)
            source-ms (- (clock.monotonic-ms) source-start)]
        (table.insert diagnostics
                      {:phase :compiler
                       :elapsed-ms source-ms
                       :status batch.status
                       :modules (length candidates)})
        (if (= batch.status :failed)
            ;; Compilation is transactional: on batch error execute no module at all.
            ;; Record every withheld module as failed so the next reload retries
            ;; even when no fingerprint changes: a forced reload of unchanged
            ;; sources, or one after recovery cleared the baseline, would
            ;; otherwise commit fresh fingerprints and keep the old core running.
            (do
              (each [_ item (ipairs observations)]
                (tset prior-failures item.module true))
              (table.insert failures (.. "compiler: " (tostring batch.error)))
              (table.insert diagnostics
                            {:phase :compiler-error
                             :error (tostring batch.error)}))
            (each [_ item (ipairs observations)]
              (let [m item.module
                    observation item.observation
                    compiled (and (= batch.status :ok) (. batch.outputs m))]
                (if reload-all?
                    (let [started (clock.monotonic-ms)
                          (ok? err phase) (if compiled
                                              (reload-compiled-module-in-place! m
                                                                                compiled)
                                              (reload-module-in-place! m
                                                                       observation))
                          elapsed (- (clock.monotonic-ms) started)]
                      (when compiled
                        (table.insert diagnostics
                                      {:phase (or phase :execution)
                                       :module m
                                       :source compiled.path
                                       :elapsed-ms elapsed}))
                      (if ok?
                          (do
                            (set reload-count (+ reload-count 1))
                            (tset prior-failures m nil)
                            (commit-reloaded! observation m (or compiled nil)))
                          (do
                            (tset prior-failures m true)
                            (table.insert failures (.. m ": " (tostring err))))))
                    (commit-fingerprint! observation.key
                                         observation.fingerprint))
                (set processed-count (+ processed-count 1))
                (when ?yield (?yield {:phase :core :module m})))))))
    (values reload-count failures
            {:checked (length mods)
             :reloaded reload-count
             :changed (length changed-modules)
             :changed-modules changed-modules
             :failed (length failures)
             :diagnostics diagnostics})))

M

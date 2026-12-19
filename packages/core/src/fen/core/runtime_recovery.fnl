;; Scoped runtime recovery: mutates only listed registry buckets; session, UI identity, diagnostics, logs, overlays, and the state table stay intact.

(local state (require :fen.core.extensions.state))
(local util (require :fen.core.extensions.util))
(local contrib (require :fen.core.extensions.contrib))

(local M {})

;; Every contrib view target (plus :hooks below), the loader records and the
;; reload fingerprints. A view missing here would keep serving pre-recovery
;; records until its next rebuild.
(local REGISTRY-BUCKETS [:handlers
                         :tools-extra
                         :commands-extra
                         :controls-extra
                         :status-extra
                         :panel-extra
                         :presenters
                         :introspectors-extra
                         :actions-extra
                         :providers
                         :auth-backends
                         :session-backends
                         :input-handlers
                         :prompt-fragments
                         :extensions
                         :reload-fingerprints])

(fn copy-list [items]
  (let [out []]
    (each [_ item (ipairs items)]
      (table.insert out item))
    out))

;; @doc fen.core.runtime_recovery.supported-scopes
;; kind: function
;; signature: (supported-scopes) -> [keyword]
;; summary: Return the small explicit set of runtime recovery scopes accepted by deferred reload requests.
;; tags: reload recovery runtime
(fn M.supported-scopes [] [:registries])

;; @doc fen.core.runtime_recovery.recover!
;; kind: function
;; signature: (recover! scope) -> RecoveryResult|nil, error
;; summary: Reset the per-owner contribution store and the declared registry buckets for scope, preserving session, UI table identity, logs, diagnostics, overlays, and other persistent extension state.
;; tags: reload recovery runtime extensions
(fn M.recover! [scope]
  (if (not= scope :registries)
      (values nil "unsupported recovery scope")
      (do
        ;; The views are folds over contrib's per-owner sets. Forget the sets
        ;; too, or the next rebuild of a view re-serves pre-recovery records
        ;; and a failed re-register rolls back to them as if they were the
        ;; owner's previous version. Ranks are re-reserved in discovery order
        ;; by the reload's extension pass, as on a fresh start.
        (contrib.reset!)
        (each [_ bucket (ipairs REGISTRY-BUCKETS)]
          (let [value (. state bucket)]
            (when (= (type value) :table)
              (util.clear-table value))))
        ;; `hooks` is a persistent container; clear the before-tool bucket, not its table shape.
        (when (and state.hooks state.hooks.before-tool)
          (util.clear-table state.hooks.before-tool))
        ;; The old session backend is registry-owned and must not be reused after bootstrap installs a fresh one.
        (when state.session
          (set state.session.backend nil))
        ;; Preserve `state.ui` table identity across reload; only its presenter slot is recoverable.
        (when state.ui
          (set state.ui.slot nil))
        {:scope :registries
         :buckets (doto (copy-list REGISTRY-BUCKETS)
                    (table.insert :hooks)
                    (table.insert :contributions))
         :preserved [:session :ui :logs :errors :dev-overlay :runtime-info]})))

M

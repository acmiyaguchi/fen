;; Protected calls behind the injectable fen.util.protect.backend seam (#696).
;;
;; Core and util code call `protect.call` instead of the `xpcall` global, so a
;; host whose Lua lacks `xpcall`, or needs another implementation, swaps one
;; backend instead of patching a global.
;;
;; Backend contract: a table with one field,
;;   (xpcall f handler ...) -> (true ...results) | (false handler-result)
;; with the semantics of Lua 5.4 `xpcall`:
;; - `f` is called with the extra arguments; on success every return value
;;   passes through unchanged.
;; - On error the backend returns false and `(handler err)`; `handler` is the
;;   caller's function, passed through untouched (it defaults to
;;   `debug.traceback`, which most sites use).
;; - Yield-transparent: a coroutine yield inside `f` must reach whoever resumes
;;   the caller, and the resumed values must flow back into `f`. `agent.step`
;;   runs cooperative turns through this boundary.
;; A backend that runs `f` in its own coroutine (forwarding yields outward)
;; calls `handler` only after that coroutine has unwound; when `handler` is
;; `debug.traceback` it should return `(debug.traceback co (tostring err))` so
;; the traceback reports the failed coroutine's stack. Custom handlers that
;; call `debug.traceback` themselves then see the backend's stack instead.
;;
;; The default backend (fen.util.protect.backends.native) is the host `xpcall`.
;; Hosts inject theirs by pre-loading package.loaded["fen.util.protect.backend"]
;; before first require.

;; Backend resolved once at load; /reload re-requires it; tests pre-load package.loaded first.
(local backend (require :fen.util.protect.backend))

(local M {})

;; @doc fen.util.protect.call
;; kind: function
;; signature: (call f ?handler ...) -> (ok? ...)
;; summary: Call f with xpcall semantics through the injectable protect backend; handler defaults to debug.traceback.
;; tags: util protect xpcall error seam
(fn M.call [f ?handler ...]
  (backend.xpcall f (or ?handler debug.traceback) ...))

M

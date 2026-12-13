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
;;   passes through unchanged (trailing nils included).
;; - On error the backend returns false and the handler's result. It calls
;;   `(handler err ?failed-co)`: a backend that runs the handler on the failing
;;   stack (native `xpcall`) passes only `err`; one that runs `f` in its own
;;   coroutine and calls the handler after that coroutine has unwound passes
;;   the dead coroutine as `failed-co`, so the handler can report its stack
;;   with `(debug.traceback failed-co msg)`. The error object reaches the
;;   handler unchanged (cancel markers rely on identity).
;; - Yield-transparent: a coroutine yield inside `f` must reach whoever resumes
;;   the caller, and the resumed values must flow back into `f`. `agent.step`
;;   runs cooperative turns through this boundary.
;; The default handler is `protect.traceback`, so the host must provide
;; `debug.traceback`.
;;
;; Logical identity: a coroutine-based backend runs `f` in a child coroutine,
;; so `coroutine.running` inside `f` is not the caller's. Code that compares
;; coroutine identity (job ownership, file mutex owners, "am I in a
;; coroutine") uses `protect.running`, which maps a protect child back to the
;; coroutine that made the outermost protected call. Backends need no extra
;; support: `call` records the mapping when `f` starts.
;;
;; Hosts that compile .fnl at runtime must still keep a global `xpcall`: the
;; Fennel compiler calls it (Picotron's bundled fennel.lua does). This seam
;; only removes fen's own direct dependency on it.
;;
;; The default backend (fen.util.protect.backends.native) is the host `xpcall`.
;; Hosts inject theirs by pre-loading package.loaded["fen.util.protect.backend"]
;; before first require.

;; Backend resolved once at load; /reload re-requires it; tests pre-load package.loaded first.
(local backend (require :fen.util.protect.backend))
(local state (require :fen.util.protect.state))

(local M {})

;; @doc fen.util.protect.running
;; kind: function
;; signature: (running) -> (co main?)
;; summary: Like coroutine.running, but inside a protected call made through a coroutine-based backend it returns the caller's logical coroutine.
;; tags: util protect coroutine identity
(fn M.running []
  (let [(co main?) (coroutine.running)
        owner (. state.owners co)]
    (if owner
        (values owner.co owner.main?)
        (values co main?))))

;; @doc fen.util.protect.traceback
;; kind: function
;; signature: (traceback err ?failed-co) -> string|err
;; summary: Default protect handler: debug.traceback of the failing stack, read from ?failed-co when a coroutine backend passes it; non-string errors pass through.
;; tags: util protect xpcall traceback
(fn M.traceback [err ?failed-co]
  (if ?failed-co
      (debug.traceback ?failed-co err)
      (debug.traceback err 2)))

;; @doc fen.util.protect.call
;; kind: function
;; signature: (call f ?handler ...) -> (ok? ...)
;; summary: Call f with xpcall semantics through the injectable protect backend; handler (err ?failed-co) defaults to protect.traceback.
;; tags: util protect xpcall error seam
(fn M.call [f ?handler ...]
  (let [(owner main?) (M.running)]
    (backend.xpcall (fn [...]
                      (let [co (coroutine.running)]
                        (when (not= co owner)
                          (tset state.owners co {:co owner : main?})))
                      (f ...)) (or ?handler M.traceback)
                    ...)))

M

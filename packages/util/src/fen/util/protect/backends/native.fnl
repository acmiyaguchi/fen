;; Default backend: the host Lua's own `xpcall`, yield-transparent on Lua 5.4.

(local M {})

;; @doc fen.util.protect.backends.native.xpcall
;; kind: function
;; signature: (xpcall f handler ...) -> (ok? ...)
;; summary: Call f through the host Lua xpcall, passing every result or the handler result through.
;; tags: util protect xpcall native
(fn M.xpcall [f handler ...]
  (xpcall f handler ...))

M

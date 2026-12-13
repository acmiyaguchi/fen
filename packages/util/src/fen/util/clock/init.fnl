;; Wall/monotonic clock and sleep in their own module so the agent hot path never pulls in the subprocess surface.

;; Backend resolved once at load; /reload re-requires it; tests pre-load package.loaded first.
(local backend (require :fen.util.clock.backend))

;; An injected backend must provide every primitive: fail here, naming the gap,
;; rather than with "attempt to call a nil value" deep in a caller.
(each [_ f (ipairs [:monotonic-ms :now-ms :sleep-ms])]
  (when (not= (type (?. backend f)) :function)
    (error (.. "fen.util.clock: backend module fen.util.clock.backend lacks required function "
               f) 0)))

(local M {})

;; @doc fen.util.clock.monotonic-ms
;; kind: function
;; signature: (monotonic-ms) -> number
;; summary: Return a monotonic clock reading in milliseconds via the injectable clock backend.
;; tags: util clock time monotonic
(fn M.monotonic-ms []
  (backend.monotonic-ms))

;; @doc fen.util.clock.now-ms
;; kind: function
;; signature: (now-ms) -> number
;; summary: Return wall-clock epoch milliseconds via the injectable clock backend.
;; tags: util clock time wall-clock
(fn M.now-ms []
  (backend.now-ms))

;; @doc fen.util.clock.now-s
;; kind: function
;; signature: (now-s) -> integer
;; summary: Return whole wall-clock epoch seconds derived from now-ms; backends still only provide now-ms.
;; tags: util clock time wall-clock
(fn M.now-s []
  (math.floor (/ (backend.now-ms) 1000)))

;; @doc fen.util.clock.sleep-ms
;; kind: function
;; signature: (sleep-ms ms) -> nil
;; summary: Sleep for the given number of milliseconds via the injectable clock backend.
;; tags: util clock time sleep
(fn M.sleep-ms [ms]
  (backend.sleep-ms ms))

M

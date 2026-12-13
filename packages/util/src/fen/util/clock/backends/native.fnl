;; Default backend: fen_process monotonic_ms/sleep_ms plus LuaSocket's sub-second wall clock (bundled in every fen binary).

(local native (require :fen_process))
(local socket-core (require :socket.core))

(local M {})

;; @doc fen.util.clock.backends.native.monotonic-ms
;; kind: function
;; signature: (monotonic-ms) -> number
;; summary: Return a monotonic millisecond reading from the fen_process native clock, erroring if it is unavailable.
;; tags: util clock time monotonic native
(fn M.monotonic-ms []
  (let [(ms err) (native.monotonic_ms)]
    (if ms ms (error (.. "monotonic_ms failed: " (tostring err))))))

;; @doc fen.util.clock.backends.native.now-ms
;; kind: function
;; signature: (now-ms) -> number
;; summary: Return wall-clock epoch milliseconds (integer) from LuaSocket's socket.core gettime.
;; tags: util clock time wall-clock native
(fn M.now-ms []
  (math.floor (* (socket-core.gettime) 1000)))

;; @doc fen.util.clock.backends.native.sleep-ms
;; kind: function
;; signature: (sleep-ms ms) -> nil
;; summary: Sleep for ms milliseconds using the fen_process native sleep.
;; tags: util clock time sleep native
(fn M.sleep-ms [ms]
  (native.sleep_ms ms))

M

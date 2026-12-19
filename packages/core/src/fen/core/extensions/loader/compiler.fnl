;; One-shot compiler worker for development-overlay core reloads; only a complete
;; successful batch is eligible for application in the long-lived VM.

(local process (require :fen.util.process))
(local clock (require :fen.util.clock))
(local binary (require :fen.core.binary))

(local M {})

;; Records are length-framed because generated Lua can contain arbitrary bytes.
;; Each record carries the source text the worker compiled, so the loader can
;; tell whether the module it runs is still the source on disk.
(local WORKER "local fennel=require('fennel')
local function read(path) local f,err=io.open(path,'rb'); assert(f,err); local s=f:read('*a'); f:close(); return s end
for i=1,#arg,2 do
  local mod,path=arg[i],arg[i+1]
  local src=read(path)
  local ok,lua=pcall(fennel.compileString,src,{filename=path})
  if not ok then error(path..': '..tostring(lua), 0) end
  io.write('FEN-COMPILE\\t',#mod,'\\t',#path,'\\t',#lua,'\\t',#src,'\\n',mod,path,lua,src)
end")

(fn parse-output [text expected]
  (let [out {}
        n (length text)]
    (var pos 1)
    (while (<= pos n)
      (let [newline (string.find text "\n" pos true)]
        (when (not newline)
          (error "compiler worker returned an incomplete header"))
        (let [header (string.sub text pos (- newline 1))
              (ml pl ll sl) (string.match header
                                          "^FEN%-COMPILE\t(%d+)\t(%d+)\t(%d+)\t(%d+)$")
              _header (when (not ml)
                        (error "compiler worker returned an invalid header"))
              mod-len (tonumber ml)
              path-len (tonumber pl)
              lua-len (tonumber ll)
              source-len (tonumber sl)
              body-start (+ newline 1)
              mod-end (+ body-start mod-len -1)
              path-start (+ mod-end 1)
              path-end (+ path-start path-len -1)
              lua-start (+ path-end 1)
              lua-end (+ lua-start lua-len -1)
              source-start (+ lua-end 1)
              source-end (+ source-start source-len -1)]
          (when (> source-end n)
            (error "compiler worker returned a truncated record"))
          (let [mod (string.sub text body-start mod-end)
                path (string.sub text path-start path-end)
                compiled-lua (string.sub text lua-start lua-end)
                source (string.sub text source-start source-end)]
            (when (or (not (. expected mod)) (not= (. expected mod) path))
              (error (.. "compiler worker returned an unexpected module " mod)))
            (when (. out mod)
              (error (.. "compiler worker returned duplicate module " mod)))
            (tset out mod {:module mod
                           :path path
                           :lua compiled-lua
                           :source source})
            (set pos (+ source-end 1))))))
    out))

;; @doc fen.core.extensions.loader.compiler.source-current?
;; kind: function
;; signature: (source-current? output) -> boolean
;; summary: Whether the file a compiled output came from still holds the source text the worker compiled.
;; tags: extensions loader reload compiler
(fn M.source-current? [output]
  (let [(f _err) (io.open output.path :rb)]
    (if (not f)
        false
        (let [now (f:read "*a")]
          (f:close)
          (= now output.source)))))

(fn M.compile! [candidates ?yield!]
  "Candidates are ordered {:module :path} records. Unsupported when this
   process cannot identify its own executable; callers retain normal require
   fallback in that case. A nonzero worker exit is a batch failure, never a
   partial result."
  (if (= (length (or candidates [])) 0)
      {:status :ok :outputs {} :duration-ms 0}
      (let [bin (binary.path)]
        (if (not bin)
            {:status :unsupported :reason "fen executable unavailable"}
            (let [argv [bin :eval WORKER]
                  expected {}]
              (each [_ candidate (ipairs candidates)]
                (table.insert argv candidate.module)
                (table.insert argv candidate.path)
                (tset expected candidate.module candidate.path))
              ;; Mark errors raised inside the yield callback so they re-raise unchanged
              ;; instead of being classified as batch failures.
              (let [started (clock.monotonic-ms)
                    yield-error {}
                    (ok? result-or-err) (pcall process.run-captured
                                               {:argv argv
                                                :max-bytes (* 16 1024 1024)
                                                :max-lines 100000
                                                :spill? false}
                                               (fn []
                                                 (when ?yield!
                                                   (let [(yield-ok? yield-result) (pcall ?yield!
                                                                                         {:phase :compiler-poll})]
                                                     (when (not yield-ok?)
                                                       (tset yield-error :value
                                                             yield-result)
                                                       (error yield-error))))))
                    elapsed (- (clock.monotonic-ms) started)]
                (if (and (not ok?) (= result-or-err yield-error))
                    (error yield-error.value)
                    (if (not ok?)
                        {:status :failed
                         :duration-ms elapsed
                         :error (tostring result-or-err)}
                        (let [result result-or-err]
                          (if (or result.cancelled? result.timed-out?
                                  (not= result.exit-code 0))
                              {:status :failed
                               :duration-ms elapsed
                               :error (or result.output
                                          "compiler worker failed")
                               :cancelled? result.cancelled?
                               :timed-out? result.timed-out?}
                              (let [(parsed? parsed-or-err) (pcall parse-output
                                                                   result.output
                                                                   expected)]
                                (if (not parsed?)
                                    {:status :failed
                                     :duration-ms elapsed
                                     :error (tostring parsed-or-err)}
                                    (let [outputs parsed-or-err
                                          missing (accumulate [name nil _ candidate (ipairs candidates)]
                                                    (or name
                                                        (and (not (. outputs
                                                                     candidate.module))
                                                             candidate.module)))]
                                      (if missing
                                          {:status :failed
                                           :duration-ms elapsed
                                           :error (.. "compiler worker omitted "
                                                      missing)}
                                          {:status :ok
                                           :outputs outputs
                                           :duration-ms elapsed}))))))))))))))

M

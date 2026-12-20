;; One-shot compiler worker for development-overlay core reloads; only a complete
;; successful batch is eligible for application in the long-lived VM.

(local process (require :fen.util.process))
(local clock (require :fen.util.clock))
(local binary (require :fen.core.binary))

(local M {})

;; Records are length-framed because generated Lua can contain arbitrary bytes.
;; Each record carries the source text the worker compiled, so the loader can
;; tell whether the module it runs is still the source on disk. A FEN-MACRO
;; record carries a Fennel macro module the batch loaded (including modules a
;; macro module requires at compile time): the worker reads each one once and
;; expands with exactly that text, so the loader can check it too.
(local WORKER "local fennel=require('fennel')
local function read(path) local f,err=io.open(path,'rb'); assert(f,err); local s=f:read('*a'); f:close(); return s end
table.insert(fennel['macro-searchers'],1,function(name)
  local path=fennel['search-module'](name,fennel['macro-path'])
  if not path then return nil end
  local src=read(path)
  io.write('FEN-MACRO\\t',#name,'\\t',#path,'\\t',#src,'\\n',name,path,src)
  return function(...) return fennel.eval(src,{env='_COMPILER',['module-name']=name,filename=path,requireAsInclude=false},...) end,path
end)
for i=1,#arg,2 do
  local mod,path=arg[i],arg[i+1]
  local src=read(path)
  local ok,lua=pcall(fennel.compileString,src,{filename=path})
  if not ok then error(path..': '..tostring(lua), 0) end
  io.write('FEN-COMPILE\\t',#mod,'\\t',#path,'\\t',#lua,'\\t',#src,'\\n',mod,path,lua,src)
end")

(local RECORD-FIELDS {:FEN-COMPILE 4 :FEN-MACRO 3})

(fn parse-output [text expected]
  "Outputs by module. Every output shares the batch's :macros list: a macro
   module loaded once in the batch may serve any later module."
  (let [out {}
        loaded-macros []
        n (length text)]
    (var pos 1)
    (while (<= pos n)
      (let [newline (string.find text "\n" pos true)]
        (when (not newline)
          (error "compiler worker returned an incomplete header"))
        (let [header (string.sub text pos (- newline 1))
              kind (string.match header "^(FEN%-%u+)\t")
              lengths (icollect [l (string.gmatch header "\t(%d+)")]
                        (tonumber l))
              _header (when (or (not kind)
                                (not= (. RECORD-FIELDS kind) (length lengths))
                                (not= header
                                      (.. kind "\t" (table.concat lengths "\t"))))
                        (error "compiler worker returned an invalid header"))
              fields []]
          (var start (+ newline 1))
          (each [_ len (ipairs lengths)]
            (when (> (+ start len -1) n)
              (error "compiler worker returned a truncated record"))
            (table.insert fields (string.sub text start (+ start len -1)))
            (set start (+ start len)))
          (if (= kind :FEN-MACRO)
              (let [[name path source] fields]
                (table.insert loaded-macros {: name : path : source}))
              (let [[mod path compiled-lua source] fields]
                (when (or (not (. expected mod)) (not= (. expected mod) path))
                  (error (.. "compiler worker returned an unexpected module "
                             mod)))
                (when (. out mod)
                  (error (.. "compiler worker returned duplicate module " mod)))
                (tset out mod
                      {:module mod
                       :path path
                       :lua compiled-lua
                       :source source
                       :macros loaded-macros})))
          (set pos start))))
    out))

(fn file-holds? [file-path text]
  (let [(f _err) (io.open file-path :rb)]
    (if (not f)
        false
        (let [now (f:read "*a")]
          (f:close)
          (= now text)))))

;; @doc fen.core.extensions.loader.compiler.source-current?
;; kind: function
;; signature: (source-current? output) -> boolean
;; summary: Whether the file a compiled output came from, and every Fennel macro module its batch loaded, still hold the text the worker compiled with.
;; tags: extensions loader reload compiler
(fn M.source-current? [output]
  (and (file-holds? output.path output.source)
       (accumulate [current? true _ m (ipairs (or output.macros []))]
         (and current? (file-holds? m.path m.source)))))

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

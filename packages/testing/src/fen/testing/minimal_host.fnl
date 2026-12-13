;; The minimal embedded-host contract (#698): the Lua surface fen's headless
;; boot and turns may use, modelled on hosts like Picotron and fen-web that
;; ship no `io`, `os`, `package` searchers, `xpcall`, or C modules.
;; packages/core/tests/contract/headless_boot_test.fnl enforces it; this
;; module is the authoritative definition (docs/architecture.md points here).
;;
;; `(run host thunk)` builds a fresh global environment and a fresh module
;; cache, then calls `(thunk require)` where `require` loads fen modules into
;; that environment. Nothing fen loaded before is shared: every `fen.*` module
;; is resolved and compiled by the host (Fennel's compiler needs real
;; globals) and its chunk then runs with the restricted environment as its
;; _ENV, so a top-level capture like `(local io-util (require :io))` or
;; `os.getenv` at load is seen like any other access. The thunk itself is
;; host code (it registers providers, drives the turn); only fen's code runs
;; restricted. The real globals and package.loaded are never touched, so
;; there is nothing to restore.
;;
;; The restricted environment provides:
;; - the base functions in ALLOWED-GLOBALS below. Any other global read is
;;   recorded as a violation and raises; a write is too.
;; - `coroutine`, `debug`, `math`, `string`, `table` = only the functions in
;;   LIBRARIES below; any other field read, and any write, is a violation.
;;   No `utf8`. Two entries are host requirements worth calling out:
;;   - `table.sort`: a host without a native one (Picotron) must install one.
;;     Stability is NOT assumed: every comparator fen sorts with is a strict
;;     total order over the data it sorts (ties fall back to input position
;;     through fen.util.sort), so any correct sort gives the same result.
;;     `host.table-sort` swaps the sort the environment sees, to check that.
;;   - `debug.traceback`: fen.util.protect's default handler calls it.
;;   String methods (`s:find`) go through the host's shared string metatable,
;;   so only `string.*` field reads are checked, not method calls.
;; - `io` = {:stderr <sink>} only; the sink records writes.
;; - `os` = {} (any read is a violation): time, env, and sleep go through the
;;   clock and path seams.
;; - `package` = PACKAGE-FIELDS only; any other read, and any write, is a
;;   violation and never reaches a real table.
;; - `require` resolving `fen.*` modules (by name, however the host likes) and
;;   the backends in `host.backends`; any other module is "not found", so
;;   `cjson` is absent and fen.util.json pins its pure backend.
;; - no `xpcall`: host.backends must inject fen.util.protect.backend.

(local fennel (require :fennel))

(local M {})

;; Base globals a host must provide, all pure Lua. `load` is not here:
;; nothing on the headless path compiles code at runtime.
(local ALLOWED-GLOBALS [:assert
                        :error
                        :getmetatable
                        :ipairs
                        :next
                        :pairs
                        :pcall
                        :rawequal
                        :rawget
                        :rawlen
                        :rawset
                        :select
                        :setmetatable
                        :tonumber
                        :tostring
                        :type
                        :_VERSION])

;; The library functions fen's headless boot and turns read, per library: the
;; set headless_boot_test's minimal-host cases exercise, plus debug.traceback
;; (protect's default error handler, which those cases never reach). Extend a
;; list only when fen needs the function on embedded hosts too.
(local LIBRARIES {:coroutine [:running :yield]
                  :debug [:getmetatable :getregistry :traceback]
                  :math [:ceil :floor :huge :max :min :random :type]
                  :string [:byte :char :find :format :gsub :lower :match :sub]
                  :table [:concat :insert :sort]})

;; Globals a missing-key read may probe without it being a violation: Fennel
;; compiles `table.unpack` as `(table.unpack or _G.unpack)` for Lua 5.1, so
;; reading the absent 5.1 name is expected and yields nil, as on a 5.4 host.
(local PROBED-GLOBALS {:unpack true})

;; The only `package` fields fen may read, with why:
;; - loaded: fen's seams honour backends pre-loaded there, the reload path
;;   clears entries, and modules memoize optional lookups through it.
(local PACKAGE-FIELDS {:loaded true})

(fn module-not-found [name]
  ;; Lua's own wording, so callers that treat absence as expected (the json
  ;; seam's cjson probe) behave as on a host that lacks the module.
  (.. "module '" name "' not found:\n\tminimal host provides no " name))

;; Compiled Lua per source file, shared by every environment this test process
;; builds: compiling is the slow part and its output does not depend on _ENV.
(local compiled {})

(fn resolve-source [name]
  "Find fen module `name`'s source file through the host's real searchers
   without running their loaders. Returns the filename or nil."
  (var found nil)
  (each [_ searcher (ipairs package.searchers) &until found]
    (let [(loader extra) (searcher name)]
      (when (and (= (type loader) :function) (= (type extra) :string)
                 (or (string.find extra "%.fnl$") (string.find extra "%.lua$")))
        (set found extra))))
  found)

(fn read-file [filename]
  (let [f (assert (io.open filename :rb))
        src (f:read :*a)]
    (f:close)
    src))

(fn lua-source [name filename]
  (or (. compiled filename) (let [src (read-file filename)
                                  code (if (string.find filename "%.fnl$")
                                           (fennel.compile-string src
                                                                  {: filename
                                                                   :module-name name})
                                           src)]
                              ;; lint-allow reload/state: compile memo; test processes never /reload
                              (tset compiled filename code)
                              code)))

(fn denying [what provided violation!]
  "Table exposing only `provided`; any other read or a write is a violation."
  (setmetatable provided
                {:__index (fn [_ key]
                            (violation! (.. what "." (tostring key)
                                            " is not provided")))
                 :__newindex (fn [_ key]
                               (violation! (.. what "." (tostring key)
                                               " written")))}))

;; @doc fen.testing.minimal_host.run
;; kind: function
;; signature: (run host thunk) -> {:value :violations :stderr :loads :misses :env}
;; summary: Run (thunk require) against a fresh module cache whose fen modules execute under the minimal embedded-host environment; host.backends pre-loads seam backends, host.table-sort replaces table.sort. Records forbidden accesses instead of letting them through.
;; tags: testing embedding contract
(fn M.run [host thunk]
  "host: {:backends {module-name value} :table-sort ?fn}; table-sort models a
   host whose sort differs from Lua's (default: the real table.sort).
   thunk receives (require env).
   Returns {:value thunk-result
   :violations [msg] :stderr [chunk] :loads [fen module] :misses [module]
   :env env}. A violation raises at the access (so a direct read fails where
   it happens) and is also recorded (so a caller that pcalls it cannot hide
   it). An error out of thunk is re-raised with violations appended."
  (let [violations []
        stderr []
        loads []
        misses []
        violation! (fn [msg]
                     (let [full (.. "minimal host: " msg)]
                       (table.insert violations full)
                       (error full 2)))
        loaded {}
        sink {:write (fn [self ...]
                       (each [_ chunk (ipairs [...])]
                         (table.insert stderr (tostring chunk)))
                       self)
              :flush (fn [self] self)}
        env {}
        env-package (setmetatable {}
                                  {:__index (fn [_ key]
                                              (if (. PACKAGE-FIELDS key)
                                                  loaded
                                                  (violation! (.. "package."
                                                                  (tostring key)
                                                                  " read"))))
                                   :__newindex (fn [_ key]
                                                 (violation! (.. "package."
                                                                 (tostring key)
                                                                 " written")))})]
    (fn env-require [name]
      (let [cached (. loaded name)]
        (if (not= cached nil) cached
            (not (string.find (tostring name) "^fen%."))
            (do
              (table.insert misses name)
              (error (module-not-found name) 2))
            (let [filename (or (resolve-source name)
                               (error (module-not-found name) 2))
                  chunk (assert (load (lua-source name filename)
                                      (.. "@" filename) :t env))]
              (table.insert loads name)
              (let [value (chunk name filename)]
                (when (= (. loaded name) nil)
                  (tset loaded name
                        (if (= value nil)
                            true
                            value)))
                (. loaded name))))))

    (each [_ name (ipairs ALLOWED-GLOBALS)]
      (tset env name (. _G name)))
    (each [lib names (pairs LIBRARIES)]
      (let [provided {}]
        (each [_ name (ipairs names)]
          (tset provided name (. _G lib name)))
        (tset env lib (denying lib provided violation!))))
    (when host.table-sort
      (rawset env.table :sort host.table-sort))
    (set env._G env)
    (set env.require env-require)
    (set env.package env-package)
    (set env.io (denying :io {:stderr sink} violation!))
    (set env.os (denying :os {} violation!))
    (each [name value (pairs (or host.backends {}))]
      (tset loaded name value))
    (setmetatable env
                  {:__index (fn [_ key]
                              (when (not (. PROBED-GLOBALS key))
                                (violation! (.. "global " (tostring key)
                                                " is not provided"))))
                   :__newindex (fn [_ key]
                                 (violation! (.. "global " (tostring key)
                                                 " written")))})
    (let [r (table.pack (pcall thunk env-require env))]
      (when (not (. r 1))
        (error (.. (tostring (. r 2))
                   (if (> (length violations) 0)
                       (.. "\nviolations:\n" (table.concat violations "\n"))
                       "")) 0))
      {:value (. r 2) : violations : stderr : loads : misses : env})))

M

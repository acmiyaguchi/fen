;; Load fen.util.json against each JSON backend so suites can run once per backend.

(local state (require :fen.util.json.state))

(local M {})

(fn absent-searchers []
  ;; Every searcher reports cjson as not found, so require raises Lua's own
  ;; "module 'cjson' not found" error, as on a host without the C module.
  (icollect [_ searcher (ipairs package.searchers)]
    (fn [name]
      (if (= name :cjson) "\n\tcjson hidden by fen.testing.json_backends"
          (searcher name)))))

(fn M.load-json [?cjson]
  "Fresh fen.util.json instance with a fresh backend selection (the session pin
   in fen.util.json.state is cleared for the load). ?cjson: nil uses the real
   environment; :absent makes `cjson` not found; a function becomes cjson's
   package.preload loader (raise to simulate a broken cjson, return a partial
   table for an incomplete one). package and pin state are restored before
   returning or raising."
  (let [saved-json (. package.loaded :fen.util.json)
        saved-cjson (. package.loaded :cjson)
        saved-preload (. package.preload :cjson)
        saved-searchers package.searchers
        saved-name state.backend-name
        saved-reason state.fallback-reason]
    (tset package.loaded :fen.util.json nil)
    (set state.backend-name nil)
    (set state.fallback-reason nil)
    (when (not= ?cjson nil)
      (tset package.loaded :cjson nil)
      (if (= ?cjson :absent)
          (do
            (tset package.preload :cjson nil)
            (set package.searchers (absent-searchers)))
          (tset package.preload :cjson ?cjson)))
    (let [(ok? mod) (pcall require :fen.util.json)]
      (set package.searchers saved-searchers)
      (tset package.loaded :fen.util.json saved-json)
      (tset package.loaded :cjson saved-cjson)
      (tset package.preload :cjson saved-preload)
      (set state.backend-name saved-name)
      (set state.fallback-reason saved-reason)
      (assert ok? mod)
      mod)))

(fn M.backends []
  "[{:name :lib :json}] for the loaded/loadable cjson (when present) and the pure fallback."
  (let [out []
        (cjson? cjson) (pcall require :cjson)]
    (when cjson?
      (table.insert out {:name :cjson :lib cjson :json (M.load-json)}))
    (table.insert out {:name :pure
                       :lib (require :fen.util.json.pure)
                       :json (M.load-json :absent)})
    out))

M

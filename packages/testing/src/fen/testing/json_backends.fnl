;; Load fen.util.json against each JSON backend so suites can run once per backend.

(local M {})

(fn M.load-json [force-pure?]
  "Fresh fen.util.json instance. With force-pure?, `cjson` cannot be required
   (a raising package.preload loader), so the module takes its pure fallback.
   package.loaded/preload are restored before returning or raising."
  (let [saved-json (. package.loaded :fen.util.json)
        saved-cjson (. package.loaded :cjson)
        saved-preload (. package.preload :cjson)]
    (tset package.loaded :fen.util.json nil)
    (when force-pure?
      (tset package.loaded :cjson nil)
      (tset package.preload :cjson
            (fn []
              (error "cjson unavailable (forced by fen.testing.json_backends)"))))
    (let [(ok? mod) (pcall require :fen.util.json)]
      (tset package.loaded :fen.util.json saved-json)
      (tset package.loaded :cjson saved-cjson)
      (tset package.preload :cjson saved-preload)
      (assert ok? mod)
      mod)))

(fn M.backends []
  "[{:name :lib :json}] for the loaded/loadable cjson (when present) and the pure fallback."
  (let [out []
        (cjson? cjson) (pcall require :cjson)]
    (when cjson?
      (table.insert out
                    {:name :cjson :lib cjson :json (require :fen.util.json)}))
    (table.insert out {:name :pure
                       :lib (require :fen.util.json.pure)
                       :json (M.load-json true)})
    out))

M

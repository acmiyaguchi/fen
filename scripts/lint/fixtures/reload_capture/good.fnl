;; Call-time resolution, captures that are only called, non-fen sources, the
;; module's own tables, shadowing parameters/locals, and plain data stores.
(local state (require :fen.extensions.tui.state))
(local render (require :fen.extensions.tui.render))
(local fennel (require :fennel))
(local view fennel.view)
(local draw render.draw)
(local {: theme} render)
(local M {})
(local cache {})
(set state.draw-fn #(render.draw $...))
(set state.view view)
(set M.draw draw)
(tset cache :draw draw)
(set state.draw-name :draw)
(fn M.paint [] (draw) (state.redraw theme))
(fn M.shadow [draw] (set state.draw-fn draw))
(fn M.rebind []
  (let [draw #(render.draw $...)]
    (set state.draw-fn draw)))

(fn M.loop [fns]
  (each [_ draw (ipairs fns)] (table.insert state.fns draw)))

M

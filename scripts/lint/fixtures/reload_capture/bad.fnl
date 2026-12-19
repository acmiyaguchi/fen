;; Each store below pins a load-time capture of another module's export into
;; that module's long-lived state.
(local state (require :fen.extensions.tui.state))
(local render (require :fen.extensions.tui.render))
(local draw render.draw)
(local paint (. render :paint))
(local {: format :parse decode} (require :fen.util.text))
(local flush (. (require :fen.util.io) :flush))
(local M {})
(set state.draw-fn draw)
(fn M.install []
  (tset state.hooks :paint paint)
  (table.insert state.formatters format)
  (set state.codec {:decode decode}))

(fn M.later [] (tset (. state :io) :flush flush))
M

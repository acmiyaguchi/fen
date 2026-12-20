;; Overlay fen.main that imports a macro module from the same --dev-path root:
;; the launcher must put dev-path roots on Fennel's macro path (#726).
(import-macros {: sentinel} :fen.dev_path_macros)
(io.write (.. (sentinel) "\n"))
(os.exit 0)

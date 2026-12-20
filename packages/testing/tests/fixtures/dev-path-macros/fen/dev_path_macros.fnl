;; Macro module for the dev-path-macros launcher smoke; its compile-time
;; require resolves through the same macro path.
(local helper (require :fen.dev_path_macros_helper))
(fn sentinel [] (helper.text))
{: sentinel}

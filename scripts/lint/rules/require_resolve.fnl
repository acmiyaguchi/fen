;; require/resolve: every literal reference to a `fen.*` module names a module
;; that exists. References are `require`, `pcall require`, `import-macros`, and
;; `package.loaded` mocks, in sources, tests, spec harnesses, and scripts.
;; A module exists when some source file maps to it, or a rockspec installs it
;; (generated modules such as fen.extensions.skills.bundled_data).
;; Renaming a module without updating a caller is the bug class: a plain
;; require fails at load, but a `pcall require` or a stale mock fails silently.
;; Tests that inject made-up modules name them under `fen.test.*` or with
;; `fake` in the name; those are exempt.

(local M {})

(fn fake? [module]
  (or (not= nil (string.find module "^fen%.test%."))
      (not= nil (string.find module "fake" 1 true))))

(fn M.check [facts]
  "facts: {:known {module true}
           :refs [{:path :line :module :kind}]}"
  (icollect [_ r (ipairs facts.refs)]
    (when (and (not (. facts.known r.module)) (not (fake? r.module)))
      {:rule :require/resolve
       :path r.path
       :line r.line
       :message (.. r.kind " of " r.module
                    ", which no source file or rockspec install provides")})))

M

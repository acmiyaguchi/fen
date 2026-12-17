(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl"))
(local scanner (require :docs.scanner))
(local graph (require :docs.graph))
(local rules (require :architecture.rules))

;; Reject a circular policy even before source imports realize the cycle.
(fn check-policy [policy]
  (let [nodes []
        edges []]
    (each [group rule (pairs policy)]
      (table.insert nodes group)
      (each [_ target (ipairs rule.allows)]
        (assert (. policy target) (.. "unknown group " target))
        (when (not= group target)
          (table.insert edges {:from group :to target}))))
    (each [_ component (ipairs (graph.scc nodes edges))]
      (table.sort component)
      (error (.. "circular group permissions involving "
                 (table.concat component ", "))))))

(check-policy rules)

(fn check [files dependencies]
  (let [groups {}
        allowed {}
        nodes []
        edges []
        errors []]
    (fn fail [fmt ...] (table.insert errors (string.format fmt ...)))

    (each [group rule (pairs rules)]
      (tset allowed group (graph.set-from-list rule.allows))
      (each [_ name (ipairs (or rule.modules []))]
        (let [id (.. "fen.core." name)]
          (assert (not (. groups id)) (.. "duplicate membership " id))
          (tset groups id group))))
    (local sources {})
    (each [_ file (ipairs files)]
      (let [id (?. file :module-info :module)]
        (when (and id (or (id:match "^fen%.core%.") (id:match "^fen%.util%.")))
          (if (id:match "^fen%.util%.")
              (tset groups id :util)
              (not (. groups id))
              (fail "%s needs a group in scripts/architecture/rules.fnl" id))
          (tset sources id true)
          (table.insert nodes id))))
    (each [id _ (pairs groups)]
      (when (not (. sources id)) (fail "missing source for %s" id)))
    (each [_ dep (ipairs dependencies)]
      (let [from dep.from
            to dep.module
            group (. groups from)
            target (. groups to)]
        (when (and group (to:match "^fen%."))
          (when (not (. allowed group target))
            (fail "%s:%d %s (%s) cannot import %s (%s) via %s" dep.path
                  dep.line from group to (or target :unclassified) dep.kind))
          (when (and target (or (= dep.kind :require) (= dep.kind :macro)))
            (if (= from to)
                (fail "%s:%d load-time self-import %s" dep.path dep.line from)
                (table.insert edges {: from : to}))))))
    (each [_ component (ipairs (graph.scc nodes edges))]
      (table.sort component)
      (fail "load-time cycle involving %s" (table.concat component ", ")))
    (table.sort errors)
    errors))

(local tree (scanner.scan-tree))
(local errors (check tree.files (. (scanner.aggregate tree) :dependencies)))
(each [_ err (ipairs errors)] (io.stderr:write err "\n"))
(when (> (length errors) 0) (os.exit 1))

;; Exercise the rules with isolated imports against the current membership.
(fn imports [from source]
  (let [deps (scanner.scan-dependencies source)]
    (assert (> (length deps) 0))
    (each [_ dep (ipairs deps)]
      (tset dep :from (.. "fen.core." from))
      (tset dep :path "fixture.fnl"))
    deps))

(fn expect [deps expected]
  (let [actual (check tree.files deps)]
    (assert (= (length actual) (length expected)) (table.concat actual "\n"))
    (each [i msg (ipairs expected)]
      (assert (string.find (. actual i) msg 1 true) (. actual i)))))

(expect (imports :tasks "(fn resume [] (require :fen.core.tasks))") [])
(expect (imports :tasks "(require :fen.core.tasks)") ["load-time self-import"])
(expect (imports :types "(fn load [] (require :fen.core.extensions.state))")
        ["cannot import fen.core.extensions.state (state) via late-require"])

(expect (imports :agent "(pcall require :fen.main)") ["cannot import fen.main"])
(let [deps (imports :usage "(require :fen.core.tokens)")]
  (table.insert deps (. (imports :tokens "(require :fen.core.usage)") 1))
  (expect deps ["load-time cycle"]))

(let [(ok err) (pcall check-policy
                      {:low {:allows [:high]} :high {:allows [:low]}})]
  (assert (and (not ok) (string.find err "circular group permissions" 1 true))))

(print "Architecture checks passed")

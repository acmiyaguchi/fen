(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl"))
(local scanner (require :docs.scanner))
(local graph (require :docs.graph))
(local rules (require :architecture.rules))
(local effects (require :architecture.effects))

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
    (values errors groups)))

(local tree (scanner.scan-tree))
(local (errors groups)
       (check tree.files (. (scanner.aggregate tree) :dependencies)))

(each [_ file (ipairs tree.files)]
  (when (= :decisions (. groups (?. file :module-info :module)))
    (let [(ok err) (pcall effects.check file.path (scanner.read-file file.path))]
      (when (not ok) (table.insert errors (tostring err))))))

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
(expect (imports :tasks.plan "(require :fen.core.tasks.state)")
        ["cannot import fen.core.tasks.state"])

(expect (imports :tasks.machine "(fn run [] (require :fen.core.tasks.runtime))")
        ["cannot import fen.core.tasks.runtime"])

(expect (imports :tasks "(require :fen.core.extensions.events)")
        ["cannot import fen.core.extensions.events"])

(expect (imports :agent "(require :fen.core.tasks.runtime)")
        ["cannot import fen.core.tasks.runtime"])

(expect (imports :tasks.runtime "(require :fen.core.tasks.plan)")
        ["cannot import fen.core.tasks.plan"])

(expect (imports :tasks "(require :fen.core.tasks.plan)")
        ["cannot import fen.core.tasks.plan"])

(expect (imports :types "(fn load [] (require :fen.core.extensions.state))")
        ["cannot import fen.core.extensions.state (state) via late-require"])

(expect (imports :agent "(pcall require :fen.main)") ["cannot import fen.main"])
(let [deps (imports :usage "(require :fen.core.tokens)")]
  (table.insert deps (. (imports :tokens "(require :fen.core.usage)") 1))
  (expect deps ["load-time cycle"]))

(let [(ok err) (pcall check-policy
                      {:low {:allows [:high]} :high {:allows [:low]}})]
  (assert (and (not ok) (string.find err "circular group permissions" 1 true))))

;; Exercise the parsed forms, including lexical shadowing and indirect calls.
(effects.check "fixture.fnl"
               "(fn inc [n] (+ 1 n)) (fn step [s] (let [n (inc s.n)] {: n :label \"os.time\"})) {: step}")

(effects.check "fixture.fnl"
               "(fn cap [raw] (let [n (tonumber raw)] (if n (math.floor n) 1)))")

(fn forbidden [source expected]
  (let [(ok err) (pcall effects.check "fixture.fnl" source)]
    (assert (and (not ok) (string.find err expected 1 true))
            (.. source " => " (tostring err)))))

(forbidden "(os.time)" "<module>: unapproved call or form os.time")
(forbidden "(fn read []\n (io.read)) (fn step [] (read))"
           "fixture.fnl:2 read: unapproved")

(forbidden "(fn step [s] (set s.n 1))" "unapproved call or form set")
(forbidden "(fn step [s] (let [alias s] (tset alias :n 1)))"
           "unapproved call or form tset")

(forbidden "(fn step [s] (s.callback))" "unapproved call or form s.callback")
(forbidden "(fn step [s] ((. s :callback)))"
           "unapproved call or form <computed>")

(forbidden "(fn step [s] (let [f s.callback] (f)))" "unapproved call or form f")
(forbidden "(fn add [n] (+ n 1)) (fn step [add] (add 1))"
           "shadowed binding add")

(forbidden "(fn step [s] (case s f (f)))" "literal patterns")
(forbidden "(fn step [] {:n _G.counter})" "nonlocal read _G.counter")
(forbidden "(fn step [] (math.floor.x 1))"
           "unapproved call or form math.floor.x")

(forbidden "(fn step [] (let [f math.floor] (f 1)))" "nonlocal read math.floor")
(forbidden "(fn step [] {(math.random) true})"
           "unapproved call or form math.random")

(forbidden "(fn step [] (require :other))" "unapproved call or form require")
(forbidden "(fn step [] (coroutine.yield))"
           "unapproved call or form coroutine.yield")

(forbidden "(fn step [] (lua \"os.time()\"))" "unapproved call or form lua")

(forbidden "(fn get [s] (. s (os.time)))" "unapproved call or form os.time")
(forbidden "(fn get [s] (length (s.callback)))"
           "unapproved call or form s.callback")

(forbidden "(fn get [s] (tostring (io.read)))"
           "unapproved call or form io.read")

(print "Architecture checks passed")

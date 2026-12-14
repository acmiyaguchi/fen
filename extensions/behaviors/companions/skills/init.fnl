;; Skill discovery — scan filesystem roots for Agent Skills (`SKILL.md`) and
;; render the available-skills prompt fragment.
;;
;; This intentionally mirrors the load-bearing parts of pi-mono's skills
;; discovery while staying POSIX/Lua-only:
;;   - `description` frontmatter is required; `name` is optional and falls
;;     back to the skill directory (or md filename for direct-root .md skills).
;;   - `disable-model-invocation: true` skills are discovered but omitted from
;;     the model prompt.
;;   - Discovery is recursive and stops at directories containing `SKILL.md`.
;;   - Dot-directories, node_modules, and paths matched by .gitignore,
;;     .ignore, or .fdignore are ignored.
;;   - Skills are deduped by canonical path and by skill name; first wins.

(local log (require :fen.util.log))
(local path (require :fen.util.path))
(local clock (require :fen.util.clock))
(local ignore (require :fen.extensions.skills.ignore))
(local bundled (require :fen.extensions.skills.bundled))
(local frontmatter (require :fen.util.text.frontmatter))
(local types (require :fen.core.types))
(local panel-state (require :fen.extensions.skills.state))

(local M {})

(local DIRS-BEFORE-YIELD 64)
;; Discovery cache lifetime in milliseconds. This is a duration, compared
;; against elapsed monotonic-ms readings (see discover-for-ctx), not a
;; wall-clock epoch window.
(local DISCOVER-CACHE-TTL 1000)

(fn maybe-yield [?yield-fn]
  (when ?yield-fn (?yield-fn)))

(fn config-dir []
  (path.config-dir :fen))

(fn data-dir []
  (path.data-dir :fen))

(local trim (. (require :fen.util.text) :trim))

(fn strip-md [name]
  (or (string.match name "^(.*)%.md$") name))

(fn parent-name-for-skill [skill-path]
  (if (= (path.basename skill-path) "SKILL.md")
      (path.basename (path.dirname skill-path))
      (strip-md (path.basename skill-path))))

(fn bool-value? [s]
  (let [v (string.lower (trim (tostring s)))]
    (or (= v "true") (= v "yes") (= v "1"))))

;; @doc fen.extensions.skills.dir-exists?
;; kind: data
;; signature: function
;; summary: Filesystem helper alias used by tests to stub directory existence during skill discovery.
;; tags: skills paths tests
(set M.dir-exists? path.dir-exists?)

;; @doc fen.extensions.skills.file-exists?
;; kind: data
;; signature: function
;; summary: Filesystem helper alias used by tests to stub skill file existence checks.
;; tags: skills paths tests
(set M.file-exists? path.file-exists?)

;; @doc fen.extensions.skills.realpath
;; kind: data
;; signature: function
;; summary: Filesystem helper alias used to canonicalize skill paths for deduplication and tests.
;; tags: skills paths tests
(set M.realpath path.realpath)

(fn mkdir-p [dir]
  ;; A write, not a probe: routed through path.ensure-dir! (POSIX `mkdir -p`),
  ;; consistent with the seam's write precedent. The #473/#488 path seam covers
  ;; read probes and env lookups; virtualizing writes would extend the backend
  ;; surface, which is out of scope here. ensure-dir! matches this module's
  ;; prior `mkdir -p <quoted>` behavior (no 2>/dev/null), so this is a no-op for
  ;; default CLI behavior.
  (let [ok (path.ensure-dir! dir)]
    (or (= ok true) (= ok 0))))

(fn read-all [p]
  (let [f (io.open p :r)]
    (when f
      (let [data (f:read :*a)]
        (f:close)
        data))))

(fn write-all-if-changed [p content]
  (when (not= (read-all p) content)
    (let [f (assert (io.open p :w))]
      (f:write content)
      (f:close))))

(var bundled-materialized? false)
(var bundled-materialized-root nil)

(fn list-children [dir ?yield-fn]
  "Return immediate child names for `dir`. Empty for absent/unreadable dirs.
   Enumeration is routed through the fen.util.path VFS seam (list-dir), which
   receives the cooperative callback so its backend can yield while draining a
   large directory. Yield once more per returned child for injected backends
   that return a complete list synchronously."
  (let [out []]
    (each [_ name (ipairs (path.list-dir dir ?yield-fn))]
      (table.insert out name)
      (maybe-yield ?yield-fn))
    out))

(fn rm-rf [p]
  ;; A write, not a probe: the path seam covers read probes and env lookups.
  ;; Recursive removal has no seam surface, so this stays a direct POSIX
  ;; `rm -rf`; a host that fully virtualizes writes would extend the backend.
  (let [ok (os.execute (.. "rm -rf " (path.shell-quote p)))]
    (or (= ok true) (= ok 0))))

(fn prune-stale-bundled-skills [root specs]
  (let [keep {}]
    (each [_ spec (ipairs specs)]
      (tset keep spec.dir true))
    (each [_ child (ipairs (list-children root))]
      (let [child-path (.. root "/" child)]
        (when (and (M.dir-exists? child-path) (not (. keep child)))
          (rm-rf child-path))))))

(fn materialize-bundled-skills []
  "Write built-in skills to XDG data storage once and return their root dir.
   Skills are exposed as real files so relative references resolve with `read`."
  (var result nil)
  (when (not= (path.getenv :FEN_DISABLE_BUNDLED_SKILLS) "1")
    (if bundled-materialized?
        (set result bundled-materialized-root)
        (let [root (.. (data-dir) "/skills/bundled")
              specs (bundled.skills)]
          ;; lint-allow reload/state: materialization memo; re-materializing after /reload is idempotent
          (set bundled-materialized? true)
          (if (not (mkdir-p root))
              (log.warn (.. "skills: cannot create bundled skills dir " root))
              (let [(ok? err) (pcall (fn []
                                       (prune-stale-bundled-skills root specs)
                                       (each [_ spec (ipairs specs)]
                                         (let [dir (.. root "/" spec.dir)]
                                           (if (not (mkdir-p dir))
                                               (log.warn (.. "skills: cannot create bundled skill dir "
                                                             dir))
                                               (write-all-if-changed (.. dir
                                                                         "/"
                                                                         (or spec.file
                                                                             "SKILL.md"))
                                                                     spec.content))))))]
                (if ok?
                    (do
                      ;; lint-allow reload/state: materialization memo; re-materializing after /reload is idempotent
                      (set bundled-materialized-root root)
                      (set result root))
                    (log.warn (.. "skills: cannot materialize bundled skills: "
                                  (tostring err)))))))))
  result)

(fn parse-frontmatter* [path fallback-name]
  "Return metadata from YAML frontmatter or nil when the skill is not
   model-invokable. `description` is required; `name` falls back to the
   directory/file name."
  (let [(meta reason err) (frontmatter.parse-file path)]
    (if (not meta)
        (do
          (log.warn (if (= reason :unreadable)
                        (.. "skills: cannot read " path ": " (tostring err))
                        (.. "skills: " path " missing frontmatter")))
          nil)
        (let [name (or meta.name fallback-name)
              description (trim (or meta.description ""))
              disabled? (bool-value? (or (. meta "disable-model-invocation")
                                         meta.disable_model_invocation "false"))]
          (if (= description "")
              (do
                (log.warn (.. "skills: " path " missing description"))
                nil)
              (do
                (when (not (string.match name "^[A-Za-z0-9][A-Za-z0-9_-]*$"))
                  (log.warn (.. "skills: suspicious skill name '" name "' in "
                                path)))
                {: name : description :disable-model-invocation? disabled?}))))))

;; @doc fen.extensions.skills.parse-frontmatter
;; kind: function
;; signature: (parse-frontmatter path) -> SkillMeta|nil
;; summary: Parse a skill file's YAML frontmatter into invokable metadata using the path-derived fallback name.
;; tags: skills discovery frontmatter
(fn M.parse-frontmatter [path]
  (parse-frontmatter* path (parent-name-for-skill path)))

(fn add-skill [acc seen-paths seen-names path scope]
  (let [canonical (M.realpath path)]
    (when (not (. seen-paths canonical))
      (let [meta (parse-frontmatter* path (parent-name-for-skill path))]
        (when meta
          ;; Mark every valid canonical path, including a name-shadowed copy,
          ;; so a second route to that file does not duplicate its annotation.
          (tset seen-paths canonical true)
          (let [winner (. seen-names meta.name)]
            (if winner
                (do
                  (table.insert winner.shadowed-paths canonical)
                  (log.debug (.. "skills: duplicate skill name '" meta.name
                                 "' at " path " shadowed by " winner.path)))
                (let [skill {:name meta.name
                             :description meta.description
                             :path canonical
                             :scope scope
                             :shadowed-paths []
                             :disable-model-invocation? meta.disable-model-invocation?}]
                  (tset seen-names meta.name skill)
                  (table.insert acc skill)))))))))

(fn ignored-child-dir? [target child rules]
  (or (= child "node_modules") (string.match child "^%.")
      (ignore.match? target true rules)))

(fn scan-skill-dir [dir scope acc seen-paths seen-names rules ?yield-fn]
  (let [local-rules (ignore.with-dir rules dir)
        skill-md (.. dir "/SKILL.md")]
    (if (and (M.file-exists? skill-md)
             (not (ignore.match? skill-md false local-rules)))
        (add-skill acc seen-paths seen-names skill-md scope)
        (each [_ child (ipairs (list-children dir ?yield-fn))]
          (let [child-path (.. dir "/" child)]
            (when (and (M.dir-exists? child-path)
                       (not (ignored-child-dir? child-path child local-rules)))
              (scan-skill-dir child-path scope acc seen-paths seen-names
                              local-rules ?yield-fn)))
          (maybe-yield ?yield-fn)))))

(fn scan-root [root scope direct-md? acc seen-paths seen-names ?yield-fn]
  (let [root (M.realpath root)]
    (when (M.dir-exists? root)
      (let [rules (ignore.load-chain root)]
        (when (not (ignore.match? root true rules))
          (let [local-rules (ignore.with-dir rules root)]
            (when direct-md?
              (each [_ child (ipairs (list-children root ?yield-fn))]
                (let [child-path (.. root "/" child)]
                  (when (and (M.file-exists? child-path)
                             (string.match child "%.md$")
                             (not (ignore.match? child-path false local-rules)))
                    (add-skill acc seen-paths seen-names child-path scope)))
                (maybe-yield ?yield-fn)))
            (each [_ child (ipairs (list-children root ?yield-fn))]
              (let [child-path (.. root "/" child)]
                (when (and (M.dir-exists? child-path)
                           (not (ignored-child-dir? child-path child
                                                    local-rules)))
                  (scan-skill-dir child-path scope acc seen-paths seen-names
                                  local-rules ?yield-fn)))
              (maybe-yield ?yield-fn))))))))

(fn marker-root? [dir]
  (or (M.dir-exists? (.. dir "/.git")) (M.file-exists? (.. dir "/.git"))
      (M.dir-exists? (.. dir "/.hg")) (M.file-exists? (.. dir "/.hg"))))

(fn ancestors [cwd stop-at-git?]
  "Return cwd ancestors leaf-to-root. When stop-at-git? is true, stop at the
   nearest VCS marker; otherwise continue through the filesystem root."
  (let [start (or (path.pwd-physical cwd) cwd)
        parts []]
    (var cur start)
    (var done? false)
    (while (not done?)
      (table.insert parts cur)
      (if (or (= cur "/") (and stop-at-git? (marker-root? cur)))
          (set done? true)
          (set cur (path.dirname cur))))
    parts))

(fn default-roots []
  (let [roots []]
    ;; fen's original roots stay first for backwards compatibility.
    (table.insert roots {:path (.. (config-dir) "/skills") :scope :user})
    (table.insert roots {:path "./.fen/skills" :scope :project})
    ;; pi/Agent Skills-compatible global roots.
    (table.insert roots {:path (.. (path.home) "/.pi/agent/skills")
                         :scope :user})
    (table.insert roots {:path (.. (path.home) "/.agents/skills") :scope :user})
    ;; Common Claude/Codex compatibility roots.
    (table.insert roots {:path (.. (path.home) "/.claude/skills") :scope :user})
    (table.insert roots {:path (.. (path.home) "/.codex/skills") :scope :user})
    ;; Project/ancestor roots scan nearest-first. .pi/skills supports direct
    ;; root .md files; .agents/.claude/.codex roots use SKILL.md directories only.
    (each [_ dir (ipairs (ancestors (path.cwd) true))]
      (table.insert roots {:path (.. dir "/.pi/skills")
                           :scope :project
                           :direct-md? true})
      (table.insert roots {:path (.. dir "/.agents/skills") :scope :project})
      (table.insert roots {:path (.. dir "/.claude/skills") :scope :project})
      (table.insert roots {:path (.. dir "/.codex/skills") :scope :project}))
    roots))

(fn normalize-extra-path [p]
  (if (and p (not= p "")) {:path p :scope :cli :explicit? true} nil))

(fn discover-from-roots [roots ?yield-fn]
  (let [acc []
        seen-paths {}
        seen-names {}]
    (var scanned 0)
    (each [_ root (ipairs (or roots []))]
      (when root.path
        (if (and root.explicit? (M.file-exists? root.path))
            (add-skill acc seen-paths seen-names root.path root.scope)
            (scan-root root.path root.scope root.direct-md? acc seen-paths
                       seen-names ?yield-fn))
        (set scanned (+ scanned 1))
        (when (and ?yield-fn (>= scanned DIRS-BEFORE-YIELD))
          (set scanned 0)
          (?yield-fn))))
    acc))

(fn M.discover [extra-paths ?yield-fn]
  "Scan default roots plus explicit paths from --skill.
   Explicit file paths are accepted; directory paths are scanned as roots."
  (let [roots (default-roots)]
    (each [_ p (ipairs (or extra-paths []))]
      (let [r (normalize-extra-path p)]
        (when r (table.insert roots r))))
    ;; Bundled skills scan last so any user, project, or --skill copy with the
    ;; same name shadows them (dedupe is first-wins by name).
    (let [builtin-root (materialize-bundled-skills)]
      (when builtin-root
        (table.insert roots {:path builtin-root :scope :builtin})))
    (discover-from-roots roots ?yield-fn)))

(fn M.system-prompt-section [skills]
  "Render a compact catalogue of model-invokable skills. Full instructions
   are loaded on demand through the skill tool."
  (let [lines ["Available skills (activate the skill tool through tool_search, then load matching instructions):"]]
    (each [_ s (ipairs (or skills []))]
      (when (not s.disable-model-invocation?)
        (table.insert lines
                      (.. "- " (tostring s.name) ": "
                          (tostring (or s.description ""))))))
    (when (> (length lines) 1)
      (table.concat lines "\n"))))

;; @doc fen.extensions.skills.user-skills-dir
;; kind: function
;; signature: (user-skills-dir) -> string
;; summary: Return fen's user-level skills directory under the XDG configuration root.
;; tags: skills paths user
(set M.user-skills-dir (fn [] (.. (config-dir) "/skills")))

;; @doc fen.extensions.skills.project-skills-dir
;; kind: function
;; signature: (project-skills-dir) -> string
;; summary: Return fen's project-local skills directory path relative to the current workspace.
;; tags: skills paths project
(set M.project-skills-dir (fn [] "./.fen/skills"))
;; @doc fen.extensions.skills.bundled-skills-dir
;; kind: function
;; signature: (bundled-skills-dir) -> string
;; summary: Return the XDG data directory where fen materializes built-in skills.
;; tags: skills paths builtin
(set M.bundled-skills-dir (fn [] (.. (data-dir) "/skills/bundled")))
;; @doc fen.extensions.skills._discover-from-roots
;; kind: data
;; signature: function
;; summary: Test helper alias for scanning an explicit root list without loading default skill roots.
;; tags: skills discovery tests
(set M._discover-from-roots discover-from-roots)

;; @doc fen.extensions.skills._default-roots
;; kind: data
;; signature: function
;; summary: Test helper alias returning the ordered default user, project, and compatibility skill roots.
;; tags: skills discovery tests roots
(set M._default-roots default-roots)

;; @doc fen.extensions.skills._ancestors
;; kind: data
;; signature: function
;; summary: Test helper alias for the project-ancestor walker used when building default skill roots.
;; tags: skills discovery tests paths
(set M._ancestors ancestors)

(fn discover-cache-key [extra]
  ;; Derive the cache key from path-seam values (cwd, home, XDG config/data)
  ;; rather than raw env vars. In an env-less host with an injected VFS backend,
  ;; os.getenv would collapse every context to the same string and share one
  ;; cache entry; routing through the seam lets a host-supplied identity (its
  ;; cwd/home/config resolution) participate, so distinct contexts get distinct
  ;; keys. FEN_DISABLE_BUNDLED_SKILLS stays an explicit env flag read through the
  ;; seam's getenv.
  (let [parts [(path.cwd)
               (path.home)
               (path.config-home)
               (path.data-home)
               (or (path.getenv :FEN_DISABLE_BUNDLED_SKILLS) "")]]
    (each [_ p (ipairs (or extra []))]
      (table.insert parts (tostring p)))
    (table.concat parts "\0")))

;; @doc fen.extensions.skills._discover-cache-key
;; kind: data
;; signature: function
;; summary: Test helper alias exposing the path-seam-derived discover cache key so tests can assert distinct keys under injected VFS identities.
;; tags: skills discovery tests cache
(set M._discover-cache-key discover-cache-key)

(fn discover-for-ctx [ctx]
  (let [extra (or (?. ctx :opts :extra-skill-paths)
                  (?. ctx :opts :extra-skill-dirs) [])
        key (discover-cache-key extra)
        ;; A TTL is a duration comparison, so it uses the monotonic clock seam
        ;; (fen.util.clock, PR #489): compare elapsed ms since the last
        ;; discovery against DISCOVER-CACHE-TTL (ms). discover-cache-at holds a
        ;; monotonic-ms reading, not a wall-clock epoch.
        now (clock.monotonic-ms)]
    (if (and panel-state.discover-cache (= panel-state.discover-cache-key key)
             (< (- now (or panel-state.discover-cache-at 0)) DISCOVER-CACHE-TTL))
        panel-state.discover-cache
        (let [skills (M.discover extra (?. ctx :yield))]
          (set panel-state.discover-cache-key key)
          (set panel-state.discover-cache skills)
          (set panel-state.discover-cache-at now)
          skills))))

(fn fit [s w]
  (let [s (tostring (or s ""))]
    (if (> (length s) w)
        (if (> w 1) (.. (string.sub s 1 (- w 1)) "…") "…")
        s)))

(fn pad [s w]
  (let [s (fit s w)
        n (length s)]
    (.. s (string.rep " " (math.max 0 (- w n))))))

(fn visible? [skill]
  (not skill.disable-model-invocation?))

(fn skill-matches-filter? [skill filter]
  (or (= filter "") (= filter "all")
      (and (= filter "visible") (visible? skill))
      (and (= filter "hidden") (not (visible? skill)))
      (= (tostring skill.scope) filter)))

(fn M.skills-text [skills ?filter]
  "Render discovered skills as a human-readable table for /skills list."
  (let [filter (string.lower (trim (or ?filter "")))
        shown []
        visible-count (accumulate [n 0 _ s (ipairs (or skills []))]
                        (if (visible? s) (+ n 1) n))
        hidden-count (- (length (or skills [])) visible-count)]
    (each [_ skill (ipairs (or skills []))]
      (when (skill-matches-filter? skill filter)
        (table.insert shown skill)))
    (let [lines [(.. "# Skills (" (length shown) " shown, " visible-count
                     " visible, " hidden-count " hidden)")
                 ""]]
      (if (= (length shown) 0)
          (table.insert lines "No skills discovered.")
          (do
            (table.insert lines "```text")
            (table.insert lines
                          (.. (pad "name" 28) " " (pad "scope" 8)
                              " visibility  location"))
            (table.insert lines
                          (.. (pad "----" 28) " " (pad "-----" 8)
                              " ----------  --------"))
            (each [_ s (ipairs shown)]
              (table.insert lines
                            (.. (pad s.name 28) " " (pad (tostring s.scope) 8)
                                " "
                                (pad (if (visible? s) "visible" "hidden") 10)
                                "  " (tostring s.path))))
            (table.insert lines "```")))
      (when (not= filter "")
        (table.insert lines "")
        (table.insert lines (.. "filter: `" filter "`")))
      (table.concat lines "\n"))))

(fn skill-items [skills]
  (let [items []]
    (each [_ s (ipairs (or skills []))]
      (table.insert items s))
    (table.sort items (fn [a b] (< (tostring a.name) (tostring b.name))))
    items))

(fn find-skill-by-name [skills name]
  (let [wanted (tostring (or name ""))]
    (var found nil)
    (each [_ s (ipairs (or skills []))]
      (when (and (not found) (= (tostring s.name) wanted))
        (set found s)))
    found))

(fn skill-choices [skills]
  (let [choices []]
    (each [_ s (ipairs (skill-items skills))]
      (table.insert choices
                    {:label (.. (tostring s.name) "  " (tostring s.scope) "  "
                                (if (visible? s) "visible" "hidden"))
                     :value s
                     :description (or s.description s.path "")}))
    choices))

(fn dim [text] {:text text :style :dim})
(fn heading [text] {:text text :style :assistant})

(fn M.skill-detail-lines [skill]
  (let [lines [(heading (.. "Skill: " (tostring skill.name)))
               (dim (.. "scope: " (tostring skill.scope)))
               (dim (.. "visibility: "
                        (if (visible? skill) "visible to model"
                            "hidden from model")))]]
    (when skill.description
      (table.insert lines
                    (dim (.. "description: " (tostring skill.description)))))
    (when skill.path
      (table.insert lines (dim (.. "path: " (tostring skill.path)))))
    (when skill.disable-model-invocation?
      (table.insert lines (dim "disable-model-invocation: true")))
    lines))

(fn skills-list-lines [skills]
  (let [items (skill-items skills)
        rows [(heading "Skills")]]
    (if (= (length items) 0)
        (table.insert rows (dim "  (none discovered)"))
        (do
          (table.insert rows
                        (dim (.. "  " (pad "name" 28) "  " (pad "scope" 8)
                                 "  visibility  path")))
          (table.insert rows
                        (dim (.. "  " (pad "----" 28) "  " (pad "-----" 8)
                                 "  ----------  ----")))
          (each [_ s (ipairs items)]
            (table.insert rows
                          (dim (.. "  " (pad s.name 28) "  "
                                   (pad (tostring s.scope) 8) "  "
                                   (pad (if (visible? s) "visible" "hidden") 10)
                                   "  " (tostring s.path)))))))
    rows))

(fn wrap-text [text width]
  (let [out []
        text (tostring (or text ""))
        width (math.max 1 width)]
    (var rest text)
    (while (> (length rest) width)
      (var cut width)
      (for [i width 1 -1]
        (when (and (= cut width) (= (string.sub rest i i) " "))
          (set cut i)))
      (if (<= cut 1)
          (do
            (table.insert out (string.sub rest 1 width))
            (set rest (string.sub rest (+ width 1))))
          (do
            (table.insert out (string.sub rest 1 (- cut 1)))
            (set rest (string.sub rest (+ cut 1))))))
    (table.insert out rest)
    out))

(fn box-top [w title]
  (let [head (.. "┌─ " title " ")
        head-cols (+ 4 (length title))
        fill-cols (math.max 0 (- w head-cols 1))]
    (.. head (string.rep "─" fill-cols) "┐")))

(fn box-bottom [w]
  (.. "└" (string.rep "─" (math.max 0 (- w 2))) "┘"))

(fn box-side [w text]
  (let [inner-w (math.max 0 (- w 4))
        text (or text "")
        n (length text)
        clipped (if (> n inner-w) (string.sub text 1 inner-w) text)
        pad (math.max 0 (- inner-w (length clipped)))]
    (.. "│ " clipped (string.rep " " pad) " │")))

(fn bordered-rows [w content ?title]
  (let [out [{:text (box-top w (or ?title "skills")) :style :dim}]
        inner-w (math.max 1 (- w 4))]
    (each [_ row (ipairs content)]
      (each [_ line (ipairs (wrap-text row.text inner-w))]
        (table.insert out {:text (box-side w line) :style row.style})))
    (table.insert out {:text (box-bottom w) :style :dim})
    out))

(fn selected-skill-rows [ctx]
  (let [skills (discover-for-ctx ctx)]
    (if panel-state.selected-name
        (let [skill (find-skill-by-name skills panel-state.selected-name)]
          (if skill
              (M.skill-detail-lines skill)
              [(heading "Skills")
               (dim (.. "selected skill not found: "
                        (tostring panel-state.selected-name)))]))
        (skills-list-lines skills))))

(fn panel-title []
  (if panel-state.selected-name
      (.. "skill: " (tostring panel-state.selected-name))
      "skills"))

(fn panel-rows [ctx w]
  ;; Per-second tick from the monotonic clock seam (fen.util.clock): cached
  ;; rows refresh at most once a second. cached-at holds a monotonic second
  ;; counter (floor(monotonic-ms/1000)), not a wall-clock epoch.
  (let [now (math.floor (/ (clock.monotonic-ms) 1000))]
    (when (or (not panel-state.cached-rows) (not= now panel-state.cached-at)
              (not= w panel-state.cached-w)
              (not= panel-state.selected-name panel-state.cached-selected-name))
      (set panel-state.cached-rows
           (bordered-rows w (selected-skill-rows ctx) (panel-title)))
      (set panel-state.cached-at now)
      (set panel-state.cached-w w)
      (set panel-state.cached-selected-name panel-state.selected-name))
    panel-state.cached-rows))

(fn invalidate-cache! []
  (set panel-state.cached-rows nil)
  (set panel-state.cached-at 0)
  (set panel-state.cached-w 0)
  (set panel-state.cached-selected-name nil)
  (set panel-state.discover-cache-key nil)
  (set panel-state.discover-cache nil)
  (set panel-state.discover-cache-at 0))

(fn show-skill-panel [api ctx name]
  (let [skill (find-skill-by-name (discover-for-ctx ctx) name)]
    (if skill
        (do
          (api.emit {:type :dismiss})
          (set panel-state.selected-name (tostring skill.name))
          (set panel-state.visible? true)
          (invalidate-cache!)
          (api.emit {:type :redraw}))
        (api.emit {:type :error
                   :error (.. "skill not found: " (tostring name))}))))

(fn show-skills-panel [api]
  (api.emit {:type :dismiss})
  (set panel-state.selected-name nil)
  (set panel-state.visible? true)
  (invalidate-cache!)
  (api.emit {:type :redraw}))

(fn pick-skill! [api ctx]
  (let [choices (skill-choices (discover-for-ctx ctx))]
    (if (= (length choices) 0)
        (api.emit {:type :info :text "no skills discovered"})
        (let [picked (api.ui.select {:label "skill details" :choices choices})]
          (when picked
            (let [skill (or picked.value picked)]
              (when skill.name
                (show-skill-panel api ctx skill.name))))))))

(fn panel-spec []
  {:name :skills
   :placement :above-input
   :order 58
   :height (fn [ctx]
             (if panel-state.visible?
                 (length (panel-rows ctx (or (?. ctx :w) 80)))
                 0))
   :render (fn [ctx]
             (if panel-state.visible?
                 (panel-rows ctx (or (?. ctx :w) 80))
                 []))})

(fn split-args [args]
  (let [out []]
    (each [arg (string.gmatch (tostring (or args "")) "%S+")]
      (table.insert out arg))
    out))

(fn tool-has? [tools name]
  (var found? false)
  (each [_ t (ipairs (or tools []))]
    (when (= (tostring t.name) (tostring name))
      (set found? true)))
  found?)

(fn skill-tool-result [text error?]
  {:content [(types.text-block (or text ""))] :is-error? (or error? false)})

(fn visible-skill-names [skills]
  (let [names []]
    (each [_ s (ipairs (skill-items skills))]
      (when (visible? s) (table.insert names (tostring s.name))))
    names))

(fn execute-skill-tool [args ctx ?yield-fn]
  (let [lookup-ctx {:opts (or (?. ctx :state :opts) (?. ctx :opts))
                    :yield ?yield-fn}
        skills (discover-for-ctx lookup-ctx)
        skill (find-skill-by-name skills args.name)]
    (if (or (not skill) (not (visible? skill)))
        (skill-tool-result (.. "unknown skill: " (tostring args.name)
                               "\navailable: "
                               (table.concat (visible-skill-names skills) ", "))
                           true)
        (let [content (read-all skill.path)]
          (if content
              (skill-tool-result (.. "Skill: " skill.name "\n" "Directory: "
                                     (path.dirname skill.path) "\n\n" content))
              (skill-tool-result (.. "cannot read skill: " skill.path) true))))))

(fn prompt-fragment [ctx]
  (when (tool-has? ctx.tools :skill)
    (M.system-prompt-section (discover-for-ctx ctx))))

(fn register! [api]
  (api.register :tool {:name :skill
                       :label "Skill"
                       :exposure :search
                       :snippet "Load instructions for a discovered skill"
                       :description "Load a discovered skill's full instructions by name. The system prompt lists available skill names and descriptions; use this tool when a task matches one."
                       :parameters {:type :object
                                    :properties {:name {:type :string
                                                        :description "Exact skill name from the available-skills catalogue"}}
                                    :required [:name]}
                       :execute execute-skill-tool})
  (api.prompt prompt-fragment
              {:order 60
               :id :available-skills
               :title "Available skills"
               :description "Discovered Agent Skills that the model can read on demand."})
  (api.register :command
                {:name :skills
                 :order 65
                 :description "Pick a skill, show details, or list discovered Agent Skills"
                 :complete (fn [_arg-prefix ctx]
                             ;; Argument completions for `/skills <name>`:
                             ;; the list filters and the sub-word matching
                             ;; happen in the TUI completion layer, so here
                             ;; we just expose every discovered skill name
                             ;; plus the recognized list filters. `:value`
                             ;; is the bare token spliced into the input.
                             (let [out [{:label "list"
                                         :value "list"
                                         :description "List all discovered skills"}
                                        {:label "visible"
                                         :value "visible"
                                         :description "List skills visible to the model"}
                                        {:label "hidden"
                                         :value "hidden"
                                         :description "List skills hidden from the model"}]]
                               (each [_ s (ipairs (discover-for-ctx ctx))]
                                 (table.insert out
                                               {:label (tostring s.name)
                                                :value (tostring s.name)
                                                :description (or s.description
                                                                 (tostring s.scope))}))
                               out))
                 :handler (fn [args ctx]
                            (let [parts (split-args args)
                                  first (. parts 1)]
                              (if (or (= first "list") (= first "all")
                                      (= first "visible") (= first "hidden")
                                      (= first "builtin") (= first "user")
                                      (= first "project") (= first "cli"))
                                  (api.emit {:type :assistant-text
                                             :text (M.skills-text (discover-for-ctx ctx)
                                                                  (if (or (= first
                                                                             "list")
                                                                          (= first
                                                                             "all"))
                                                                      ""
                                                                      first))})
                                  (and first (not= first ""))
                                  (show-skill-panel api ctx first)
                                  (pick-skill! api ctx))))})
  ;; @doc register-site:panel:skills
  ;; summary: Skill picker/detail panel backing the /skills command.
  ;; tags: panel skills commands
  (api.register :panel (panel-spec))
  (api.register :introspect
                {:name :discovered-skills
                 :description "Discovered Agent Skills, source scopes, paths, and model visibility"
                 :snapshot (fn [ctx]
                             (let [skills (discover-for-ctx ctx)]
                               {:count (length skills)
                                :visible-count (accumulate [n 0 _ s (ipairs skills)]
                                                 (if (visible? s) (+ n 1) n))
                                :panel {:visible? panel-state.visible?
                                        :selected-name panel-state.selected-name
                                        :cached-w panel-state.cached-w
                                        :cached-at panel-state.cached-at}
                                :skills skills}))})
  (api.on :dismiss
          (fn [ev]
            (when panel-state.visible?
              (set panel-state.visible? false)
              (invalidate-cache!)
              (when ev.announce?
                (api.emit {:type :info :text "skills panel: off"})))))
  true)

;; @doc fen.extensions.skills.register!
;; kind: data
;; signature: function
;; summary: Registration entrypoint alias for installing the available-skills prompt fragment.
;; tags: skills register prompt
(set M.register register!)
(set M.register! register!)

M

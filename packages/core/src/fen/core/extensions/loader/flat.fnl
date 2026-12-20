;; Lua searcher mapping `fen.extensions.<snake>` requires to flat extension sources; `?`-substitution cannot strip the prefix, so a real searcher is required.

(local path (require :fen.util.path))
(local protect (require :fen.util.protect))

(local M {})

(fn read-all [path]
  (let [(f err) (io.open path :r)]
    (if (not f)
        (values nil err)
        (let [data (f:read :*a)]
          (f:close)
          (values data nil)))))

(fn file-exists? [path]
  (let [f (io.open path :r)]
    (if f (do
            (f:close)
            true) false)))

(fn parse-manifest-name [text]
  "Manifests are literal tables; text-match :name with no Fennel eval."
  (when text
    (or (string.match text ":name%s+:([%w_%-]+)")
        (string.match text ":name%s+\"([^\"]+)\"")
        (string.match text "name%s*=%s*\"([^\"]+)\""))))

(var lfs-mod :unknown)

(fn lfs []
  (when (= lfs-mod :unknown)
    (let [(ok? mod) (pcall require :lfs)]
      ;; lint-allow reload/state: lazy optional require; re-resolved after /reload
      (set lfs-mod (if ok? mod false))))
  (if lfs-mod lfs-mod nil))

(fn manifest-snake-of [dir]
  "Read <dir>/manifest.{fnl,lua} and return its :name, or nil."
  (let [candidates [(.. dir "/manifest.fnl") (.. dir "/manifest.lua")]]
    (var found nil)
    (each [_ candidate (ipairs candidates)]
      (when (and (not found) (file-exists? candidate))
        (let [(text _err) (read-all candidate)]
          (when text
            (set found (parse-manifest-name text))))))
    found))

(fn M.ignored-component? [rel]
  "True when any path component is hidden (leading `.`/`_`) or a generated
   `dist` tree. The flat first-party searcher and first-party loader discovery
   both skip these so a source run resolves editable source files, not
   compiled dist trees or dotfiles. One pass over the components covers both
   cases."
  (var ignored? false)
  (each [part (string.gmatch (or rel "") "[^/]+")]
    (let [first (string.sub part 1 1)]
      (when (or (= first ".") (= first "_") (= part "dist"))
        (set ignored? true))))
  ignored?)

(fn list-manifest-dirs-lfs [dir]
  (let [l (lfs)]
    (when (and l l.dir l.attributes)
      (let [out []
            seen {}]
        (var failed? false)

        (fn visit [cur rel]
          (let [(ok? _err) (protect.call (fn []
                                           (each [name (l.dir cur)]
                                             (when (and (not= name ".")
                                                        (not= name "..")
                                                        (not= name ""))
                                               (let [child (.. cur "/" name)
                                                     child-rel (if (= rel "")
                                                                   name
                                                                   (.. rel "/"
                                                                       name))
                                                     mode (l.attributes child
                                                                        :mode)]
                                                 (if (and (= mode :file)
                                                          (or (= name
                                                                 "manifest.fnl")
                                                              (= name
                                                                 "manifest.lua")))
                                                     (when (not (. seen cur))
                                                       (tset seen cur true)
                                                       (table.insert out cur))
                                                     (and (= mode :directory)
                                                          (not (M.ignored-component? child-rel)))
                                                     (visit child child-rel)))))))]
            (when (not ok?)
              (set failed? true))))

        (visit dir "")
        (if failed? nil out)))))

(fn list-manifest-dirs-shell [dir]
  "Recursive `find` through the fen.util.process seam, required at call time
   so this boot-time searcher module stays light and hosts can inject it. A
   nonzero exit (e.g. one unreadable subdir) still yields the paths found."
  (let [out []
        cmd (.. "find " (path.shell-quote dir)
                " -type f \\( -name manifest.fnl -o -name manifest.lua \\) 2>/dev/null")
        (ok? result) (pcall #((. (require :fen.util.process) :run-captured) {:cmd cmd
                                                                             :max-bytes (* 4
                                                                                           1024
                                                                                           1024)
                                                                             :max-lines 100000
                                                                             :spill? false}))]
    (when (and ok? result)
      (each [line (string.gmatch (or result.output "") "[^\n]+")]
        (let [parent (or (string.match line "^(.+)/manifest%.[^/]+$") dir)]
          (table.insert out parent))))
    out))

(fn list-manifest-dirs [dir]
  "Return absolute paths of manifest-bearing dirs below `dir`. Prefer
   LuaFileSystem to avoid a blocking recursive `find`; keep a POSIX fallback
   for stripped-down runtimes."
  (or (list-manifest-dirs-lfs dir) (list-manifest-dirs-shell dir)))

(fn M.build-map [roots]
  "Walk each root recursively for manifest dirs and return a snake->dir map.
   First snake wins across roots, matching the loader's first-party
   discovery precedence."
  (let [map {}]
    (each [_ root (ipairs (or roots []))]
      (each [_ child (ipairs (list-manifest-dirs root))]
        (let [prefix (.. root "/")
              ;; Plain prefix compare: a root is a path, not a Lua pattern
              ;; (`-`, `.` or `%` in it would break string.match).
              rel (if (= (string.sub child 1 (length prefix)) prefix)
                      (string.sub child (+ (length prefix) 1))
                      child)]
          (when (not (M.ignored-component? rel))
            (let [snake (manifest-snake-of child)]
              (when (and snake (= nil (. map snake)))
                (tset map snake child)))))))
    map))

(fn M.resolve-fnl [map modname]
  "Return the flat .fnl path for `fen.extensions.<snake>[.<rest>]` or nil."
  (let [(snake rest) (string.match modname "^fen%.extensions%.([^.]+)%.?(.*)$")
        dir (and snake (. map snake))]
    (when dir
      (if (or (not rest) (= rest ""))
          (let [c (.. dir "/init.fnl")]
            (when (file-exists? c) c))
          (let [sub (string.gsub rest "%." "/")
                a (.. dir "/" sub ".fnl")
                b (.. dir "/" sub "/init.fnl")]
            (if (file-exists? a) a
                (file-exists? b) b
                nil))))))

(fn split-colon [s]
  (let [out []]
    (each [part (string.gmatch (or s "") "([^:]+)")]
      (table.insert out part))
    out))

(var source-map-cache nil)

;; @doc fen.core.extensions.loader.flat.source-path
;; kind: function
;; signature: (source-path modname) -> string|nil
;; summary: Resolve a `fen.extensions.*` module to its flat .fnl source under FEN_FIRST_PARTY_EXTENSIONS_PATH, so reload can fingerprint modules that package.searchpath cannot see.
;; tags: extensions loader flat reload
(fn M.source-path [modname]
  "The manifest walk is memoized per roots value and rebuilt on a miss, so
   reload does not rescan the whole tree for every module yet still sees new
   extensions."
  (when (string.match (tostring modname) "^fen%.extensions%.")
    (let [env (os.getenv :FEN_FIRST_PARTY_EXTENSIONS_PATH)
          roots (split-colon env)]
      (when (> (length roots) 0)
        (let [name (tostring modname)
              cached (and source-map-cache (= source-map-cache.env env)
                          (M.resolve-fnl source-map-cache.map name))]
          (or cached (let [map (M.build-map roots)]
                       ;; lint-allow reload/state: derived cache; refilled on demand after /reload
                       (set source-map-cache {:env env :map map})
                       (M.resolve-fnl map name))))))))

(fn M.make-searcher [fennel map]
  "Build a Lua package.searchers entry that resolves flat extensions.
   Defers to package.preload[modname] when set so callers (notably tests
   that stub modules via package.preload) can override resolution."
  (fn [modname]
    (if (. package.preload modname)
        nil
        (let [path (M.resolve-fnl map modname)]
          (if (not path)
              nil
              (values (fn [] (fennel.dofile path)) path))))))

(fn tagged-searchers []
  ;; package survives reload while this module's lexical locals do not.
  (when (not package._fen-flat-extension-searchers)
    (set package._fen-flat-extension-searchers {}))
  package._fen-flat-extension-searchers)

(fn remove-searcher! [searcher]
  (let [searchers (or package.searchers package.loaders)]
    (for [i (length searchers) 1 -1]
      (when (= (. searchers i) searcher)
        (table.remove searchers i)))))

(fn M.install! [opts]
  "Convenience installer. opts.roots is the list of extension roots to
   walk; opts.fennel is the fennel module; opts.position is the
   package.searchers slot to insert at (default 2). opts.tag makes the
   searcher replaceable, which lets a running development session switch
   trusted worktrees without retaining stale extension roots."
  (let [opts (or opts {})
        roots (or opts.roots [])
        fennel (or opts.fennel (require :fennel))
        position (or opts.position 2)
        tag opts.tag
        map (M.build-map roots)
        searcher (M.make-searcher fennel map)
        searchers (or package.searchers package.loaders)]
    (when tag
      (let [tags (tagged-searchers)
            old (. tags tag)]
        (when old (remove-searcher! old))
        (tset tags tag searcher)))
    (table.insert searchers position searcher)
    searcher))

M

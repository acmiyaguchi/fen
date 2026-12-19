;; Fold the Fennel macro modules a source imports into its reload fingerprint.
;;
;; A module compiled with import-macros depends on the macro module's source,
;; and on every module that macro module requires at compile time. None of
;; those ever appear in package.loaded, so a per-file fingerprint misses an
;; edit to them and /reload keeps running the old expansion. Fennel also caches
;; macro modules in fennel.macro-loaded, which forget! clears so the next
;; in-process compile sees the edit.

(local fennel (require :fennel))

(local M {})

(fn read [path]
  (let [(f _err) (io.open path :rb)]
    (when f
      (let [text (f:read :*a)]
        (f:close)
        text))))

(fn string-arg [form i]
  (let [x (. form i)]
    (when (= :string (type x)) x)))

(fn scan [text path mode]
  "Module names `text` loads at compile time: every import-macros and
   require-macros target, and in :macro mode (a macro module's own source,
   which runs inside the compiler) every literal require too."
  (let [found []]
    (fn walk [form]
      (when (fennel.list? form)
        (let [head (. form 1)
              name (and (fennel.sym? head) (tostring head))]
          (if (= name :import-macros)
              (for [i 3 (length form) 2]
                (case (string-arg form i)
                  m (table.insert found m)))
              (= name :require-macros)
              (case (string-arg form 2)
                m (table.insert found m))
              (and (= mode :macro) (= name :require))
              (case (string-arg form 2)
                m (table.insert found m)))))
      (when (= :table (type form))
        (each [_ child (ipairs form)]
          (walk child))))

    ;; Most modules import no macros; skip the parse for them.
    (when (or (= mode :macro) (string.find text "-macros" 1 true))
      ;; A parse error leaves the fingerprint to the file alone: compiling
      ;; the module will report it.
      (pcall #(each [ok form (fennel.parser text path)]
                (when ok (walk form)))))
    found))

(fn closure [names]
  "[{: name : path : text}] for each Fennel macro dependency reachable from
   `names`, sorted by name. Lua macro modules and unresolved names are left
   out: neither has a Fennel source to fingerprint."
  (let [seen {}
        out []
        queue [(table.unpack names)]]
    (each [_ name (ipairs queue)]
      (when (not (. seen name))
        (tset seen name true)
        (let [path (fennel.search-module name fennel.macro-path)
              text (and path (read path))]
          (when text
            (table.insert out {: name : path : text})
            (each [_ m (ipairs (scan text path :macro))]
              (table.insert queue m))))))
    (table.sort out #(< $1.name $2.name))
    out))

;; @doc fen.util.macro_deps.extend
;; kind: function
;; signature: (extend fp) -> table|nil
;; summary: Return a file fingerprint extended with the sources of the Fennel macro modules the file imports (transitively), plus their names in :macros; unchanged when it imports none.
;; tags: util reload fingerprint fennel macros
(fn M.extend [fp]
  (if (not (and fp (= :string (type fp.path))
                (= ".fnl" (string.sub fp.path -4))))
      fp
      ;; The default checksum backend fingerprints by content; reuse it.
      (let [text (if (and (= :string (type fp.fingerprint))
                          (= fp.size (length fp.fingerprint)))
                     fp.fingerprint
                     (read fp.path))
            deps (if text (closure (scan text fp.path :module)) [])]
        (if (= 0 (length deps))
            fp
            (let [parts [(tostring fp.fingerprint)]]
              (each [_ d (ipairs deps)]
                (table.insert parts (.. "\000macro " d.name "\000" d.text)))
              {:path fp.path
               :size fp.size
               :fingerprint (table.concat parts)
               :macros (icollect [_ d (ipairs deps)] d.name)})))))

;; @doc fen.util.macro_deps.forget!
;; kind: function
;; signature: (forget! names) -> nil
;; summary: Drop the named macro modules from fennel.macro-loaded so the next compile loads their current source.
;; tags: util reload fennel macros
(fn M.forget! [names]
  (each [_ name (ipairs (or names []))]
    (tset fennel.macro-loaded name nil)))

M

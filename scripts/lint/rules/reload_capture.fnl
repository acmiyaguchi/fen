;; reload/capture: a reloadable module must not pin another module's export
;; into long-lived state. A module-level alias of a fen.* module export
;;   (local f mod.f)  (local f (. mod :f))  (local f (. (require :fen.m) :f))
;;   (local {: f} (require :fen.m))  (local {: f} mod)
;; captures the function as of load time. Storing that alias into another
;; fen.* module's table -- (set mod2.x f), (tset mod2.t :k f),
;; (table.insert mod2.list f), directly or as a value inside a table literal --
;; keeps the old function alive in that module after the source reloads.
;; Resolve at call time instead: (set state.x #(mod.f $...)).
;;
;; Deliberately narrow: calling an alias, storing into the module's own tables,
;; closures that call an alias, aliases of non-fen modules, and stores through
;; a second alias of the target table are not reported. Scope-aware for
;; fn/let/each/for bindings, like reload/state.

(local fennel (require :fennel))
(local {: head : root-name : table-literal? : line-of : scoped}
       (require :lint.ast))

(local M {})

(fn fen-require [form]
  "Module name of a `(require \"fen.…\")` form, or nil."
  (when (= (head form) :require)
    (let [m (. form 2)]
      (when (and (= :string (type m)) (string.find m "^fen%."))
        m))))

(fn bare-module [form mods]
  "Module name a bare (undotted) symbol is bound to by a module-level require."
  (when (and (fennel.sym? form) (not (string.find (tostring form) "[.:]")))
    (. mods (tostring form))))

(fn field-ref [form mods]
  "\"fen.m.f\" for `mod.f`, `(. mod :f)` or `(. (require :fen.m) :f)`, else nil."
  (if (fennel.sym? form)
      (let [(root field) (string.match (tostring form) "^([^.:]+)%.([^:]+)$")
            m (and root (. mods root))]
        (when m (.. m "." field)))
      (= (head form) ".")
      (let [m (or (bare-module (. form 2) mods) (fen-require (. form 2)))
            ks (fcollect [i 3 (length form)] (. form i))
            literal? (accumulate [ok (< 0 (length ks)) _ k (ipairs ks)]
                       (and ok (= :string (type k))))]
        (when (and m literal?)
          (.. m "." (table.concat ks "."))))))

(local REBINDERS {:local true
                  :var true
                  :global true
                  :fn true
                  :lambda true
                  "λ" true})

(fn rebound-names [form out]
  "Names re-bound by nested local/var/global or named fn forms anywhere in
   `form` (scoping is not modeled for these, so any re-binding disqualifies)."
  (when (and (= :table (type form)) (not (fennel.sym? form)))
    (let [target (and (. REBINDERS (or (head form) "")) (. form 2))]
      (when (and (fennel.sym? target)
                 (not (string.find (tostring target) "[.:]")))
        (tset out (tostring target) true))
      (when (and target (table-literal? target))
        (each [_ v (pairs target)]
          (when (fennel.sym? v) (tset out (tostring v) true)))))
    (each [_ child (pairs form)]
      (rebound-names child out)))
  out)

(fn module-bindings [forms]
  "mods: name -> fen module for module-level requires; aliases: name -> the
   \"fen.m.f\" export it captured at load time. A name bound again anywhere
   else in the file (other than by its own top-level form) is dropped."
  (let [mods {}
        aliases {}
        rebound {}]
    (each [_ form (ipairs forms)]
      (let [h (head form)]
        ;; A top-level local/var's own target is the definition, not a rebind.
        (if (or (= h :local) (= h :var))
            (for [i 3 (length form)]
              (rebound-names (. form i) rebound))
            (rebound-names form rebound))))
    (each [_ form (ipairs forms)]
      (let [h (head form)
            target (. form 2)
            value (. form 3)]
        (when (or (= h :local) (= h :var))
          (if (fennel.sym? target)
              (let [name (tostring target)
                    m (and (= h :local) (fen-require value))
                    ref (and (= h :local) (not m) (field-ref value mods))]
                (tset mods name m)
                (tset aliases name ref))
              (and (= h :local) (table-literal? target))
              (let [m (or (fen-require value) (bare-module value mods))]
                (each [k v (pairs target)]
                  (when (fennel.sym? v)
                    (tset mods (tostring v) nil)
                    (tset aliases (tostring v)
                          (and m (= :string (type k)) (.. m "." k))))))))))
    (each [name (pairs rebound)]
      (tset mods name nil)
      (tset aliases name nil))
    (values mods aliases)))

(fn store-parts [h form]
  "(target value) of a store form, or nil."
  (let [n (length form)]
    (if (and (= h :set) (= n 3)) (values (. form 2) (. form 3))
        (and (= h :tset) (<= 4 n)) (values (. form 2) (. form n))
        (and (= h :table.insert) (<= 3 n) (<= n 4))
        (values (. form 2) (. form n)))))

(fn M.scan [source]
  "Stores of a captured export into another module, as [{:name :ref :target
   :line}]. `source` is Fennel text. Raises on a parse error."
  (let [forms (icollect [_ form (fennel.parser source)] form)
        (mods aliases) (module-bindings forms)
        out []
        seen {}]
    (fn stored [value shadowed acc]
      (if (fennel.sym? value)
          (let [n (tostring value)]
            (when (and (. aliases n) (not (. shadowed n)))
              (table.insert acc n)))
          (table-literal? value)
          (each [_ v (pairs value)]
            (stored v shadowed acc)))
      acc)

    (fn foreign-target [target shadowed]
      ;; A field of a module table: `mod.x`, `(. mod :x)`, never a bare `mod`.
      (let [r (and (or (= (head target) ".")
                       (and (fennel.sym? target)
                            (string.find (tostring target) "." 1 true)))
                   (root-name target))]
        (when (and r (. mods r) (not (. shadowed r)))
          r)))

    (fn walk [form shadowed line]
      (when (and (= :table (type form)) (not (fennel.sym? form)))
        (let [line (line-of form line)
              h (or (head form) "")
              shadowed (scoped h form shadowed)
              (target value) (store-parts h form)
              r (and target (foreign-target target shadowed))]
          (when r
            (each [_ n (ipairs (stored value shadowed []))]
              (let [key (.. line ":" n)]
                (when (not (. seen key))
                  (tset seen key true)
                  (table.insert out
                                {:name n
                                 :ref (. aliases n)
                                 :target (. mods r)
                                 : line})))))
          (each [_ child (pairs form)]
            (walk child shadowed line)))))

    (each [_ form (ipairs forms)]
      (walk form {} 1))
    out))

(fn M.check [facts]
  "facts: {:files [{:path :reloadable? :source}]}. Unparseable files are left
   to reload/state, which reports them as lint/parse."
  (let [findings []]
    (each [_ f (ipairs facts.files)]
      (when f.reloadable?
        (let [(ok? hits) (pcall M.scan f.source)]
          (when ok?
            (each [_ hit (ipairs hits)]
              (table.insert findings
                            {:rule :reload/capture
                             :path f.path
                             :line hit.line
                             :message (.. "`" hit.name "` captures " hit.ref
                                          " at load time and is stored into "
                                          hit.target
                                          "; it stays pinned after /reload, resolve it at call time")}))))))
    findings))

M

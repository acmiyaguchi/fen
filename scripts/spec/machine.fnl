;; Expand a lemma-machines declaration into a plain Fennel module.
;;
;;   machine.fnl SOURCE.fnl OUT.fnl           write the module
;;   machine.fnl --check SOURCE.fnl OUT.fnl   fail if OUT is not current
;;
;; The module holds `initial`, `step` and the helpers they call, exactly as the
;; macro emitted them, so fen builds and reloads it without lemma-machines.
;; LEMMA_ROOT names the pinned checkout; nix develop sets it.
(local fennel (require :fennel))
(local root
       (assert (os.getenv :LEMMA_ROOT)
               "LEMMA_ROOT is not set; run inside nix develop"))

(set fennel.macro-path (.. root "/hosts/fennel/src/?.fnl;" fennel.macro-path))

(fn read-all [path]
  (with-open [f (assert (io.open path :rb))]
    (f:read :*a)))

(fn write-all [path text]
  (with-open [f (assert (io.open path :wb))]
    (f:write text)))

(fn expand [path]
  "The macro's expansion, (let [name (fn ...) ...] {: exports}), as an AST."
  (var declaration nil)
  (each [_ form (fennel.parser (read-all path) path)]
    (when (and (fennel.list? form) (= "defmachine" (tostring (. form 1))))
      (assert (not declaration) (.. path ": more than one defmachine"))
      (set declaration form)))
  (assert declaration (.. path ": no defmachine"))
  (let [text (fennel.eval (.. "(import-macros {: defmachine} :lemma-machines.macros)
                               (macro expand [form] (view (macroexpand form)))
                               (expand "
                              (fennel.view declaration) ")")
                          {:filename path})
        (_ form) ((fennel.parser text path))]
    form))

(fn mentions [form names out]
  "Add to `out` every name in `names` that `form` refers to."
  (if (fennel.sym? form)
      (when (. names (tostring form)) (tset out (tostring form) true))
      (= :table (type form))
      (each [_ v (pairs form)] (mentions v names out)))
  out)

(fn render [path]
  (let [[_ bindings exports] (expand path)
        functions {}
        order []
        needed {}
        out [(.. ";; Generated from " path " by `make machines`. Do not edit.")]]
    (for [i 1 (length bindings) 2]
      (let [name (tostring (. bindings i))]
        (tset functions name (. bindings (+ i 1)))
        (table.insert order name)))

    (fn need [form]
      (each [name (pairs (mentions form functions {}))]
        (when (not (. needed name))
          (tset needed name true)
          (need (. functions name)))))

    (fn define [name [_ args & body]]
      (table.insert out (.. "(fn " name " " (fennel.view args) " "
                            (table.concat (icollect [_ form (ipairs body)]
                                            (fennel.view form))
                                          " ") ")")))

    (need exports.initial)
    (need exports.step)
    (each [_ name (ipairs order)]
      (when (. needed name) (define name (. functions name))))
    (define :step exports.step)
    (table.insert out (.. "{:initial " (fennel.view exports.initial)
                          " : step}\n"))
    (table.concat out "\n\n")))

(fn formatted [text]
  (let [tmp (os.tmpname)]
    (write-all tmp text)
    (assert (os.execute (.. "fennel scripts/format/check.fnl --fix " tmp
                            " >/dev/null")))
    (let [result (read-all tmp)]
      (os.remove tmp)
      result)))

(let [check? (= (. arg 1) :--check)
      [source out] (if check? [(. arg 2) (. arg 3)] arg)
      text (formatted (render source))]
  (if (not check?) (write-all out text) (not= text (read-all out))
      (do
        (io.stderr:write out " is not current with " source
                         "; run make machines\n")
        (os.exit 1)) (print (.. out " is current"))))

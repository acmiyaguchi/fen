;; Translate a machine IR (fen.util.machine.ir) into a Quint model for the
;; existing spec workflow (scripts/spec/check.fnl and verify.fnl).
;;
;; Quint is a replaceable verification adapter: authors write machines, never
;; Quint. Every name and finite domain below is derived from the IR plus a
;; domain table, so the adapter can change without touching machine sources.
;;
;; The model has two halves:
;;   pure definitions  - initial, one guard g_<action> and one update u_<action>
;;                       per action, successor/actionOf/accepts. A conformance test
;;                       asserts compiled-Lua observations against these.
;;   a state machine   - var s (the machine state) and var last (the action that
;;                       produced it); init chooses parameters from the domain,
;;                       step chooses an accepted input from INPUTS, and a
;;                       state that accepts nothing stutters, so terminal states
;;                       are not reported as deadlocks.
;;
;; Domains (a Fennel table, see spec/machines/turn/domain.fnl):
;;   :params {name values}       values a parameter may take (options add none)
;;   :state  {field [lo hi] | strings}
;;   :input  {field [lo hi] | strings}
;; A state string field also ranges over every literal the machine stores in it.

(local ir (require :fen.util.machine.ir))

(local M {})

(local RESERVED (collect [_ w (ipairs [:module
                                       :import
                                       :from
                                       :export
                                       :as
                                       :const
                                       :var
                                       :def
                                       :val
                                       :pure
                                       :nondet
                                       :action
                                       :temporal
                                       :assume
                                       :type
                                       :Set
                                       :List
                                       :Rec
                                       :Tup
                                       :not
                                       :and
                                       :or
                                       :iff
                                       :implies
                                       :all
                                       :any
                                       :if
                                       :else
                                       :match
                                       :true
                                       :false
                                       :Int
                                       :Nat
                                       :Bool
                                       :s
                                       :i
                                       :last
                                       :next
                                       :init
                                       :step])]
                  w
                  true))

(fn M.mangle [name]
  "A Quint identifier for a machine name: - becomes _, ? becomes _p, ! _x."
  (let [out (-> name (string.gsub "%-" "_") (string.gsub "%?" "_p")
                (string.gsub "!" "_x"))]
    (when (not (string.match out "^[%a][%w_]*$"))
      (error (.. "cannot translate name " name " to Quint") 0))
    (if (. RESERVED out) (.. out "_") out)))

(fn camel [name]
  (-> (M.mangle name)
      (string.gsub "_(%w)" string.upper)))

(fn base [t]
  (case t.kind
    :int :Int
    :bool :Bool
    :option (.. :Opt (base t.of))
    _ :Str))

(fn qtype [t]
  (case t.kind
    :int :int
    :bool :bool
    :option (.. :Opt (base t.of))
    _ :str))

(fn quote-str [s]
  (when (string.find s "[\"\\\n]")
    (error (.. "unsupported character in string literal " s) 0))
  (.. "\"" s "\""))

(fn lit [v t]
  (if (= v nil) (.. :None (base t.of))
      (= t.kind :option) (.. :Some (base t.of) "(" (lit v t.of) ")")
      (= :string (type v)) (quote-str v)
      (tostring v)))

(fn expr [e vars]
  (fn args []
    (icollect [_ a (ipairs e.args)] (expr a vars)))

  (case e.op
    :lit (lit e.value e.type)
    :none (.. :None (base e.type.of))
    :some (.. :Some (base e.type.of) "(" (expr e.arg vars) ")")
    :state (.. "s." (M.mangle e.field))
    :input (.. "i." (M.mangle e.field))
    :var (M.mangle e.name)
    :and (.. "(" (table.concat (args) " and ") ")")
    :or (.. "(" (table.concat (args) " or ") ")")
    :not (.. "not(" (. (args) 1) ")")
    "=" (let [[a b] (args)] (.. "(" a " == " b ")"))
    :not= (let [[a b] (args)] (.. "(" a " != " b ")"))
    :default (let [[o d] (args)]
               (.. :dflt (base (. e.args 1 :type :of)) "(" o ", " d ")"))
    :some? (.. :isSome (base (. e.args 1 :type :of)) "(" (. (args) 1) ")")
    :call (.. "h_" (M.mangle e.name) "(" (table.concat (args) ", ") ")")
    :if (let [parts (args)
              out ["("]]
          (for [i 1 (- (length parts) 1) 2]
            (table.insert out (.. "if (" (. parts i) ") " (. parts (+ i 1))
                                  " else ")))
          (table.insert out (. parts (length parts)))
          (table.insert out ")")
          (table.concat out))
    op (let [[a b] (args)] (.. "(" a " " op " " b ")"))))

(fn option-types [m]
  "Option payload bases used anywhere in declarations."
  (let [seen {}]
    (fn note [t]
      (when (= t.kind :option) (tset seen (base t.of) true)))

    (each [_ f (ipairs m.state)] (note f.type))
    (each [_ i (ipairs m.inputs)]
      (each [_ f (ipairs i.fields)] (note f.type)))
    (each [_ p (ipairs m.params)] (note p.type))
    (each [_ h (ipairs m.helpers)]
      (note h.type)
      (each [_ p (ipairs h.params)] (note p.type)))
    (doto (icollect [k (pairs seen)] k)
      (table.sort))))

(fn zero [t]
  "The canonical filler for an input field another input kind does not use."
  (case t.kind
    :int "0"
    :bool "false"
    :option (.. :None (base t.of))
    :enum (quote-str (. t.values 1))
    _ "\"\""))

(fn domain-values [t spec what]
  "Quint literals for every value of type t a check may use."
  (let [core (case t.kind
               :bool [:false :true]
               :enum (icollect [_ v (ipairs t.values)] (quote-str v))
               :int (let [[lo hi] (or spec
                                      (error (.. what
                                                 " needs an [lo hi] domain")
                                             0))]
                      (fcollect [n lo hi] (tostring n)))
               :str (icollect [_ v (ipairs (or spec
                                               (error (.. what
                                                          " needs a string domain")
                                                      0)))]
                      (quote-str v))
               :option (domain-values t.of spec what))]
    (if (= t.kind :option)
        (let [out [(.. :None (base t.of))]]
          (each [_ v (ipairs core)]
            (table.insert out (.. :Some (base t.of) "(" v ")")))
          out)
        core)))

(fn merged-strings [extra literals]
  (let [seen {}
        out []]
    (each [_ v (ipairs (or extra []))]
      (when (not (. seen v)) (tset seen v true) (table.insert out v)))
    (each [_ v (ipairs literals)]
      (when (not (. seen v)) (tset seen v true) (table.insert out v)))
    (table.sort out)
    out))

(fn product [lists]
  "Every combination of one element from each list, in order."
  (var out [[]])
  (each [_ xs (ipairs lists)]
    (let [next []]
      (each [_ prefix (ipairs out)]
        (each [_ x (ipairs xs)]
          (let [row [(table.unpack prefix)]]
            (table.insert row x)
            (table.insert next row))))
      (set out next)))
  out)

(fn input-shape [m]
  "Field names (sorted) and types of the one Input record all kinds share."
  (let [types {}
        order []]
    (each [_ i (ipairs m.inputs)]
      (each [_ f (ipairs i.fields)]
        (when (not (. types f.name))
          (table.insert order f.name))
        (tset types f.name f.type)))
    (table.sort order)
    (values order types)))

(fn M.state-literal [m s]
  "A Lua state table as a Quint State literal, for conformance claims."
  (.. "{ " (table.concat (icollect [_ f (ipairs m.state)]
                           (let [v (. s f.name)]
                             (when (and (= v nil) (not= f.type.kind :option))
                               (error (.. "state field " f.name " is absent") 0))
                             (.. (M.mangle f.name) ": " (lit v f.type))))
                         ", ") " }"))

(fn M.input-literal [m input]
  "A Lua input table as a Quint Input literal."
  (let [(order types) (input-shape m)
        kind (accumulate [k nil _ i (ipairs m.inputs)]
               (or k (and (= i.kind input.type) i)))
        own (collect [_ f (ipairs (or (and kind kind.fields) []))]
              f.name
              true)]
    (when (not kind)
      (error (.. "undeclared input " (tostring input.type)) 0))
    (.. "{ tag: " (quote-str input.type)
        (table.concat (icollect [_ n (ipairs order)]
                        (.. ", " (M.mangle n) ": "
                            (if (. own n)
                                (let [t (. types n)
                                      v (. input n)]
                                  (if (and (= v nil) (not= t.kind :option))
                                      (zero t)
                                      (lit v t)))
                                (zero (. types n)))))) " }")))

(fn M.model [m domains ?source]
  "Quint text for machine m, checked over `domains`."
  (let [module-name (camel m.name)
        names {}
        out []]
    (fn line [...]
      (table.insert out (table.concat [...])))

    (fn unique! [name what]
      (let [q (M.mangle name)]
        (when (and (. names q) (not= (. names q) name))
          (error (.. what " " name " and " (. names q) " both translate to " q)
                 0))
        (tset names q name)
        q))

    (each [_ f (ipairs m.state)] (unique! f.name "state field"))
    (let [(input-order input-fields) (input-shape m)]
      (line "// Generated from " (or ?source m.name)
            " by fen.util.machine.quint. Do not edit.")
      (line "module " module-name " {")
      (each [_ b (ipairs (option-types m))]
        (let [payload (case b :Int :int :Bool :bool _ :str)]
          (line "  type Opt" b " = Some" b "(" payload ") | None" b)
          (line "  pure def isSome" b "(o: Opt" b "): bool = match o { | Some"
                b "(_) => true | None" b " => false }")
          (line "  pure def dflt" b "(o: Opt" b ", d: " payload "): " payload
                " = match o { | Some" b "(x) => x | None" b " => d }")))
      (line "  type State = { "
            (table.concat (icollect [_ f (ipairs m.state)]
                            (.. (M.mangle f.name) ": " (qtype f.type)))
                          ", ") " }")
      (line "  type Input = { tag: str"
            (table.concat (icollect [_ n (ipairs input-order)]
                            (.. ", " (unique! n "input field") ": "
                                (qtype (. input-fields n))))) " }")
      (line "")
      (each [_ h (ipairs m.helpers)]
        (line "  pure def h_" (M.mangle h.name) "("
              (table.concat (icollect [_ p (ipairs h.params)]
                              (.. (M.mangle p.name) ": " (qtype p.type)))
                            ", ") "): " (qtype h.type) " = "
              (expr h.body {})))
      (let [params (table.concat (icollect [_ p (ipairs m.params)]
                                   (.. (M.mangle p.name) ": " (qtype p.type)))
                                 ", ")
            given (collect [_ f (ipairs m.init.fields)] f.field f.value)]
        (line "  pure def initOk(" params "): bool = "
              (if (= 0 (length m.init.requires)) "true"
                  (.. "and { "
                      (table.concat (icollect [_ r (ipairs m.init.requires)]
                                      (expr r {}))
                                    ", ") " }")))
        (line "  pure def initial(" params "): State = { "
              (table.concat (icollect [_ f (ipairs m.state)]
                              (.. (M.mangle f.name) ": "
                                  (case (. given f.name)
                                    v (expr v {})
                                    _ (.. :None (base f.type.of)))))
                            ", ") " }"))
      (each [_ a (ipairs m.actions)]
        (let [n (unique! a.name :action)]
          (line "  // " a.name " (" a.at ")")
          (line "  pure def g_" n "(s: State, i: Input): bool = (i.tag == "
                (quote-str a.input) " and " (expr a.guard {}) ")")
          (line "  pure def u_" n "(s: State, i: Input): State = "
                (if (= 0 (length a.update)) "s"
                    (.. "{ ...s, "
                        (table.concat (icollect [_ f (ipairs a.update)]
                                        (.. (M.mangle f.field) ": "
                                            (expr f.value {})))
                                      ", ") " }")))))

      (fn chain [f ?else]
        (.. (table.concat (icollect [_ a (ipairs m.actions)]
                            (.. "if (g_" (M.mangle a.name) "(s, i)) " (f a)
                                " else ")) "") ?else))

      (line "  pure def accepts(s: State, i: Input): bool = or { "
            (table.concat (icollect [_ a (ipairs m.actions)]
                            (.. "g_" (M.mangle a.name) "(s, i)"))
                          ", ") " }")
      (line "  pure def enabledCount(s: State, i: Input): int = "
            (table.concat (icollect [_ a (ipairs m.actions)]
                            (.. "(if (g_" (M.mangle a.name) "(s, i)) 1 else 0)"))
                          " + "))
      (line "  pure def successor(s: State, i: Input): State = "
            (chain #(.. "u_" (M.mangle $.name) "(s, i)") "s"))
      (line "  pure def actionOf(s: State, i: Input): str = "
            (chain #(quote-str $.name) "\"none\""))
      (line "")
      (line "  // Finite check domain.")
      (each [_ p (ipairs m.params)]
        (let [vals (. (or domains.params {}) p.name)]
          (when (not vals)
            (error (.. "parameter " p.name " needs a domain") 0))
          (line "  pure val P_" (M.mangle p.name) ": Set[" (qtype p.type)
                "] = Set(" (table.concat (let [ls (icollect [_ v (ipairs vals)]
                                                   (lit v
                                                        (if (= p.type.kind
                                                               :option)
                                                            p.type.of
                                                            p.type)))]
                                          (when (= p.type.kind :option)
                                            (table.insert ls 1
                                                          (.. :None
                                                              (base p.type.of)))
                                            (for [k 2 (length ls)]
                                              (tset ls k
                                                    (.. :Some (base p.type.of)
                                                        "(" (. ls k) ")"))))
                                          ls)
                                        ", ") ")")))
      (let [inputs []]
        (each [_ i (ipairs m.inputs)]
          (let [own (collect [_ f (ipairs i.fields)] f.name f.type)
                cols (icollect [_ f (ipairs i.fields)]
                       (domain-values f.type (. (or domains.input {}) f.name)
                                      (.. "input field " f.name)))]
            (each [_ row (ipairs (product cols))]
              (let [vals (collect [k f (ipairs i.fields)] f.name (. row k))]
                (table.insert inputs
                              (.. "{ tag: " (quote-str i.kind)
                                  (table.concat (icollect [_ n (ipairs input-order)]
                                                  (.. ", " (M.mangle n) ": "
                                                      (if (. own n) (. vals n)
                                                          (zero (. input-fields
                                                                   n))))))
                                  " }"))))))
        (line "  pure val INPUTS: Set[Input] = Set(\n    "
              (table.concat inputs ",\n    ") ")"))
      (let [cols (icollect [_ f (ipairs m.state)]
                   (let [spec (. (or domains.state {}) f.name)
                         t (if (= f.type.kind :option) f.type.of f.type)
                         spec (if (= t.kind :str)
                                  (merged-strings spec
                                                  (ir.string-literals m f.name))
                                  spec)]
                     (.. "Set("
                         (table.concat (domain-values f.type spec
                                                      (.. "state field " f.name))
                                       ", ") ")")))
            vars (icollect [k f (ipairs m.state)] (.. "x" k))]
        (line "  pure val STATES: Set[State] = tuples("
              (table.concat cols ", ") ").map(((" (table.concat vars ", ")
              ")) => { " (table.concat (icollect [k f (ipairs m.state)]
                                        (.. (M.mangle f.name) ": " (. vars k)))
                                      ", ") " })"))
      (line "  pure val LAST: Set[str] = Set(\"init\", \"stutter\", "
            (table.concat (icollect [_ a (ipairs m.actions)] (quote-str a.name))
                          ", ") ")")
      (line "")
      (line "  var s: State")
      (line "  var last: str")
      (line "")
      (let [ps (icollect [_ p (ipairs m.params)] (M.mangle p.name))]
        (line "  action initWith("
              (table.concat (icollect [_ p (ipairs m.params)]
                              (.. (M.mangle p.name) ": " (qtype p.type)))
                            ", ") "): bool = all { initOk("
              (table.concat ps ", ") "), s' = initial(" (table.concat ps ", ")
              "), last' = \"init\" }")
        (line "  action init = {")
        (each [_ p (ipairs ps)]
          (line "    nondet " p " = P_" p ".oneOf()"))
        (line "    initWith(" (table.concat ps ", ") ")")
        (line "  }"))
      (line "  action doInput(i: Input): bool = all { accepts(s, i), s' = successor(s, i), last' = actionOf(s, i) }")
      (line "  action step = if (INPUTS.exists(x => accepts(s, x))) {")
      (line "    nondet i = INPUTS.filter(x => accepts(s, x)).oneOf()")
      (line "    doInput(i)")
      (line "  } else all { s' = s, last' = \"stutter\" }")
      (line "")
      (line "  // Invariants from the machine source, and determinism.")
      (line "  val deterministic = INPUTS.forall(x => enabledCount(s, x) <= 1)")
      (each [_ inv (ipairs m.invariants)]
        (line "  val inv_" (unique! inv.name :invariant) " = "
              (expr inv.expr {})))
      (line "  val allInvariants = and { deterministic"
            (table.concat (icollect [_ inv (ipairs m.invariants)]
                            (.. ", inv_" (M.mangle inv.name)))) " }")
      (line "  val inductiveInv = and { s.in(STATES), last.in(LAST), allInvariants }")
      (line "}")
      (table.concat out "\n"))))

(fn M.checks [m]
  "checks.tsv rows: every invariant must hold in simulation."
  (let [main (camel m.name)
        rows ["# main\tinvariant\texpect (holds|violated)\tissues (violated rows)"
              (.. main "\tdeterministic\tholds")]]
    (each [_ inv (ipairs m.invariants)]
      (table.insert rows (.. main "\tinv_" (M.mangle inv.name) "\tholds")))
    (table.insert rows (.. main "\tallInvariants\tholds"))
    (.. (table.concat rows "\n") "\n")))

(fn M.verify [m steps]
  "verify.tsv rows: induction over the whole STATES domain, plus a bounded
   check from the initial states."
  (let [main (camel m.name)]
    (.. "# main\tinvariants\tmode\tsteps\tseconds\twhy\n" main
        "\tinductiveInv\tinductive\t1\t300\tInduction over every typed state in the finite domain: the invariants hold at any depth.\n"
        main "\tallInvariants\tbounded\t" steps
        "\t300\tEvery behavior from every initial parameter choice up to this depth.\n")))

(set M.camel camel)

M

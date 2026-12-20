;; Reference interpreter for the checked machine IR (#731): evaluates the IR
;; that fen.util.machine.ir elaborates, directly. Development tooling only: it
;; never calls the Fennel emitter, compiles a generated expression or runs
;; Quint, and production code never requires it.
;;
;; Values follow the compiled code's Lua semantics on purpose, so the two can
;; be compared on any input: and/or return operands, guards test truthiness,
;; arithmetic wraps, and a missing input field raises where Lua raises.
;; Run-time messages match the compiled code where docs/machine-language.md
;; specifies them, except that a no-match error carries no Lua position prefix.
;; See docs/machine-language.md#reference-interpreter.

(local fennel (require :fennel))
(local ir (require :fen.util.machine.ir))

(local M {})

;; ----- Parsing ----------------------------------------------------------------

(fn M.parse [text filename]
  "The IR of the defmachine form in module `text`, or nil and a diagnostic:
   the elaborator's `<file>:<line>: <message>`, or a parse error."
  (let [checker (ir.new {:sym? fennel.sym?
                         :list? fennel.list?
                         :sequence? fennel.sequence?})
        (ok result) (pcall #(let [forms (icollect [_ f (fennel.parser text
                                                                      filename)]
                                          f)]
                              (var form nil)
                              (each [_ f (ipairs forms)]
                                (when (and (fennel.list? f)
                                           (= :defmachine (tostring (. f 1))))
                                  (set form f)))
                              (when (not form)
                                (error (.. filename ": no defmachine form") 0))
                              (checker.elaborate-form form)))]
    (if ok result (values nil (tostring result)))))

;; ----- Expressions ------------------------------------------------------------

(var eval nil)

(fn args [e env]
  (icollect [_ a (ipairs e.args)] (eval a env)))

(set eval
     (fn [e env]
       (case e.op
         :lit
         e.value
         :none
         nil
         :some
         (eval e.arg env)
         :state
         (. env.state e.field)
         :input
         (. env.input e.field)
         :var
         (. env.vars e.name)
         ;; Lua's and/or: the first deciding operand, else the last.
         :and
         (accumulate [v true _ a (ipairs e.args) &until (not v)]
           (eval a env))
         :or
         (accumulate [v false _ a (ipairs e.args) &until v]
           (eval a env))
         :not
         (not (eval (. e.args 1) env))
         :if
         (let [n (length e.args)]
           (var out nil)
           (var done false)
           (for [i 1 (- n 1) 2 &until done]
             (when (eval (. e.args i) env)
               (set out (eval (. e.args (+ i 1)) env))
               (set done true)))
           (if done out (eval (. e.args n) env)))
         ;; Both operands are evaluated first, as a call evaluates its arguments.
         :default
         (let [[v d] (args e env)]
           (if (= v nil) d v))
         :some?
         (not= nil (eval (. e.args 1) env))
         :call
         (let [h (. env.helpers e.name)
               vals (args e env)]
           (eval h.body {:vars (collect [i p (ipairs h.params)]
                                 p.name
                                 (. vals i))
                         :helpers env.helpers}))
         op
         (let [[a b] (args e env)]
           (case op
             "=" (= a b)
             :not= (not= a b)
             :< (< a b)
             :<= (<= a b)
             :> (> a b)
             :>= (>= a b)
             "+" (+ a b)
             "-" (- a b)
             _ (error (.. "interpreter: unknown operation " (tostring op))))))))

(set M.eval eval)

;; ----- Machines ---------------------------------------------------------------

(fn M.load [m]
  "A handle for IR `m`: the IR plus helper and action lookup tables."
  {:ir m
   :helpers (collect [_ h (ipairs m.helpers)] h.name h)
   :actions (collect [_ a (ipairs m.actions)] a.name a)})

(fn M.action-at [h name]
  (?. h.actions name :at))

(fn M.initial [h args]
  "The initial state for parameter values `args` (in order), checking each
   requires form in order like the compiled initializer's assert."
  (let [m h.ir
        env {:vars (collect [i p (ipairs m.params)] p.name (. args i))
             :helpers h.helpers}]
    (each [i r (ipairs m.init.requires)]
      (when (not (eval r env))
        (error (.. m.name ": init requirement " i " failed") 0)))
    (collect [_ f (ipairs m.init.fields)] f.field (eval f.value env))))

(fn enabled? [h a state input]
  (and (= input.type a.input) (eval a.guard
                                    {:vars {}
                                     :helpers h.helpers
                                     : state
                                     : input})))

(fn M.successor [h a state input]
  "A fresh successor: each named field evaluated against the pre-state, every
   other declared field copied."
  (let [env {:vars {} :helpers h.helpers : state : input}
        given (collect [_ f (ipairs a.update)] f.field f.value)]
    (collect [_ f (ipairs h.ir.state)]
      f.name
      (case (. given f.name)
        v (eval v env)
        _ (. state f.name)))))

(fn M.enabled [h state input ?trace]
  "Names of every enabled action in declaration order. ?trace.at is left at
   the action being evaluated, so a raise can be located."
  (icollect [_ a (ipairs h.ir.actions)]
    (do
      (when ?trace (set ?trace.at a.at))
      (when (enabled? h a state input) a.name))))

(fn M.select [h state input ?trace]
  "The first enabled action in declaration order, evaluating guards only up
   to it as the compiled step does, or nil when the input is disabled."
  (accumulate [found nil _ a (ipairs h.ir.actions) &until found]
    (do
      (when ?trace (set ?trace.at a.at))
      (when (enabled? h a state input) a))))

(fn M.step [h state input ?trace]
  "The successor of the first enabled action and that action's name; raises
   `<name>: no action accepts input <type>` for a disabled input."
  (case (M.select h state input ?trace)
    a (values (M.successor h a state input) a.name)
    _ (error (.. h.ir.name ": no action accepts input " (tostring input.type))
             0)))

;; ----- Value shapes -----------------------------------------------------------

(fn fits? [t v]
  (case t.kind
    :option (or (= v nil) (fits? t.of v))
    :int (= :integer (math.type v))
    :bool (= :boolean (type v))
    :str (= :string (type v))
    :enum (accumulate [ok false _ x (ipairs t.values)] (or ok (= x v)))
    _ false))

(fn field-problem [fields record what]
  (or (accumulate [bad nil _ f (ipairs fields) &until bad]
        (when (not (fits? f.type (. record f.name)))
          (string.format "%s field %s is %s, not %s" what f.name
                         (fennel.view (. record f.name)) (ir.type-string f.type))))))

(fn M.shape-problem [h state input]
  "Why `state` and `input` lie outside the declared types, or nil. A table
   input whose type names no declared kind is a valid, disabled input."
  (let [m h.ir
        declared (collect [_ f (ipairs m.state)] f.name
                   true)
        kind (and (= :table (type input))
                  (accumulate [k nil _ i (ipairs m.inputs) &until k]
                    (when (= i.kind input.type) i)))]
    (if (not= :table (type state)) "state is not a table"
        (not= :table (type input)) "input is not a table"
        (not= :string (type input.type)) "input type is not a keyword"
        (or (field-problem m.state state :state)
            (accumulate [bad nil k (pairs state) &until bad]
              (when (not (. declared k))
                (.. "state has undeclared field " (tostring k))))
            (and kind (field-problem kind.fields input :input))))))

(fn M.args-problem [h args]
  (field-problem h.ir.params (collect [i p (ipairs h.ir.params)]
                               p.name
                               (. args i))
                 :parameter))

;; ----- Analysis ---------------------------------------------------------------

(fn M.analyse [h state input]
  "Every enabled action and the runtime's first-match selection, kept apart:
   {:enabled names :selected name :overlap? bool :disabled? bool :at loc
    :successor table}, or {:raised message :at loc} when evaluation raises."
  (let [trace {}
        (ok names) (pcall M.enabled h state input trace)]
    (if (not ok) {:raised (tostring names) :at trace.at}
        (let [(sok a) (pcall M.select h state input trace)]
          (if (not sok) {:raised (tostring a) :at trace.at :enabled names}
              {:enabled names
               :selected (?. a :name)
               :overlap? (< 1 (length names))
               :disabled? (= nil a)
               :at (?. a :at)
               :successor (and a (M.successor h a state input))})))))

;; ----- Fixture backend --------------------------------------------------------

(fn outcome [good bad f ...]
  (let [(ok value) (pcall f ...)]
    (if ok {good value} {bad (tostring value)})))

(set M.backend {:name :interpreter
                :prepare (fn [{: text : filename}]
                           (case (M.parse text filename)
                             m {:machine (M.load m)}
                             (nil msg) {:diagnostic msg}))
                :initial (fn [h args]
                           (let [r (outcome :state :raised M.initial h args)]
                             (set r.at h.ir.init.at)
                             (set r.malformed (M.args-problem h args))
                             r))
                :transition (fn [h state input]
                              (let [trace {}
                                    r (outcome :enabled :enabled-raised
                                               M.enabled h state input trace)
                                    enabled-at trace.at
                                    (ok s action) (pcall M.step h state input
                                                         trace)]
                                (if ok
                                    (do
                                      (set r.successor s)
                                      (set r.action action)
                                      (set r.at (M.action-at h action)))
                                    (do
                                      (set r.raised (tostring s))
                                      (set r.disabled?
                                           (and r.enabled
                                                (= 0 (length r.enabled))))
                                      (set r.at (if r.disabled? nil trace.at))))
                                (when (and r.enabled-raised (not r.at))
                                  (set r.at enabled-at))
                                (set r.overlap?
                                     (and r.enabled (< 1 (length r.enabled))))
                                (set r.malformed
                                     (M.shape-problem h state input))
                                r))})

M

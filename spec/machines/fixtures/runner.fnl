;; Run the handwritten machine fixtures (spec/machines/fixtures/cases/*.fnl)
;; against a pluggable backend and report the first difference of a failing
;; case. Development tooling only: no solver, no generated expectations.
;; See docs/machine-language.md#fixtures for the case format.
;;
;; A backend is a table:
;;   {:name str
;;    :prepare (fn [source] result)
;;       source = {:text str :filename str}, a complete defmachine module;
;;       result = {:machine handle} or {:diagnostic "<file>:<line>: <message>"}
;;    :initial (fn [handle args] result)
;;       args = parameter values in order (trailing parameters may be nil);
;;       result = {:state table} or {:raised message}
;;    :transition (fn [handle state input] result)
;;       result = {:enabled names} or {:enabled-raised message}, plus
;;                {:successor table} or {:raised message}}
;; A backend may add to an :initial or :transition result:
;;   :at "<file>:<line>"  the source of the action (or init) that decided it;
;;   :action name         the action step selected;
;;   :disabled? true      no action was enabled: step rejected the input;
;;   :malformed why       the arguments lie outside the declared types.
;; A failure's :kind is :mismatch, or :malformed when the fixture itself is
;; at fault: a malformed case, an unreadable machine, a source that does not
;; compile, or data the backend reports outside the declared types. A disabled
;; step (no action enabled) is a valid rejection, not a malformed fixture.
;; The runner owns the caller's tables: it passes fresh copies of the
;; fixture's pre-state and input, then checks they are unchanged.
;; M.backends.compiled compiles each module through the defmachine macro, as
;; require does; M.backends.interpreter evaluates the elaborated IR directly
;; (spec/machines/interpreter.fnl, #731). Fixtures do not change.

(local fennel (require :fennel))

(local M {})

(local CASES-DIR :spec/machines/fixtures/cases)

;; Prepended to an inline :source on its first line, so the source's own line
;; numbers are the ones a diagnostic reports.
(local MACRO-IMPORT "(import-macros {: defmachine} :fen.util.machine.macros) ")

(fn M.read-file [path]
  (let [f (assert (io.open path :r) (.. "cannot read " path))
        text (f:read :*a)]
    (f:close)
    text))

;; ----- Values -----------------------------------------------------------------

(fn copy [x]
  (if (= :table (type x))
      (collect [k v (pairs x)] k (copy v))
      x))

(fn M.view [x]
  (if (= nil x) "absent" (fennel.view x {:one-line? true})))

(fn key-order [a b]
  (let [ta (type a)
        tb (type b)]
    (if (not= ta tb) (< ta tb)
        (or (= ta :number) (= ta :string)) (< a b)
        (< (tostring a) (tostring b)))))

(fn child [path k]
  (if (= :number (type k))
      (.. path "[" k "]")
      (.. path "." (tostring k))))

(fn same-scalar? [a b]
  ;; 1 and 1.0 are equal in Lua but are different machine values: an int field
  ;; holding a float is visible to the caller.
  (and (= a b) (or (not= :number (type a)) (= (math.type a) (math.type b)))))

(fn M.first-difference [path expected actual]
  "The first path, in sorted key order, where `actual` differs from
   `expected`, with both values there; nil when they are equal."
  (if (and (= :table (type expected)) (= :table (type actual)))
      (let [keys []
            seen {}]
        (each [_ t (ipairs [expected actual])]
          (each [k (pairs t)]
            (when (not (. seen k))
              (tset seen k true)
              (table.insert keys k))))
        (table.sort keys key-order)
        (var found nil)
        (each [_ k (ipairs keys) &until found]
          (let [(p e a) (M.first-difference (child path k) (. expected k)
                                            (. actual k))]
            (when p (set found [p e a]))))
        (when found (table.unpack found 1 3)))
      (same-scalar? expected actual)
      nil
      (values path expected actual)))

;; ----- Cases ------------------------------------------------------------------

(local CASE-DEFAULTS [:category :machine])

(fn M.load [path]
  "A case file's cases, with file-level :category and :machine applied."
  (let [data (fennel.dofile path)
        cases []]
    (each [_ c (ipairs (or data.cases []))]
      (let [c (copy c)]
        (each [_ k (ipairs CASE-DEFAULTS)]
          (when (= nil (. c k)) (tset c k (. data k))))
        (set c.file path)
        (table.insert cases c)))
    cases))

(fn M.corpus []
  "Every case file of the checked-in corpus, sorted."
  (let [p (assert (io.popen (.. "find " CASES-DIR " -name '*.fnl' | sort")))
        out (icollect [line (p:lines)] line)]
    (p:close)
    out))

(fn M.kind-of [c]
  (if (not= nil c.diagnostic) :invalid
      (not= nil c.init) :init
      :transition))

(fn malformed [c]
  "A description of what is wrong with the shape of case `c`, or nil."
  (let [k (M.kind-of c)
        outcomes (+ (if (not= nil c.post) 1 0) (if (not= nil c.raises) 1 0))]
    (if (not= :string (type c.id)) "missing :id"
        (not= :string (type c.category)) "missing :category"
        (= (= nil c.machine) (= nil c.source))
        "needs exactly one of :machine or :source"
        (and (= k :invalid) (not c.source)) "a :diagnostic case needs :source"
        (and (= k :invalid) (not= 0 outcomes))
        "a :diagnostic case has no :post or :raises"
        (and (not= k :invalid) (not= 1 outcomes))
        "needs exactly one of :post or :raises"
        (and (not= k :invalid) (not= :boolean (type c.quint-domain?)))
        "needs :quint-domain? true or false"
        (and (= false c.quint-domain?) (not c.why))
        "a case outside the Quint domain needs :why"
        (and (= k :transition) (not (and c.pre c.input c.enabled)))
        "a transition case needs :pre, :input and :enabled"
        (and c.absent c.post
             (accumulate [hit nil _ f (ipairs c.absent)]
               (or hit (not= nil (. c.post f)))))
        ":absent names a field that :post sets")))

;; ----- Running one case -----------------------------------------------------

(fn M.source-of [c read]
  "The {: text : filename} a backend prepares for case `c`, or
   {: unreadable} when its :machine cannot be read."
  (if c.source
      {:text (.. MACRO-IMPORT c.source)
       :filename (or c.filename (.. c.id :.fnl))}
      (let [(ok text) (pcall read c.machine)]
        (if ok {:text text :filename c.machine} {:unreadable (tostring text)}))))

(fn ends-with? [s suffix]
  (= suffix (string.sub s (- (length s) (length suffix) -1))))

(fn check-raised [path expected actual]
  "Compare an expected :raises (a message suffix, or true for any error) with
   a raised message, or nil when the call returned instead."
  (if (= nil actual) [path (.. "raises " (M.view expected)) "returned"]
      (and (= :string (type expected)) (not (ends-with? actual expected))) [path
                                                                            expected
                                                                            actual]))

(fn check-outcome [c successor raised]
  (if (not= nil c.raises)
      (if (not= nil successor)
          [:outcome (.. "raises " (M.view c.raises)) successor]
          (check-raised :outcome c.raises raised))
      (not= nil raised)
      [:outcome "a successor" (.. "raised " raised)]
      (let [(p e a) (M.first-difference :post c.post successor)]
        (if p [p e a]
            (accumulate [hit nil _ f (ipairs (or c.absent []))]
              (or hit
                  (when (not= nil (. successor f))
                    [(.. :post. f) nil (. successor f)])))))))

(fn run-transition [backend handle c]
  (let [pre (copy c.pre)
        input (copy c.input)
        r (backend.transition handle pre input)]
    (values (or (if (= :raises c.enabled)
                    (check-raised :enabled true r.enabled-raised)
                    r.enabled-raised
                    [:enabled c.enabled (.. "raised " r.enabled-raised)]
                    (let [(p e a) (M.first-difference :enabled c.enabled
                                                      r.enabled)]
                      (when p [p e a])))
                (check-outcome c r.successor r.raised)
                (when (and r.successor
                           (or (rawequal r.successor pre)
                               (rawequal r.successor input)))
                  [:post "a fresh table" "a caller-owned table"])
                ;; Caller-owned data: the tables the runner passed in are unchanged.
                (let [(p e a) (M.first-difference :pre c.pre pre)]
                  (when p [p e a]))
                (let [(p e a) (M.first-difference :input c.input input)]
                  (when p [p e a]))) r)))

(fn run-case [backend c read cache]
  "nil when case `c` holds for `backend`, or [path expected actual], then the
   backend's result (for :at, :action and :malformed) and a failure kind."
  (case (malformed c)
    why (values [:case "a well-formed case" why] nil :malformed)
    _ (let [src (M.source-of c read)]
        (if src.unreadable
            (values [:machine "a readable machine" src.unreadable] nil
                    :malformed)
            (let [key (.. src.filename "\0" src.text)
                  prepared (or (. cache key) (backend.prepare src))]
              (tset cache key prepared)
              (case (M.kind-of c)
                :invalid (when (not= c.diagnostic prepared.diagnostic)
                           [:diagnostic
                            c.diagnostic
                            (or prepared.diagnostic "the source compiled")])
                _ (if prepared.diagnostic
                      (values [:source
                               "the source compiles"
                               prepared.diagnostic]
                              nil :malformed)
                      (= :init (M.kind-of c))
                      (let [r (backend.initial prepared.machine c.init)]
                        (values (check-outcome c r.state r.raised) r))
                      (run-transition backend prepared.machine c))))))))

(fn M.report [f]
  "A first-difference report for failure `f` from M.run. The kind line
   appears for a malformed fixture, the source line when the backend located
   the deciding action."
  (let [lines [(string.format "FAIL %s [%s] %s" f.id f.backend f.file)]]
    (when (= f.kind :malformed)
      (table.insert lines
                    (.. "  kind:     malformed fixture"
                        (if f.malformed (.. " (" f.malformed ")") ""))))
    (table.insert lines (.. "  first difference at " f.path))
    (table.insert lines (.. "  expected: "
                            (if (= :string (type f.expected))
                                f.expected
                                (M.view f.expected))))
    (table.insert lines (.. "  actual:   "
                            (if (= :string (type f.actual)) f.actual
                                (M.view f.actual))))
    (when f.disabled?
      (table.insert lines "  step:     disabled (no action enabled)"))
    (when f.at
      (table.insert lines
                    (.. "  source:   " f.at
                        (if f.action (.. " (action " f.action ")") ""))))
    (table.insert lines (.. "  pre:      " (M.view f.pre)))
    (table.insert lines (.. "  input:    " (M.view f.input)))
    (table.concat lines "\n")))

(fn M.run [backend files ?opts]
  "Run every case of `files` (default: the corpus) against `backend`.
   opts.read overrides how a :machine path is read, for source mutants.
   Returns {: total : passed : failed : pending : fixed : categories : quint
   : malformed} where failed holds failures {: id : file : backend : kind
   : path : expected : actual : at : action : disabled? : pre : input
   : report} and
   malformed lists {: id : why} for cases whose data the backend reports
   outside the declared types, failing or not."
  (let [read (or (?. ?opts :read) M.read-file)
        cache {}
        ids {}
        result {:total 0
                :passed 0
                :failed []
                :pending []
                :fixed []
                :categories {}
                :quint 0
                :malformed []}]
    (each [_ file (ipairs (or files (M.corpus)))]
      (each [_ c (ipairs (M.load file))]
        (set result.total (+ result.total 1))
        (tset result.categories c.category
              (+ 1 (or (. result.categories c.category) 0)))
        (when c.quint-domain? (set result.quint (+ result.quint 1)))
        (let [(diff r kind) (if (. ids c.id)
                                (values [:id "a unique case id" c.id] nil
                                        :malformed)
                                (let [(ok d r kind) (pcall run-case backend c
                                                           read cache)]
                                  (if ok (values d r kind)
                                      [:runner "no runner error" (tostring d)])))
              bad-data (?. r :malformed)]
          (tset ids c.id true)
          (when bad-data
            (table.insert result.malformed {:id c.id :why bad-data}))
          (if diff
              (let [[path expected actual] diff
                    f {:id c.id
                       :file c.file
                       :backend backend.name
                       :kind (or kind (if bad-data :malformed :mismatch))
                       :malformed bad-data
                       : path
                       : expected
                       : actual
                       :at (?. r :at)
                       :action (?. r :action)
                       :disabled? (?. r :disabled?)
                       :pre (or c.pre (and c.init {:init c.init}))
                       :input c.input}]
                (set f.report (M.report f))
                (table.insert (if c.pending result.pending result.failed) f))
              (if c.pending
                  (table.insert result.fixed c)
                  (set result.passed (+ result.passed 1)))))))
    result))

;; ----- Source mutants ---------------------------------------------------------

(fn M.mutant-row [tsv expect]
  "The {: from : to : expect : why} row of mutants file `tsv` whose expect
   column is `expect`."
  (var found nil)
  (each [line (string.gmatch (M.read-file tsv) "[^\n]+")]
    (when (not (string.match line "^#"))
      (let [[from to want why] (icollect [col (string.gmatch line "[^\t]+")]
                                 col)]
        (when (= want expect)
          (assert (not found) (.. tsv ": more than one row expects " expect))
          (set found {: from : to :expect want : why})))))
  (assert found (.. tsv ": no row expects " expect)))

(fn M.edited-read [path from to]
  "A read function that applies one exact, unique replacement to `path`."
  (fn [p]
    (let [text (M.read-file p)]
      (if (not= p path) text
          (let [(i j) (string.find text from 1 true)]
            (assert i (.. "mutant target not found in " path ": " from))
            (assert (not (string.find text from (+ j 1) true))
                    (.. "mutant target is not unique in " path ": " from))
            (.. (string.sub text 1 (- i 1)) to (string.sub text (+ j 1))))))))

;; ----- Backends ---------------------------------------------------------------

(fn compile-diagnostic [err]
  ;; Through the macro Fennel wraps the elaborator's "<file>:<line>: <message>"
  ;; as "<file>:<line>:<col>: Compile error: <diagnostic>".
  (let [msg (tostring err)]
    (or (string.match msg "Compile error: ([^\n]*)")
        (string.match msg "^([^\n]*)"))))

(fn outcome [good bad f ...]
  "Call f and name its result `good`, or its error message `bad`."
  (let [(ok value) (pcall f ...)]
    (if ok {good value} {bad (tostring value)})))

(set M.backends
     {:compiled {:name :compiled
                 :prepare (fn [{: text : filename}]
                            (let [(ok m) (pcall fennel.eval text {: filename})]
                              (if ok {:machine m}
                                  {:diagnostic (compile-diagnostic m)})))
                 :initial (fn [m args]
                            (outcome :state :raised m.initial
                                     (table.unpack args 1
                                                   (or args.n (length args)))))
                 :transition (fn [m state input]
                               (let [r (outcome :enabled :enabled-raised
                                                m.enabled state input)
                                     s (outcome :successor :raised m.step state
                                                input)]
                                 (set r.successor s.successor)
                                 (set r.raised s.raised)
                                 r))}
      :interpreter (. (require :spec.machines.interpreter) :backend)})

M

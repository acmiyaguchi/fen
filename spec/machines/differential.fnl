;; Differential replay (#731): the reference interpreter against another
;; fixture backend (normally the compiled Fennel), on the corpus states and on
;; a bounded exploration of the turn machine. Both sides share the elaborator
;; (fen.util.machine.ir), so this finds emitter and evaluation differences,
;; never elaboration mistakes: only the handwritten fixtures catch those.
;; See docs/machine-language.md#reference-interpreter.

(local fennel (require :fennel))
(local runner (require :spec.machines.fixtures.runner))
(local interp (require :spec.machines.interpreter))
(local emit (require :fen.util.machine.fennel))

(local M {})

(local reference interp.backend)

(fn copy [x]
  (if (= :table (type x))
      (collect [k v (pairs x)] k (copy v))
      x))

(fn strip [msg]
  "A raised message without Lua's leading `<chunk>:<line>: ` position."
  (pick-values 1 (string.gsub msg "^.-:%d+: " "" 1)))

(fn specified? [msg]
  ;; Messages docs/machine-language.md specifies; other raises are Lua's own
  ;; (a comparison with a missing field), whose wording may differ.
  (or (string.find msg "no action accepts input" 1 true)
      (string.find msg "init requirement" 1 true)))

(fn compare-raise [path a b]
  (if (and a b)
      (when (and (or (specified? a) (specified? b)) (not= (strip a) (strip b)))
        [path (strip a) (strip b)])
      (or a b)
      [path
       (if a (.. "raised " a) "returned")
       (if b (.. "raised " b) "returned")]))

(fn compare-value [path a b]
  (let [(p x y) (runner.first-difference path a b)]
    (when p [p x y])))

(fn M.compare-transition [ra rb]
  "The first difference between two :transition results, or nil."
  (or (compare-raise :enabled ra.enabled-raised rb.enabled-raised)
      (when (and ra.enabled rb.enabled)
        (compare-value :enabled ra.enabled rb.enabled))
      (compare-raise :step ra.raised rb.raised)
      (when (and ra.successor rb.successor)
        (compare-value :post ra.successor rb.successor))))

(fn M.compare-initial [ra rb]
  (or (compare-raise :initial ra.raised rb.raised)
      (when (and ra.state rb.state)
        (compare-value :post ra.state rb.state))))

(fn locate [h ra rb]
  "Where the interpreter says the decision was made: the selected (or
   raising) action, else the first action the two enabled lists disagree on."
  (or ra.at (let [names (collect [_ n (ipairs (or ra.enabled []))]
                          n
                          true)]
              (each [_ n (ipairs (or rb.enabled []))]
                (when (not (. names n)) (tset names n false)))
              (accumulate [at nil _ a (ipairs h.ir.actions) &until at]
                (when (= false (. names a.name)) a.at)))))

(fn M.report [m subject]
  (table.concat [(string.format "MISMATCH interpreter vs %s" subject)
                 (.. "  first difference at " m.path)
                 (.. "  interpreter: " (runner.view m.reference))
                 (.. "  " subject ": " (runner.view m.subject))
                 (.. "  source:   " (or m.at "?")
                     (if m.action (.. " (action " m.action ")") ""))
                 (.. "  pre:      " (runner.view m.pre))
                 (.. "  input:    " (runner.view m.input))]
                "\n"))

(fn mismatch [subject diff h ra rb pre input]
  (let [[path x y] diff
        m {: path
           :reference x
           :subject y
           :at (locate h ra rb)
           :action (or ra.action (?. rb :action))
           : pre
           : input}]
    (set m.report (M.report m subject.name))
    m))

(fn transition [subject hr hs pre input]
  "Compare one pre-state and input on both backends: the first mismatch, or
   nil and the interpreter's result."
  (let [ra (reference.transition hr (copy pre) (copy input))
        rb (subject.transition hs (copy pre) (copy input))]
    (case (M.compare-transition ra rb)
      diff (mismatch subject diff hr ra rb pre input)
      _ (values nil ra))))

(fn initial [subject hr hs args]
  (let [ra (reference.initial hr args)
        rb (subject.initial hs args)]
    (case (M.compare-initial ra rb)
      diff (mismatch subject diff hr ra rb {:init args} nil)
      _ (values nil ra))))

;; ----- Corpus replay ------------------------------------------------------------

(fn M.corpus [subject ?opts]
  "Replay the corpus on the interpreter and `subject`: every init case's
   arguments, and every pre-state of a machine's cases with every input of
   that machine's cases. opts.files and opts.read as for runner.run.
   Returns {: machines : inits : states : inputs : transitions : mismatch}."
  (let [read (or (?. ?opts :read) runner.read-file)
        groups []
        by-key {}]
    (each [_ file (ipairs (or (?. ?opts :files) (runner.corpus)))]
      (each [_ c (ipairs (runner.load file))]
        (let [src (runner.source-of c read)]
          (when (and (not= :invalid (runner.kind-of c)) src.text)
            (let [key (.. src.filename "\0" src.text)
                  g (or (. by-key key)
                        (let [g {: src :inits [] :pres [] :inputs [] :seen {}}]
                          (tset by-key key g)
                          (table.insert groups g)
                          g))]
              (fn add [list x]
                (let [k (.. list "\0" (runner.view x))]
                  (when (not (. g.seen k))
                    (tset g.seen k true)
                    (table.insert (. g list) x))))

              (if c.init (add :inits c.init)
                  (do
                    (add :pres c.pre)
                    (add :inputs c.input))))))))
    (let [out {:machines 0
               :inits 0
               :states 0
               :inputs 0
               :transitions 0
               :mismatch nil}]
      (each [_ g (ipairs groups) &until out.mismatch]
        (let [pr (reference.prepare g.src)
              ps (subject.prepare g.src)]
          (if (or pr.diagnostic ps.diagnostic)
              (when (not= pr.diagnostic ps.diagnostic)
                (set out.mismatch
                     {:path :diagnostic
                      :reference pr.diagnostic
                      :subject ps.diagnostic
                      :report (.. "MISMATCH diagnostic for " g.src.filename)}))
              (do
                (set out.machines (+ out.machines 1))
                (set out.states (+ out.states (length g.pres)))
                (set out.inputs (+ out.inputs (length g.inputs)))
                (each [_ args (ipairs g.inits) &until out.mismatch]
                  (set out.inits (+ out.inits 1))
                  (set out.mismatch
                       (initial subject pr.machine ps.machine args)))
                (each [_ pre (ipairs g.pres) &until out.mismatch]
                  (each [_ input (ipairs g.inputs) &until out.mismatch]
                    (set out.transitions (+ out.transitions 1))
                    (set out.mismatch
                         (transition subject pr.machine ps.machine pre input))))))))
      out)))

;; ----- Bounded exploration --------------------------------------------------------

(fn M.explore [subject src initials inputs]
  "Explore machine source `src` ({: text : filename}) breadth-first from the
   interpreter's initial states for each argument tuple in `initials`,
   offering every input in `inputs` in every reachable state, and compare
   each initial state, enabled list, successor and rejection with `subject`.
   Returns {: states : transitions : overlaps : rejections : mismatch}."
  (let [pr (reference.prepare src)
        ps (subject.prepare src)
        _ (assert pr.machine (or pr.diagnostic "no machine"))
        _ (assert ps.machine (or ps.diagnostic "no machine"))
        queue []
        seen {}
        out {:states 0 :transitions 0 :overlaps 0 :rejections 0 :mismatch nil}]
    (fn enqueue [s]
      (let [k (runner.view s)]
        (when (not (. seen k))
          (tset seen k true)
          (table.insert queue s))))

    (each [_ args (ipairs initials) &until out.mismatch]
      (case (initial subject pr.machine ps.machine args)
        m (set out.mismatch m)
        (nil r) (when r.state (enqueue r.state))))
    (each [_ s (ipairs queue) &until out.mismatch]
      (each [_ input (ipairs inputs) &until out.mismatch]
        (set out.transitions (+ out.transitions 1))
        (case (transition subject pr.machine ps.machine s input)
          m (set out.mismatch m)
          (nil r) (do
                    (when r.overlap? (set out.overlaps (+ out.overlaps 1)))
                    (if r.successor (enqueue r.successor)
                        (set out.rejections (+ out.rejections 1)))))))
    (set out.states (length queue))
    out))

;; ----- A backend-only mutation ------------------------------------------------------

(fn M.emitted-backend [name ?rename]
  "A fixture backend that elaborates the source standalone and evaluates the
   emitter's forms, renaming emitted operator symbols through ?rename (for
   example {:<= :<}): a mutation of the emitted code only, which the source,
   the IR and the interpreter never see. Negative-control tooling."
  (var n 0)
  (let [builders {:sym (fn [s]
                         (fennel.sym (or (?. ?rename s) s)))
                  :list fennel.list
                  :sequence fennel.sequence
                  :name (fn [base]
                          (set n (+ n 1))
                          (fennel.sym (.. "__" base "_" n)))}]
    {: name
     :prepare (fn [{: text : filename}]
                (case (interp.parse text filename)
                  m {:machine (fennel.eval (fennel.view (emit.module m builders))
                                           {: filename})}
                  (nil msg) {:diagnostic msg}))
     :initial runner.backends.compiled.initial
     :transition runner.backends.compiled.transition}))

M

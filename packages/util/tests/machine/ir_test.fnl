;; The machine elaborator accepts only the closed fragment of #716 and reports
;; every rejection at its source location, before anything expands or runs.
(local fennel (require :fennel))
(local ir (require :fen.util.machine.ir))

(local checker (ir.new {:sym? fennel.sym?
                        :list? fennel.list?
                        :sequence? fennel.sequence?}))

(fn machine [body]
  (.. "(import-macros {: defmachine} :fen.util.machine.macros)\n"
      "(defmachine m\n"
      "  (state {:n int :mode (enum :idle :busy) :note (option str)})\n"
      "  (input :tick {:by int})\n" "  (init [] {:n 0 :mode :idle})\n" body
      ")\n"))

(fn elaborate [text]
  (var form nil)
  (each [_ f (fennel.parser text "m.fnl")]
    (when (and (fennel.list? f) (= :defmachine (tostring (. f 1))))
      (set form f)))
  (checker.elaborate-form form))

(fn rejects [body pattern]
  (let [(ok err) (pcall elaborate (machine body))]
    (assert.is_false ok (.. "accepted: " body))
    (assert.truthy (string.find err pattern) err)
    ;; Every diagnostic carries a file:line location.
    (assert.truthy (string.find err "^m%.fnl:%d+: ") err)
    err))

(fn compile [body]
  (fennel.eval (machine body) {:filename "m.fnl"}))

(describe "machine elaboration"
          (fn []
            (it "accepts the closed fragment"
                (fn []
                  (let [m (elaborate (machine "(action go :tick (and (= state.mode :idle) (> input.by 0)) {:n (+ state.n input.by) :mode :busy})"))]
                    (assert.are.equal 1 (length m.actions))
                    (assert.are.equal :go (. m.actions 1 :name)))))
            (it "rejects calls, raw mutation, yields and host I/O"
                (fn []
                  (rejects "(action go :tick (os.execute \"touch x\") {})"
                           "operation os.execute is not allowed")
                  (rejects "(action go :tick true {:n (tset state :n 1)})"
                           "operation tset is not allowed")
                  (rejects "(action go :tick (coroutine.yield) {})"
                           "operation coroutine.yield is not allowed")
                  (rejects "(action go :tick true {:n (do (set x 1) 2)})"
                           "operation do is not allowed")
                  (rejects "(action go :tick (fn [] true) {})"
                           "operation fn is not allowed")))
            (it "rejects a nested macro without expanding it"
                (fn []
                  (set _G.machine_macro_ran nil)
                  (let [(ok err) (pcall compile
                                        (.. "(action go :tick (and true (boom)) {})"))]
                    (assert.is_false ok)
                    (assert.truthy (string.find err
                                                "operation boom is not allowed")
                                   err))
                  ;; A macro that would record its expansion is never reached.
                  (let [text (.. "(macro boom [] (set _G.machine_macro_ran true) true)\n"
                                 (machine "(action go :tick (and true (boom)) {})"))
                        (ok err) (pcall fennel.eval text {:filename "m.fnl"})]
                    (assert.is_false ok)
                    (assert.truthy (string.find err
                                                "operation boom is not allowed")
                                   err)
                    (assert.is_nil _G.machine_macro_ran))))
            (it "rejects undeclared captures and fields"
                (fn []
                  (rejects "(action go :tick (> outer 0) {})"
                           "unknown name outer")
                  (rejects "(action go :tick (> state.missing 0) {})"
                           "undeclared state field missing")
                  (rejects "(action go :tick (> input.size 0) {})"
                           "input tick has no field size")
                  (rejects "(invariant bad (> input.by 0))"
                           "input is not available here")
                  (rejects "(action go :wait true {})" "undeclared input wait")))
            (it "rejects ill-typed and invalid assignments"
                (fn []
                  (rejects "(action go :tick true {:n true})"
                           "field n expects int, got bool")
                  (rejects "(action go :tick true {:mode :sleeping})"
                           "field mode expects %(enum :busy :idle%)")
                  (rejects "(action go :tick (= state.mode :bsy) {})"
                           "\"bsy\" is not one of %(enum :busy :idle%)")
                  (rejects "(action go :tick true {:size 1})"
                           "update sets undeclared field size")
                  (rejects "(action go :tick 1 {})"
                           "guard expects bool, got int")
                  (rejects "(action go :tick (= state.n 1.5) {})"
                           "only integers are supported")
                  (rejects "(action go :tick true {:n (if true 1)})"
                           "if needs condition/value pairs and a final else")))
            (it "rejects duplicate names and missing init fields"
                (fn []
                  (rejects "(action go :tick true {}) (action go :tick true {})"
                           "duplicate name go")
                  (let [(ok err) (pcall elaborate
                                        "(defmachine m (state {:n int}) (input :t {}) (init [] {}) (action a :t true {}))")]
                    (assert.is_false ok)
                    (assert.truthy (string.find err "init must set field n")
                                   err))))
            (it "keeps generated locals hygienic"
                (fn []
                  ;; Parameter and helper names that collide with the generated
                  ;; code's own locals must not capture them.
                  (let [m (fennel.eval (.. "(import-macros {: defmachine} :fen.util.machine.macros)\n"
                                           "(defmachine m\n"
                                           "  (state {:n int :out (option str)})\n"
                                           "  (input :t {:by int})\n"
                                           "  (init [state int input int default int] {:n (+ state (+ input default))})\n"
                                           "  (defn step [initial int] (+ initial 1))\n"
                                           "  (action enabled :t true {:n (step state.n) :out (default state.out \"x\")}))")
                                       {:filename "m.fnl"})
                        s (m.initial 1 2 3)
                        t (m.step s {:type :t :by 0})]
                    (assert.are.equal 6 s.n)
                    (assert.are.equal 7 t.n)
                    (assert.are.equal "x" t.out)
                    (assert.are.same [:enabled] (m.enabled s {:type :t :by 0})))))
            (it "updates from one snapshot and keeps unmentioned fields"
                (fn []
                  (let [m (fennel.eval (.. "(import-macros {: defmachine} :fen.util.machine.macros)\n"
                                           "(defmachine swap\n"
                                           "  (state {:x int :y int :z int})\n"
                                           "  (input :swap {})\n"
                                           "  (init [] {:x 1 :y 2 :z 3})\n"
                                           "  (action swap :swap true {:x state.y :y state.x}))")
                                       {:filename "m.fnl"})
                        s (m.initial)
                        t (m.step s {:type :swap})]
                    (assert.are.same {:x 2 :y 1 :z 3} t)
                    (assert.are.same {:x 1 :y 2 :z 3} s)
                    (assert.has_error #(m.step s {:type :other})
                                      "swap: no action accepts input other"))))))

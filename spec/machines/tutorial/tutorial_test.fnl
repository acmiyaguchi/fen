;; The tutorial machine of docs/machine-language.md, run as the page describes
;; it. Each block below backs one claim of the tutorial, and the rejected
;; forms assert the exact elaboration diagnostics the page quotes, so the page
;; cannot drift silently from the elaborator.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local testing (require :fen.testing))
(local ir (require :fen.util.machine.ir))
(local quint (require :fen.util.machine.quint))
(local m (require :spec.machines.tutorial.machine))

(local SOURCE "spec/machines/tutorial/machine.fnl")
(local MUTANTS "spec/machines/tutorial/mutants.tsv")
(local DOMAIN "spec/machines/tutorial/domain.fnl")

(fn source [] (testing.read-file! SOURCE))

(fn replace [text from to]
  (let [(i j) (string.find text from 1 true)]
    (assert i (.. "target not found: " from))
    (assert (not (string.find text from (+ j 1) true))
            (.. "target is not unique: " from))
    (.. (string.sub text 1 (- i 1)) to (string.sub text (+ j 1)))))

(fn line-of [text needle]
  "1-based line of the first occurrence of needle in text."
  (let [i (assert (string.find text needle 1 true) needle)]
    (+ 1 (select 2 (string.gsub (string.sub text 1 i) "\n" "")))))

(fn elaborate [text]
  "The standalone elaborator's view of machine source (no macro expansion)."
  (let [checker (ir.new {:sym? fennel.sym?
                         :list? fennel.list?
                         :sequence? fennel.sequence?})]
    (var form nil)
    (each [_ f (fennel.parser text SOURCE)]
      (when (and (fennel.list? f) (= :defmachine (tostring (. f 1))))
        (set form f)))
    (checker.elaborate-form form)))

(fn compile [text]
  "Compile machine source through the defmachine macro, as require would."
  (fennel.eval text {:filename SOURCE}))

(fn mutant [expect]
  "The mutants.tsv row whose expected violation is `expect`."
  (var found nil)
  (each [line (string.gmatch (testing.read-file! MUTANTS) "[^\n]+")]
    (when (not (string.match line "^#"))
      (let [[from to want] (icollect [c (string.gmatch line "[^\t]+")] c)]
        (when (= want expect) (set found {: from : to})))))
  (assert found (.. "no mutant expects " expect)))

(fn rejects [from to statement message]
  "Elaborating the edited source fails with exactly
   `<file>:<line of statement>: <message>`, before and through the macro."
  (let [text (replace (source) from to)
        want (.. SOURCE ":" (line-of text statement) ": " message)
        (ok err) (pcall elaborate text)]
    (assert.is_false ok)
    (assert.are.equal want err)
    ;; Through the macro the compiler wraps the same diagnostic.
    (let [(ok err) (pcall compile text)]
      (assert.is_false ok)
      (assert.truthy (string.find (tostring err) want 1 true) (tostring err)))))

(describe "the capped-counter tutorial"
          (fn []
            (it "initializes from a parameter and checks the requirement"
                (fn []
                  (assert.are.same {:count 0 :limit 3 :mode :counting}
                                   (m.initial 3))
                  (assert.has_error #(m.initial 0)
                                    "capped-counter: init requirement 1 failed")))
            (it "clamps an add that reaches the limit"
                (fn []
                  (let [s (m.initial 3)
                        a (m.step s {:type :add :by 1})
                        b (m.step a {:type :add :by 2})]
                    (assert.are.same [:add-below]
                                     (m.enabled s {:type :add :by 1}))
                    (assert.are.same {:count 1 :limit 3 :mode :counting} a)
                    (assert.are.same [:add-to-limit]
                                     (m.enabled a {:type :add :by 2}))
                    (assert.are.same {:count 3
                                      :limit 3
                                      :mode :stopped
                                      :note "limit"}
                                     b)
                    ;; An add past the room clamps instead of overshooting.
                    (assert.are.same {:count 3
                                      :limit 3
                                      :mode :stopped
                                      :note "limit"}
                                     (m.step s {:type :add :by 4})))))
            (it "rejects a disabled input and leaves the caller's state alone"
                (fn []
                  (let [s (m.initial 3)
                        stopped (m.step s {:type :stop})]
                    ;; Zero is not a positive amount: no action accepts it.
                    (assert.are.same [] (m.enabled s {:type :add :by 0}))
                    (let [(ok err) (pcall m.step s {:type :add :by 0})
                          want "capped-counter: no action accepts input add"]
                      ;; Lua prefixes its own position to the message.
                      (assert.is_false ok)
                      (assert.are.equal want (string.sub err (- (length want)))))
                    (assert.are.same {:count 0 :limit 3 :mode :counting} s)
                    ;; Once stopped, only reset is enabled.
                    (assert.are.same [] (m.enabled stopped {:type :add :by 1}))
                    (assert.are.same [] (m.enabled stopped {:type :stop}))
                    (assert.are.same [:reset]
                                     (m.enabled stopped {:type :reset})))))
            (it "updates from the pre-state and keeps omitted fields"
                (fn []
                  (let [s (m.step (m.initial 3) {:type :add :by 1})
                        stopped (m.step s {:type :stop :why "manual"})
                        silent (m.step s {:type :stop})
                        again (m.step stopped {:type :reset})]
                    ;; stop omits count and limit, so they are copied.
                    (assert.are.same {:count 1
                                      :limit 3
                                      :mode :stopped
                                      :note "manual"}
                                     stopped)
                    ;; An absent optional input leaves the note absent.
                    (assert.is_nil silent.note)
                    ;; reset writes nil to clear the note.
                    (assert.are.same {:count 0 :limit 3 :mode :counting} again)
                    ;; Every step returned a fresh table.
                    (assert.are.same {:count 1 :limit 3 :mode :counting} s))))
            (it "does not check input types at run time"
                (fn []
                  ;; The caller owns input validity: a float amount is
                  ;; accepted and stored, and a missing one raises a Lua error.
                  (assert.are.equal 1.5
                                    (. (m.step (m.initial 3)
                                               {:type :add :by 1.5})
                                       :count))
                  (assert.has_error #(m.step (m.initial 3) {:type :add}))))
            (it "reports overlapping guards instead of resolving them by order"
                (fn []
                  (let [{: from : to} (mutant :deterministic)
                        overlap (compile (replace (source) from to))
                        s (overlap.initial 2)
                        input {:type :add :by 2}]
                    ;; Both actions accept the exact remaining room.
                    (assert.are.same [:add-below :add-to-limit]
                                     (overlap.enabled s input))
                    ;; step silently takes the first one, reaching the limit
                    ;; while still counting: the overlap is the bug, and only
                    ;; enabled and the model's determinism check expose it.
                    (assert.are.same {:count 2 :limit 2 :mode :counting}
                                     (overlap.step s input))
                    ;; The checked-in machine has exactly one match.
                    (assert.are.same [:add-to-limit] (m.enabled s input)))))
            (it "rejects forms outside the language with file and line"
                (fn []
                  (rejects "{:mode :stopped :note input.why}"
                           "{:mode :paused :note input.why}" "(action stop"
                           "field mode expects (enum :counting :stopped), got \"paused\"")
                  (rejects "(action reset :reset (= state.mode :stopped)"
                           "(action reset :reset (= state.mode :stoped)"
                           "(action reset"
                           "\"stoped\" is not one of (enum :counting :stopped)")
                  (rejects "(- limit count)" "(* limit count)" "(defn room"
                           "operation * is not allowed in a machine expression")
                  (rejects "{:count 0 :limit limit :mode :counting}"
                           "{:count 0 :mode :counting}" "(init"
                           "init must set field limit")))
            (it "generates a model from the checked-in domain"
                (fn []
                  (let [ir-m (elaborate (source))
                        model (quint.model ir-m (fennel.dofile DOMAIN) SOURCE)]
                    (assert.truthy (string.find model "val deterministic" 1
                                                true))
                    (assert.are.equal (.. "# main\tinvariant\texpect (holds|violated)\tissues (violated rows)\n"
                                          "cappedCounter\tdeterministic\tholds\n"
                                          "cappedCounter\tinv_count_in_range\tholds\n"
                                          "cappedCounter\tinv_counting_below_limit\tholds\n"
                                          "cappedCounter\tinv_note_only_when_stopped\tholds\n"
                                          "cappedCounter\tallInvariants\tholds\n")
                                      (quint.checks ir-m)))))))

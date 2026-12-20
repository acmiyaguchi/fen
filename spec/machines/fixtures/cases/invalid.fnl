;; Invalid source (docs/machine-language.md#what-happens-where): elaboration
;; rejects the form before the macro expands, with "<file>:<line>: <message>".
;; Each :source is a machine module without its import-macros line; the runner
;; prepends that on line 1, so the line numbers are those of the string as
;; written. The file is the case id plus ".fnl". The line is that of the
;; innermost list or symbol around the problem; a literal or record has no
;; position, so an error about one reports the enclosing statement's line; an
;; error about the whole machine reports the line of the machine name.
{:category :invalid
 :cases [{:id :invalid/operation
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go true {:a (* state.a 2)}))"
          :diagnostic "invalid/operation.fnl:5: operation * is not allowed in a machine expression"}
         {:id :invalid/enum-literal-in-comparison
          :source "(defmachine bad
  (state {:mode (enum :open :closed)})
  (input :go {})
  (init [m int] {:mode :open})
  (action go :go
          (= state.mode :shut)
          {}))"
          :diagnostic "invalid/enum-literal-in-comparison.fnl:6: \"shut\" is not one of (enum :closed :open)"}
         {:id :invalid/record-value-type
          :source "(defmachine bad
  (state {:mode (enum :open :closed)})
  (input :go {})
  (init [m int] {:mode :open})
  (action go :go
          true
          {:mode :paused}))"
          :diagnostic "invalid/record-value-type.fnl:5: field mode expects (enum :closed :open), got \"paused\""}
         {:id :invalid/float-literal
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go
          true
          {:a 1.5}))"
          :diagnostic "invalid/float-literal.fnl:5: only integers are supported"}
         {:id :invalid/init-missing-field
          :source "(defmachine bad
  (state {:a int :b int})
  (input :go {})
  (init [a int]
        {:a a})
  (action go :go true {}))"
          :diagnostic "invalid/init-missing-field.fnl:4: init must set field b"}
         {:id :invalid/unknown-statement
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (output :go {})
  (action go :go true {}))"
          :diagnostic "invalid/unknown-statement.fnl:5: unknown machine statement output"}
         {:id :invalid/missing-init
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (action go :go true {}))"
          :diagnostic "invalid/missing-init.fnl:1: missing init"}
         {:id :invalid/conflicting-input-field
          :source "(defmachine bad
  (state {:a int})
  (input :go {:n int})
  (input :set {:n bool})
  (init [a int] {:a a})
  (action go :go true {}))"
          :diagnostic "invalid/conflicting-input-field.fnl:1: input field n has different types in different inputs"}
         {:id :invalid/unknown-name
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go
          (> state.a
             limit)
          {}))"
          :diagnostic "invalid/unknown-name.fnl:7: unknown name limit"}
         {:id :invalid/other-input-field
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (input :set {:value int})
  (init [a int] {:a a})
  (action go :go true {:a input.value}))"
          :diagnostic "invalid/other-input-field.fnl:6: input go has no field value"}
         {:id :invalid/input-tag
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go (= input.type :go) {}))"
          :diagnostic "invalid/input-tag.fnl:5: input go has no field type"}
         {:id :invalid/state-in-init
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a state.a})
  (action go :go true {}))"
          :diagnostic "invalid/state-in-init.fnl:4: state is not available here"}
         {:id :invalid/duplicate-name
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go true {})
  (action go :go false {}))"
          :diagnostic "invalid/duplicate-name.fnl:6: duplicate name go"}
         {:id :invalid/if-without-else
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go true {:a (if (> state.a 0) 1)}))"
          :diagnostic "invalid/if-without-else.fnl:5: if needs condition/value pairs and a final else"}
         {:id :invalid/arithmetic-arity
          :source "(defmachine bad
  (state {:a int})
  (input :go {})
  (init [a int] {:a a})
  (action go :go true {:a (+ state.a 1 2)}))"
          :diagnostic "invalid/arithmetic-arity.fnl:5: + takes two operands"}
         {:id :invalid/ordering-on-option
          :source "(defmachine bad
  (state {:a int :n (option int)})
  (input :go {})
  (init [a int] {:a a})
  (action go :go (< state.n 1) {}))"
          :diagnostic "invalid/ordering-on-option.fnl:5: < expects int, got (option int)"}
         {:id :invalid/nested-option
          :source "(defmachine bad
  (state {:a (option (option int))})
  (input :go {})
  (init [a int] {})
  (action go :go true {}))"
          :diagnostic "invalid/nested-option.fnl:2: nested options are not supported"}]}

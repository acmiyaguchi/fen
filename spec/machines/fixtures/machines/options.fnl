;; Fixture machine for optional values (docs/machine-language.md#optional-values):
;; absent (nil) and false are different values of (option bool), a named
;; field takes the value written even when it is absent, and an omitted field
;; keeps its value.

(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine options
  (state {:count int :flag (option bool) :note (option str)})
  (input :mark {:flag (option bool)})
  (input :annotate {:text (option str)})
  (input :clear {})
  (input :count-present {})
  (input :count-true {})
  (init [start int] {:count start})
  (action mark :mark true {:flag input.flag})
  (action annotate :annotate true {:note input.text})
  (action clear :clear true {:flag nil :note nil})
  (action count-present :count-present (some? state.flag)
          {:count (+ state.count 1)})
  (action count-true :count-true (default state.flag
                                   true)
          {:count (+ state.count 1)}))

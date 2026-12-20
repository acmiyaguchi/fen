;; Fixture machine for snapshot updates (docs/machine-language.md#updates):
;; every right-hand side reads the pre-state, omitted fields are copied and an
;; empty record copies every field. init has two ordered requirements.

(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine registers
  (state {:a int :b int :steps int})
  (input :swap {})
  (input :shift {})
  (input :keep {})
  (init [a int b int] (requires (<= a b)) (requires (< b 100))
        {:a a :b b :steps 0})
  (action swap :swap true {:a state.b :b state.a :steps (+ state.steps 1)})
  (action shift :shift true {:a state.b :b (+ state.a state.b)})
  (action keep :keep true {}))

;; Fixture machine for overlapping guards
;; (docs/machine-language.md#guards-and-dispatch): several actions accept the
;; same input, enabled lists all of them in declaration order and step applies
;; the first. The overlap is deliberate; a real machine should not have it.

(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine overlap
  (state {:level int :last (enum :none :low :any :high)})
  (input :hit {:by int})
  (init [level int] {:level level :last :none})
  (action low :hit (< input.by 5) {:level (+ state.level input.by) :last :low})
  (action any :hit (>= input.by 0) {:level (+ state.level 1) :last :any})
  (action high :hit (> input.by 3) {:last :high}))

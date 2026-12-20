;; Tutorial machine for docs/machine-language.md: a counter that stops at a
;; limit. It shows a disabled input, a boundary update that clamps to the
;; limit, an optional field and invariants that reach only the model.
;; mutants.tsv seeds the overlapping-guard and overshoot mistakes the
;; tutorial walks through; tutorial_test.fnl asserts the observations.

(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine capped-counter
  (state {:count int
          :limit int
          :mode (enum :counting :stopped)
          :note (option str)})
  (input :add {:by int})
  (input :stop {:why (option str)})
  (input :reset {})
  (init [limit int] (requires (> limit 0))
        {:count 0 :limit limit :mode :counting})
  (defn room [count int limit int] (- limit count))
  (action add-below :add
          (and (= state.mode :counting) (> input.by 0)
               (< input.by (room state.count state.limit)))
          {:count (+ state.count input.by)})
  (action add-to-limit :add
          (and (= state.mode :counting) (> input.by 0)
               (>= input.by (room state.count state.limit)))
          {:count state.limit :mode :stopped :note "limit"})
  (action stop :stop (= state.mode :counting) {:mode :stopped :note input.why})
  (action reset :reset (= state.mode :stopped)
          {:count 0 :mode :counting :note nil})
  (invariant count-in-range
             (and (>= state.count 0) (<= state.count state.limit)))
  (invariant counting-below-limit
             (or (= state.mode :stopped) (< state.count state.limit)))
  (invariant note-only-when-stopped
             (or (not (some? state.note)) (= state.mode :stopped))))

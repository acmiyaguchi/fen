;; A run never gets stuck before its results are committed.
(defenvironment any-runtime
  (parameters {:n (range 1 3) :cap (range 1 3)})
  (domain {:n (range 1 3)
           :cap (range 1 3)
           :next (range 1 4)
           :active (range 0 3)
           :completed (range 0 3)
           :last (range 0 3)
           :cursor (range 0 3)}))

(defenvironment children-finish
  (parameters {:n (range 1 3) :cap (range 1 3)})
  (domain {:n (range 1 3)
           :cap (range 1 3)
           :next (range 1 4)
           :active (range 0 3)
           :completed (range 0 3)
           :last (range 0 3)
           :cursor (range 0 3)})
  (weak-fair :commit))

(defproperty stops-only-when-done (terminal state.done?))
(defproperty commit-is-final
  (on :commit true (and post.done? (= post.last pre.last))))

(defproperty reaching-commit-finishes
  (leads-to (= state.phase :commit) state.done?))

(verify batch-system (under any-runtime)
        (check stops-only-when-done commit-is-final))

(verify batch-system (under children-finish) (check reaching-commit-finishes))

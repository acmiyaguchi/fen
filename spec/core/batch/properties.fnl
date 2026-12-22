;; Every child ends in time and the runtime always performs :commit. Fairness
;; matters only to the two rules about finishing.
(defenvironment fair-runtime
  (parameters {:n (range 1 3) :cap (range 1 3)})
  (domain {:n (range 1 3)
           :cap (range 1 3)
           :next (range 1 4)
           :active (range 0 3)
           :completed (range 0 3)
           :last (range 0 3)
           :cursor (range 0 3)})
  (inputs {:index (range 1 3)})
  (weak-fair :resumed :round :commit))

;; A run never gets stuck before its results are committed.
(defproperty stops-only-when-done (terminal state.done?))
(defproperty commit-is-final
  (on :commit true (and post.done? (= post.last pre.last))))

(defproperty finished-run-never-yields
  (on :round (= pre.completed pre.n) (not= post.phase :yield)))

(defproperty reaching-commit-finishes
  (leads-to (= state.phase :commit) state.done?))

(defproperty cancelling-finishes
  (leads-to (= state.phase :cancel) state.done?))

(verify batch (under fair-runtime)
        (check stops-only-when-done commit-is-final finished-run-never-yields
               reaching-commit-finishes cancelling-finishes))

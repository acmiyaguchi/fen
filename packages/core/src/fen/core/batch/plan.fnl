;; Batch planning: which consecutive tool calls may run concurrently, and how
;; many at once. The runtime folds `extend` over the calls of one reply; see
;; spec/core/batch/model.qnt for the projection and its laws.

(fn normalize-cap [raw]
  ;; A positive fraction still asks for very little concurrency, so it rounds up to one.
  (let [n (if (= raw nil) nil (tonumber raw))]
    (if (and n (> n 0))
        (if (< n 1) 1 (math.floor n))
        4)))

(fn eligible? [cooperative? call]
  ;; Children multiplex through the caller's yield, and same-file edits must
  ;; validate against one snapshot, so either rules out concurrency.
  (and cooperative? call.parallel-safe? (not call.conflict?)))

(fn extend [run cooperative? call]
  "The open parallel run after offering `call`, or nil when `call` is a serial
   barrier. `run` is nil or {:cap n}; `call` is {:parallel-safe? :conflict? :cap}.
   A run's cap is the smallest normalized cap among its calls."
  (if (eligible? cooperative? call)
      (let [cap (normalize-cap call.cap)]
        (if (or (= run nil) (< cap run.cap)) {: cap} run))
      nil))

{: normalize-cap : extend}

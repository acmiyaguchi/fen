;; Selection runs after any admission or job request in this step.
(fn choose [occupied? pending? jobs? trigger]
  ;; Only next-job can start either kind. An immediate request cannot
  ;; supply a turn builder, and an idle submit cannot launch a queued job.
  (let [tick? (= trigger :next-job)
        allow-turn? (or tick? (= trigger :offer-start))
        allow-job? (or tick? (= trigger :immediate))]
    (if occupied? :none
        pending? (if allow-turn? :turn :none)
        (and jobs? allow-job?) :exclusive
        :none)))

;; target: :local (absent or negative), :idle (0), :current (positive,
;; matches running turn), :other (positive, no match).
(fn route [kind target follow-up?]
  (if follow-up? :follow-up
      (= target :current) (if (= kind :turn) :steering :stale)
      (= target :other) :stale
      (= target :idle) (if (= kind :none) :start :busy)
      (= kind :turn) :steering
      :start))

{: choose : route}

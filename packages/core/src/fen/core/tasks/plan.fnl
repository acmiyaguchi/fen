;; Selection runs after any admission or job request in this step.
(fn kind-of [m]
  (if m.holder m.holder.kind :none))

(fn start-pending? [m]
  (and m.start? (> (length m.follow-up) 0)))

(fn choose [m input]
  ;; Only next-job can start either kind. An immediate request cannot
  ;; supply a turn builder, and an idle submit cannot launch a queued job.
  (let [request? (= input.type :request-job)
        jobs-allowed? (or (= input.type :next-job)
                          (and request? input.start-now?))]
    (if m.holder :wait
        (start-pending? m) (if request? :wait :turn)
        (= (length m.jobs) 0) :idle
        jobs-allowed? :exclusive
        :wait)))

(fn route [m input]
  (let [t input.turn
        turn? (= (kind-of m) :turn)]
    (if input.follow-up? :follow-up
        (and t (> t 0)) (if (and turn? (= t m.holder.n)) :steering :stale)
        (= t 0) (if m.holder :busy :start)
        turn? :steering
        :start)))

{: choose : route : kind-of : start-pending?}

;; Observe the production machine boundaries. Keep assertions outside held
;; coroutines so a tool error cannot swallow a monitor failure.
(local scheduler (require :fen.core.tasks.machine))
(local batch (require :fen.core.batch.machine))
(local tasks (require :fen.core.tasks))
(local state (require :fen.core.tasks.state))

(fn install [cleanup]
  (local schedule scheduler.step)
  (local advance batch.step)
  (var effects [])

  (fn record [kind ?id ?detail]
    (table.insert effects [kind ?id ?detail]))

  (cleanup (fn []
             (set scheduler.step schedule)
             (set batch.step advance)))
  (set scheduler.step (fn [m input]
                        (let [(next-state outs) (schedule m input)]
                          (each [_ out (ipairs outs)]
                            (record out.type (or out.hid out.job out.seq)
                                    (if (= out.type :cancel) out.accepted?
                                        out.kind)))
                          (values next-state outs))))
  (set batch.step (fn [m input]
                    (let [next-state (advance m input)]
                      (record input.type
                              (if (= input.type :launched) m.next input.index)
                              (or input.outcome input.unwind))
                      (when (= next-state.phase :commit)
                        (record :settled next-state.last
                                (or next-state.unwind :none)))
                      next-state)))

  (fn drain []
    (let [out effects]
      (set effects [])
      out))

  {: record : drain})

;; Expected effects for the two-child witness, derived from the action and
;; lease, independently of the implementation's phase and result counters.
(fn expected [action hid n prior-kind active?]
  (case action
    :offer [[:admitted (+ n 1)] [:counts]]
    :start [[:started hid]
            [:spawn hid :turn]
            [:counts]
            [:enter hid]
            [:user hid]]
    :calls [[:assistant hid :tool-use]]
    :finish [[:assistant hid :stop]]
    :requestJob [[:requested 1]]
    :exclusive [[:job-started hid] [:spawn hid :exclusive]]
    :release [[:released hid prior-kind] [:forget hid] [:counts]]
    :cancel [[:cancel hid true]]
    :stale [[:cancel hid false]]
    :launch [[:execute 1 hid]
             [:launched 1 :suspended]
             [:execute 2 hid]
             [:launched 2 :suspended]
             [:resumed 1 :suspended]
             [:resumed 2 :suspended]
             [:round]]
    :commit [[:yielded]
             [:resumed 1 :ok]
             [:resumed 2 :ok]
             [:round]
             [:settled 2 :none]
             [:result 1 hid]
             [:result 2 hid]]
    :abort (if active?
               [[:unwound nil :cancel]
                [:resumed 1 :cancelled]
                [:resumed 2 :cancelled]
                [:round]
                [:settled 0 :cancel]
                [:synthetic 1 hid]
                [:synthetic 2 hid]
                [:assistant hid :aborted]
                [:close hid :cancelled]]
               [[:synthetic 1 hid]
                [:synthetic 2 hid]
                [:assistant hid :aborted]
                [:close hid :cancelled]])
    :closeTurn [[:close hid :ok]]
    _ []))

(fn registered? [h]
  (let [job (tasks.current-job)]
    (and (if (= h.kind :none)
             (= job nil)
             (and job (= job.hid h.hid) (= job.kind h.kind)
                  (= (coroutine.status job.co) :suspended)))
         (accumulate [ok true id entry (pairs state.jobs)]
           (and ok (= id h.hid) (= entry job))))))

{: install : expected : registered?}

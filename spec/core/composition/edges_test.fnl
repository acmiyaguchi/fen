;; Reverse-direction edges (docs/core-refinement.md, milestone 2): BFS over the
;; states the real `fen.core.tasks.machine` step reaches within finite bounds.
;; Every state is tried with a fixed input alphabet (stale/absent holder ids,
;; stale turns, bad modes, unknown inputs), not the model's enabled actions.
;; The next state and ordered outputs must equal an independent relation for
;; acquisition priority, cancellation, release and the mailbox feeding them.
(local machine (require :fen.core.tasks.machine))

(local MAX-LINES 2)
(local MAX-HID 3)
(local MAX-JOBS 2)
(local MAX-STATES 50000)

(fn seqs [items]
  (icollect [_ i (ipairs items)] i.seq))

(fn view [m]
  (let [h m.holder]
    {:kind (if h h.kind :none)
     :hn (?. h :n)
     :job (?. h :job)
     :hh (?. h :hid)
     :c (?. h :cancel?)
     :n m.n
     :hid m.hid
     :steer (seqs m.steer)
     :fu (seqs m.follow-up)
     :start m.start?
     :first m.first-up
     :jobs (icollect [_ j (ipairs m.jobs)] {:id j.id :key j.spec.key})
     :next-job m.next-job
     :ms m.modes.steering
     :mf m.modes.follow-up
     :next-seq m.next-seq}))

(fn key [v]
  (let [s tostring]
    (table.concat [v.kind
                   (s v.hn)
                   (s v.job)
                   (s v.hh)
                   (s v.c)
                   v.n
                   v.hid
                   (table.concat v.steer ",")
                   (table.concat v.fu ",")
                   (s v.start)
                   (s v.first)
                   v.next-job
                   v.ms
                   v.mf
                   v.next-seq
                   (table.concat (icollect [_ j (ipairs v.jobs)]
                                   (.. j.id (or j.key "")))
                                 ",")] "|")))

(fn within? [v]
  (and (<= v.next-seq (+ MAX-LINES 1)) (<= v.hid MAX-HID)
       (<= v.next-job (+ MAX-JOBS 1))))

(fn shape [o]
  "The output fields both sides must agree on, as one string."
  (let [s tostring]
    (table.concat [o.type
                   (s o.hid)
                   (s o.turn)
                   (s (or o.seq (?. o :item :seq)))
                   (s o.kind)
                   (if (= (type o.job) :table) o.job.id (s o.job))
                   (s o.queue)
                   (if (= o.type :released) o.reason "")
                   (s o.accepted?)
                   (s o.merged?)
                   (s o.start?)
                   (s o.consumed?)
                   (if o.info
                       (.. o.info.steering-queued "/" o.info.follow-up-queued)
                       "")
                   (table.concat (seqs (or o.items [])) ",")]
                  ":")))

;; ---- independent relation over views ----

(fn put [outs ...]
  (each [_ o (ipairs [...])]
    (table.insert outs o)))

(fn wrap [l]
  (icollect [_ s (ipairs l)] {:seq s}))

(fn counts [w]
  {:type :counts
   :info {:steering-queued (length w.steer) :follow-up-queued (length w.fu)}})

(fn unstart! [w] (set w.start false) (set w.first nil))

(fn hold! [w kind n job]
  (set w.hid (+ w.hid 1))
  (each [k x (pairs {:kind kind :hn n :job job :hh w.hid :c false})]
    (tset w k x)))

(fn acquire! [w input outs]
  "A holder blocks every start. A pending turn start beats waiting jobs and is
   never taken by a request. A job starts only from next-job or start-now."
  (let [request? (= input.type :request-job)]
    (if (not= w.kind :none) nil (and w.start (> (length w.fu) 0))
        (when (not request?)
          (var idx 1)
          (each [i s (ipairs w.fu)] (when (= s w.first) (set idx i)))
          (let [s (table.remove w.fu idx)]
            (unstart! w)
            (set w.n (+ w.n 1))
            (hold! w :turn w.n nil)
            (put outs {:type :started :item {:seq s} :turn w.n :hid w.hid}
                 {:type :spawn :kind :turn :hid w.hid :item {:seq s}} (counts w))
            s))
        (and (> (length w.jobs) 0)
             (or (= input.type :next-job) (and request? input.start-now?)))
        (let [j (table.remove w.jobs 1)]
          (hold! w :exclusive nil j.id)
          (put outs {:type :job-started :job j.id :hid w.hid}
               {:type :spawn :kind :exclusive :hid w.hid :job j.id})
          nil))))

(fn release! [w hid reason outs]
  "Only the current holder id releases; a turn's steer lines go back."
  (when (and (not= w.kind :none) (= hid w.hh))
    (table.insert outs {:type :released
                        :kind w.kind
                        :hid hid
                        :reason reason
                        :turn (when (= w.kind :turn) w.hn)
                        :items (wrap w.steer)})
    (set w.kind :none)
    (each [_ k (ipairs [:hn :job :hh :c])]
      (tset w k nil))
    (set w.steer [])
    (put outs {:type :forget : hid} (counts w))))

(fn offer! [w input outs]
  (if (not (and (= (type input.text) :string) (not= input.text "")))
      (table.insert outs {:type :rejected})
      (let [s w.next-seq
            t input.turn
            turn? (= w.kind :turn)
            admit (fn [queue start?]
                    (table.insert (if (= queue :steering) w.steer w.fu) s)
                    (when start?
                      (set w.start true)
                      (when (= w.first nil) (set w.first s)))
                    (put outs {:type :admitted :seq s : queue : start?}
                         (counts w)))
            refuse #(table.insert outs {:type :refused :seq s :turn w.n})]
        (set w.next-seq (+ s 1))
        (if input.follow-up? (admit :follow-up false) (and t (> t 0))
            (if (and turn? (= t w.hn)) (admit :steering false) (refuse)) (= t 0)
            (if (= w.kind :none) (admit :follow-up true) (refuse)) turn?
            (admit :steering false) (admit :follow-up true)))))

(fn drain! [l mode]
  (let [out []]
    (while (and (> (length l) 0) (or (= mode :all) (= (length out) 0)))
      (table.insert out (table.remove l 1)))
    out))

(fn relation [v input]
  (let [w (collect [k x (pairs v)] k x)
        outs []
        q input.queue]
    (each [_ k (ipairs [:steer :fu :jobs])]
      (tset w k (icollect [_ x (ipairs (. v k))]
                  x)))
    (case input.type
      :next-job (acquire! w input outs)
      :request-job (let [k (?. input :spec :key)
                         at (when k
                              (accumulate [f nil i j (ipairs w.jobs)]
                                (or f (when (= j.key k) i))))]
                     (if at
                         (table.insert outs
                                       {:type :requested
                                        :job (. w.jobs at :id)
                                        :merged? true})
                         (do
                           (table.insert w.jobs {:id w.next-job :key k})
                           (table.insert outs
                                         {:type :requested :job w.next-job})
                           (set w.next-job (+ w.next-job 1))))
                     (acquire! w input outs))
      :release (release! w input.hid :exit outs)
      :spawn-failed (do
                      (release! w input.hid :spawn-failed outs)
                      (table.insert outs {:type :spawn-error :hid input.hid}))
      :offer (offer! w input outs)
      :offer-start (do
                     (offer! w input outs)
                     (let [s (acquire! w input outs)]
                       (each [_ o (ipairs outs)]
                         (when (and (= o.type :admitted) (= o.seq s))
                           (set o.consumed? true)))))
      :take (let [taken (if (not= w.kind :turn) []
                            (= q :steering) (drain! w.steer w.ms)
                            (= 0 (length w.steer)) (drain! w.fu w.mf)
                            [])]
              (table.insert outs
                            {:type :taken
                             :queue q
                             :turn w.n
                             :items (wrap taken)})
              (when (> (length taken) 0) (table.insert outs (counts w))))
      :cancel (let [ok? (and (not= w.kind :none) (= input.hid w.hh))]
                (when ok? (set w.c true))
                (table.insert outs {:type :cancel :accepted? ok? :hid w.hid}))
      :clear (let [dropped (icollect [_ s (ipairs (if (= q :follow-up) []
                                                      w.steer))]
                             s)]
               (when (not= q :follow-up) (set w.steer []))
               (when (not= q :steering)
                 (each [_ s (ipairs w.fu)] (table.insert dropped s))
                 (set w.fu [])
                 (unstart! w))
               (put outs {:type :cleared :turn w.n :items (wrap dropped)}
                    (counts w)))
      :set-mode (if (or (= input.mode :one-at-a-time) (= input.mode :all))
                    (do
                      (if (= q :steering) (set w.ms input.mode)
                          (set w.mf input.mode))
                      (put outs {:type :mode :accepted? true} (counts w)))
                    (table.insert outs {:type :rejected}))
      :detach (do
                (unstart! w)
                (table.insert outs (counts w)))
      _ (table.insert outs {:type :rejected}))
    (values w outs)))

(local INPUTS (let [l []
                    add #(table.insert l [$1 $2])]
                (each [_ f (ipairs [false true])]
                  (add (.. "offer:nil:" (tostring f))
                       {:type :offer :text "x" :follow-up? f})
                  (for [t 0 3]
                    (add (.. "offer:" t ":" (tostring f))
                         {:type :offer :text "x" :turn t :follow-up? f})))
                (each [label input (pairs {:offer-empty {:type :offer :text ""}
                                           :offer-start {:type :offer-start
                                                         :text "x"}
                                           :offer-start-0 {:type :offer-start
                                                           :text "x"
                                                           :turn 0}
                                           :request {:type :request-job
                                                     :spec {}}
                                           :request-now {:type :request-job
                                                         :spec {}
                                                         :start-now? true}
                                           :request-key {:type :request-job
                                                         :spec {:key :k}}
                                           :next-job {:type :next-job}
                                           :clear {:type :clear}
                                           :detach {:type :detach}
                                           :bogus {:type :bogus}})]
                  (add label input))
                (each [_ typ (ipairs [:release :spawn-failed :cancel])]
                  (add (.. typ ":nil") {:type typ})
                  (for [h 0 (+ MAX-HID 1)]
                    (add (.. typ ":" h) {:type typ :hid h})))
                (each [_ q (ipairs [:steering :follow-up])]
                  (add (.. "take:" q) {:type :take :queue q})
                  (add (.. "clear:" q) {:type :clear :queue q})
                  (each [_ mode (ipairs [:one-at-a-time :all :bogus])]
                    (add (.. "mode:" q ":" mode)
                         {:type :set-mode :queue q : mode})))
                l))

(fn refused? [outs]
  (accumulate [r false _ o (ipairs outs)]
    (or r (= o.type :rejected) (= o.type :refused)
        (and (= o.type :cancel) (not o.accepted?)))))

(fn explore [step]
  (let [m0 (machine.initial-machine)
        queue [m0]
        seen {(key (view m0)) true}
        edges {}
        stats {:states 0 :inputs 0 :edges 0 :silent 0 :refused 0}
        bump #(tset stats $1 (+ (. stats $1) 1))]
    (var err nil)
    (while (and (not err) (< stats.states (math.min (length queue) MAX-STATES)))
      (bump :states)
      (let [m (. queue stats.states)
            v (view m)
            src (key v)]
        (each [_ [label input] (ipairs INPUTS) &until err]
          (bump :inputs)
          (let [(m2 outs) (step m input)
                (want wouts) (relation v input)
                got (view m2)
                dst (key got)
                gs (table.concat (icollect [_ o (ipairs outs)] (shape o)) " ")
                ws (table.concat (icollect [_ o (ipairs wouts)] (shape o)) " ")]
            (if (not= dst (key want))
                (set err (.. src " --" label "--> " dst ", relation "
                             (key want)))
                (not= gs ws)
                (set err (.. src " --" label "--> " gs ", relation " ws))
                (do
                  (when (refused? outs) (bump :refused))
                  (if (= dst src) (when (= (length outs) 0) (bump :silent))
                      (not (. edges (.. src ">" dst)))
                      (do
                        (tset edges (.. src ">" dst) true)
                        (bump :edges)))
                  (when (and (not (. seen dst)) (within? got))
                    (tset seen dst true)
                    (table.insert queue m2))))))))
    (values stats err (length queue))))

(describe "scheduler edges #slow #spec"
          (fn []
            (it "every input at every reachable state matches the relation"
                (fn []
                  (let [(stats err total) (explore machine.step)]
                    (print (string.format "tasks edges: %d states, %d inputs, %d distinct edges, %d silent, %d refused"
                                          stats.states stats.inputs stats.edges
                                          stats.silent stats.refused))
                    (assert.is_nil err)
                    (assert.are.equal total stats.states)
                    (assert.are.equal 48 (length INPUTS))
                    (assert.are.equal 1756 total)
                    (assert.are.equal (* total (length INPUTS)) stats.inputs)
                    (assert.are.equal 16100 stats.edges)
                    (assert.are.equal 10676 stats.silent)
                    (assert.are.equal 23396 stats.refused))))
            (it "catches mutants that drop the holder-id fence"
                (fn []
                  (each [_ typ (ipairs [:release :cancel])]
                    (let [mutant #(machine.step $1
                                                (if (and (= $2.type typ)
                                                         $1.holder)
                                                    {:type typ
                                                     :hid $1.holder.hid}
                                                    $2))]
                      (assert.is_not_nil (select 2 (explore mutant)))))))))

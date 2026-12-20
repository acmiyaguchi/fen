;; #753: can :start? and :first-up vary independently in reachable states?
;; A bounded breadth-first walk of the pure step from a fresh machine, over
;; admission, refusal, stalled exclusive work, take, cancel, release (current
;; and stale), clear, detach and reacquisition. These are Fennel observations;
;; the model evidence is `inductiveInv` in spec/core/tasks/proofs/holder.

(local machine (require :fen.core.tasks.machine))

(fn seqs [items]
  (table.concat (icollect [_ i (ipairs items)] (tostring i.seq)) ","))

(fn state-key [m]
  (let [h m.holder]
    (table.concat [(if h (.. h.kind ":" h.hid ":" (tostring h.cancel?)) "-")
                   m.n
                   m.hid
                   (seqs m.steer)
                   (seqs m.follow-up)
                   (tostring m.start?)
                   (tostring m.first-up)
                   (table.concat (icollect [_ j (ipairs m.jobs)] j.id) ",")
                   m.modes.steering
                   m.modes.follow-up
                   m.next-seq] "|")))

(fn inputs-for [m]
  "Inputs offered from M, including a refused :turn 0 and a stale target
   while anything holds, and releases for the current and the previous id."
  [{:type :offer :text "l"}
   {:type :offer :text "f" :follow-up? true}
   {:type :offer :text "z" :turn 0}
   {:type :offer :text "t" :turn (+ m.n 1)}
   {:type :offer :text "c" :turn m.n}
   {:type :offer-start :text "s"}
   {:type :request-job :spec {} :start-now? true}
   {:type :request-job :spec {}}
   {:type :next-job}
   {:type :take :queue :steering}
   {:type :take :queue :follow-up}
   {:type :cancel :hid m.hid}
   {:type :release :hid m.hid}
   {:type :release :hid (- m.hid 1)}
   {:type :clear :queue :follow-up}
   {:type :clear :queue :steering}
   {:type :detach}
   {:type :set-mode :queue :follow-up :mode :all}])

(fn member? [items seq]
  (accumulate [found false _ i (ipairs items)] (or found (= i.seq seq))))

(fn explore [depth check]
  "Visit every distinct state reachable within DEPTH steps; call CHECK on
   each with the input that produced it. Returns the number visited."
  (var frontier [(machine.initial-machine)])
  (let [seen {(state-key (. frontier 1)) true}]
    (var visited 1)
    (check (. frontier 1) nil)
    (for [_ 1 depth]
      (let [next []]
        (each [_ m (ipairs frontier)]
          (each [_ input (ipairs (inputs-for m))]
            (let [(m2 _outs) (machine.step m input)
                  k (state-key m2)]
              (when (not (. seen k))
                (tset seen k true)
                (set visited (+ visited 1))
                (check m2 input)
                (table.insert next m2)))))
        (set frontier next)))
    visited))

(describe "fen.core.tasks start request representation (#753)"
          (fn []
            (it "keeps :start? equal to (first-up ~= nil) in every reachable state"
                (fn []
                  (var with-start 0)
                  (var under-exclusive 0)
                  (let [n (explore 6
                                   (fn [m input]
                                     (when m.start?
                                       (set with-start (+ with-start 1))
                                       (when (and m.holder
                                                  (= m.holder.kind :exclusive))
                                         (set under-exclusive
                                              (+ under-exclusive 1))))
                                     (assert.are.equal m.start?
                                                       (not= m.first-up nil)
                                                       (.. "after "
                                                           (tostring (?. input
                                                                         :type))))
                                     (when m.start?
                                       (assert.is_true (member? m.follow-up
                                                                m.first-up))
                                       (assert.are_not.equal :turn
                                                             (?. m.holder :kind)))))]
                    ;; The walk is not vacuous: it reaches pending starts both
                    ;; idle and behind a stalled exclusive holder.
                    (assert.is_true (> n 1000))
                    (assert.is_true (> with-start 0))
                    (assert.is_true (> under-exclusive 0)))))
            (it "derives the same pending start from :first-up alone"
                (fn []
                  (explore 5
                           (fn [m]
                             (assert.are.equal (machine.start-pending? m)
                                               (and (not= m.first-up nil)
                                                    (> (length m.follow-up) 0)))))))
            (it "distinguishes the hand-built true/nil table, which no step reaches"
                (fn []
                  ;; Negative control: this table exists only as a fixture.
                  ;; 5db3b588 removed the pre-holder migration, which had set
                  ;; :first-up whenever it set :start?.
                  (let [m (doto (machine.initial-machine)
                            (tset :follow-up
                                  [{:seq 1 :text "old"} {:seq 2 :text "new"}])
                            (tset :next-seq 3)
                            (tset :start? true))
                        (_ outs) (machine.step m {:type :next-job})
                        started (icollect [_ o (ipairs outs)]
                                  (when (= o.type :started) o))]
                    (assert.are.equal "old" (. started 1 :item :text))
                    (explore 6
                             (fn [r]
                               (assert.is_false (and r.start?
                                                     (= r.first-up nil))))))))))

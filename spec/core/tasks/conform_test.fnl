;; Holder conformance: Quint traces of spec/core/tasks/proofs/holder
;; `holderSpec` are replayed through the real pure step, `fen.core.tasks.step`.
;; Each model action becomes the matching machine input(s); after every step
;; the code's holder kind, turn number, steer and follow-up seqs, start
;; request and the line it starts first (firstUp), holder id (hid), the
;; exclusive request (exReq: a job waits in the scheduler), cancel flag, and drain modes must equal the model's, and every
;; issued line's disposition (taken, started, released, refused, cleared) and
;; the turn it is attributed to must equal the model's `why`/`whyN`. Every
;; line in the step's outputs (admitted, refused, started, taken, released,
;; cleared) must carry the tag the model recorded for its seq (`tagOf`), and a
;; cancel's `accepted?` must say whether it hit the current holder.
;; The model's stale release (`doReleaseStale`, sent with a nil hid for id 0)
;; and clear of both queues (`doClearBoth`) are sent as :release and :clear.
;; Every other trace sends an idle local offer immediately followed by its
;; turn start as one :offer-start (its `consumed?` must say whether the start
;; took the offered line), and an exclusive request immediately followed by
;; its start, or one that cannot start, with :start-now?.
;; At every state the replay also probes transitions the model forbids there
;; (replacing a holder by :next-job, :offer-start or :start-now?, an
;; exclusive holder while a turn start is pending, take! without a turn, a
;; follow-up while a steer line waits) and requires the code to refuse them.
;; See spec/README.md for running conformance.

(local testing (require :fen.testing))

(local json (require :fen.util.json))
(local tasks (require :fen.core.tasks))

;; --negative: drop every body exit (a leaked holder), so a harness that
;; cannot see a missing release makes the check fail.
(local CORRUPT? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) :1))

;; holderSpec bounds (see proofs/holder/model.qnt).
(local MAX-N 3)
(local MAX-BODY 4)
(local MAX-IDLE 2)
(local MAX-H 4)

(fn int [v]
  (if (= (type v) :table) (tonumber (. v "#bigint")) v))

(fn set-of [v]
  "ITF set -> sorted list of ints."
  (let [out (icollect [_ x (ipairs (or (?. v "#set") []))]
              (int x))]
    (table.sort out)
    out))

(fn map-of [v]
  (let [out {}]
    (each [_ [k x] (ipairs (or (?. v "#map") []))]
      (tset out (int k) (if (= (type x) :table) (int x) x)))
    out))

(fn pick [st name]
  (let [p (?. st "mbt::nondetPicks" name)]
    (when (and p (= p.tag :Some))
      (if (= (type p.value) :table) (int p.value) p.value))))

(local MODE {:one :one-at-a-time :all :all})

(fn seqs [items]
  "Code seqs are 1-based; the model's are 0-based."
  (let [out (icollect [_ item (ipairs items)] (- item.seq 1))]
    (table.sort out)
    out))

(fn same-list? [a b]
  (and (= (length a) (length b))
       (accumulate [ok true i x (ipairs a)]
         (and ok (= x (. b i))))))

(fn show [l]
  (.. "[" (table.concat (icollect [_ x (ipairs l)] (tostring x)) ",") "]"))

(fn waiting? [st]
  (and (= st.kind :none) st.start (> (length (set-of st.followUp)) 0)
       (< (int st.n) MAX-N) (< (int st.hid) MAX-H)))

(fn forced-action [prev]
  "The step relation forces a move when a fairness bound is reached; the
   trace then labels it `step`. Recover which one from the previous state."
  (if (and prev.body (>= (int prev.heldFor) MAX-BODY)) :doBodyExit
      (and (waiting? prev) (>= (int prev.waitedFor) MAX-IDLE))
      ;; waiting? is startGuard here, so the forced tick starts the turn.
      :doStartTurn :unknown))

(fn find-out [outs typ]
  (var found nil)
  (each [_ o (ipairs outs)]
    (when (and (not found) (= o.type typ)) (set found o)))
  found)

(fn action-at [states i]
  "The model action that produced state i (nil past the end)."
  (let [st (. states i)]
    (when st
      (let [label (. st "mbt::actionTaken")]
        (if (= label :step) (forced-action (. states (- i 1))) label)))))

(fn idle-start-offer? [prev st]
  "An idle local offer: no holder, not a follow-up, :turn absent or 0."
  (and (= prev.kind :none) (not (pick st :f)) (<= (pick st :t) 0)))

(fn replay-trace [path fuse?]
  "Returns nil, or a mismatch description. With fuse?, an idle local offer
   immediately followed by its turn start is sent as one :offer-start, and
   an exclusive request immediately followed by its start (or one that
   cannot start anyway) carries :start-now?."
  (let [itf (with-open [f (assert (io.open path :r))]
              (json.decode (f:read :a)))
        why {}
        why-n {}]
    (var m (tasks.initial-machine))
    (var err nil)
    ;; The previous step was fused into this one: send nothing.
    (var fused-ahead? false)
    ;; The state before a fused offer is not compared (the code has none).
    (var skip-compare? false)

    (fn dispose! [items w turn]
      (each [_ item (ipairs (or items []))]
        (tset why (- item.seq 1) w)
        (tset why-n (- item.seq 1) turn)))

    ;; [seq tag] of every line in this step's outputs, compared with tagOf.
    (var out-tags [])

    (fn tags! [items]
      (each [_ item (ipairs (or items []))]
        (table.insert out-tags [(- item.seq 1) (or item.tag 0)])))

    (fn record! [outs]
      (each [_ o (ipairs outs)]
        (case o.type
          :admitted (tags! [o])
          :refused (tags! [o])
          :released (tags! o.items)
          :taken (tags! o.items)
          :started (tags! [o.item])
          :cleared (tags! o.items)))
      (each [_ o (ipairs outs)]
        (case o.type
          :taken (dispose! o.items :taken o.turn)
          :started (dispose! [o.item] :started o.turn)
          :released (dispose! o.items :released o.turn)
          :refused (dispose! [o] :refused o.turn)
          :cleared (dispose! o.items :cleared o.turn))))

    (fn run! [input]
      (let [(m2 outs) (tasks.step m input)]
        (set m m2)
        (record! outs)
        outs))

    (fn probe [input]
      (let [(_ outs) (tasks.step m input)] outs))

    (each [i st (ipairs itf.states) &until err]
      (let [prev (. itf.states (- i 1))
            action (action-at itf.states i)
            next-action (action-at itf.states (+ i 1))]
        (set skip-compare? false)
        (case (if fused-ahead? :fused action)
          :fused
          (set fused-ahead? false)
          ;; One scheduler step: a pending turn start goes first, else the
          ;; requested exclusive job (the model's two start actions).
          :doStartTurn
          (run! {:type :next-job})
          :doStartExclusive
          (run! {:type :next-job})
          :doRequestExclusive
          ;; start-now? starts the job only when idle with no pending turn
          ;; start; elsewhere it must be a no-op, like the model's request.
          (let [now? (and fuse?
                          (or (= next-action :doStartExclusive)
                              (not= st.kind :none)
                              (and st.start
                                   (> (length (set-of st.followUp)) 0))))]
            (run! {:type :request-job :spec {} :start-now? now?})
            (when (and now? (= next-action :doStartExclusive))
              (set fused-ahead? true)
              (set skip-compare? true)))
          :doBodyExit
          (when (not CORRUPT?)
            (run! {:type :release :hid (?. m :holder :hid)}))
          :doOffer
          (let [t (pick st :t)
                q (int prev.nextSeq)
                fuse-start? (and fuse? (= next-action :doStartTurn)
                                 (idle-start-offer? prev st))
                g (pick st :g)
                outs (run! {:type (if fuse-start? :offer-start :offer)
                            :text (.. "line" q)
                            ;; Tag 0 is the model's absent tag.
                            :tag (when (not= g 0) g)
                            :turn (when (not= t -1) t)
                            :follow-up? (pick st :f)})]
            (when fuse-start?
              (set fused-ahead? true)
              (set skip-compare? true)
              ;; consumed?: the start took the offered line itself.
              (let [consumed? (= true (?. (find-out outs :admitted)
                                          :consumed?))]
                (when (not= consumed? (= (int st.firstUp) q))
                  (set err
                       (string.format "%s step %d (offer-start): consumed? model %s, code %s"
                                      path (- i 1)
                                      (tostring (= (int st.firstUp) q))
                                      (tostring consumed?)))))))
          :doTakeSteer
          (run! {:type :take :queue :steering})
          :doTakeFollowUp
          (run! {:type :take :queue :follow-up})
          :doCancel
          (let [target (pick st :m)
                ;; cancelHolder(m) fences on hid: only the current holder.
                want (and (not= prev.kind :none) (= target (int prev.hid)))
                got (?. (find-out (run! {:type :cancel :hid target}) :cancel)
                        :accepted?)]
            (when (not= want got)
              (set err
                   (string.format "%s step %d (doCancel %d): accepted? model %s, code %s"
                                  path (- i 1) target (tostring want)
                                  (tostring got)))))
          :doClearSteer
          (run! {:type :clear :queue :steering})
          :doClearFollowUp
          (run! {:type :clear :queue :follow-up})
          :doClearBoth
          (run! {:type :clear})
          :doReleaseStale
          ;; Holder id 0 is never a holder's: send it as a nil hid.
          (let [target (pick st :m)]
            (run! {:type :release :hid (when (not= target 0) target)}))
          :doSetMode
          (run! {:type :set-mode
                 :queue (if (= (pick st :which) :steer) :steering :follow-up)
                 :mode (. MODE (pick st :mode))})
          :doStarved
          nil
          :init
          nil
          other
          (set err (.. path ": unmapped action " (tostring other))))
        (when (and (not err) (not skip-compare?))
          (let [code-kind (if m.holder m.holder.kind :none)
                checks [[:kind st.kind code-kind]
                        [:n (int st.n) m.n]
                        [:start st.start m.start?]
                        [:firstUp
                         (int st.firstUp)
                         (if m.first-up (- m.first-up 1) -1)]
                        [:cancel st.cancel (= true (?. m :holder :cancel?))]
                        [:hid (int st.hid) m.hid]
                        [:exReq st.exReq (> (length m.jobs) 0)]
                        [:exclusiveHasNoTurn
                         true
                         (or (not= code-kind :exclusive) (= nil m.holder.n))]
                        [:steerMode (. MODE st.steerMode) m.modes.steering]
                        [:followMode (. MODE st.followMode) m.modes.follow-up]]
                model-why (map-of st.why)
                model-tag (map-of st.tagOf)
                model-why-n (map-of st.whyN)]
            (when (not (same-list? (set-of st.steer) (seqs m.steer)))
              (table.insert checks
                            [:steer
                             (show (set-of st.steer))
                             (show (seqs m.steer))]))
            (when (not (same-list? (set-of st.followUp) (seqs m.follow-up)))
              (table.insert checks
                            [:followUp
                             (show (set-of st.followUp))
                             (show (seqs m.follow-up))]))
            (each [_ [q tag] (ipairs out-tags)]
              (table.insert checks [(.. "tag[" q "]") (. model-tag q) tag]))
            (set out-tags [])
            (for [q 0 (- (int st.nextSeq) 1)]
              (table.insert checks
                            [(.. "why[" q "]")
                             (. model-why q)
                             (or (. why q) "")])
              (when (not= (. model-why q) "")
                (table.insert checks
                              [(.. "whyN[" q "]")
                               (. model-why-n q)
                               (. why-n q)])))
            ;; Forbidden transitions, probed on the pure step (state unchanged).
            (when (not= st.kind :none)
              (each [_ [name input] (ipairs [[:next-job {:type :next-job}]
                                             [:offer-start
                                              {:type :offer-start
                                               :text :probe}]
                                             [:start-now
                                              {:type :request-job
                                               :spec {}
                                               :start-now? true}]])]
                (table.insert checks
                              [(.. "neverReplace:" name)
                               0
                               (length (icollect [_ o (ipairs (probe input))]
                                         (when (= o.type :spawn) o)))])))
            (when (and (= st.kind :none) st.start
                       (> (length (set-of st.followUp)) 0))
              (when st.exReq
                (table.insert checks
                              [:startBeatsExclusive
                               :turn
                               (?. (find-out (probe {:type :next-job}) :spawn)
                                   :kind)]))
              ;; A request made while a turn start is pending never starts.
              (table.insert checks
                            ["startBeatsExclusive(start-now)"
                             0
                             (length (icollect [_ o (ipairs (probe {:type :request-job
                                                                    :spec {}
                                                                    :start-now? true}))]
                                       (when (= o.type :spawn) o)))]))
            (when (not= st.kind :turn)
              (each [_ q (ipairs [:steering :follow-up])]
                (table.insert checks
                              [(.. "noTakeWithoutTurn:" q)
                               0
                               (length (. (find-out (probe {:type :take
                                                            :queue q})
                                                    :taken)
                                          :items))])))
            (when (and (= st.kind :turn) (> (length (set-of st.steer)) 0))
              (table.insert checks
                            [:steeringWins
                             0
                             (length (. (find-out (probe {:type :take
                                                          :queue :follow-up})
                                                  :taken)
                                        :items))]))
            (each [_ [name want got] (ipairs checks) &until err]
              (when (not= want got)
                (set err
                     (string.format "%s step %d (%s): %s model %s, code %s"
                                    path (- i 1) (tostring action) name
                                    (tostring want) (tostring got)))))))))
    err))

(describe "holder conformance #slow #spec"
          (fn []
            (it "fen.core.tasks.step follows every replayed model trace"
                (fn []
                  (let [paths (testing.quint-traces {:cwd "spec/core/tasks/proofs/holder"
                                                     :model "model.qnt"
                                                     :main :holderSpec
                                                     :mbt true
                                                     :samples 100
                                                     :max-steps 30}
                                                    finally)
                        failures []]
                    ;; Odd traces fuse offer+start and request+start (the
                    ;; :offer-start and :start-now? inputs), even ones don't.
                    (each [i path (ipairs paths)]
                      (let [e (replay-trace path (= (% i 2) 1))]
                        (when e (table.insert failures e))))
                    (print (string.format "tasks conformance: %d traces, %d mismatched"
                                          (length paths) (length failures)))
                    (each [_ e (ipairs failures)] (print (.. "  " e)))
                    (assert.are.equal 0 (length failures)))))))

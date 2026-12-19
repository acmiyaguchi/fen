;; The session holder, its mailbox, and the one job scheduler
;; (spec/core/tasks/proofs/holder, `holderAbstract`).
;;
;; holder     who has the session: nil | {:kind :turn :n :hid :cancel?}
;;            | {:kind :exclusive :job :hid :cancel?}
;; steer      a line for the running turn
;; follow-up  a line for a natural stop or a later turn
;; seq        the mailbox's own admission number (FIFO order and identity)
;; tag        the caller's opaque id for a line: carried back, never used for
;;            order or lookup
;; job        an exclusive job (/reload, /handoff, compaction) waiting in the
;;            scheduler's queue, or the body of the holder that runs it
;;
(local plan (require :fen.core.tasks.plan))

(local M {})

(local MODES {:one-at-a-time true :all true})

(fn canonical-queue [kind]
  (if (= kind :steering) :steering
      (= kind :follow-up) :follow-up
      nil))

(fn M.initial-machine []
  {:holder nil
   :n 0
   :hid 0
   :steer []
   :follow-up []
   :start? false
   :first-up nil
   :jobs []
   :next-job 1
   :modes {:steering :one-at-a-time :follow-up :one-at-a-time}
   :next-seq 1})

(fn copy-holder [h]
  (when h
    (case h.kind
      :turn {:kind :turn :n h.n :hid h.hid :cancel? h.cancel?}
      :exclusive {:kind :exclusive :job h.job :hid h.hid :cancel? h.cancel?})))

(fn copy-machine [m]
  ;; Items and job entries are immutable once created: shallow list copies.
  {:holder (copy-holder m.holder)
   :n m.n
   :hid m.hid
   :steer (icollect [_ item (ipairs m.steer)] item)
   :follow-up (icollect [_ item (ipairs m.follow-up)] item)
   :start? m.start?
   :first-up m.first-up
   :jobs (icollect [_ job (ipairs m.jobs)] job)
   :next-job m.next-job
   :modes {:steering m.modes.steering :follow-up m.modes.follow-up}
   :next-seq m.next-seq})

(fn M.info [m]
  {:steering-queued (length m.steer)
   :follow-up-queued (length m.follow-up)
   :steering-mode m.modes.steering
   :follow-up-mode m.modes.follow-up})

(fn M.kind-of [m]
  (if m.holder m.holder.kind :none))

(fn M.start-pending? [m]
  (and m.start? (> (length m.follow-up) 0)))

(fn counts [m]
  {:type :counts :info (M.info m)})

(fn reject [reason]
  {:type :rejected : reason})

(fn take-by-mode! [items mode]
  "Remove the head item, or every item for mode :all; return them in order."
  (let [out []]
    (while (and (> (length items) 0) (or (= mode :all) (= (length out) 0)))
      (table.insert out (table.remove items 1)))
    out))

(fn valid-text? [text]
  (and (= (type text) :string) (not= text "")))

(fn pop-start-line! [m]
  "Remove the line whose offer asked for the start (else the oldest
   follow-up) and clear the request."
  (var idx 1)
  (each [i item (ipairs m.follow-up)]
    (when (= item.seq m.first-up) (set idx i)))
  (set m.start? false)
  (set m.first-up nil)
  (table.remove m.follow-up idx))

(local STEPS {})

;; ---- scheduler ----

(fn start-turn! [m input outs]
  "startTurn: the start line opens turn n+1 under a fresh holder id."
  (let [item (pop-start-line! m)]
    (set m.n (+ m.n 1))
    (set m.hid (+ m.hid 1))
    (set m.holder {:kind :turn :n m.n :hid m.hid :cancel? false})
    (table.insert outs {:type :started : item :turn m.n :hid m.hid})
    (table.insert outs {:type :spawn
                        :kind :turn
                        :hid m.hid
                        : item
                        :n m.n
                        :make-turn input.make-turn
                        :on-spawn input.on-turn})
    (table.insert outs (counts m))
    item))

(fn start-exclusive! [m outs]
  "startExclusive: the oldest requested job takes the session."
  (let [job (table.remove m.jobs 1)]
    (set m.hid (+ m.hid 1))
    (set m.holder {:kind :exclusive :job job.id :hid m.hid :cancel? false})
    (table.insert outs {:type :job-started :job job.id :hid m.hid})
    (table.insert outs
                  {:type :spawn
                   :kind :exclusive
                   :hid m.hid
                   : job
                   :on-spawn (?. job :spec :on-spawn)})
    job))

(fn schedule! [m input outs]
  (let [trigger (if (= input.type :request-job)
                    (if input.start-now? :immediate :deferred)
                    input.type)]
    (case (plan.choose (not= m.holder nil) (M.start-pending? m)
                       (> (length m.jobs) 0) trigger)
      :turn (start-turn! m input outs)
      :exclusive (start-exclusive! m outs))))

(set STEPS.next-job schedule!)

;; request-job!: an exclusive job asks the scheduler; it never starts itself
;; past a pending turn. A request with the key of one already waiting updates
;; that one instead.
(fn STEPS.request-job [m input outs]
  (let [spec (or input.spec {})
        at (when spec.key
             (accumulate [found nil i job (ipairs m.jobs)]
               (or found (when (= job.spec.key spec.key) i))))]
    (if at
        ;; Replace the waiting entry (entries are shared with the old machine).
        (let [old (. m.jobs at)
              merged (collect [k v (pairs old.spec)] k v)]
          (set merged.reason spec.reason)
          (tset m.jobs at {:id old.id :spec merged})
          (table.insert outs {:type :requested :job old.id :merged? true}))
        (let [job {:id m.next-job : spec}]
          (set m.next-job (+ m.next-job 1))
          (table.insert m.jobs job)
          (table.insert outs {:type :requested :job job.id})))
    (schedule! m input outs)))

;; ---- holder exit ----

(fn release! [m hid outs reason]
  "The holder's body exited (return, error, cancel), its coroutine was
   dropped, or it could not be spawned. Fenced by holder id: nil or a stale
   id is a no-op. A turn's unread steer lines are handed back."
  (let [h m.holder]
    (when (and h (not= hid nil) (= hid h.hid))
      (let [leftover m.steer
            turn (when (= h.kind :turn) h.n)]
        (set m.holder nil)
        (set m.steer [])
        (table.insert outs {:type :released
                            :kind h.kind
                            : turn
                            : hid
                            : reason
                            :items leftover})
        (table.insert outs {:type :forget : hid})
        (table.insert outs (counts m))))))

(fn STEPS.release [m input outs]
  (release! m input.hid outs :exit))

(fn STEPS.spawn-failed [m input outs]
  (release! m input.hid outs :spawn-failed)
  (table.insert outs {:type :spawn-error :hid input.hid :error input.error}))

;; ---- mailbox ----

(fn admit! [m outs item queue start?]
  (if (= queue :steering)
      (table.insert m.steer item)
      (table.insert m.follow-up item))
  (when start?
    (set m.start? true)
    ;; The line whose offer raised the request starts first.
    (when (= m.first-up nil) (set m.first-up item.seq)))
  (table.insert outs {:type :admitted
                      :seq item.seq
                      :tag item.tag
                      :text item.text
                      : queue
                      :start? start?})
  (table.insert outs (counts m)))

(fn refuse! [m outs item reason]
  (table.insert outs {:type :refused
                      :seq item.seq
                      :tag item.tag
                      :text item.text
                      :turn m.n
                      : reason}))

;; offer! routing. turn nil: local (Enter, extensions); 0: start only if idle;
;; > 0: steer only that turn. A local line behind an exclusive job asks for
;; the turn that follows it.
(fn STEPS.offer [m input outs]
  (if (not (valid-text? input.text))
      (table.insert outs (reject "cannot queue an empty message"))
      ;; :make-turn rides on the line (opaque, like :tag): the body of the
      ;; turn this line starts, whenever the scheduler starts it.
      (let [item {:seq m.next-seq
                  :tag input.tag
                  :text input.text
                  :make-turn input.line-turn}
            t input.turn
            h m.holder
            kind (M.kind-of m)
            follow? (not (not input.follow-up?))
            target (if follow? :local
                       (= t 0) :idle
                       (and t (> t 0)) (if (and (= kind :turn) (= t h.n))
                                           :current
                                           :other)
                       :local)]
        (set m.next-seq (+ m.next-seq 1))
        (case (plan.route kind target follow?)
          :follow-up (admit! m outs item :follow-up false)
          :start (admit! m outs item :follow-up true)
          :steering (admit! m outs item :steering false)
          :busy (refuse! m outs item "session is busy")
          :stale (refuse! m outs item
                          (.. "turn " (tostring t) " is not running"
                              (if (= kind :turn)
                                  (.. " (turn " (tostring h.n) " is)")
                                  "")))))))

;; offer! then the turn start it raises, in one step (an idle submit). The
;; offer the start consumes is marked so no :queued event is shown for it.
(fn STEPS.offer-start [m input outs]
  (STEPS.offer m input outs)
  (let [admitted (accumulate [a nil _ o (ipairs outs)]
                   (if (= o.type :admitted) o a))
        item (schedule! m input outs)]
    (when (and admitted item (= item.seq admitted.seq))
      (set admitted.consumed? true))))

(fn STEPS.take [m input outs]
  (let [queue (canonical-queue input.queue)
        turn? (= (M.kind-of m) :turn)
        taken (if (not turn?) [] (= queue :steering)
                  (take-by-mode! m.steer m.modes.steering)
                  ;; Steering wins: follow-ups only once steer lines are drained.
                  (and (= queue :follow-up) (= (length m.steer) 0))
                  (take-by-mode! m.follow-up m.modes.follow-up) [])]
    (table.insert outs {:type :taken : queue :turn m.n :items taken})
    (when (> (length taken) 0) (table.insert outs (counts m)))))

;; cancel! hid (cancelHolder): arms only the holder that is still holder hid,
;; turn or exclusive; release clears it, so a stale keypress is a no-op.
(fn STEPS.cancel [m input outs]
  (let [h m.holder
        ok? (and h (not= input.hid nil) (= input.hid h.hid))]
    (when ok? (set h.cancel? true))
    (table.insert outs {:type :cancel :accepted? (not (not ok?)) :hid m.hid})))

(fn STEPS.clear [m input outs]
  (let [kind (canonical-queue input.queue)
        dropped []]
    (when (or (= kind nil) (= kind :steering))
      (each [_ item (ipairs m.steer)] (table.insert dropped item))
      (set m.steer []))
    (when (or (= kind nil) (= kind :follow-up))
      (each [_ item (ipairs m.follow-up)] (table.insert dropped item))
      (set m.follow-up [])
      (set m.start? false)
      (set m.first-up nil))
    (table.insert outs {:type :cleared :turn m.n :items dropped})
    (table.insert outs (counts m))))

(fn STEPS.set-mode [m input outs]
  (let [kind (canonical-queue input.queue)]
    (if (and kind (. MODES input.mode))
        (do
          (tset m.modes kind input.mode)
          (table.insert outs {:type :mode :accepted? true})
          (table.insert outs (counts m)))
        (table.insert outs (reject "unknown queue or mode")))))

(fn STEPS.detach [m _input outs]
  (set m.start? false)
  (set m.first-up nil)
  (table.insert outs (counts m)))

(fn M.step [machine input]
  (let [m (copy-machine machine)
        outs []
        f (. STEPS (?. input :type))]
    (if f
        (f m input outs)
        (table.insert outs
                      (reject (.. "unknown input: " (tostring (?. input :type))))))
    (values m outs)))

M

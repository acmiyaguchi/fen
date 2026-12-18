;; The session holder, its mailbox, and the one job scheduler
;; (spec/core/tasks/proofs/holder, `holderAbstract`).
;;
;; A closed-loop Mealy machine. `step` is pure: (step machine input) ->
;; (machine' outputs). Outputs are data: notifications (:admitted, :started,
;; :released ...) and effects (:spawn, :forget). `dispatch!` commits the new
;; machine first and then interprets the outputs: it creates and registers
;; each spawned coroutine, emits bus events, and feeds any failure back as an
;; input ({:type :spawn-failed :hid}) whose step releases. So no effect ever
;; runs between two state changes of one operation, and a holder id never
;; leaves this module without its coroutine registered in the job table
;; (`fen.core.tasks.state.jobs`). The body itself is built inside the
;; protected coroutine, so a builder that throws is released like any body
;; error.
;;
(local state (require :fen.core.tasks.state))
(local plan (require :fen.core.tasks.plan))
(local machine (require :fen.core.tasks.machine))
(local runtime (require :fen.core.tasks.runtime))

(local M {})

;; @doc fen.core.tasks.info
;; kind: function
;; signature: (info ?machine) -> {:steering-queued n :follow-up-queued n :steering-mode mode :follow-up-mode mode}
;; summary: Queue depths and drain modes in the status-line field names, for the given machine or the live one.
;; tags: tasks steering status
(fn M.info [?machine]
  (machine.info (or ?machine state.machine)))

;; @doc fen.core.tasks.step
;; kind: function
;; signature: (step machine input) -> machine' [output]
;; summary: Pure step. Inputs: :offer, :offer-start, :next-job, :request-job, :release, :spawn-failed, :take, :cancel, :clear, :set-mode, :detach. Outputs: notifications (:admitted, :refused, :rejected, :started, :job-started, :requested, :released, :taken, :cancel, :cleared, :mode, :counts, :spawn-error) and effects (:spawn, :forget) that dispatch! interprets.
;; tags: tasks steering pure
(fn M.step [m input]
  (machine.step m input))

(fn M.initial-machine []
  (machine.initial-machine))

;; @doc fen.core.tasks.dispatch!
;; kind: function
;; signature: (dispatch! input) -> [output]
;; summary: Advance the live machine by one step, commit it, then interpret the outputs: spawn and register coroutines (failures fed back as :spawn-failed inputs), forget released jobs, and emit bus events (:counts as one :set-status-info, :admitted as :queued unless consumed by its start, :started as :turn-line-started, released steer lines as :steering-returned). Returns every output, including those of fed-back inputs.
;; tags: tasks steering
(fn M.dispatch! [input]
  (runtime.dispatch! input))

(fn find-output [outs typ]
  (var found nil)
  (each [_ out (ipairs outs)]
    (when (and (not found) (= out.type typ)) (set found out)))
  found)

;; ---- public API ----

;; @doc fen.core.tasks.holder
;; kind: function
;; signature: (holder) -> {:kind :none|:turn|:exclusive :n n :hid n :job id :cancel? bool}
;; summary: Who holds the session now. :n is the current (or last) turn number, :hid the current (or last) holder id; :job is set for an exclusive holder.
;; tags: tasks turn
(fn M.holder []
  (let [m state.machine
        h m.holder]
    {:kind (plan.kind-of m)
     :n m.n
     :hid m.hid
     :job (?. h :job)
     :cancel? (= true (?. h :cancel?))}))

;; @doc fen.core.tasks.release!
;; kind: function
;; signature: (release! hid) -> [text]|nil
;; summary: Release holder hid; a no-op for nil or a hid that no longer holds. Held bodies call it on every exit. Returns the handed-back steer lines, also emitted as :steering-returned.
;; tags: tasks turn
(fn M.release! [hid]
  (let [out (find-output (M.dispatch! {:type :release : hid}) :released)]
    (when out (runtime.texts out.items))))

(fn job-result [outs]
  (let [s (find-output outs :spawn)
        failed? (find-output outs :spawn-error)]
    (when (and s (not failed?))
      (let [job (. state.jobs s.hid)]
        {:kind s.kind
         :hid s.hid
         :co (?. job :co)
         :item s.item
         :turn s.n
         :job (?. s.job :id)}))))

;; @doc fen.core.tasks.next-job!
;; kind: function
;; signature: (next-job! ?opts) -> {:kind :turn|:exclusive :co co :hid hid :item item :turn n :job id}|nil
;; summary: The scheduler, at the driver's idle tick: start the pending turn if any (opts.make-turn (fn [item n hid]) returns its body, built inside the held coroutine; opts.on-turn (fn [co hid n item]) adopts it), else the oldest requested exclusive job. The coroutine is registered in the job table before anything else runs.
;; tags: tasks steering runtime
(fn M.next-job! [?opts]
  (let [opts (or ?opts {})]
    (job-result (M.dispatch! {:type :next-job
                              :make-turn opts.make-turn
                              :on-turn opts.on-turn}))))

;; @doc fen.core.tasks.request-job!
;; kind: function
;; signature: (request-job! spec) -> {:requested job-id :started? bool :co co :hid hid}
;; summary: Ask the scheduler for an exclusive job. spec: :run (fn [hid]) the body, :on-spawn (fn [co hid]) adopts the coroutine, :key coalesces a still-waiting request, :reason. Starts at once only when idle with no turn start pending; else it waits for next-job!, behind any pending turn.
;; tags: tasks runtime
(fn M.request-job! [spec]
  (let [outs (M.dispatch! {:type :request-job : spec :start-now? true})
        req (find-output outs :requested)
        started (job-result outs)]
    {:requested (?. req :job)
     :started? (not= nil started)
     :co (?. started :co)
     :hid (?. started :hid)}))

;; @doc fen.core.tasks.adopter
;; kind: function
;; signature: (adopter state) -> (fn [co hid])
;; summary: An :on-spawn for request-job! that points a run-state at the job's registered coroutine (state.turn, state.busy?).
;; tags: tasks runtime
(fn M.adopter [run-state]
  (fn [co _hid]
    (set run-state.turn co)
    (set run-state.busy? true)))

;; @doc fen.core.tasks.current-job
;; kind: function
;; signature: (current-job) -> {:co co :hid hid :kind kind :item item :n n :job job}|nil
;; summary: The registered coroutine of the holder that holds now.
;; tags: tasks runtime
(fn M.current-job []
  (runtime.current-job))

;; @doc fen.core.tasks.in-exclusive-job?
;; kind: function
;; signature: (in-exclusive-job?) -> bool
;; summary: Whether the caller runs inside the current exclusive job's own coroutine (logically, through protected calls).
;; tags: tasks runtime
(fn M.in-exclusive-job? []
  (runtime.in-exclusive-job?))

;; @doc fen.core.tasks.run-exclusive!
;; kind: function
;; signature: (run-exclusive! spec) -> {:inline? true :result value}|request-job! result
;; summary: Run spec.run now when called from inside the current exclusive job's own coroutine (a deferred request dispatching its command), else request-job! it.
;; tags: tasks runtime
(fn M.run-exclusive! [spec]
  (if (runtime.in-exclusive-job?)
      {:inline? true :result (spec.run (. (runtime.current-job) :hid))}
      (M.request-job! spec)))

;; @doc fen.core.tasks.resume-current!
;; kind: function
;; signature: (resume-current! ?co) -> ok? value done?
;; summary: Resume the current job's coroutine (or ?co when it is not a registered job, e.g. a headless state). When a job finishes or errors, its holder is released and its table entry dropped.
;; tags: tasks runtime
(fn M.resume-current! [?co]
  (runtime.resume-current! ?co))

;; @doc fen.core.tasks.drop-current!
;; kind: function
;; signature: (drop-current! ?co) -> nil
;; summary: Abandon the current job (quit, crash, a presenter that stops resuming it): release its holder and drop its table entry. With ?co, only if the current job is that coroutine, so dropping a finished job never touches a newer one.
;; tags: tasks runtime
(fn M.drop-current! [?co]
  (runtime.drop-current! ?co))

;; @doc fen.core.tasks.offer!
;; kind: function
;; signature: (offer! text ?opts) -> {:ok true :queue kind :seq n :tag tag :start-pending? bool}|{:ok false :refused? bool :error msg :tag tag :turn n}
;; summary: Queue a line; never starts work. opts: :tag (opaque, carried back), :follow-up? (always a follow-up), :turn (n: steer only turn n; 0: start only if idle). Without :turn: steer a running turn; otherwise queue it and request the turn that starts when the session is free.
;; tags: tasks steering
(fn M.offer! [text ?opts]
  (let [opts (or ?opts {})
        outs (M.dispatch! {:type :offer
                           : text
                           :tag opts.tag
                           :turn opts.turn
                           :follow-up? opts.follow-up?})
        ok (find-output outs :admitted)
        no (find-output outs :refused)]
    (if ok
        {:ok true
         :queued true
         :queue ok.queue
         :seq ok.seq
         :tag ok.tag
         :start-pending? (when ok.start?
                           true)}
        no
        {:ok false :refused? true :error no.reason :tag no.tag :turn no.turn}
        {:ok false
         :error (or (?. (find-output outs :rejected) :reason) "rejected")
         :tag opts.tag})))

;; @doc fen.core.tasks.offer-start!
;; kind: function
;; signature: (offer-start! text ?opts) -> {:ok true :started? bool :co co :item item :turn n :hid hid :queue kind :start-pending? bool}|{:ok false :error msg}
;; summary: An idle submit in one step: a local offer and, when idle, the turn start it raises. opts: :tag, :make-turn, :on-turn (as next-job!), :line-turn (this line's own body builder, kept with the line if it waits). The line that asked first starts; a line it did not start stays queued (and is shown as queued); behind an exclusive job the line waits with a start request.
;; tags: tasks steering runtime
(fn M.offer-start! [text ?opts]
  (let [opts (or ?opts {})
        outs (M.dispatch! {:type :offer-start
                           : text
                           :tag opts.tag
                           :line-turn opts.line-turn
                           :make-turn opts.make-turn
                           :on-turn opts.on-turn})
        started (job-result outs)
        admitted (find-output outs :admitted)]
    (if started
        {:ok true
         :started? true
         :co started.co
         :item started.item
         :turn started.turn
         :hid started.hid}
        (and admitted (not (find-output outs :spawn-error)))
        {:ok true
         :started? false
         :queued true
         :queue admitted.queue
         :seq admitted.seq
         :start-pending? (when admitted.start?
                           true)}
        {:ok false
         :error (or (?. (find-output outs :refused) :reason)
                    (?. (find-output outs :rejected) :reason)
                    (?. (find-output outs :spawn-error) :error) "rejected")})))

;; @doc fen.core.tasks.take!
;; kind: function
;; signature: (take! kind) -> [text] [{:seq :tag :text}]
;; summary: Drain lines by mode for injection, only while a turn holds: steering first; follow-ups only once no steer line waits. Returns texts, then the items with their tags.
;; tags: tasks steering agent
(fn M.take! [kind]
  (let [out (find-output (M.dispatch! {:type :take :queue kind}) :taken)
        items (or (?. out :items) [])]
    (values (runtime.texts items) items)))

;; @doc fen.core.tasks.start-pending?
;; kind: function
;; signature: (start-pending?) -> bool
;; summary: Whether an offer asked for a turn start that the scheduler has not taken yet.
;; tags: tasks steering runtime
(fn M.start-pending? []
  (plan.start-pending? state.machine))

;; @doc fen.core.tasks.cancel!
;; kind: function
;; signature: (cancel! hid) -> ok?
;; summary: Arm cancellation of holder hid (a turn or an exclusive job); fenced, so it does nothing unless hid still holds the session.
;; tags: tasks turn
(fn M.cancel! [hid]
  (?. (find-output (M.dispatch! {:type :cancel : hid}) :cancel) :accepted?))

;; @doc fen.core.tasks.cancel-current!
;; kind: function
;; signature: (cancel-current!) -> ok?
;; summary: Ctrl-C and other cancel controls: cancel! the holder that holds right now.
;; tags: tasks turn
(fn M.cancel-current! []
  (let [h (. state.machine :holder)]
    (if h (M.cancel! h.hid) false)))

;; @doc fen.core.tasks.cancel-requested?
;; kind: function
;; signature: (cancel-requested? hid) -> bool
;; summary: Whether cancel! armed holder hid and it still holds.
;; tags: tasks turn
(fn M.cancel-requested? [hid]
  (let [h (. state.machine :holder)]
    (and (not= h nil) (= h.hid hid) (= true h.cancel?))))

;; @doc fen.core.tasks.clear!
;; kind: function
;; signature: (clear! ?kind) -> [{:seq :tag :text}]
;; summary: Empty the named queue, or both when kind is nil or :all; clearing follow-ups drops the start request. Returns the cleared items.
;; tags: tasks steering
(fn M.clear! [?kind]
  (or (?. (find-output (M.dispatch! {:type :clear :queue ?kind}) :cleared)
          :items) []))

;; @doc fen.core.tasks.set-mode!
;; kind: function
;; signature: (set-mode! kind mode) -> ok?
;; summary: Set a queue's drain mode to :one-at-a-time or :all; persists across turns, releases, and clears.
;; tags: tasks steering
(fn M.set-mode! [kind mode]
  (= true (?. (find-output (M.dispatch! {:type :set-mode :queue kind : mode})
                           :mode) :accepted?)))

;; @doc fen.core.tasks.snapshot
;; kind: function
;; signature: (snapshot) -> {:holder kind :turn n :running? bool :steering [text] :follow-up [text] :jobs n :steering-mode mode :follow-up-mode mode}
;; summary: Copied queue texts, modes, holder, turn, and the number of waiting exclusive jobs for UI rendering such as the /queue panel.
;; tags: tasks steering introspect
(fn M.snapshot []
  (let [m state.machine]
    {:holder (plan.kind-of m)
     :turn m.n
     :running? (= (plan.kind-of m) :turn)
     :steering (runtime.texts m.steer)
     :follow-up (runtime.texts m.follow-up)
     :jobs (length m.jobs)
     :steering-mode m.modes.steering
     :follow-up-mode m.modes.follow-up}))

;; @doc fen.core.tasks.attach!
;; kind: function
;; signature: (attach! attached?) -> nil
;; summary: Mark whether an interactive runtime drives the machine; detaching drops a pending idle start.
;; tags: tasks runtime
(fn M.attach! [attached?]
  (set state.attached? (not (not attached?)))
  (when (not attached?)
    (M.dispatch! {:type :detach})))

;; @doc fen.core.tasks.reset!
;; kind: function
;; signature: (reset!) -> nil
;; summary: Restore the initial machine and an empty job table; for tests.
;; tags: tasks testing
(fn M.reset! []
  (set state.machine (machine.initial-machine))
  (set state.jobs {})
  (set state.attached? false))

M

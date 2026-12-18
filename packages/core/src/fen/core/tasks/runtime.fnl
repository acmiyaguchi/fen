(local machine (require :fen.core.tasks.machine))
(local state (require :fen.core.tasks.state))
(local events (require :fen.core.extensions.events))
(local coroutines (require :fen.util.coroutines))
(local protect (require :fen.util.protect))

(local M {})

(fn M.texts [items]
  (icollect [_ item (ipairs items)] item.text))

(fn tags [items]
  (icollect [_ item (ipairs items)] item.tag))

;; ---- interpreter ----

(fn keep-error [e ?failed-co]
  ;; Error objects (cancel markers) pass through; strings get the traceback.
  (if (= (type e) :string) (protect.traceback e ?failed-co) e))

(fn run-held [hid build]
  "The protected body of holder hid: build the body here, inside the
   coroutine, run it, and release on every exit."
  (let [result (table.pack (protect.call #((build)) keep-error))]
    ;; Resolved through the module table: the body may span a /reload.
    ((. (require :fen.core.tasks.runtime) :dispatch!) {:type :release : hid})
    (if (. result 1)
        (table.unpack result 2 result.n)
        (error (. result 2) 0))))

(fn builder [out]
  (case out.kind
    :turn (let [make-turn (or (?. out.item :make-turn) out.make-turn)
                item out.item
                n out.n
                hid out.hid]
            (fn []
              (if make-turn
                  (make-turn item n hid)
                  (error "turn started without a body builder"))))
    :exclusive (let [run (?. out.job :spec :run)
                     hid out.hid]
                 (fn []
                   (fn [] (when run (run hid)))))))

(fn spawn! [out failures]
  "Create, register, and adopt the coroutine for a :spawn effect. Any
   failure is returned as a :spawn-failed input."
  (let [(ok? err) (pcall (fn []
                           (let [build (builder out)
                                 co (coroutines.create #(run-held out.hid build))]
                             (tset state.jobs out.hid
                                   {: co
                                    :hid out.hid
                                    :kind out.kind
                                    :item out.item
                                    :n out.n
                                    :job out.job})
                             (when out.on-spawn
                               (out.on-spawn co out.hid out.n out.item)))))]
    (when (not ok?)
      (tset state.jobs out.hid nil)
      (table.insert failures
                    {:type :spawn-failed :hid out.hid :error (tostring err)}))))

(fn emit-output! [out]
  (case out.type
    :counts (events.emit {:type :set-status-info :info out.info})
    :admitted (when (not out.consumed?)
                (events.emit {:type :queued
                              :queue out.queue
                              :text out.text
                              :tag out.tag}))
    :started (events.emit {:type :turn-line-started
                           :turn out.turn
                           :text out.item.text
                           :tag out.item.tag})
    :released (when (> (length out.items) 0)
                (events.emit {:type :steering-returned
                              :turn out.turn
                              :texts (M.texts out.items)
                              :tags (tags out.items)}))
    :spawn-error (events.emit {:type :error
                               :error (.. "could not start session work: "
                                          (tostring out.error))})))

(fn M.dispatch! [input]
  (let [all []
        pending [input]]
    (while (> (length pending) 0)
      (let [(m outs) (machine.step state.machine (table.remove pending 1))
            failures []]
        (set state.machine m)
        (each [_ out (ipairs outs)]
          (case out.type
            :spawn (spawn! out failures)
            :forget (tset state.jobs out.hid nil)))
        ;; One status update per step: the last :counts is the settled state.
        (var last-counts nil)
        (each [_ out (ipairs outs)]
          (when (= out.type :counts) (set last-counts out)))
        (each [_ out (ipairs outs)]
          (when (or (not= out.type :counts) (= out last-counts))
            (emit-output! out))
          (table.insert all out))
        (each [_ f (ipairs failures)] (table.insert pending f))))
    all))

(fn M.current-job []
  (let [h state.machine.holder]
    (when h (. state.jobs h.hid))))

(fn M.in-exclusive-job? []
  (let [job (M.current-job)]
    (and (not= job nil) (= job.kind :exclusive) (= job.co (protect.running)))))

(fn M.resume-current! [?co]
  (let [job (M.current-job)
        co (if (and job (or (= ?co nil) (= ?co job.co))) job.co ?co)]
    (if (not co)
        (values true nil true)
        (let [(ok? value) (coroutine.resume co)
              done? (or (not ok?) (= (coroutine.status co) :dead))]
          (when (and done? job (= co job.co))
            (M.dispatch! {:type :release :hid job.hid})
            (tset state.jobs job.hid nil))
          (values ok? value done?)))))

(fn M.drop-current! [?co]
  (let [h state.machine.holder
        job (when h (. state.jobs h.hid))]
    (when (and h (or (= ?co nil) (= ?co (?. job :co))))
      (M.dispatch! {:type :release :hid h.hid})
      (tset state.jobs h.hid nil))))

M

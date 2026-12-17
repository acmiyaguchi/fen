;; Run the real agent on every call list of up to four calls and observe how it
;; executes them. The runs recovered from the trace must match Quint's plan,
;; and the transcript must not depend on the order in which children finish.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local observations (require :spec.core.observations))
(local types (require :fen.core.types))
(local provider {:queue []})
(tset package.loaded :fen.core.llm provider)
(local agent (require :fen.core.agent))

(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

;; Tool kinds: nil cap means not parallel-safe.
(local KINDS {:serial nil :one 1 :two 2 :eight 8})
(local NAMES [:serial :one :two :eight])

(fn provider.complete [_api _model _context _opts _event yield!]
  (when yield! (yield!))
  (table.remove provider.queue 1))

(fn reply [content stop]
  (types.assistant-message {:content content :stop-reason stop}))

(fn make-tool [name trace delays]
  (let [cap (. KINDS name)]
    {: name
     :description name
     :label name
     :parameters {:type :object :properties {}}
     :parallel-safe? (not= cap nil)
     :parallel-cap cap
     :execute (fn [args _ctx yield!]
                (table.insert trace [:start args.id])
                ;; Every call yields at least once, so a run fills to its cap.
                (for [_ 1 (. delays args.id)] (yield!))
                (table.insert trace [:end args.id])
                {:content [(types.text-block (.. "out " args.id))]})}))

(fn execute [names schedule]
  "Run one reply calling `names` in order. :forward finishes calls in order,
   :reverse finishes later calls first. Returns the trace and the transcript."
  (let [trace []
        n (length names)
        delays (fcollect [i 1 n]
                 (if (= schedule :forward) i (- (+ n 1) i)))
        calls (icollect [i name (ipairs names)]
                (types.tool-call-block (tostring i) name {:id i}))
        tools (icollect [_ name (ipairs NAMES)] (make-tool name trace delays))
        a (agent.make-agent {:model :test
                             : tools
                             :on-event (fn [ev]
                                         (when (and (= ev.type
                                                       :message-appended)
                                                    (= ev.message.role
                                                       :tool-result))
                                           (table.insert trace
                                                         [:commit
                                                          (tonumber ev.message.tool-call-id)])))})]
    (set provider.queue
         [(reply calls :tool-use) (reply [(types.text-block "done")] :stop)])
    (let [co (coroutine.create #(agent.step a "go"))]
      (var steps 0)
      (while (not= (coroutine.status co) :dead)
        (assert (coroutine.resume co))
        (set steps (+ steps 1))
        (assert (< steps 1000) "agent did not finish")))
    (values trace
            (icollect [_ m (ipairs a.messages)]
              (when (= m.role :tool-result)
                (.. m.tool-call-id "=" (. m.content 1 :text)))))))

(fn recover-runs [trace]
  "Group calls into runs: a call joins the open run until a result is
   committed. Width is the most calls of a run live at once."
  (let [runs []]
    (var current nil)
    (each [_ [kind id] (ipairs trace)]
      (case kind
        :start (do
                 (when (or (= current nil) current.closed?)
                   (set current {:start id :stop id :active 0 :width 0})
                   (table.insert runs current))
                 (set current.stop id)
                 (set current.active (+ current.active 1))
                 (set current.width (math.max current.width current.active)))
        :end (set current.active (- current.active 1))
        :commit (set current.closed? true)))
    runs))

(fn q-call [name]
  (let [cap (. KINDS name)]
    (if cap
        (string.format "{ safe: true, conflict: false, raw: { pos: true, whole: %d } }"
                       cap)
        "{ safe: false, conflict: false, raw: { pos: false, whole: 0 } }")))

(fn claim [names runs]
  (string.format "widths(plan(true, [%s])) == [%s]"
                 (table.concat (icollect [_ name (ipairs names)] (q-call name))
                               ", ")
                 (table.concat (icollect [_ r (ipairs runs)]
                                 (string.format "(%d, %d, %d)" (- r.start 1)
                                                r.stop r.width))
                               ", ")))

(fn check [checks names]
  (let [(trace transcript) (execute names :forward)
        (reverse-trace reverse-transcript) (execute names :reverse)
        commits (icollect [_ [kind id] (ipairs reverse-trace)]
                  (when (= kind :commit) id))
        finishes (icollect [_ [kind id] (ipairs reverse-trace)]
                   (when (= kind :end) id))]
    ;; Every call is answered once, in call order, whatever the finish order.
    (assert.are.same (fcollect [i 1 (length names)] i)
                     (if corrupt? finishes commits))
    (assert.are.same transcript reverse-transcript)
    (tset checks (claim names (recover-runs trace)) :forward)
    (tset checks (claim names (recover-runs reverse-trace)) :reverse)))

(fn enumerate [checks names]
  (var count 0)
  (when (< 0 (length names))
    (check checks names)
    (set count 1))
  (when (< (length names) 4)
    (each [_ name (ipairs NAMES)]
      (table.insert names name)
      (set count (+ count (enumerate checks names)))
      (table.remove names)))
  count)

(describe "batch execution against the plan"
          (fn []
            (it "runs every call list as planned and commits results in call order under both finish orders"
                (fn []
                  (let [checks {}]
                    (assert.are.equal 340 (enumerate checks []))
                    (assert.are.equal 340
                                      (accumulate [n 0 _ (pairs checks)]
                                        (+ n 1)))
                    (observations.verify checks "spec/core/batch/plan.qnt"
                                         :batchPlan finally 200))))))

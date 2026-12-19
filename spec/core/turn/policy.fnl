;; Explore concrete states, deduplicate only the resulting Quint obligations.
(local machine (require :fen.core.turn.machine))

(fn inputs []
  (let [replies []]
    (each [_ stop (ipairs [:stop :length :tool-use :aborted :error])]
      (each [_ calls? (ipairs [true false])]
        (each [_ steered? (ipairs [true false])]
          (table.insert replies
                        {:type :reply
                         : stop
                         : calls?
                         : steered?
                         :error "probe"}))))
    {:request replies
     :execute [{:type :settled}]
     :refuse [{:type :settled}]
     :poll [{:type :polled :injected? true} {:type :polled :injected? false}]}))

;; A new state field could change future decisions. Require the projection
;; to account for it before merging two concrete states in the worklist.
(local fields {:phase true :remaining true :disabled? true :refusals true})
(fn key [s]
  (each [field (pairs s)]
    (assert (. fields field) (.. "unprojected policy field " field)))
  (assert (= :boolean (type s.disabled?)))
  (string.format "%s/%d/%s/%d" s.phase s.remaining s.disabled? s.refusals))

;; Empty vs nonempty is sufficient for Quint's *guard*, not a quotient of
;; the machine. Verify the exact budget delta on each nonterminal edge.
(fn decision [before after]
  (if (= after.phase :done) (string.format "(%q,false,0,0)" :done)
      (= after.phase :failed)
      (let [reason (case after.error
                     "probe" :provider
                     "model called tools while tool-choice is none" :repeated
                     "tool-call loop exceeded safety cap" :cap
                     _ (error (.. "unexpected failure " after.error)))]
        (assert (= (= reason :cap) (= true after.cap?)))
        (string.format "(%q,false,0,0)" reason))
      (string.format "(%q,%s,%d,%d)" after.phase after.disabled? after.refusals
                     (- before.remaining after.remaining))))

(fn explore [limit ?machine]
  "Explore every reachable policy state of `?machine` (default: the production
   turn machine) and return the distinct claims against policy.qnt."
  (let [machine (or ?machine machine)
        actions (inputs)
        queue []
        seen {}
        checks {}]
    (var transitions 0)

    (fn enqueue [state]
      (when (not (or (= state.phase :done) (= state.phase :failed)))
        (assert (. actions state.phase) (.. "missing inputs for " state.phase))
        (assert (and (<= 0 state.remaining limit) (<= 0 state.refusals 2)))
        (let [id (key state)]
          (when (not (. seen id))
            (tset seen id true)
            (table.insert queue state)))))

    (assert (= (key (machine.initial limit))
               (key (machine.initial limit :auto))))
    (each [_ choice (ipairs [:auto :none])]
      (let [s (machine.initial limit choice)]
        (assert (= (key s)
                   (string.format "request/%d/%s/0" limit (= choice :none))))
        (enqueue s)))
    ;; ipairs also visits states appended while processing earlier entries.
    (each [_ state (ipairs queue)]
      (let [id (key state)]
        (each [_ input (ipairs (. actions state.phase))]
          (let [after (machine.step state input)
                expected (string.format "decide(%q,%s,%d,%s,%q,%s,%s)"
                                        state.phase state.disabled?
                                        state.refusals (= state.remaining 0)
                                        (or input.stop "") (= true input.calls?)
                                        (or input.steered? input.injected?
                                            false))
                claim (.. expected " == " (decision state after))]
            (set transitions (+ transitions 1))
            (assert (= id (key state)) "machine mutated its input state")
            (tset checks claim (or (. checks claim) id))
            (enqueue after)))))
    (values checks (length queue) transitions)))

{: explore}

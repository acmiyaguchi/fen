;; Explore every reachable fen.core.batch.machine state for small runs and check
;; each Fennel transition against spec/core/batch/machine.qnt with Quint itself.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local observations (require :spec.core.observations))
(local machine (require :fen.core.batch.machine))

(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))
(local OUTCOMES [:suspended :ok :nil :failed :cancelled])

(fn q-state [m]
  (string.format "{ phase: %q, n: %d, cap: %d, next: %d, active: %d, completed: %d, last: %d, unwind: %q }"
                 m.phase m.n m.cap m.next m.active m.completed m.last
                 (or m.unwind :none)))

(fn q-input [x]
  (string.format "{ kind: %q, index: %d, outcome: %q, unwind: %q }" x.type
                 (or x.index 0) (or x.outcome :none) (or x.unwind :none)))

(fn key [node]
  (.. (q-state node.m) "|" (table.concat node.status ",") "|" node.cursor))

(fn with-status [status i value]
  (let [out (icollect [_ s (ipairs status)] s)]
    (tset out i value)
    out))

(fn next-live [node]
  (var found nil)
  (for [i (+ node.cursor 1) node.m.n]
    (when (and (= found nil) (= (. node.status i) :running))
      (set found i)))
  found)

(fn successors [node]
  "Every input the runtime can give in this state, with the ghost status after it."
  (let [m node.m
        out []]
    (case m.phase
      :launch (each [_ o (ipairs OUTCOMES)]
                (table.insert out [{:type :launched :outcome o}
                                   (with-status node.status m.next
                                     (if (= o :suspended) :running o))
                                   0]))
      :yield (each [_ x (ipairs [{:type :yielded}
                                 {:type :unwound :unwind :cancel}
                                 {:type :unwound :unwind :error}])]
               (table.insert out [x node.status 0]))
      _ (let [i (next-live node)]
          (if i
              (each [_ o (ipairs OUTCOMES)]
                (table.insert out [{:type :resumed :index i :outcome o}
                                   (with-status node.status i
                                     (if (not= o :suspended) o
                                         (= m.phase :cancel) :abandoned
                                         :running))
                                   i]))
              (table.insert out [{:type :round} node.status 0]))))
    out))

(local probes [{:type :launched :outcome :ok}
               {:type :resumed :index 1 :outcome :ok}
               {:type :round}
               {:type :yielded}
               {:type :unwound :unwind :cancel}])

(fn accepts? [phase x]
  (case [phase x.type]
    [:launch :launched] true
    [:resume :resumed] true
    [:resume :round] true
    [:cancel :resumed] true
    [:cancel :round] true
    [:yield :yielded] true
    [:yield :unwound] true
    _ false))

(fn explore [checks]
  (var states 0)
  (var edges 0)
  (let [seen {}
        queue []]
    (for [n 1 3]
      (for [cap 1 3]
        (table.insert queue {:m (machine.initial n cap)
                             :status (fcollect [_ 1 n] :pending)
                             :cursor 0})))
    (while (< 0 (length queue))
      (let [node (table.remove queue 1)
            k (key node)]
        (when (not (. seen k))
          (tset seen k true)
          (set states (+ states 1))
          (when (not= node.m.phase :commit)
            (each [_ [x status cursor] (ipairs (successors node))]
              (let [m (machine.step node.m x)
                    reported (if (and corrupt? (= x.outcome :ok)
                                      (not= x.type :launched))
                                 {:phase m.phase
                                  :n m.n
                                  :cap m.cap
                                  :next m.next
                                  :active m.active
                                  :completed m.completed
                                  :last node.m.last
                                  :unwind m.unwind}
                                 m)]
                (set edges (+ edges 1))
                (tset checks
                      (.. "transition(" (q-state node.m) ", " (q-input x)
                          ") == " (q-state reported))
                      :edge)
                (table.insert queue {: m : status : cursor}))))
          ;; Inputs a phase does not accept must be refused on both sides.
          (each [_ x (ipairs probes)]
            (when (not (accepts? node.m.phase x))
              (assert.has_error #(machine.step node.m x))
              (tset checks
                    (.. "transition(" (q-state node.m) ", " (q-input x)
                        ").phase == \"invalid\"") :refused))))))
    (values states edges)))

(describe "batch machine refinement #slow #spec"
          (fn []
            (it "agrees with Quint on every reachable transition, refusal and settlement"
                (fn []
                  (let [checks {}
                        (states edges) (explore checks)]
                    (each [_ o (ipairs [:ok
                                        :failed
                                        :nil
                                        :cancelled
                                        :abandoned
                                        :pending])]
                      (each [_ u (ipairs [:cancel :error])]
                        (tset checks
                              (string.format "settle(%q, %q) == %q" o u
                                             (machine.settle o u))
                              :settle)))
                    (assert.are.equal 4078 states)
                    (assert.are.equal 6476 edges)
                    (observations.verify checks "spec/core/batch/machine.qnt"
                                         :batchMachine finally 200))))))

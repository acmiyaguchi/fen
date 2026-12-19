;; Compare the generated turn policy with the handwritten machine on the same
;; input trace: time and bytes allocated per committed step.
;;
;;   fennel scripts/machines/bench.fnl [turns]
;;
;; One turn starts at the production budget (1000) and alternates tool rounds
;; and refusals until the cap, so every step commits one transition.

(local fennel (require :fennel))
(set fennel.path (.. "./?.fnl;./packages/core/src/?.fnl;./packages/util/src/?.fnl;"
                     fennel.path))

(set fennel.macro-path (.. "./packages/util/src/?.fnl;" fennel.macro-path))

(local subjects
       [[:handwritten (require :fen.core.turn.machine)]
        [:generated (require :spec.machines.turn.machine)]])

(local reply {:type :reply :stop :tool-use :calls? true :steered? false})
(local steered {:type :reply :stop :tool-use :calls? true :steered? true})
(local settled {:type :settled})

(fn turn [m choice]
  (var s (m.initial 1000 choice))
  (var n 0)
  (while (or (= s.phase :request) (= s.phase :execute) (= s.phase :refuse))
    (set s (m.step s (if (= s.phase :request)
                         (if (= 0 (% n 3)) steered reply)
                         settled)))
    (set n (+ n 1)))
  n)

(fn measure [m turns]
  (collectgarbage :collect)
  (collectgarbage :stop)
  (let [kb (collectgarbage :count)
        t (os.clock)]
    (var steps 0)
    (for [_ 1 turns]
      (set steps (+ steps (turn m nil) (turn m :none))))
    (let [secs (- (os.clock) t)
          bytes (* 1024 (- (collectgarbage :count) kb))]
      (collectgarbage :restart)
      (values steps (/ (* secs 1e9) steps) (/ bytes steps)))))

(let [turns (tonumber (or (. arg 1) 200))]
  (print (.. _VERSION ", " turns " turns per subject, 3 runs"))
  (each [_ [name m] (ipairs subjects)]
    (for [run 1 3]
      (let [(steps ns bytes) (measure m turns)]
        (print (string.format "%-12s run %d: %d steps, %.0f ns/step, %.0f bytes/step"
                              name run steps ns bytes))))))

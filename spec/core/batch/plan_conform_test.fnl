(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local observations (require :spec.core.observations))
(local plan (require :fen.core.batch.plan))

;; Concrete raw caps and the class each one belongs to in the model:
;; pos is "a positive number" and whole is its floor.
(local raws [[nil false 0]
             ["abc" false 0]
             [0 false 0]
             [-1 false 0]
             [(/ 0 0) false 0]
             [0.5 true 0]
             ["0.5" true 0]
             [1 true 1]
             ["1" true 1]
             [1.9 true 1]
             [2.5 true 2]
             [3 true 3]
             [8 true 8]])

(fn claim [open coop? safe? conflict? pos? whole result]
  (string.format "extend(%d, %s, { safe: %s, conflict: %s, raw: { pos: %s, whole: %d } }) == %d"
                 open coop? safe? conflict? pos? whole result))

(describe "batch planner"
          (fn []
            (it "agrees with Quint's extend on every open run, call class and raw cap"
                (fn []
                  (let [checks {}
                        corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1")]
                    ;; 0 stands for no open run: ipairs would stop at a leading nil.
                    (each [_ open (ipairs [0 1 2 4 8])]
                      (each [_ coop? (ipairs [true false])]
                        (each [_ safe? (ipairs [true false])]
                          (each [_ conflict? (ipairs [true false])]
                            (each [_ [raw pos? whole] (ipairs raws)]
                              (let [run (if (= open 0) nil {:cap open})
                                    out (plan.extend run coop?
                                                     {:parallel-safe? (or safe?
                                                                          nil)
                                                      :conflict? conflict?
                                                      :cap raw})
                                    cap (if out out.cap 0)
                                    observed (if (and corrupt? pos? (= whole 0)
                                                      out)
                                                 0
                                                 cap)]
                                (when out (assert (>= out.cap 1)))
                                (tset checks
                                      (claim open coop? safe? conflict? pos?
                                             whole observed)
                                      (tostring raw))))))))
                    ;; 5 open caps x 8 flag combinations x 6 raw classes.
                    (assert.are.equal 240
                                      (accumulate [n 0 _ (pairs checks)]
                                        (+ n 1)))
                    (observations.verify checks "spec/core/batch/plan.qnt"
                                         :batchPlan finally 200))))
            (it "normalizes caps the runtime can receive"
                (fn []
                  (assert.are.equal 4 (plan.normalize-cap nil))
                  (assert.are.equal 1 (plan.normalize-cap 0.5))
                  (assert.are.equal 1 (plan.normalize-cap "1"))
                  (assert.are.equal 2 (plan.normalize-cap 2.9))
                  (assert.are.equal 4 (plan.normalize-cap (/ 0 0)))
                  (assert.are.equal 4 (plan.normalize-cap {}))))))

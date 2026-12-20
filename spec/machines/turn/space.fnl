;; The bounded input space of the turn-policy machine, shared by the
;; handwritten comparison (conform_test.fnl) and the interpreter/compiled
;; differential replay (spec/machines/differential.fnl).

(local M {})

(fn M.inputs []
  "Every input the domain allows, of every kind: the same set the generated
   Quint model calls INPUTS (the error text is free; one probe value)."
  (let [out []]
    (each [_ stop (ipairs [:stop :length :tool-use :aborted :error])]
      (each [_ calls? (ipairs [false true])]
        (each [_ steered? (ipairs [false true])]
          (each [_ err (ipairs [:none "probe"])]
            (table.insert out
                          {:type :reply
                           : stop
                           : calls?
                           : steered?
                           :error (if (= err :none) nil err)})))))
    (each [_ injected? (ipairs [false true])]
      (table.insert out {:type :polled : injected?}))
    (table.insert out {:type :settled})
    out))

(fn M.initials [limits choices]
  "Parameter tuples [limit tool-choice] for every limit and choice; the
   choice :nil stands for an absent tool-choice."
  (let [out []]
    (each [_ limit (ipairs limits)]
      (each [_ choice (ipairs choices)]
        (table.insert out {:n 2 1 limit 2 (if (= choice :nil) nil choice)})))
    out))

M

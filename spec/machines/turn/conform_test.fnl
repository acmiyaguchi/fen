;; Executable-machines pilot (#720): the turn policy written once with
;; defmachine (spec/machines/turn/machine.fnl), checked against references
;; written independently of it:
;;   - fen.core.turn.machine, the handwritten production machine;
;;   - spec/core/turn/policy.qnt, the handwritten Quint policy.
;; It also checks that the two generated backends (compiled Fennel and the
;; generated Quint model) agree, and that a seeded defect both backends share
;; is still caught by the independent references.
(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./?.fnl"))
(local testing (require :fen.testing))
(local policy (require :spec.core.turn.policy))
(local observations (require :spec.core.observations))
(local handwritten (require :fen.core.turn.machine))
(local generated (require :spec.machines.turn.machine))
(local ir (require :fen.util.machine.ir))
(local quint (require :fen.util.machine.quint))

(local SOURCE "spec/machines/turn/machine.fnl")
(local DOMAIN "spec/machines/turn/domain.fnl")
(local PRODUCTION-LIMIT 1000)

;; The defect #720 names: steering no longer forgives earlier refusals.
(local STEERING-MUTANT
       ["(defn carried [steered? bool refusals int] (if steered? 0 refusals))"
        "(defn carried [steered? bool refusals int] refusals)"])

(fn source [] (testing.read-file! SOURCE))

(fn mutate [text [from to]]
  (let [(i j) (string.find text from 1 true)]
    (assert i (.. "mutation target not found: " from))
    (.. (string.sub text 1 (- i 1)) to (string.sub text (+ j 1)))))

(fn standalone-ir [text]
  (let [checker (ir.new {:sym? fennel.sym?
                         :list? fennel.list?
                         :sequence? fennel.sequence?})]
    (var form nil)
    (each [_ f (fennel.parser text SOURCE)]
      (when (and (fennel.list? f) (= :defmachine (tostring (. f 1))))
        (set form f)))
    (checker.elaborate-form form)))

(fn compile-machine [text]
  "Compile machine source through the defmachine macro, as require would."
  (fennel.eval text {:filename SOURCE}))

(fn domain [] (fennel.dofile DOMAIN))

;; ----- Shared input space ----------------------------------------------------

(fn inputs []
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

(fn project [s]
  "What the runtime observes: the next command, its counters, and on a
   terminal phase the reason. Terminal states drop counters by contract."
  (case s.phase
    :done :done
    :failed (string.format "failed/%s/%s" (tostring s.error) (tostring s.cap?))
    _ (string.format "%s/%d/%s/%d" s.phase s.remaining (tostring s.disabled?)
                     s.refusals)))

(fn copy [t]
  (collect [k v (pairs t)] k v))

(fn same-table? [a b]
  (and (accumulate [ok true k v (pairs a)]
         (and ok (= v (. b k))))
       (accumulate [ok true k v (pairs b)]
         (and ok (= v (. a k))))))

;; ----- Differential exploration ------------------------------------------------

(fn differential [subject limits choices]
  "Explore handwritten and `subject` side by side from every initial state.
   Every input of every kind is offered in every reachable state, so disabled
   inputs must be rejected by both. Returns counts, or the first mismatch."
  (let [all (inputs)
        queue []
        seen {}]
    (var edges 0)
    (var mismatch nil)

    (fn enqueue [h g]
      (when (not (or (= h.phase :done) (= h.phase :failed)))
        (let [id (project h)]
          (when (not (. seen id))
            (tset seen id true)
            (table.insert queue [h g])))))

    (each [_ limit (ipairs limits)]
      (each [_ choice (ipairs choices)]
        (let [tc (if (= choice :nil) nil choice)
              h (handwritten.initial limit tc)
              g (subject.initial limit tc)]
          (if (= (project h) (project g))
              (enqueue h g)
              (set mismatch
                   (or mismatch
                       {:initial [limit tc]
                        :handwritten (project h)
                        :generated (project g)}))))))
    (each [_ [h g] (ipairs queue)]
      (each [_ input (ipairs all)]
        (when (not mismatch)
          (let [before (copy g)
                (hok h2) (pcall handwritten.step h input)
                (gok g2) (pcall subject.step g input)
                enabled (subject.enabled g input)]
            (set edges (+ edges 1))
            (assert (same-table? before g) "generated step mutated its state")
            (assert (<= (length enabled) 1)
                    (.. "two actions enabled: " (table.concat enabled " ")))
            (assert (= gok (= 1 (length enabled)))
                    "step disagrees with the enabled-actions probe")
            (if (not= hok gok)
                (set mismatch
                     {:state (project h)
                      :input (fennel.view input {:one-line? true})
                      :handwritten (if hok (project h2) :rejected)
                      :generated (if gok (project g2) :rejected)})
                (and hok (not= (project h2) (project g2)))
                (set mismatch
                     {:state (project h)
                      :input (fennel.view input {:one-line? true})
                      :handwritten (project h2)
                      :generated (project g2)})
                hok
                (enqueue h2 g2))))))
    {: edges :states (length queue) : mismatch}))

;; ----- Lua against the generated Quint model -----------------------------------

(fn backend-claims [m subject limit]
  "Ground claims that the generated Quint model computes what the compiled
   Lua computed: the initial states, then every domain input in every
   reachable state, accepted (successor and action) or rejected."
  (let [claims {}
        all (inputs)
        queue []
        seen {}]
    (fn claim! [text tag]
      (tset claims text (or (. claims text) tag)))

    (fn enqueue [s]
      (let [id (quint.state-literal m s)]
        (when (not (. seen id))
          (tset seen id true)
          (table.insert queue s))))

    (each [_ choice (ipairs [:nil :none :auto])]
      (for [l 1 limit]
        (let [tc (if (= choice :nil) nil choice)
              s (subject.initial l tc)]
          (claim! (string.format "initial(%d, %s) == %s" l
                                 (if tc (.. "SomeStr(\"" tc "\")") :NoneStr)
                                 (quint.state-literal m s))
                  :initial)
          (enqueue s))))
    (each [_ s (ipairs queue)]
      (let [S (quint.state-literal m s)]
        (each [_ input (ipairs all)]
          (let [I (quint.input-literal m input)
                [action] (subject.enabled s input)]
            (if action
                (let [after (subject.step s input)]
                  (claim! (string.format "successor(%s, %s) == %s and actionOf(%s, %s) == %q"
                                         S I (quint.state-literal m after) S I
                                         action)
                          action)
                  (enqueue after))
                (claim! (string.format "not(accepts(%s, %s))" S I) :rejected))))))
    claims))

(fn write-model [m dir]
  (let [path (.. dir "/model.qnt")]
    (testing.write-file path (quint.model m (domain) SOURCE))
    path))

;; ----- Tests ---------------------------------------------------------------------

(describe "turn-policy machine elaboration"
          (fn []
            (it "gives the macro and standalone tooling the same normalized IR"
                (fn []
                  (let [text (source)
                        via-macro (fennel.eval (-> text
                                                   (mutate ["{: defmachine}"
                                                            "{: machine-ir}"])
                                                   (mutate ["(defmachine "
                                                            "(machine-ir "]))
                                               {:filename SOURCE})
                        via-parser (standalone-ir text)]
                    (assert.are.equal (fennel.view via-parser)
                                      (fennel.view via-macro))
                    (assert.are.equal 12 (length via-parser.actions))
                    (assert.are.equal 7 (length via-parser.invariants)))))
            (it "compiles to code with no runtime dependencies"
                (fn []
                  (let [code (fennel.compile-string (source) {:filename SOURCE})]
                    (assert.is_nil (string.find code "require(" 1 true))
                    (assert.is_nil (string.find code "fen.util.machine" 1 true)))))))

(describe "generated turn policy against the handwritten machine #spec"
          (fn []
            (it "observes the same outcome for every input in every reachable state"
                (fn []
                  (let [r (differential generated [1 2 3 7 PRODUCTION-LIMIT]
                                        [:nil :none :auto :required])]
                    (assert.is_nil r.mismatch (fennel.view r.mismatch))
                    (assert.is_true (< 0 r.states))
                    (assert.are.equal (* r.states (length (inputs))) r.edges))))
            (it "is accepted by policy.qnt at the production limit with the handwritten counts"
                (fn []
                  (let [(checks states transitions) (policy.explore PRODUCTION-LIMIT
                                                                    generated)]
                    (observations.verify checks "spec/core/turn/policy.qnt"
                                         :turnPolicy finally)
                    (assert.are.equal (- (* 9 PRODUCTION-LIMIT) 3) states)
                    (assert.are.equal (- (* 69 PRODUCTION-LIMIT) 23)
                                      transitions))))))

(describe "generated Fennel against generated Quint #slow #spec"
          (fn []
            (it "agrees on initial states, successors, actions and rejections"
                (fn []
                  (let [m (standalone-ir (source))
                        dir (testing.make-tmpdir)
                        _ (finally #(testing.rmtree dir))
                        claims (backend-claims m generated 3)]
                    (assert.is_true (< 1000
                                       (length (icollect [k (pairs claims)] k))))
                    (observations.verify claims (write-model m dir) :turnPolicy
                                         finally 200))))))

(describe "a defect both generated backends share #slow #spec"
          (fn []
            (it "passes backend agreement but fails both independent references"
                (fn []
                  (let [text (mutate (source) STEERING-MUTANT)
                        m (standalone-ir text)
                        mutant (compile-machine text)
                        dir (testing.make-tmpdir)
                        _ (finally #(testing.rmtree dir))]
                    ;; The generators agree with each other on the wrong policy.
                    (observations.verify (backend-claims m mutant 3)
                                         (write-model m dir) :turnPolicy finally
                                         200)
                    ;; The handwritten machine disagrees, at a replayable input.
                    (let [r (differential mutant [3] [:none])]
                      (assert.is_table r.mismatch)
                      (assert.are.equal "request/2/true/1" r.mismatch.state)
                      (assert.truthy (string.find r.mismatch.input
                                                  "steered%? true"))
                      (assert.are.equal "poll/1/true/0" r.mismatch.handwritten)
                      (assert.are.equal "poll/1/true/1" r.mismatch.generated))
                    ;; The handwritten Quint policy rejects its claims too.
                    (let [checks (policy.explore 3 mutant)
                          (ok err) (pcall observations.verify checks
                                          "spec/core/turn/policy.qnt"
                                          :turnPolicy finally)]
                      (assert.is_false ok)
                      (assert.truthy (string.find (tostring err) "refuse"))))))))

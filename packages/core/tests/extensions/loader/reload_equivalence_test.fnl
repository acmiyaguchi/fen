;; Changed-source reload differential: the real loader reloads temporary A/B
;; Fennel sources in place, and a live consumer reached through the module
;; table must behave like a fresh start of B on the same preserved state.
;; Negative controls (stale capture, state replacement) prove the oracle can
;; tell the difference.

(local fennel (require :fennel))
(local h (require :fen.testing))
(local checksum (require :fen.util.checksum))
(local ext-state (require :fen.core.extensions.state))
(local reload-loader (require :fen.core.extensions.loader.reload))

;; Sources use %P% for the per-test module prefix.

(local STATE-SRC "{:counter 0 :log []}\n")

;; A state source that differs from STATE-SRC, used when a negative control
;; lets the loader re-run the state module.
(local STATE-SRC-V2 ";; schema v2\n{:counter 0 :log [] :schema 2}\n")

(local DEP-A "(local M {:version :a})
(fn M.format [x] (.. \"a<\" (tostring x) \">\"))
(fn M.legacy [] :a-only)
M
")

(local DEP-B "(local M {:version :b})
(fn M.format [x] (.. \"b[\" (tostring x) \"]\"))
(fn M.added [] :b-only)
M
")

(local CONSUMER-A "(local dep (require :%P%.dep))
(local state (require :%P%.state))
(local M {:generation :a})
(fn M.render [x] (.. \"A:\" (dep.format x)))
(fn M.record! [x]
  (set state.counter (+ state.counter 1))
  (table.insert state.log (M.render x))
  state.counter)
(fn M.old-api [] :a)
M
")

(local CONSUMER-B "(local dep (require :%P%.dep))
(local state (require :%P%.state))
(local M {:generation :b})
(fn M.render [x] (.. \"B:\" (dep.format x)))
(fn M.record! [x]
  (set state.counter (+ state.counter 10))
  (table.insert state.log (M.render x))
  state.counter)
(fn M.new-api [] :b)
M
")

;; Negative control: captures a dependency *function* at load time instead of
;; resolving it through the module table at call time.
(local STALE-SRC "(local fmt (. (require :%P%.dep) :format))
{:render (fn [x] (.. \"S:\" (fmt x)))}
")

(fn sorted-keys [t]
  (let [out []]
    (each [k (pairs t)]
      (table.insert out (tostring k)))
    (table.sort out)
    out))

(fn deep-copy [v]
  (if (= (type v) :table)
      (collect [k x (pairs v)]
        (values k (deep-copy x)))
      v))

(fn deep-equal? [a b]
  (if (and (= (type a) :table) (= (type b) :table))
      (and (accumulate [ok? true k v (pairs a)]
             (and ok? (deep-equal? v (. b k))))
           (accumulate [ok? true k (pairs b)]
             (and ok? (not= nil (. a k)))))
      (= a b)))

(describe "changed-source reload matches a fresh start of B"
          (fn []
            (var seq 0)
            (var ctx nil)

            (fn mod [suffix]
              (.. ctx.prefix "." suffix))

            (fn file-for [suffix]
              (.. ctx.root "/" ctx.prefix "/" suffix ".fnl"))

            (fn module-file [modname]
              "The temporary source behind a fixture module, or nil."
              (let [prefix (.. ctx.prefix ".")]
                (when (= prefix (modname:sub 1 (length prefix)))
                  (file-for (modname:sub (+ 1 (length prefix)))))))

            (fn write-source! [suffix src]
              (h.write-file (file-for suffix)
                            (pick-values 1 (string.gsub src "%%P%%" ctx.prefix))))

            (fn all-modules []
              [(mod :state) (mod :dep) (mod :consumer) (mod :stale)])

            (fn clear-modules! []
              (each [_ m (ipairs (all-modules))]
                (tset package.loaded m nil)))

            (fn manifest [?opts]
              (let [opts (or ?opts {})
                    mods [(mod :state) (mod :dep) (mod :consumer)]]
                (when opts.stale?
                  (table.insert mods (mod :stale)))
                {:reload-modules mods
                 :reload-exclude (if opts.reload-state?
                                     (if opts.stale? [(mod :stale)] [])
                                     opts.stale?
                                     [(mod :state) (mod :stale)]
                                     [(mod :state)])}))

            (fn reload! [?opts]
              (let [progress []
                    (summary err) (reload-loader.clear-reload-modules! (manifest ?opts)
                                                                       []
                                                                       (fn [item]
                                                                         (table.insert progress
                                                                                       item.module)))]
                (values summary err progress)))

            (fn boot! [?opts]
              "Load version A the way an extension load would, then commit the
               baseline fingerprints through the real loader (no changes yet)."
              (write-source! :state STATE-SRC)
              (write-source! :dep DEP-A)
              (write-source! :consumer CONSUMER-A)
              (when (?. ?opts :stale?)
                (write-source! :stale STALE-SRC))
              (require (mod :consumer))
              (when (?. ?opts :stale?)
                (require (mod :stale)))
              (let [(summary err progress) (reload! ?opts)]
                (assert.is_nil err)
                (assert.are.equal 0 summary.changed)
                (assert.are.same [] progress "baseline reload re-runs nothing")))

            (fn live []
              {:state (. package.loaded (mod :state))
               :dep (. package.loaded (mod :dep))
               :consumer (. package.loaded (mod :consumer))
               :stale (. package.loaded (mod :stale))})

            (fn observe [world]
              "Everything an outside caller can see, compared by value; running
               record! advances the given world's state identically in both."
              (let [{: dep : consumer : state : stale} world]
                {:dep-keys (sorted-keys dep)
                 :consumer-keys (sorted-keys consumer)
                 :dep-version dep.version
                 :generation consumer.generation
                 :render (consumer.render 7)
                 :record (consumer.record! :x)
                 :stale (when stale (stale.render 7))
                 :state (deep-copy state)}))

            (fn fresh-world-observation [preserved ?opts]
              "Start the on-disk sources from scratch with `preserved` as the
               state module, observe, and put the live modules back."
              (let [snapshot (h.package-loaded-snapshot (all-modules))]
                (clear-modules!)
                (tset package.loaded (mod :state) (deep-copy preserved))
                (let [(ok? obs) (pcall (fn []
                                         (require (mod :consumer))
                                         (when (?. ?opts :stale?)
                                           (require (mod :stale)))
                                         (observe (live))))]
                  (h.restore-package-loaded! snapshot)
                  (assert.is_true ok? (tostring obs))
                  obs)))

            (fn assert-equivalent-to-fresh! [preserved ?opts]
              (let [fresh (fresh-world-observation preserved ?opts)
                    observed (observe (live))]
                (assert.are.same fresh observed)
                observed))

            (before_each (fn []
                           (set seq (+ seq 1))
                           (let [root (h.make-tmpdir)]
                             (set ctx
                                  {: root
                                   :prefix (.. :fen_reloadeq_ seq)
                                   :fennel-path fennel.path
                                   :fingerprint checksum.module-fingerprint
                                   :fingerprints ext-state.reload-fingerprints})
                             ;; fennel.path loads the sources; fixture modules
                             ;; fingerprint their real temporary files.
                             (set fennel.path (.. root "/?.fnl;" fennel.path))
                             (set checksum.module-fingerprint
                                  (fn [modname]
                                    (let [file (module-file modname)]
                                      (if file
                                          (checksum.file-fingerprint file)
                                          (ctx.fingerprint modname)))))
                             (set ext-state.reload-fingerprints {}))))
            (after_each (fn []
                          (clear-modules!)
                          (set fennel.path ctx.fennel-path)
                          (set checksum.module-fingerprint ctx.fingerprint)
                          (set ext-state.reload-fingerprints ctx.fingerprints)
                          (h.rmtree ctx.root)
                          (each [_ m (ipairs (all-modules))]
                            (assert.is_nil (. package.loaded m)))
                          (assert.are.equal ctx.fennel-path fennel.path)
                          (assert.are.equal ctx.fingerprint
                                            checksum.module-fingerprint)
                          (assert.is_nil (io.open (file-for :dep) :r)
                                         "temp sources removed")
                          (set ctx nil)))
            (it "uses real on-disk fingerprints for the temporary sources"
                (fn []
                  (boot!)
                  (let [summary (reload-loader.change-summary [(mod :dep)
                                                               (mod :consumer)])]
                    (assert.are.same [] summary.unresolved-modules)
                    (assert.are.equal 0 summary.changed))
                  (write-source! :dep DEP-B)
                  (let [summary (reload-loader.change-summary [(mod :dep)
                                                               (mod :consumer)])]
                    (assert.are.same [(mod :dep)] summary.changed-modules))))
            (it "reloads A to B in place and matches a fresh B on the preserved state"
                (fn []
                  (boot!)
                  (let [before (live)
                        holder {:ext before.consumer}
                        old-render before.consumer.render]
                    (assert.are.equal "A:a<1>" (holder.ext.render 1))
                    (before.consumer.record! :warm)
                    (write-source! :dep DEP-B)
                    (write-source! :consumer CONSUMER-B)
                    (let [preserved (deep-copy before.state)
                          (summary err progress) (reload!)
                          after (live)]
                      (assert.is_nil err)
                      (assert.are.same [(mod :dep) (mod :consumer)]
                                       summary.changed-modules)
                      (assert.are.same [(mod :dep) (mod :consumer)] progress
                                       "excluded state is not re-run")
                      ;; Identity: every module table survives the reload.
                      (each [_ k (ipairs [:state :dep :consumer])]
                        (assert.is_true (rawequal (. before k) (. after k))
                                        (.. k " keeps its table identity")))
                      (assert.is_true (rawequal holder.ext
                                                (. package.loaded
                                                   (mod :consumer))))
                      (assert.are.same preserved after.state
                                       "state module was not replaced")
                      ;; Behavior replaced; obsolete exports removed.
                      (assert.are_not.equal old-render after.consumer.render)
                      (assert.is_nil (rawget after.dep :legacy))
                      (assert.is_nil (rawget after.consumer :old-api))
                      (assert.are.equal :b-only (after.dep.added))
                      (assert.are.equal :b (after.consumer.new-api))
                      (assert.are.equal "B:b[1]" (holder.ext.render 1)
                                        "the live consumer reaches B through the table")
                      (let [obs (assert-equivalent-to-fresh! preserved)]
                        (assert.are.equal 11 obs.record)
                        (assert.are.same ["A:a<warm>" "B:b[x]"] obs.state.log))))))
            (it "stays equivalent to a fresh start across repeated reloads"
                (fn []
                  (boot!)
                  (let [first (live)]
                    (fn step! [dep-src consumer-src expected-progress]
                      (write-source! :dep dep-src)
                      (write-source! :consumer consumer-src)
                      (let [preserved (deep-copy first.state)
                            (_ err progress) (reload!)]
                        (assert.is_nil err)
                        (assert.are.same expected-progress progress)
                        (let [now (live)]
                          (each [_ k (ipairs [:state :dep :consumer])]
                            (assert.is_true (rawequal (. first k) (. now k)))))
                        (assert-equivalent-to-fresh! preserved)))

                    (let [o (step! DEP-B CONSUMER-B
                                   [(mod :dep) (mod :consumer)])]
                      (assert.are.equal :b o.generation))
                    ;; Unchanged sources: nothing re-runs, functions are untouched.
                    (let [render first.consumer.render
                          format first.dep.format
                          o (step! DEP-B CONSUMER-B [])]
                      (assert.is_true (rawequal render first.consumer.render))
                      (assert.is_true (rawequal format first.dep.format))
                      (assert.are.equal "B:b[7]" o.render))
                    ;; Back to A: B-only exports are obsolete now.
                    (let [o (step! DEP-A CONSUMER-A
                                   [(mod :dep) (mod :consumer)])]
                      (assert.are.equal "A:a<7>" o.render)
                      (assert.is_nil (rawget first.dep :added))
                      (assert.is_nil (rawget first.consumer :new-api))
                      (assert.are.equal :a-only (first.dep.legacy)))
                    ;; Only the dependency changes: the consumer still re-runs
                    ;; because it follows the first changed module.
                    (let [o (step! DEP-B CONSUMER-A
                                   [(mod :dep) (mod :consumer)])]
                      (assert.are.equal "A:b[7]" o.render))
                    ;; Only the consumer changes: the dependency is not re-run.
                    (let [format first.dep.format
                          o (step! DEP-B CONSUMER-B [(mod :consumer)])]
                      (assert.is_true (rawequal format first.dep.format))
                      (assert.are.equal "B:b[7]" o.render)
                      ;; counter: 10 (B) + 10 (B) + 1 (A) + 1 (A) + 10 (B)
                      (assert.are.equal 32 o.record)
                      (assert.are.equal 5 (length o.state.log))))))
            (it "negative control: a captured function value stays stale and the oracle detects it"
                (fn []
                  (boot! {:stale? true})
                  (let [before (live)
                        captured-render before.consumer.render]
                    (write-source! :dep DEP-B)
                    (write-source! :consumer CONSUMER-B)
                    (let [preserved (deep-copy before.state)
                          (_ err progress) (reload! {:stale? true})]
                      (assert.is_nil err)
                      (assert.are.same [(mod :dep) (mod :consumer)] progress
                                       "the excluded capturing module is not re-run")
                      (assert.are.equal "A:b[7]" (captured-render 7)
                                        "a captured consumer function keeps A's code")
                      (let [fresh (fresh-world-observation preserved
                                                           {:stale? true})
                            observed (observe (live))]
                        (assert.is_false (deep-equal? fresh observed)
                                         "oracle must reject the stale capture")
                        (assert.are.equal "S:b[7]" fresh.stale)
                        (assert.are.equal "S:a<7>" observed.stale)
                        ;; Everything resolved through tables still matches.
                        (set fresh.stale nil)
                        (set observed.stale nil)
                        (assert.are.same fresh observed))))))
            (it "negative control: re-running the state module replaces state and the oracle detects it"
                (fn []
                  (boot! {:reload-state? true})
                  (let [before (live)]
                    (before.consumer.record! :warm)
                    (before.consumer.record! :again)
                    (write-source! :state STATE-SRC-V2)
                    (write-source! :dep DEP-B)
                    (write-source! :consumer CONSUMER-B)
                    (let [preserved (deep-copy before.state)
                          (_ err progress) (reload! {:reload-state? true})
                          after (live)]
                      (assert.is_nil err)
                      (assert.are.same [(mod :state)
                                        (mod :dep)
                                        (mod :consumer)]
                                       progress)
                      (assert.is_true (rawequal before.state after.state)
                                      "identity survives even though contents do not")
                      (assert.are.equal 0 after.state.counter)
                      (let [fresh (fresh-world-observation preserved)
                            observed (observe (live))]
                        (assert.is_false (deep-equal? fresh observed)
                                         "oracle must reject replaced state")
                        (assert.are.equal 12 fresh.record)
                        (assert.are.equal 10 observed.record)
                        (assert.are.same fresh.render observed.render))))))))

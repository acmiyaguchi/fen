;; Owner registration reload vs fresh start, through the real loader.
;; Two (or three) user extensions live as temporary Fennel sources with real
;; on-disk fingerprints. Each test computes its oracle by fresh-starting the
;; target sources, then boots the starting sources and reloads (or fails to
;; reload) in place. The oracle is a by-value projection that *calls* every
;; registered callable (commands, tools, status, panels, hooks, input
;; handlers, introspectors, actions, prompt fragments, bus subscribers), so a
;; stale handler, a leaked staged entry, or a lost removal shows up as a diff.
;; Existing coverage this does not repeat: same-source owner order (#626),
;; module-error stale marking (#624), fingerprint retry (#625), and
;; module-level A/B reload (reload_equivalence_test).

(local fennel (require :fennel))
(local h (require :fen.testing))
(local test-api (require :fen.testing.api))
(local ext-state (require :fen.core.extensions.state))

(local SWAPPED-MODULES [:fen.core.extensions.loader
                        :fen.core.extensions.loader.reload
                        :fen.core.extensions.loader.discover
                        :fen.core.extensions.loader.discover.backend
                        :fen.core.settings])

;; One registration form per kind. OWNER, GEN and %P% are substituted; outputs
;; embed owner, generation and (where marked) the helper module's tag.
(local FORMS {:cmd "(api.register :command {:name \"OWNER-cmd\" :description \"GEN\" :handler (fn [args] (.. \"cmd/OWNER/GEN/\" (helper.tag) \"/\" (tostring args)))})"
              :shared "(api.register :command {:name \"shared\" :description \"GEN\" :handler (fn [] \"shared/OWNER/GEN\")})"
              :extra "(api.register :command {:name \"OWNER-extra-GEN\" :description \"GEN\" :handler (fn [] \"extra/OWNER/GEN\")})"
              :tool "(api.register :tool {:name \"OWNER_tool\" :description \"GEN\" :parameters {:type :object} :execute (fn [] (.. \"tool/OWNER/GEN/\" (helper.tag)))})"
              :status "(api.register :status {:name \"OWNER-status\" :side :left :render (fn [] \"status/OWNER/GEN\")})"
              :panel "(api.register :panel {:name \"OWNER-panel\" :render (fn [] [{:text \"panel/OWNER/GEN\"}]) :height (fn [] 1)})"
              :control "(api.register :control {:name \"OWNER-control\" :description \"GEN\" :keys [\"C-GEN\"]})"
              :hook "(api.register :hook {:before-tool (fn [] \"hook/OWNER/GEN\")})"
              :input "(api.register :input-handler {:name \"OWNER-input\" :order 10 :handle (fn [input] {:action :continue :input (.. input \"|OWNER/GEN\")})})"
              :introspect "(api.register :introspect {:name \"OWNER-intro\" :snapshot (fn [] {:gen \"GEN\" :tag (helper.tag)})})"
              :action "(api.register :action {:name \"OWNER-action\" :description \"GEN\" :parameters {:type :object} :invoke (fn [] {:ok true :value \"action/OWNER/GEN\"})})"
              :prompt "(api.prompt \"prompt/OWNER/GEN\")"
              :prompt-fn "(api.prompt (fn [] (.. \"dyn/OWNER/GEN/\" (helper.tag))) {:id \"OWNER-dyn\" :order 10})"
              :sub "(api.on :probe-ev (fn [ev] (table.insert ev.trace (.. \"sub/OWNER/GEN/\" (helper.tag)))))"
              :sub-old "(api.on :probe-old (fn [ev] (table.insert ev.trace \"old/OWNER/GEN\")))"
              :boom "(error \"OWNER GEN register boom\")"})

;; A -> B removes alpha's panel and :probe-old subscriber, renames its extra
;; command, adds a dynamic fragment; beta drops its /shared claim (so alpha's
;; shadowed /shared resurfaces) and adds a status block.
(local ALPHA-A [:cmd
                :shared
                :extra
                :tool
                :status
                :panel
                :control
                :hook
                :input
                :introspect
                :action
                :prompt
                :sub
                :sub-old])

(local ALPHA-B [:cmd
                :shared
                :extra
                :tool
                :status
                :control
                :hook
                :input
                :introspect
                :action
                :prompt
                :prompt-fn
                :sub])

;; B, but registration raises after staging commands, a tool, a subscriber
;; and a fragment, so the staged set is partial when it fails.
(local ALPHA-B-BOOM [:cmd :extra :tool :sub :prompt-fn :boom :status])
(local BETA-A [:cmd :shared :tool :prompt :sub])
(local BETA-B [:cmd :tool :prompt :sub :status])

(fn ext [gen helper items ?extra]
  (let [cfg {: gen : helper : items}]
    (each [k v (pairs (or ?extra {}))]
      (tset cfg k v))
    cfg))

(fn world-a []
  {:alpha (ext :a :h1 ALPHA-A) :beta (ext :a :h1 BETA-A)})

(fn world-b []
  {:alpha (ext :b :h2 ALPHA-B) :beta (ext :b :h2 BETA-B)})

(fn subst [template owner gen]
  (pick-values 1 (-> template
                     (string.gsub :OWNER owner)
                     (string.gsub :GEN gen))))

(fn call-or-error [f ...]
  (let [(ok? v) (pcall f ...)]
    (if ok? v (.. "ERR:" (tostring v)))))

(fn sorted-by-first [rows]
  (table.sort rows
              (fn [a b]
                (< (tostring (. a 1)) (tostring (. b 1)))))
  rows)

(fn live-subscribers []
  "Owners per subscribed event, exactly as events.list reports them."
  (let [events (require :fen.core.extensions.events)
        out {}]
    (each [name entries (pairs (events.list))]
      (tset out name (icollect [_ e (ipairs entries)]
                       e.owner)))
    out))

(fn emit-trace [event-type]
  (let [events (require :fen.core.extensions.events)
        ev {:type event-type :trace []}]
    (events.emit ev)
    ev.trace))

(fn observe []
  "Every registry view by value, with each registered callable invoked."
  (let [tool-registry (require :fen.core.extensions.register.tool)
        prompt-registry (require :fen.core.extensions.register.prompt)
        register (require :fen.core.extensions.register)
        contrib (require :fen.core.extensions.contrib)]
    {:commands (sorted-by-first (icollect [name rec (pairs ext-state.commands-extra)]
                                  [name
                                   rec.__owner
                                   rec.description
                                   (call-or-error rec.handler :x)]))
     :tools (icollect [_ t (ipairs (tool-registry.merged []))]
              [t.name t.__owner t.description (call-or-error t.execute {})])
     :status (icollect [_ rec (ipairs ext-state.status-extra)]
               [rec.name rec.__owner (call-or-error rec.render)])
     :panels (icollect [_ rec (ipairs ext-state.panel-extra)]
               [rec.name rec.__owner (?. (rec.render) 1 :text) (rec.height)])
     :controls (icollect [_ rec (ipairs ext-state.controls-extra)]
                 [rec.name rec.__owner rec.description (?. rec.keys 1)])
     :hooks (icollect [_ entry (ipairs ext-state.hooks.before-tool)]
              [entry.__owner (call-or-error entry.fn {})])
     :input (icollect [_ rec (ipairs ext-state.input-handlers)]
              [rec.name rec.__owner (?. (rec.handle :in {}) :input)])
     :introspect (register.collect-introspection)
     :actions (icollect [_ rec (ipairs ext-state.actions-extra)]
                [rec.name
                 rec.__owner
                 rec.description
                 (?. (rec.invoke {} {}) :value)])
     :prompt (prompt-registry.render)
     :events (emit-trace :probe-ev)
     :events-old (emit-trace :probe-old)
     :subscribers (live-subscribers)
     :owners (contrib.owners)}))

(fn statuses []
  (collect [name rec (pairs ext-state.extensions)]
    (values name rec.status)))

(fn mentions-gen? [obs gen]
  "True when any string in obs carries generation `gen` in an output path."
  (let [needle (.. "/" gen "/")]
    (fn walk [v]
      (if (= (type v) :table)
          (accumulate [hit? false _ x (pairs v)]
            (or hit? (walk x)))
          (and (= (type v) :string) (not= nil (v:find needle 1 true)))))

    (walk obs)))

(describe "extension owner registrations: reload vs fresh start"
          (fn []
            (var seq 0)
            (var ctx nil)

            (fn mod [suffix]
              (.. ctx.prefix "." suffix))

            (fn file-for [suffix]
              (.. ctx.root "/" ctx.prefix "/" suffix ".fnl"))

            (fn module-file [modname]
              (let [prefix (.. ctx.prefix ".")]
                (when (= prefix (modname:sub 1 (length prefix)))
                  (file-for (modname:sub (+ 1 (length prefix)))))))

            (fn entry-source [owner cfg]
              (if cfg.broken-entry?
                  (.. "(local helper (require :" (mod (.. owner :_helper))
                      "))\n{:register (fn [api]\n")
                  (let [lines [(.. "(local helper (require :"
                                   (mod (.. owner :_helper)) "))")
                               "{:register (fn [api]"]]
                    (each [_ item (ipairs cfg.items)]
                      (table.insert lines
                                    (.. "  "
                                        (subst (. FORMS item) owner cfg.gen))))
                    (table.insert lines "  nil)}")
                    (table.concat lines "\n"))))

            (fn helper-source [cfg]
              (if cfg.broken-helper?
                  (.. "{:tag (fn [] \"" cfg.helper "\")\n")
                  (.. "{:tag (fn [] \"" cfg.helper "\")}\n")))

            (fn write-world! [world]
              (each [owner cfg (pairs world)]
                (h.write-file (file-for (.. owner :_helper))
                              (helper-source cfg))
                (h.write-file (file-for owner) (entry-source owner cfg))))

            (fn all-modules []
              (let [out []]
                (each [_ owner (ipairs [:alpha :beta :gamma])]
                  (table.insert out (mod (.. owner :_helper)))
                  (table.insert out (mod owner)))
                out))

            (fn clear-modules! []
              (each [_ m (ipairs (all-modules))]
                (tset package.loaded m nil)))

            (fn discovered-specs []
              ;; Fresh tables per pass, like a real enumeration.
              (icollect [_ owner (ipairs ctx.order)]
                {:name owner
                 :dir (.. ctx.root "/" owner)
                 :source :user
                 :manifest {:name owner
                            :enabled-by-default true
                            :entry-module (mod owner)
                            :reload-modules [(mod (.. owner :_helper))
                                             (mod owner)]
                            :reload-exclude (if (. ctx.exclude-helper owner)
                                                [(mod (.. owner :_helper))]
                                                [])}}))

            (fn load-opts [?reload?]
              {:interactive? false :reload? ?reload?})

            (fn fresh-start! []
              (test-api.reset!)
              (clear-modules!)
              (set ext-state.reload-fingerprints {})
              (ctx.loader.load! {:extension-paths []} (load-opts false)))

            (fn reload-pass! []
              (ctx.loader.load! {:extension-paths []} (load-opts true)))

            (fn summary-status [summary name]
              (accumulate [found nil _ item (ipairs summary.extensions)]
                (or found (when (= item.name name) item.status))))

            (fn fresh-observation [world]
              "The oracle: a fresh start of exactly these sources."
              (write-world! world)
              (fresh-start!)
              {:obs (observe) :statuses (statuses)})

            (fn boot! [world]
              (write-world! world)
              (fresh-start!))

            (before_each (fn []
                           (set seq (+ seq 1))
                           (let [root (h.make-tmpdir)
                                 snapshot (h.package-loaded-snapshot SWAPPED-MODULES)]
                             (set ctx
                                  {: root
                                   : snapshot
                                   :prefix (.. :fen_regreload_ seq)
                                   :order [:alpha :beta]
                                   :settings {}
                                   :exclude-helper {}
                                   :fennel-path fennel.path
                                   :fingerprints ext-state.reload-fingerprints})
                             (set fennel.path (.. root "/?.fnl;" fennel.path))
                             (h.stub-log-fallback! (fn [_] nil))
                             (h.stub-discover-enumeration! {:enumerate (fn [_
                                                                            _]
                                                                         (discovered-specs))})
                             (tset package.loaded :fen.core.settings
                                   {:load (fn [] {:extensions ctx.settings})})
                             ;; Fresh reload module, then patch the checksum table
                             ;; it captured so fixture modules fingerprint their
                             ;; real temporary files.
                             (h.reload-module :fen.core.extensions.loader.reload)
                             (let [checksum (require :fen.util.checksum)
                                   original checksum.module-fingerprint]
                               (set ctx.checksum checksum)
                               (set ctx.fingerprint original)
                               (set checksum.module-fingerprint
                                    (fn [modname]
                                      (let [file (module-file modname)]
                                        (if file
                                            (checksum.file-fingerprint file)
                                            (original modname))))))
                             (set ctx.loader
                                  (h.reload-module :fen.core.extensions.loader)))))
            (after_each (fn []
                          (clear-modules!)
                          (test-api.reset!)
                          (set ctx.checksum.module-fingerprint ctx.fingerprint)
                          (set fennel.path ctx.fennel-path)
                          (set ext-state.reload-fingerprints ctx.fingerprints)
                          (h.restore-log-fallback!)
                          (h.restore-discover-enumeration!)
                          (h.restore-package-loaded! ctx.snapshot)
                          (h.rmtree ctx.root)
                          (set ctx nil)))
            (it "fixtures discriminate: fresh A and fresh B differ in every projected view"
                (fn []
                  ;; Negative control for the oracle: if a reload served any A
                  ;; registration or callable, the view comparison would see it.
                  (let [a (fresh-observation (world-a))
                        b (fresh-observation (world-b))]
                    (each [view value (pairs a.obs)]
                      (when (not= view :owners)
                        (assert.are_not.same value (. b.obs view)
                                             (.. view
                                                 " must change between A and B"))))
                    (assert.is_true (mentions-gen? a.obs :a))
                    (assert.is_false (mentions-gen? a.obs :b))
                    (assert.is_true (mentions-gen? b.obs :b))
                    (assert.is_false (mentions-gen? b.obs :a))
                    ;; The /shared winner flips: beta shadows alpha in A only.
                    (assert.are.same [:shared :beta :a "shared/beta/a"]
                                     (. (icollect [_ row (ipairs a.obs.commands)]
                                          (when (= (. row 1) :shared) row))
                                        1))
                    (assert.are.same [:shared :alpha :b "shared/alpha/b"]
                                     (. (icollect [_ row (ipairs b.obs.commands)]
                                          (when (= (. row 1) :shared) row))
                                        1)))))
            (it "an unchanged reload pass, A to B, and back to A each equal a fresh start"
                (fn []
                  (let [fresh-a (fresh-observation (world-a))
                        fresh-b (fresh-observation (world-b))]
                    (boot! (world-a))
                    (assert.are.same fresh-a.obs (observe))
                    (let [alpha-entry (. package.loaded (mod :alpha))
                          cmd-record (. ext-state.commands-extra :alpha-cmd)
                          summary (reload-pass!)]
                      ;; Nothing changed on disk: no module re-runs, but every
                      ;; owner re-registers into a fresh staged set.
                      (assert.are.equal 0 summary.changed)
                      (assert.is_true (rawequal alpha-entry
                                                (. package.loaded (mod :alpha))))
                      (assert.is_false (rawequal cmd-record
                                                 (. ext-state.commands-extra
                                                    :alpha-cmd)))
                      (assert.are.same fresh-a.obs (observe)))
                    (write-world! (world-b))
                    (let [alpha-entry (. package.loaded (mod :alpha))
                          summary (reload-pass!)
                          obs (observe)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are.equal 2 summary.changed)
                      (assert.is_true (rawequal alpha-entry
                                                (. package.loaded (mod :alpha)))
                                      "entry table identity survives the reload")
                      (assert.are.same fresh-b.obs obs)
                      (assert.are.same fresh-b.statuses (statuses))
                      (assert.is_false (mentions-gen? obs :a)
                                       "no A registration or callable survives")
                      ;; Removals are absent, not merely empty-valued.
                      (assert.is_nil (. ext-state.commands-extra :alpha-extra-a))
                      (assert.are.same [] obs.panels)
                      (assert.are.same [] obs.events-old))
                    (write-world! (world-a))
                    (reload-pass!)
                    (assert.are.same fresh-a.obs (observe))
                    (assert.are.same fresh-a.statuses (statuses)))))
            (it "reload-extension! of one changed owner equals a fresh start and keeps fold order"
                (fn []
                  (let [target {:alpha (ext :b :h2 ALPHA-B)
                                :beta (ext :a :h1 BETA-A)}
                        fresh (fresh-observation target)]
                    (boot! (world-a))
                    (write-world! target)
                    (let [(ok? err) (ctx.loader.reload-extension! :alpha)]
                      (assert.is_true ok? (tostring err)))
                    (assert.are.same fresh.obs (observe))
                    (assert.are.same [:alpha :beta] (. (observe) :owners))
                    ;; beta (rank 2) still shadows alpha's /shared.
                    (assert.are.equal :beta
                                      (?. ext-state.commands-extra :shared
                                          :__owner)))))
            (it "a register failure after partial staging rolls back to A exactly, then a fixed retry equals fresh B"
                (fn []
                  (let [rolled-back (fresh-observation {:alpha (ext :a :h1
                                                                    ALPHA-A)
                                                        :beta (ext :b :h2
                                                                   BETA-B)})
                        fresh-b (fresh-observation {:alpha (ext :b :h1 ALPHA-B)
                                                    :beta (ext :b :h2 BETA-B)})]
                    (boot! (world-a))
                    ;; Helper unchanged here; the changed-helper test below
                    ;; covers module rollback.
                    (write-world! {:alpha (ext :b :h1 ALPHA-B-BOOM)
                                   :beta (ext :b :h2 BETA-B)})
                    (let [summary (reload-pass!)
                          obs (observe)]
                      (assert.are.equal :error (summary-status summary :alpha))
                      (assert.are.equal :loaded (summary-status summary :beta)
                                        "the pass continues past the failure")
                      (assert.are.equal :stale
                                        (?. ext-state.extensions :alpha :status))
                      (assert.is_not_nil (string.find (tostring (?. ext-state.extensions
                                                                    :alpha
                                                                    :error))
                                                      "alpha b register boom" 1
                                                      true))
                      ;; No staged B entry leaks; every A entry is back and serves A.
                      (assert.is_nil (. ext-state.commands-extra :alpha-extra-b))
                      (assert.are.same rolled-back.obs obs)
                      (assert.is_nil (string.find (tostring obs.prompt) "dyn/"
                                                  1 true)))
                    ;; Retry with the source unchanged: still failing, still A.
                    (let [summary (reload-pass!)]
                      (assert.are.equal :error (summary-status summary :alpha))
                      (assert.are.same rolled-back.obs (observe)))
                    (write-world! {:alpha (ext :b :h1 ALPHA-B)
                                   :beta (ext :b :h2 BETA-B)})
                    (let [summary (reload-pass!)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are.same fresh-b.obs (observe))
                      (assert.are.same fresh-b.statuses (statuses))))))
            (it "a helper compile failure stages nothing, retries while broken, and a fix equals fresh B"
                (fn []
                  (let [fresh-a (fresh-observation (world-a))
                        fresh-b (fresh-observation (world-b))]
                    (boot! (world-a))
                    (write-world! {:alpha (ext :b :h2 ALPHA-B
                                               {:broken-helper? true})
                                   :beta (ext :a :h1 BETA-A)})
                    (for [_ 1 2]
                      (let [summary (reload-pass!)]
                        (assert.are.equal :error
                                          (summary-status summary :alpha))
                        (assert.are.equal :stale
                                          (?. ext-state.extensions :alpha
                                              :status))
                        ;; The helper failed first, so the old helper and
                        ;; entry tables are intact: A behaves exactly as A.
                        (assert.are.same fresh-a.obs (observe))))
                    (write-world! (world-b))
                    (let [summary (reload-pass!)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are.same fresh-b.obs (observe))
                      (assert.are.same fresh-b.statuses (statuses))))))
            (it "an entry compile failure after a helper reload restores A's modules, then a fix equals fresh B"
                (fn []
                  ;; The helper reloads in place before the entry fails; the
                  ;; rollback puts back its A contents, so the A registrations
                  ;; never run over the B helper (model.qnt regMatchesModule).
                  (let [fresh-a (fresh-observation (world-a))
                        mixed (fresh-observation {:alpha (ext :a :h2 ALPHA-A)
                                                  :beta (ext :a :h1 BETA-A)})
                        fresh-b (fresh-observation {:alpha (ext :b :h2 ALPHA-B)
                                                    :beta (ext :a :h1 BETA-A)})]
                    (assert.are_not.same fresh-a.obs mixed.obs
                                         "the oracle sees a mixed helper")
                    (boot! (world-a))
                    (let [helper (. package.loaded (mod :alpha_helper))
                          entry (. package.loaded (mod :alpha))]
                      (write-world! {:alpha (ext :b :h2 ALPHA-B
                                                 {:broken-entry? true})
                                     :beta (ext :a :h1 BETA-A)})
                      (for [_ 1 2]
                        (let [summary (reload-pass!)]
                          (assert.are.equal :error
                                            (summary-status summary :alpha))
                          (assert.are.equal :stale
                                            (?. ext-state.extensions :alpha
                                                :status))
                          (assert.is_true (rawequal helper
                                                    (. package.loaded
                                                       (mod :alpha_helper))))
                          (assert.is_true (rawequal entry
                                                    (. package.loaded
                                                       (mod :alpha))))
                          (assert.are.equal :h1 (helper.tag))
                          (assert.are.same fresh-a.obs (observe)))))
                    ;; Fixing the entry converges on fresh B.
                    (write-world! {:alpha (ext :b :h2 ALPHA-B)
                                   :beta (ext :a :h1 BETA-A)})
                    (let [summary (reload-pass!)]
                      (assert.are.equal 0 summary.failed))
                    (assert.are.same fresh-b.obs (observe))
                    (assert.are.same fresh-b.statuses (statuses)))))
            (it "a register failure after a helper reload restores A's modules, then a fixed retry equals fresh B"
                (fn []
                  (let [fresh-a (fresh-observation (world-a))
                        fresh-b (fresh-observation {:alpha (ext :b :h2 ALPHA-B)
                                                    :beta (ext :a :h1 BETA-A)})]
                    (boot! (world-a))
                    (let [fps ext-state.reload-fingerprints
                          helper (. package.loaded (mod :alpha_helper))
                          entry (. package.loaded (mod :alpha))
                          helper-key (.. "module:" (mod :alpha_helper))
                          entry-key (.. "module:" (mod :alpha))
                          helper-fp (. fps helper-key)
                          entry-fp (. fps entry-key)]
                      (write-world! {:alpha (ext :b :h2 ALPHA-B-BOOM)
                                     :beta (ext :a :h1 BETA-A)})
                      (for [_ 1 2]
                        (let [summary (reload-pass!)]
                          (assert.are.equal :error
                                            (summary-status summary :alpha))
                          (assert.are.equal :stale
                                            (?. ext-state.extensions :alpha
                                                :status))
                          (assert.is_true (rawequal helper
                                                    (. package.loaded
                                                       (mod :alpha_helper))))
                          (assert.is_true (rawequal entry
                                                    (. package.loaded
                                                       (mod :alpha))))
                          (assert.are.equal :h1 (helper.tag))
                          ;; The A baselines are back, so the retry re-runs both.
                          (assert.are.equal helper-fp (. fps helper-key))
                          (assert.are.equal entry-fp (. fps entry-key))
                          (assert.are.same fresh-a.obs (observe)))))
                    (write-world! {:alpha (ext :b :h2 ALPHA-B)
                                   :beta (ext :a :h1 BETA-A)})
                    (let [summary (reload-pass!)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are.same [(mod :alpha_helper) (mod :alpha)]
                                       (accumulate [found nil _ item (ipairs summary.extensions)]
                                         (or found
                                             (when (= item.name :alpha)
                                               item.changed-modules)))))
                    (assert.are.same fresh-b.obs (observe))
                    (assert.are.same fresh-b.statuses (statuses)))))
            (it "a forced reload swaps modules in place, and a forced failure keeps the entry"
                (fn []
                  (let [fresh-a (fresh-observation (world-a))
                        fresh-b (fresh-observation {:alpha (ext :b :h2 ALPHA-B)
                                                    :beta (ext :a :h1 BETA-A)})
                        force-pass! #(ctx.loader.load! {:extension-paths []}
                                                       {:interactive? false
                                                        :reload? true
                                                        :force? true})]
                    (boot! (world-a))
                    (let [helper (. package.loaded (mod :alpha_helper))
                          entry (. package.loaded (mod :alpha))]
                      ;; Before, a forced pass dropped the entry up front, so a
                      ;; module failure left no entry loaded at all.
                      (write-world! {:alpha (ext :b :h2 ALPHA-B
                                                 {:broken-entry? true})
                                     :beta (ext :a :h1 BETA-A)})
                      (let [summary (force-pass!)]
                        (assert.are.equal :error
                                          (summary-status summary :alpha))
                        (assert.is_true (rawequal entry
                                                  (. package.loaded
                                                     (mod :alpha))))
                        (assert.is_true (rawequal helper
                                                  (. package.loaded
                                                     (mod :alpha_helper))))
                        (assert.are.same fresh-a.obs (observe)))
                      (write-world! {:alpha (ext :b :h2 ALPHA-B)
                                     :beta (ext :a :h1 BETA-A)})
                      (let [summary (force-pass!)]
                        (assert.are.equal 0 summary.failed)
                        (assert.is_true (rawequal entry
                                                  (. package.loaded
                                                     (mod :alpha)))
                                        "a forced reload keeps entry identity")
                        (assert.is_true (rawequal helper
                                                  (. package.loaded
                                                     (mod :alpha_helper))))
                        (assert.are.same fresh-b.obs (observe)))))))
            (it "after recovery a failed reload restores modules but not the cleared registrations; a retry converges"
                (fn []
                  (let [recovery (require :fen.core.runtime_recovery)
                        target {:alpha (ext :b :h2 ALPHA-B)
                                :beta (ext :a :h1 BETA-A)}
                        fresh-b (fresh-observation target)
                        recover-pass! (fn []
                                        (recovery.recover! :registries)
                                        (ctx.loader.load! {:extension-paths []}
                                                          {:interactive? false
                                                           :reload? true
                                                           :force? true}))]
                    (boot! (world-a))
                    (let [helper (. package.loaded (mod :alpha_helper))
                          entry (. package.loaded (mod :alpha))]
                      (write-world! {:alpha (ext :b :h2 ALPHA-B-BOOM)
                                     :beta (ext :a :h1 BETA-A)})
                      (let [summary (recover-pass!)
                            obs (observe)]
                        (assert.are.equal :error
                                          (summary-status summary :alpha))
                        (assert.are.equal :loaded
                                          (summary-status summary :beta))
                        ;; No previous set survived recovery, so nothing is
                        ;; restored: alpha is :error, not :stale.
                        (assert.are.equal :error
                                          (?. ext-state.extensions :alpha
                                              :status))
                        (assert.are.same [:beta] obs.owners)
                        (assert.is_nil (. ext-state.commands-extra :alpha-cmd))
                        (assert.is_false (mentions-gen? obs :b))
                        (assert.is_true (rawequal entry
                                                  (. package.loaded
                                                     (mod :alpha))))
                        (assert.is_true (rawequal helper
                                                  (. package.loaded
                                                     (mod :alpha_helper))))
                        (assert.are.equal :h1 (helper.tag)))
                      ;; No baseline survived either, yet an ordinary reload
                      ;; still retries the restored modules.
                      (let [summary (reload-pass!)]
                        (assert.are.equal :error
                                          (summary-status summary :alpha))
                        (assert.are.equal :h1 (helper.tag)))
                      (write-world! target)
                      (let [summary (reload-pass!)]
                        (assert.are.equal 0 summary.failed)
                        (assert.are.equal :h2 (helper.tag))
                        (assert.is_true (rawequal entry
                                                  (. package.loaded
                                                     (mod :alpha))))
                        (assert.are.same fresh-b.obs (observe))
                        (assert.are.same fresh-b.statuses (statuses)))))))
            (it "an unchanged owner skips the module pass; a changed one runs it"
                (fn []
                  (let [reload-mod (require :fen.core.extensions.loader.reload)
                        original reload-mod.clear-reload-modules!
                        calls []]
                    (set reload-mod.clear-reload-modules!
                         (fn [manifest ...]
                           (table.insert calls manifest.name)
                           (original manifest ...)))
                    (finally (fn []
                               (set reload-mod.clear-reload-modules! original)))
                    (boot! (world-a))
                    (reload-pass!)
                    (assert.are.same [] calls)
                    (write-world! {:alpha (ext :b :h2 ALPHA-B)})
                    (reload-pass!)
                    (assert.are.same [:alpha] calls))))
            (it "an entry edited after the pass observed it keeps the retry fingerprint after its register fn"
                (fn []
                  (let [reload-mod (require :fen.core.extensions.loader.reload)
                        entry-key (.. "module:" (mod :alpha))
                        world-b {:alpha (ext :b :h2 ALPHA-B)
                                 :beta (ext :a :h1 BETA-A)}]
                    (boot! (world-a))
                    (write-world! world-b)
                    ;; The pass observed B; once the helper reloads, the entry
                    ;; changes again before it runs.
                    (ctx.loader.load! {:extension-paths []}
                                      {:interactive? false
                                       :reload? true
                                       :yield (fn [p]
                                                (when (and (= p.phase
                                                              :extension-module)
                                                           (= p.module
                                                              (mod :alpha_helper)))
                                                  (h.write-file (file-for :alpha)
                                                                (entry-source :alpha
                                                                              (ext :c
                                                                                   :h2
                                                                                   ALPHA-B)))))})
                    (assert.are.equal reload-mod.RETRY-FINGERPRINT
                                      (. ext-state.reload-fingerprints
                                         entry-key))
                    ;; Back to the observed B: the entry, which ran C, re-runs.
                    (write-world! world-b)
                    (let [summary (reload-pass!)]
                      (assert.are.same [(mod :alpha)]
                                       (accumulate [found nil _ item (ipairs summary.extensions)]
                                         (or found
                                             (when (= item.name :alpha)
                                               item.changed-modules))))))))
            (it "negative control: a reload-excluded helper stays stale and the oracle detects it"
                (fn []
                  (let [fresh-b (fresh-observation (world-b))]
                    (set ctx.exclude-helper.alpha true)
                    (boot! (world-a))
                    (write-world! (world-b))
                    (let [summary (reload-pass!)
                          obs (observe)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are_not.same fresh-b.obs obs)
                      ;; Only helper-derived outputs differ: registrations are B.
                      (assert.are.same fresh-b.obs.status obs.status)
                      (assert.are.same fresh-b.obs.actions obs.actions)
                      (assert.is_not_nil (string.find (tostring obs.prompt)
                                                      "dyn/alpha/b/h1" 1 true))))))
            (it "removing an event's last subscriber drops it from events.list, as a fresh start does"
                (fn []
                  ;; The live bus bucket survives (an in-progress emit checks
                  ;; membership on it); events.list must not project it.
                  (let [events (require :fen.core.extensions.events)
                        fresh-b (fresh-observation (world-b))]
                    (assert.is_nil (. (events.list) :probe-old))
                    (boot! (world-a))
                    (assert.are.same [{:owner :alpha}]
                                     (. (events.list) :probe-old))
                    (write-world! (world-b))
                    (reload-pass!)
                    (assert.is_not_nil (. ext-state.handlers :probe-old)
                                       "the live bucket is retained")
                    (assert.are.equal 0
                                      (length (. ext-state.handlers :probe-old)))
                    (assert.is_nil (. (events.list) :probe-old))
                    (assert.are.same fresh-b.obs.subscribers
                                     (. (observe) :subscribers)))))
            (it "an owner first loaded later folds in its discovery slot, equal to a fresh start"
                (fn []
                  ;; The loader reserves discovery-order ranks before loading,
                  ;; so a later enable (settings) or a scoped pass (only-names)
                  ;; places gamma between alpha and beta, as a fresh start does.
                  (set ctx.order [:alpha :gamma :beta])
                  (let [world {:alpha (ext :a :h1 [:prompt])
                               :gamma (ext :a :h1 [:shared :prompt])
                               :beta (ext :a :h1 [:shared :prompt])}
                        fresh (fresh-observation world)
                        expect-prompt "prompt/alpha/a\n\nprompt/gamma/a\n\nprompt/beta/a"]
                    (assert.are.same [:alpha :gamma :beta] fresh.obs.owners)
                    (assert.are.equal expect-prompt fresh.obs.prompt)
                    (assert.are.equal :beta
                                      (?. ext-state.commands-extra :shared
                                          :__owner)
                                      "beta, discovered last, wins /shared")
                    ;; Later enable through settings on a reload pass.
                    (set ctx.settings {:gamma {:enabled false}})
                    (boot! world)
                    (assert.are.equal :disabled
                                      (?. ext-state.extensions :gamma :status))
                    (assert.are.same [:alpha :beta] (. (observe) :owners))
                    (set ctx.settings {})
                    (let [summary (reload-pass!)
                          obs (observe)]
                      (assert.are.equal 0 summary.failed)
                      (assert.are.same fresh.obs obs)
                      (assert.are.same fresh.statuses (statuses))
                      (assert.are.equal expect-prompt obs.prompt)
                      (assert.are.equal :beta
                                        (?. ext-state.commands-extra :shared
                                            :__owner)))
                    ;; Disable and re-enable: the rank is kept, not reassigned.
                    (set ctx.settings {:gamma {:enabled false}})
                    (reload-pass!)
                    (assert.are.same [:alpha :beta] (. (observe) :owners))
                    (set ctx.settings {})
                    (reload-pass!)
                    (assert.are.same fresh.obs (observe))
                    ;; A scoped first load: skip gamma, then load only gamma.
                    (test-api.reset!)
                    (clear-modules!)
                    (set ext-state.reload-fingerprints {})
                    (ctx.loader.load! {:extension-paths []}
                                      {:interactive? false
                                       :skip-names {:gamma true}})
                    (assert.are.same [:alpha :beta] (. (observe) :owners))
                    (ctx.loader.load! {:extension-paths []}
                                      {:interactive? false
                                       :reload? true
                                       :only-names {:gamma true}})
                    (assert.are.same fresh.obs (observe))
                    (assert.are.same fresh.statuses (statuses)))))
            (it "a repeated register failure keeps the first :stale-since, like a module failure"
                (fn []
                  ;; Each clock read returns a later time, so any re-stamp of
                  ;; :stale-since during a failure streak is visible.
                  (let [clock (require :fen.util.clock)
                        original clock.now-s]
                    (var now 1000)
                    (set clock.now-s
                         (fn []
                           (set now (+ now 1))
                           now))
                    (finally (fn []
                               (set clock.now-s original)))
                    (boot! (world-a))
                    (assert.is_nil (?. ext-state.extensions :alpha :stale-since))
                    (write-world! {:alpha (ext :b :h1 ALPHA-B-BOOM)
                                   :beta (ext :a :h1 BETA-A)})
                    (reload-pass!)
                    (assert.are.equal :stale
                                      (?. ext-state.extensions :alpha :status))
                    (let [first-stale (?. ext-state.extensions :alpha
                                          :stale-since)]
                      (assert.is_number first-stale)
                      ;; Register failure, unchanged source: keeps the first time.
                      (reload-pass!)
                      (assert.are.equal :stale
                                        (?. ext-state.extensions :alpha :status))
                      (assert.is_not_nil (string.find (tostring (?. ext-state.extensions
                                                                    :alpha
                                                                    :error))
                                                      "alpha b register boom" 1
                                                      true))
                      (assert.are.equal first-stale
                                        (?. ext-state.extensions :alpha
                                            :stale-since))
                      ;; Module failure next: same streak, same time.
                      (write-world! {:alpha (ext :b :h2 ALPHA-B
                                                 {:broken-helper? true})
                                     :beta (ext :a :h1 BETA-A)})
                      (reload-pass!)
                      (assert.are.equal :stale
                                        (?. ext-state.extensions :alpha :status))
                      (assert.are.equal first-stale
                                        (?. ext-state.extensions :alpha
                                            :stale-since))
                      ;; Back to a register failure after the module failure.
                      (write-world! {:alpha (ext :b :h2 ALPHA-B-BOOM)
                                     :beta (ext :a :h1 BETA-A)})
                      (reload-pass!)
                      (assert.are.equal :stale
                                        (?. ext-state.extensions :alpha :status))
                      (assert.are.equal first-stale
                                        (?. ext-state.extensions :alpha
                                            :stale-since))
                      ;; A successful load ends the streak.
                      (write-world! (world-b))
                      (reload-pass!)
                      (assert.are.equal :loaded
                                        (?. ext-state.extensions :alpha :status))
                      (assert.is_nil (?. ext-state.extensions :alpha
                                         :stale-since))
                      ;; A new failure starts a new streak with a later time.
                      (write-world! {:alpha (ext :c :h2 ALPHA-B-BOOM)
                                     :beta (ext :b :h2 BETA-B)})
                      (reload-pass!)
                      (let [second-stale (?. ext-state.extensions :alpha
                                             :stale-since)]
                        (assert.is_number second-stale)
                        (assert.is_true (> second-stale first-stale)))))))))

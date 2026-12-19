(local state (require :fen.core.extensions.state))
(local test-api (require :fen.testing.api))
(local contrib (require :fen.core.extensions.contrib))
(local recovery (require :fen.core.runtime_recovery))

;; One record per contrib view, keyed where the view is a dict or bus.
(local VIEW-KEYS {:tools false
                  :commands :cmd
                  :controls false
                  :status false
                  :panels false
                  :hooks false
                  :input-handlers false
                  :presenters false
                  :introspectors false
                  :actions false
                  :providers :provider
                  :auth-backends :auth
                  :session-backends :backend
                  :prompt-fragments false
                  :handlers :probe-ev})

(fn add-everywhere! [owner]
  (each [view key (pairs VIEW-KEYS)]
    (contrib.add! owner view (if key key nil) {:name (.. owner "-" view)})))

(fn owned-records [owner]
  "Every record tagged with owner anywhere in extension state, at most two
   tables deep (views, buckets of the bus, nested hook containers)."
  (let [found []
        seen {}]
    (fn walk [t path depth]
      (when (and (= (type t) :table) (not (. seen t)))
        (tset seen t true)
        (if (= t.__owner owner)
            (table.insert found path)
            (when (< depth 3)
              (each [k v (pairs t)]
                (walk v (.. path "." (tostring k)) (+ depth 1)))))))

    (each [k v (pairs state)]
      ;; The contribution store holds records by design; it is checked via
      ;; contrib.owners.
      (when (not= k :contributions)
        (walk v (tostring k) 1)))
    found))

(fn write-file! [path text]
  (with-open [f (assert (io.open path :w))]
    (f:write text)))

(describe "fen.core.runtime_recovery"
          (fn []
            (before_each (fn [] (test-api.reset!)))
            (after_each (fn [] (test-api.reset!)))
            (it "resets only explicitly declared registry buckets"
                (fn []
                  (let [ui state.ui
                        logs [{:msg "keep"}]
                        errors [{:error "keep"}]
                        overlay {:worktree "/trusted"}
                        runtime {:version "test"}
                        info {:id :session}
                        handle {:id :handle}]
                    (table.insert state.tools-extra {:name :tool})
                    (tset state.commands-extra :command {:name :command})
                    (tset state.handlers :event [{:fn (fn [] nil)}])
                    (tset state.extensions :example {:status :loaded})
                    (tset state.reload-fingerprints :module "fingerprint")
                    (set state.session.active-name :jsonl)
                    (set state.session.backend {:name :old})
                    (set state.session.info info)
                    (set state.session.handle handle)
                    (set state.ui.slot {:notify (fn [] nil)})
                    (set state.logs logs)
                    (set state.errors errors)
                    (set state.dev-overlay overlay)
                    (set state.runtime-info runtime)
                    (let [(result err) (recovery.recover! :registries)]
                      (assert.is_nil err)
                      (assert.are.equal :registries result.scope)
                      (assert.is_true (> (length result.buckets) 0))
                      (assert.are.equal 0 (length state.tools-extra))
                      (assert.is_nil (. state.commands-extra :command))
                      (assert.is_nil (. state.handlers :event))
                      (assert.is_nil (. state.extensions :example))
                      (assert.is_nil (. state.reload-fingerprints :module))
                      (assert.are.equal :jsonl state.session.active-name)
                      (assert.is_nil state.session.backend)
                      (assert.are.equal info state.session.info)
                      (assert.are.equal handle state.session.handle)
                      (assert.are.equal ui state.ui)
                      (assert.is_nil state.ui.slot)
                      (assert.are.equal logs state.logs)
                      (assert.are.equal errors state.errors)
                      (assert.are.equal overlay state.dev-overlay)
                      (assert.are.equal runtime state.runtime-info)))))
            (it "forgets every owner's contributions so no view re-serves them"
                (fn []
                  (let [views {:handlers state.handlers
                               :tools state.tools-extra
                               :commands state.commands-extra
                               :actions state.actions-extra
                               :hooks state.hooks
                               :before-tool state.hooks.before-tool
                               :providers state.providers}]
                    (add-everywhere! :old)
                    (contrib.add! nil :handlers :probe-ev {:name :anon})
                    (assert.is_true (> (length (owned-records :old)) 0))
                    (assert.is_table (recovery.recover! :registries))
                    (assert.are.same [] (owned-records :old))
                    (assert.are.same [] (contrib.owners))
                    ;; Rebuilding every view (another owner registering) must
                    ;; not bring back :old's or the anonymous records.
                    (add-everywhere! :new)
                    (assert.are.same [] (owned-records :old))
                    (assert.are.same [:new] (contrib.owners))
                    (assert.are.equal 1 (length (. state.handlers :probe-ev)))
                    (assert.are.equal :new
                                      (. state.handlers :probe-ev 1 :__owner))
                    ;; Persistent containers keep their identity.
                    (assert.are.equal views.handlers state.handlers)
                    (assert.are.equal views.tools state.tools-extra)
                    (assert.are.equal views.commands state.commands-extra)
                    (assert.are.equal views.actions state.actions-extra)
                    (assert.are.equal views.hooks state.hooks)
                    (assert.are.equal views.before-tool state.hooks.before-tool)
                    (assert.are.equal views.providers state.providers))))
            (it "clears the actions view and reports the contribution store"
                (fn []
                  (contrib.add! :old :actions nil {:name :act})
                  (assert.are.equal 1 (length state.actions-extra))
                  (let [result (recovery.recover! :registries)]
                    (assert.are.equal 0 (length state.actions-extra))
                    (var reported {})
                    (each [_ b (ipairs result.buckets)]
                      (tset reported b true))
                    (assert.is_true (. reported :actions-extra))
                    (assert.is_true (. reported :contributions))
                    (assert.is_true (. reported :hooks)))))
            (it "leaves a staged owner nothing to roll back to after recovery"
                (fn []
                  (contrib.add! :ext :commands :one {:name :one})
                  (recovery.recover! :registries)
                  (let [token (contrib.begin! :ext)]
                    (assert.is_nil token.old)
                    (contrib.add! :ext :commands :one {:name :one-v1})
                    (contrib.rollback! token))
                  (assert.is_nil (. state.commands-extra :one))
                  (assert.are.same [] (contrib.owners))))
            (it "records a failed re-register after recovery as an error, not stale pre-recovery registrations"
                (fn []
                  ;; RECOVERED-REGISTER-GAP (spec/core/reload/command_test.fnl)
                  ;; through the real loader: the register fn registers one
                  ;; command and then raises.
                  (let [loader (require :fen.core.extensions.loader)
                        dir (os.tmpname)
                        entry (.. dir ".lua")
                        name :recovery-probe
                        mode-key :__fen_runtime_recovery_test_mode
                        spec {: name
                              :dir dir
                              :entry-path entry
                              :manifest {: name}
                              :source :user}]
                    (write-file! entry
                                 (.. "return function(api)\n"
                                     "  local gen = _G." mode-key "\n"
                                     "  api.register('command', {name = 'recovery-probe-one', description = gen, handler = function() return gen end})\n"
                                     "  if gen == 'boom' then error('recovery probe boom') end\n"
                                     "  api.register('command', {name = 'recovery-probe-two', description = gen, handler = function() return gen end})\n"
                                     "end\n"))
                    (finally (fn []
                               (tset _G mode-key nil)
                               (os.remove entry)
                               (os.remove dir)))
                    (tset state.loaded-specs name spec)
                    (tset _G mode-key :v0)
                    (assert.is_true (loader.reload-extension! name))
                    (assert.are.equal :v0
                                      ((. state.commands-extra
                                          :recovery-probe-one :handler)))
                    (assert.is_truthy (. state.commands-extra
                                         :recovery-probe-two))
                    (recovery.recover! :registries)
                    (tset _G mode-key :boom)
                    (let [(ok? err) (loader.reload-extension! name)]
                      (assert.is_false ok?)
                      (assert.is_truthy (string.find (tostring err)
                                                     "recovery probe boom" 1
                                                     true)))
                    ;; model.qnt: the buckets stay cleared and the failure is
                    ;; recorded; nothing from before recovery returns.
                    (assert.is_nil (. state.commands-extra :recovery-probe-one))
                    (assert.is_nil (. state.commands-extra :recovery-probe-two))
                    (assert.are.equal :error (. state.extensions name :status))
                    (assert.are.same [] (owned-records name))
                    (assert.are.same [] (contrib.owners))
                    ;; A later rebuild by another owner does not resurrect it.
                    (contrib.add! :other :commands :other {:name :other})
                    (assert.is_nil (. state.commands-extra :recovery-probe-one))
                    ;; Fixing the entry converges on a fresh registration.
                    (tset _G mode-key :v1)
                    (assert.is_true (loader.reload-extension! name))
                    (assert.are.equal :v1
                                      ((. state.commands-extra
                                          :recovery-probe-one :handler)))
                    (assert.are.equal :loaded (. state.extensions name :status)))))
            (it "rejects unsupported blanket recovery"
                (fn []
                  (let [(result err) (recovery.recover! :everything)]
                    (assert.is_nil result)
                    (assert.are.equal "unsupported recovery scope" err))))))

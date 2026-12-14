(local h (require :fen.testing))
(local discovery (require :fen.script.discovery))
(local registry (require :fen.core.extensions.register))

(describe "fen.script.discovery"
          (fn []
            (after_each (fn []
                          (registry.unregister-by-owner :cli-discovery-test)))
            (it "exposes the documented live registry surfaces"
                (fn []
                  (assert.same [:commands
                                :tools
                                :providers
                                :models
                                :presenters
                                :session-backends
                                :extensions
                                :skills
                                :agents]
                               (discovery.kinds))))
            (it "provides named surfaces as the discovery bootstrap"
                (fn []
                  (let [surfaces (discovery.surfaces)]
                    (assert.are.equal :tools (. surfaces 2 :name))
                    (assert.are.equal "Agent tools available to a run."
                                      (. surfaces 2 :description)))))
            (it "returns an error for an unknown surface"
                (fn []
                  (let [(items err) (discovery.list :widgets {})]
                    (assert.is_nil items)
                    (assert.are.equal "unknown discovery surface: widgets" err))))
            (it "includes extension-contributed commands with ownership metadata"
                (fn []
                  (registry.register :command
                                     {:name :review-now
                                      :description "Review the current changes"
                                      :handler (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :commands {})]
                    (var found nil)
                    (each [_ item (ipairs items)]
                      (when (= item.name :review-now) (set found item)))
                    (assert.is_not_nil found)
                    (assert.are.equal :cli-discovery-test found.owner)
                    (assert.are.equal "Review the current changes"
                                      found.description))))
            (it "keeps JSON sentinels in registry metadata under the pure JSON backend"
                (fn []
                  ;; The pure backend's null/empty-array are functions; copy-data drops
                  ;; callbacks but must keep them (#694).
                  (let [pure-json ((. (require :fen.testing.json_backends)
                                      :load-json) :absent)
                        saved-json (. package.loaded :fen.util.json)
                        saved-discovery (. package.loaded :fen.script.discovery)]
                    (tset package.loaded :fen.util.json pure-json)
                    (tset package.loaded :fen.script.discovery nil)
                    (let [(ok? fresh) (pcall require :fen.script.discovery)]
                      (tset package.loaded :fen.util.json saved-json)
                      (tset package.loaded :fen.script.discovery
                            saved-discovery)
                      (assert ok? fresh)
                      (registry.register :tool
                                         {:name :null-meta
                                          :description "Has JSON sentinels"
                                          :parameters {:type :object
                                                       :properties {:x {:enum [:a
                                                                               pure-json.null]}}
                                                       :required pure-json.empty-array}
                                          :execute (fn [])}
                                         :cli-discovery-test)
                      (let [item (fresh.show :tools :null-meta {})]
                        (assert.is_nil item.execute)
                        (assert.are.equal pure-json.null
                                          (. item.parameters.properties.x.enum
                                             2))
                        (assert.are.equal pure-json.empty-array
                                          item.parameters.required))))))
            (it "uses secret-free provider introspection"
                (fn []
                  (registry.register :provider
                                     {:name :secret-provider
                                      :api :mock
                                      :api-key "do-not-print"
                                      :default-model :secret-model
                                      :models [:secret-model]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :providers
                                              {:provider :secret-provider})
                        provider (. items 1)]
                    (assert.are.equal :secret-provider provider.name)
                    (assert.are.equal :configured provider.auth.status)
                    (assert.is_nil provider.api-key))))
            (it "keeps provider readiness offline unless connectivity is explicitly checked"
                (fn []
                  (var calls 0)
                  (registry.register :provider
                                     {:name :probe-provider
                                      :api :mock
                                      :api-key "do-not-print"
                                      :default-model :probe
                                      :list-models (fn [_]
                                                     (set calls (+ calls 1))
                                                     [{:id :probe}])
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [offline (. (discovery.list :providers
                                                   {:provider :probe-provider})
                                   1)]
                    (assert.are.equal 0 calls)
                    (assert.is_true offline.registered)
                    (assert.is_true offline.configured)
                    (assert.are.equal :ready offline.readiness.status)
                    (assert.are.equal :not-checked offline.connectivity.status))
                  (let [checked (. (discovery.list :providers
                                                   {:provider :probe-provider
                                                    :check? true})
                                   1)]
                    (assert.are.equal 1 calls)
                    (assert.is_true checked.connectivity.checked)
                    (assert.is_true checked.connectivity.reachable)
                    (assert.are.equal :reachable checked.connectivity.status))))
            (it "returns stable secret-free connectivity failures"
                (fn []
                  (registry.register :provider
                                     {:name :failed-probe
                                      :api :mock
                                      :api-key "super-secret-token"
                                      :list-models (fn [_]
                                                     (error {:reason :authentication-failed
                                                             :detail "super-secret-token"}))
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [provider (. (discovery.list :providers
                                                    {:provider :failed-probe
                                                     :check? true})
                                    1)
                        rendered (discovery.render {:items [provider]} true)]
                    (assert.are.equal :unreachable provider.connectivity.status)
                    (assert.are.equal :authentication-failed
                                      provider.connectivity.reason)
                    (assert.is_nil (string.find rendered "super-secret-token" 1
                                                true)))))
            (it "renders connectivity results in plain output"
                (fn []
                  (registry.register :provider
                                     {:name :plain-probe
                                      :api :mock
                                      :api-key "configured"
                                      :list-models (fn [_] [{:id :model}])
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [provider (. (discovery.list :providers
                                                    {:provider :plain-probe
                                                     :check? true})
                                    1)
                        rendered (discovery.render {:items [provider]} false)]
                    (assert.is_truthy (string.find rendered
                                                   "connectivity=reachable" 1
                                                   true)))))
            (it "lists models with canonical provider-qualified ids"
                (fn []
                  (registry.register :provider
                                     {:name :catalog-provider
                                      :api :mock
                                      :default-model :alpha
                                      :models [:alpha :beta]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :models
                                              {:provider :catalog-provider})]
                    (assert.are.equal 2 (length items))
                    (assert.are.equal "catalog-provider/alpha"
                                      (tostring (. items 1 :canonical-id)))
                    (assert.is_true (. items 1 :default?)))))
            (it "merges every available provider's catalog"
                (fn []
                  (registry.register :provider
                                     {:name :ready-provider
                                      :api :mock
                                      :default-model :alpha
                                      :models [:alpha :beta]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (registry.register :provider
                                     {:name :other-provider
                                      :api :mock
                                      :default-model :gamma
                                      :models [:gamma]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :models {})
                        seen {}]
                    (each [_ item (ipairs items)]
                      (tset seen (tostring item.provider) true)
                      (assert.is_not_nil item.provider)
                      (assert.is_not_nil item.canonical-id))
                    (assert.is_true (. seen "ready-provider"))
                    (assert.is_true (. seen "other-provider")))))
            (it "omits providers without available auth"
                (fn []
                  (registry.register :provider
                                     {:name :configured-provider
                                      :api :mock
                                      :default-model :alpha
                                      :models [:alpha]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (registry.register :provider
                                     {:name :gated-provider
                                      :api :mock
                                      :auth-backend :cli-discovery-test-missing-backend
                                      :default-model :locked
                                      :models [:locked]
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :models {})
                        scoped (discovery.list :models
                                               {:provider :gated-provider})]
                    (var gated nil)
                    (var configured nil)
                    (each [_ item (ipairs items)]
                      (when (= (tostring item.provider) "gated-provider")
                        (set gated item))
                      (when (= (tostring item.provider) "configured-provider")
                        (set configured item)))
                    (assert.is_nil gated)
                    (assert.is_not_nil configured)
                    (assert.are.equal 0 (length scoped))
                    (assert.is_nil (discovery.show :models
                                                   "gated-provider/locked" {})))))
            (it "reports per-entry catalog-status"
                (fn []
                  (registry.register :provider
                                     {:name :dynamic-fail-provider
                                      :api :mock
                                      :default-model :alpha
                                      :models [:alpha]
                                      :list-models (fn [] (error "boom"))
                                      :complete (fn [])}
                                     :cli-discovery-test)
                  (let [items (discovery.list :models {})]
                    (var row nil)
                    (each [_ item (ipairs items)]
                      (when (= (tostring item.provider) "dynamic-fail-provider")
                        (set row item)))
                    (assert.is_not_nil row)
                    (assert.are.equal :fallback row.catalog-status))))
            (it "exposes skill shadowed paths in list and show records"
                (fn []
                  (h.with-package-loaded {:fen.extensions.skills {:discover (fn [_]
                                                                              [{:name :shared
                                                                                :description "winner"
                                                                                :path "/skills/winner/SKILL.md"
                                                                                :scope :user
                                                                                :shadowed-paths ["/skills/later/SKILL.md"]}])}}
                    (fn []
                      (let [listed (discovery.list :skills {})
                            shown (discovery.show :skill "shared" {})
                            rendered (discovery.render {:items listed} true)]
                        (assert.are.same ["/skills/later/SKILL.md"]
                                         (. listed 1 :shadowed-paths))
                        (assert.are.same ["/skills/later/SKILL.md"]
                                         shown.shadowed-paths)
                        (assert.is_truthy (string.find rendered
                                                       "\"shadowed-paths\"" 1
                                                       true)))))))
            (it "renders script output as JSON without changing its payload"
                (fn []
                  (let [text (discovery.render {:surface :tools
                                                :items [{:name :read
                                                         :owner :builtin}]}
                                               true)]
                    (assert.is_truthy (string.find text "\"surface\":\"tools\""
                                                   1 true))
                    (assert.is_truthy (string.find text "\"name\":\"read\"" 1
                                                   true)))))
            (it "renders a canonical id whenever a registry item has one"
                (fn []
                  (assert.are.equal "openai/gpt-5.4-nano"
                                    (discovery.render {:items [{:name :gpt-5.4-nano
                                                                :id :gpt-5.4-nano
                                                                :canonical-id "openai/gpt-5.4-nano"}]}
                                                      false))))
            (it "renders a terse human-readable list when JSON was not requested"
                (fn []
                  (assert.are.equal "read\tRead a file\towner=builtin"
                                    (discovery.render {:items [{:name :read
                                                                :description "Read a file"
                                                                :owner :builtin}]}
                                                      false))))))

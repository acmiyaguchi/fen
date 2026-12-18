;; Direct imports only. Core names omit fen.core. Util is classified by namespace.
{:util {:allows [:util]}
 :foundation {:allows [:util :foundation :decisions]
              :modules [:binary
                        :tasks.fence
                        :thinking
                        :tokens
                        :tool_policy
                        :turn.result
                        :types
                        :usage]}
 :decisions {:allows []
             :modules [:batch.machine
                       :batch.plan
                       :context
                       :tasks.plan
                       :turn.machine]}
 :state {:allows [] :modules [:extensions.state :tasks.state]}
 :services {:allows [:util :foundation :state :services]
            :modules [:diagnostics
                      :extensions.contrib
                      :extensions.events
                      :extensions.logs
                      :extensions.util
                      :runtime_recovery
                      :settings
                      :storage
                      :storage.backend
                      :storage.backends.default
                      :usage.ledger]}
 :mailbox {:allows [:decisions] :modules [:tasks.machine]}
 :interpreter {:allows [:util :state :services :mailbox :interpreter]
               :modules [:tasks.runtime]}
 :scheduler {:allows [:state :scheduler :decisions :mailbox :interpreter]
             :modules [:tasks]}
 :registry {:allows [:util :foundation :state :services :scheduler :registry]
            :modules [:extensions.register
                      :extensions.register.action
                      :extensions.register.auth_backend
                      :extensions.register.command
                      :extensions.register.contribution
                      :extensions.register.control
                      :extensions.register.hook
                      :extensions.register.input
                      :extensions.register.introspect
                      :extensions.register.panel
                      :extensions.register.presenter
                      :extensions.register.prompt
                      :extensions.register.provider
                      :extensions.register.session_backend
                      :extensions.register.status
                      :extensions.register.tool]}
 :runtime {:allows [:decisions
                    :util
                    :foundation
                    :services
                    :scheduler
                    :registry
                    :runtime]
           :modules [:agent
                     :llm
                     :llm.models
                     :prompt
                     :reload_request
                     :tools
                     :turn.lifecycle
                     :turn.submit]}
 :loader {:allows [:util
                   :foundation
                   :state
                   :services
                   :scheduler
                   :registry
                   :runtime
                   :loader]
          :modules [:extensions.build
                    :extensions.dev_overlay
                    :extensions.loader
                    :extensions.loader.api
                    :extensions.loader.compiler
                    :extensions.loader.discover
                    :extensions.loader.discover.backend
                    :extensions.loader.discover.backends.posix
                    :extensions.loader.flat
                    :extensions.loader.manifest
                    :extensions.loader.reload
                    :extensions.loader.reloadable
                    :extensions.rocks]}}

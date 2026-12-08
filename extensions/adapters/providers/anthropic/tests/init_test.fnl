(local provider-anthropic (require :fen.extensions.provider_anthropic))

(describe "provider_anthropic.register"
          (fn []
            (it "registers the anthropic provider with claude-haiku-5-5 as its default model"
                (fn []
                  (let [registered []]
                    (provider-anthropic.register {:register (fn [surface spec]
                                                              (table.insert registered
                                                                            {: surface
                                                                             : spec}))})
                    (assert.are.equal 1 (length registered))
                    (assert.are.equal :provider (. registered 1 :surface))
                    (assert.are.equal :anthropic (. registered 1 :spec :name))
                    (assert.are.equal :claude-haiku-5-5
                                      (. registered 1 :spec :default-model)))))))

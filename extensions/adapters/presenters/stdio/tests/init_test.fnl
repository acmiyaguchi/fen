(local presenter-reg (require :fen.core.extensions.register.presenter))
(local ext-api (require :fen.core.extensions.test_api))

(describe "stdio presenter"
          (before_each (fn []
                         (ext-api.reset!)
                         (tset package.loaded :fen.extensions.stdio nil)))
          (after_each (fn []
                        (ext-api.reset!)
                        (tset package.loaded :fen.extensions.stdio nil)))
          (it "registers an active presenter without loading termbox2"
              (fn []
                (let [stdio (require :fen.extensions.stdio)
                      api (ext-api.make-runtime-api :stdio)]
                  (stdio.register api)
                  (let [presenter (presenter-reg.active-presenter)]
                    (assert.is_table stdio)
                    (assert.is_table presenter)
                    (assert.are.equal :stdio presenter.name)
                    (assert.is_true presenter.active?)
                    (assert.is_function presenter.run)
                    (assert.is_table presenter.ui)
                    (assert.is_function presenter.ui.notify)
                    (assert.is_function presenter.ui.prompt)
                    (assert.is_function presenter.ui.select)))))
          (it "prints an image label, never base64, for tool-result images"
              (fn []
                (let [stdio (require :fen.extensions.stdio)
                      images (require :fen.testing.images)
                      out []
                      real io.stdout]
                  (set io.stdout
                       {:write (fn [_ ...]
                                 (each [_ v (ipairs [...])]
                                   (table.insert out (tostring v))))
                        :flush (fn [] nil)})
                  (let [(ok? err) (pcall stdio.render-event
                                         {:type :tool-result
                                          :name :read
                                          :result {:content [{:type :text
                                                              :text "Read image a.png"}
                                                             {:type :image
                                                              :mime-type "image/png"
                                                              :data images.PNG-BASE64}]}})]
                    (set io.stdout real)
                    (assert.is_true ok? err))
                  (let [text (table.concat out)]
                    (assert.is_not_nil (string.find text
                                                    "[image: image/png 69 B]" 1
                                                    true))
                    (assert.is_nil (string.find text images.PNG-BASE64 1 true)))))))

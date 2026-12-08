(local th (require :fen.testing.tools))
(local tools th.tools)
(local registry th.registry)
(local types th.types)
(local json th.json)
(local h th.h)
(local read-file th.read-file)
(local first-text th.first-text)
(local execute th.execute)
(local execute-coop th.execute-coop)
(import-macros {: with-tmpdir : with-tmpfile} :fen.testing.macros)

(after_each (fn [] (h.assert-no-leaks!)))

(describe "core.tools.read"
          (fn []
            (it "reads existing file contents into a TextContent block"
                (fn []
                  (with-tmpfile [path "hello world"]
                    (let [r (execute registry :read {:path path})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal "hello world" (first-text r.content))))))
            (it "is-error? for missing path arg"
                (fn []
                  (let [r (execute registry :read {})]
                    (assert.is_true r.is-error?)
                    (assert.is_truthy (string.find (first-text r.content)
                                                   "missing 'path'")))))
            (it "is-error? for nonexistent path"
                (fn []
                  (let [r (execute registry :read
                                   {:path "/no/such/path/fen-test"})]
                    (assert.is_true r.is-error?))))
            (it "yields while reading large files cooperatively"
                (fn []
                  (with-tmpfile [path (string.rep "x" 40000)]
                    (var yields 0)
                    (let [r (execute-coop registry :read {:path path}
                                          (fn [] (set yields (+ yields 1))))]
                      (assert.is_false r.is-error?)
                      (assert.is_true (> yields 0))
                      (assert.is_truthy (string.find (first-text r.content) "x"
                                                     1 true))))))))

(describe "core.tools.read offset/limit"
          (fn []
            (it "slices [offset, offset+limit) of file lines"
                (fn []
                  (with-tmpfile [path "one\ntwo\nthree\nfour\nfive\n"]
                    (let [r (execute registry :read
                                     {:path path :offset 2 :limit 2})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal "two\nthree" (first-text r.content))))))
            (it "returns empty content when offset is past the end"
                (fn []
                  (with-tmpfile [path "alpha\nbeta\n"]
                    (let [r (execute registry :read
                                     {:path path :offset 99 :limit 5})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal "" (first-text r.content))))))
            (it "accepts float-looking integer offset/limit args"
                (fn []
                  (with-tmpfile [path "one\ntwo\nthree\n"]
                    (let [r (execute registry :read
                                     {:path path :offset 2.0 :limit 1.0})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal "two" (first-text r.content))))))
            (it "is-error? when single and batched read shapes are both provided"
                (fn []
                  (let [r (execute registry :read
                                   {:path "/tmp/a" :paths ["/tmp/b"]})]
                    (assert.is_true r.is-error?)
                    (assert.is_truthy (string.find (first-text r.content)
                                                   "either 'path' or 'paths'" 1
                                                   true)))))
            (it "is-error? for empty paths array"
                (fn []
                  (let [r (execute registry :read {:paths []})]
                    (assert.is_true r.is-error?)
                    (assert.is_truthy (string.find (first-text r.content)
                                                   "missing 'paths'" 1 true)))))
            (it "reads multiple paths in one batched call with headers"
                (fn []
                  (with-tmpfile [a "alpha"]
                    (with-tmpfile [b "one\ntwo\nthree\n"]
                      (let [r (execute registry :read
                                       {:paths [a {:path b :offset 2 :limit 1}]})]
                        (assert.is_false r.is-error?)
                        (let [text (first-text r.content)]
                          (assert.is_truthy (string.find text
                                                         (.. "==> " a " <==") 1
                                                         true))
                          (assert.is_truthy (string.find text "alpha" 1 true))
                          (assert.is_truthy (string.find text
                                                         (.. "==> " b " <==") 1
                                                         true))
                          (assert.is_truthy (string.find text "two" 1 true))
                          (assert.is_falsy (string.find text "three" 1 true))))))))
            (it "includes missing-file errors inline in batched read results"
                (fn []
                  (with-tmpfile [a "alpha"]
                    (let [missing "/no/such/path/fen-read-batch-test"
                          r (execute registry :read {:paths [a missing]})]
                      (assert.is_false r.is-error?)
                      (let [text (first-text r.content)]
                        (assert.is_truthy (string.find text
                                                       (.. "==> " a " <==") 1
                                                       true))
                        (assert.is_truthy (string.find text
                                                       (.. "==> " missing
                                                           " <==")
                                                       1 true))
                        (assert.is_truthy (string.find text "error:" 1 true)))))))))

(local images (require :fen.testing.images))
(local image-util (require :fen.util.image))

(describe "core.tools.read images"
          (fn []
            (it "returns a short text block plus an image block for an image file"
                (fn []
                  (with-tmpfile [path images.PNG]
                    (let [r (execute registry :read {:path path})]
                      (assert.is_false r.is-error?)
                      (assert.are.same [{:type :text
                                         :text (.. "Read image " path
                                                   " (image/png, 69 B)")}
                                        {:type :image
                                         :mime-type "image/png"
                                         :data images.PNG-BASE64}]
                                       r.content)))))
            (it "reads an image with offset/limit as text, not as an image"
                (fn []
                  (with-tmpfile [path images.PNG]
                    (let [r (execute registry :read
                                     {:path path :offset 1 :limit 1})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal 1 (length r.content))
                      (assert.are.equal :text (. r.content 1 :type))))))
            (it "keeps a non-image binary named .png on the text path"
                (fn []
                  (with-tmpfile [path "\000\001binary\255not an image"]
                    (let [r (execute registry :read {:path path})]
                      (assert.is_false r.is-error?)
                      (assert.are.equal 1 (length r.content))
                      (assert.are.equal :text (. r.content 1 :type))))))
            (it "fails an oversize image with the cap error"
                (fn []
                  (with-tmpfile [path
                                 (.. images.PNG
                                     (string.rep "\000" image-util.MAX-BYTES))]
                    (let [r (execute registry :read {:path path})
                          text (first-text r.content)]
                      (assert.is_true r.is-error?)
                      (assert.are.equal 1 (length r.content))
                      (assert.is_truthy (string.find text "3.75 MB image cap" 1
                                                     true))
                      (assert.is_truthy (string.find text "downscale" 1 true))))))
            (it "keeps image blocks in order among batched text"
                (fn []
                  (with-tmpfile [a "alpha"]
                    (with-tmpfile [img images.PNG]
                      (with-tmpfile [b "beta"]
                        (let [r (execute registry :read {:paths [a img b img]})
                              c r.content]
                          (assert.is_false r.is-error?)
                          (assert.are.same [:text :image :text :image]
                                           (icollect [_ blk (ipairs c)]
                                             blk.type))
                          (assert.is_truthy (string.find (. c 1 :text) "alpha"
                                                         1 true))
                          (assert.is_truthy (string.find (. c 1 :text)
                                                         (.. "Read image " img)
                                                         1 true))
                          (assert.is_truthy (string.find (. c 3 :text) "beta" 1
                                                         true))
                          (assert.is_falsy (string.find (. c 3 :text) "alpha" 1
                                                        true))
                          (assert.are.equal images.PNG-BASE64 (. c 4 :data))))))))))

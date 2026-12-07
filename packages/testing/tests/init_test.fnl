(local h (require :fen.testing))
(import-macros {: with-tmpdir : with-tmpfile} :fen.testing.macros)

(describe "fen.testing temp cleanup"
          (fn []
            (it "rmtree only removes owned temp roots"
                (fn []
                  (let [dir (h.make-tmpdir)
                        path (.. dir "/nested/file.txt")]
                    (h.write-file path "ok")
                    (assert.are.equal "ok" (h.read-file! path))
                    (h.rmtree dir)
                    (assert.is_nil (h.read-file path)))
                  (let [(ok? err) (pcall h.rmtree "/tmp/not-owned-by-fen-tests")]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find (tostring err)
                                                   "unowned temp root" 1 true)))))
            (it "rm-file only removes owned temp files"
                (fn []
                  (let [path (h.make-tmpfile "ok")]
                    (assert.are.equal "ok" (h.read-file! path))
                    (h.rm-file path)
                    (assert.is_nil (h.read-file path)))
                  (let [(ok? err) (pcall h.rm-file "/tmp/not-owned-fen-file")]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find (tostring err)
                                                   "unowned temp file" 1 true)))))
            (it "with-tmpdir cleans up after the body"
                (fn []
                  (var captured nil)
                  (with-tmpdir [dir]
                    (set captured dir)
                    (h.write-file (.. dir "/file.txt") "ok")
                    (assert.are.equal "ok" (h.read-file! (.. dir "/file.txt"))))
                  (assert.is_nil (h.read-file (.. captured "/file.txt")))))
            (it "with-tmpfile cleans up after the body"
                (fn []
                  (var captured nil)
                  (with-tmpfile [path "ok"]
                    (set captured path)
                    (assert.are.equal "ok" (h.read-file! path)))
                  (assert.is_nil (h.read-file captured))))
            (it "assert-no-leaks! passes after scoped fixtures clean up"
                (fn []
                  (h.assert-no-leaks!)))
            (it "stub-getenv! delegates to the original getenv and restores"
                (fn []
                  (let [orig-home (os.getenv :HOME)]
                    (h.stub-getenv! (fn [name orig]
                                      (if (= name :FEN_TEST_ENV) "stubbed"
                                          (orig name))))
                    (assert.are.equal "stubbed" (os.getenv :FEN_TEST_ENV))
                    (assert.are.equal orig-home (os.getenv :HOME))
                    (h.restore-getenv!)
                    (assert.is_nil (os.getenv :FEN_TEST_ENV))
                    (assert.are.equal orig-home (os.getenv :HOME)))))))

(describe "fen.testing package.loaded helpers"
          (fn []
            (local modname "fen.testing.fake-module")
            (after_each (fn []
                          (tset package.loaded modname nil)))
            (it "with-package-loaded restores an existing module after the body"
                (fn []
                  (let [real {:kind :real}
                        fake {:kind :fake}
                        stubs {}]
                    (tset package.loaded modname real)
                    (tset stubs modname fake)
                    (assert.are.equal :ok
                                      (h.with-package-loaded stubs
                                        (fn []
                                          (assert.are.equal fake
                                                            (. package.loaded
                                                               modname))
                                          :ok)))
                    (assert.are.equal real (. package.loaded modname)))))
            (it "with-package-loaded restores nil entries after failures"
                (fn []
                  (let [fake {:kind :fake}
                        stubs {}]
                    (tset package.loaded modname nil)
                    (tset stubs modname fake)
                    (let [(ok? err) (pcall h.with-package-loaded stubs
                                           (fn []
                                             (assert.are.equal fake
                                                               (. package.loaded
                                                                  modname))
                                             (error "boom")))]
                      (assert.is_false ok?)
                      (assert.is_truthy (string.find (tostring err) "boom" 1
                                                     true))
                      (assert.is_nil (. package.loaded modname))))))))

(describe "fen.testing Quint traces"
          (fn []
            (after_each h.restore-getenv!)
            (it "reads an external index without invoking Quint or owning its files"
                (fn []
                  (with-tmpfile [index
                                 "/external/one.itf.json\n\n/external/two.itf.json\n"]
                    (h.stub-getenv! (fn [name _]
                                      (if (= name :FEN_SPEC_ITF_INDEX) index
                                          (= name :QUINT) "/missing/quint")))
                    (assert.are.same ["/external/one.itf.json"
                                      "/external/two.itf.json"]
                                     (h.quint-traces {}
                                                     (fn [_]
                                                       (error "unexpected cleanup")))))))
            (it "fails clearly when Quint is missing"
                (fn []
                  (h.stub-getenv! (fn [name _]
                                    (when (= name :QUINT) "/missing/quint")))
                  (let [(ok? err) (pcall h.quint-traces {} finally)]
                    (assert.is_false ok?)
                    (assert.is_truthy (string.find (tostring err)
                                                   "quint not found on PATH" 1
                                                   true)))))
            (it "quotes options, honors overrides, merges runs, and registers cleanup"
                (fn []
                  (with-tmpdir [dir]
                    (let [quint (.. dir "/fake quint")
                          log (.. dir "/args")
                          opts {:cwd dir
                                :model "a model.qnt"
                                :main :holderSpec
                                :init :initReady
                                :mbt true
                                :max-steps 14
                                :runs [{:step :next :samples 2}
                                       {:step :other
                                        :samples 3
                                        :samples-env false}]}]
                      ;; Each run appends its arguments on one line and writes one trace.
                      (h.write-file quint
                                    (.. "#!/bin/sh\necho \"$*\" >> "
                                        (h.shellquote log)
                                        "\nfor arg do\n case $arg in --out-itf=*) out=${arg#--out-itf=};; esac\ndone\n"
                                        "out=$(printf '%s' \"$out\" | sed 's/{seq}/0/')\nprintf '{}' > \"$out\"\n"))
                      (assert (os.execute (.. "chmod +x " (h.shellquote quint))))
                      (h.stub-getenv! (fn [name _]
                                        (case name :QUINT quint :SPEC_SEED "0x123"
                                          :SPEC_REPLAY_TRACES "7")))
                      (var cleanup nil)
                      (let [paths (h.quint-traces opts (fn [f] (set cleanup f)))]
                        ;; Also register with Busted so an assertion failure cannot leak.
                        (finally (fn [] (when cleanup (cleanup))))
                        (assert.are.equal 2 (length paths))
                        (assert.are.equal "{}" (h.read-file! (. paths 1)))
                        (let [(first second) (string.match (h.read-file! log)
                                                           "^([^\n]*)\n([^\n]*)\n$")]
                          (each [_ flag (ipairs ["--main=holderSpec"
                                                 "--init=initReady"
                                                 "--mbt"
                                                 "--seed=0x123"
                                                 "--max-steps=14"
                                                 "a model.qnt"])]
                            (assert.is_truthy (string.find first flag 1 true))
                            (assert.is_truthy (string.find second flag 1 true)))
                          (assert.is_truthy (string.find first "--step=next" 1
                                                         true))
                          (assert.is_truthy (string.find first "--n-traces=7" 1
                                                         true))
                          (assert.is_truthy (string.find second "--step=other"
                                                         1 true))
                          (assert.is_truthy (string.find second "--n-traces=3"
                                                         1 true)))
                        (cleanup)
                        (set cleanup nil)
                        (assert.is_nil (h.read-file (. paths 1))))))))
            (it "reports Quint stderr and cleans up after a failed run"
                (fn []
                  (with-tmpdir [dir]
                    (let [quint (.. dir "/quint")]
                      (h.write-file quint
                                    "#!/bin/sh\necho 'bad model' >&2\nexit 17\n")
                      (assert (os.execute (.. "chmod +x " (h.shellquote quint))))
                      (h.stub-getenv! (fn [name _] (when (= name :QUINT) quint)))
                      (var cleanup nil)
                      (let [(ok? err) (pcall h.quint-traces
                                             {:main :test
                                              :model "model.qnt"
                                              :max-steps 0}
                                             (fn [f] (set cleanup f)))]
                        (finally (fn [] (when cleanup (cleanup))))
                        (assert.is_false ok?)
                        (assert.is_truthy (string.find (tostring err)
                                                       "quint run failed (17)" 1
                                                       true))
                        (assert.is_truthy (string.find (tostring err)
                                                       "bad model" 1 true)))))))))

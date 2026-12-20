(local h (require :fen.testing))
(local compiler (require :fen.core.extensions.loader.compiler))
(local process (require :fen.util.process))
(local binary (require :fen.core.binary))

(describe "loader.compiler one-shot batch"
          (fn []
            (local original-run process.run-captured)
            (local original-binary binary.path)
            (after_each (fn []
                          (set process.run-captured original-run)
                          (set binary.path original-binary)))
            (it "returns every framed worker result only after one complete batch"
                (fn []
                  (var argv nil)
                  (var polls 0)
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured
                       (fn [opts yield!]
                         (set argv opts.argv)
                         (yield!)
                         {:exit-code 0
                          :output "FEN-COMPILE\t5\t5\t8\t1\nalphaa.fnlreturn 11FEN-COMPILE\t4\t5\t8\t1\nbetab.fnlreturn 22"}))
                  (let [batch (compiler.compile! [{:module "alpha"
                                                   :path "a.fnl"}
                                                  {:module "beta"
                                                   :path "b.fnl"}]
                                                 (fn [_]
                                                   (set polls (+ polls 1))))]
                    (assert.are.equal :ok batch.status (tostring batch.error))
                    (assert.are.equal "return 1" (. batch.outputs :alpha :lua))
                    (assert.are.equal "return 2" (. batch.outputs :beta :lua))
                    ;; Each output carries the source text the worker compiled.
                    (assert.are.equal "1" (. batch.outputs :alpha :source))
                    (assert.are.equal "2" (. batch.outputs :beta :source))
                    (assert.are.same ["/fake/fen" :eval]
                                     [(. argv 1) (. argv 2)])
                    (assert.are.equal 1 polls))))
            (it "propagates cooperative yield control flow after worker cleanup"
                (fn []
                  (local marker {:type :cancel-marker})
                  (var cleaned? false)
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured
                       (fn [_ yield!]
                         (let [(ok? err) (pcall yield!)]
                           (assert.is_false ok?)
                           (set cleaned? true)
                           (error err))))
                  (let [(ok? err) (pcall compiler.compile!
                                         [{:module "alpha" :path "a.fnl"}]
                                         (fn [_] (error marker)))]
                    (assert.is_false ok?)
                    (assert.is_true cleaned?)
                    (assert.is_true (= marker err)))))
            (it "classifies spawn and compiler worker errors as batch failures"
                (fn []
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured (fn [_ _] (error :spawn-failed)))
                  (let [spawn (compiler.compile! [{:module "alpha"
                                                   :path "a.fnl"}])]
                    (assert.are.equal :failed spawn.status)
                    (assert.is_truthy (string.find spawn.error "spawn%-failed")))
                  (set process.run-captured
                       (fn [_ _] {:exit-code 1 :output "compiler failed"}))
                  (let [worker (compiler.compile! [{:module "alpha"
                                                    :path "a.fnl"}])]
                    (assert.are.equal :failed worker.status)
                    (assert.are.equal "compiler failed" worker.error))))
            (it "generated worker raises a plain error for a broken source instead of exiting"
                (fn []
                  (var worker nil)
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured
                       (fn [opts _]
                         (set worker (. opts.argv 3))
                         {:exit-code 1 :output ""}))
                  (compiler.compile! [{:module "alpha" :path "a.fnl"}])
                  (let [tmp (h.make-tmpdir)
                        source (h.write-file (.. tmp "/broken.fnl") "(+ 1\n")
                        written []
                        env {:arg ["fen.broken" source]
                             : require
                             : pcall
                             : tostring
                             : error
                             : assert
                             : table
                             :io {:open io.open
                                  :write (fn [...] (table.insert written [...]))}
                             :os {:exit (fn [] (error "unexpected os.exit"))}}
                        chunk (assert (_G.load worker "=worker" :t env))
                        (ok? err) (pcall chunk)]
                    (h.rmtree tmp)
                    (assert.is_false ok?)
                    (assert.are.equal 0 (length written))
                    (assert.are.equal (.. source ": ")
                                      (string.sub err 1 (+ (length source) 2))
                                      err))))
            (it "shares the macro modules the batch read with every output"
                (fn []
                  (let [tmp (h.make-tmpdir)
                        src (h.write-file (.. tmp "/a.fnl") "1")
                        mac (h.write-file (.. tmp "/m.fnl") "old")]
                    (set binary.path (fn [] "/fake/fen"))
                    (set process.run-captured
                         (fn [_ _]
                           {:exit-code 0
                            :output (.. "FEN-MACRO\t1\t" (length mac) "\t3\nm"
                                        mac "old" "FEN-COMPILE\t5\t"
                                        (length src) "\t8\t1\nalpha" src
                                        "return 11")}))
                    (let [batch (compiler.compile! [{:module "alpha" :path src}])
                          out (. batch.outputs :alpha)]
                      (assert.are.equal :ok batch.status (tostring batch.error))
                      (assert.are.same [{:name "m" :path mac :source "old"}]
                                       out.macros)
                      (assert.is_true (compiler.source-current? out))
                      (h.write-file mac "new")
                      (assert.is_false (compiler.source-current? out)))
                    (h.rmtree tmp))))
            (it "rejects a malformed macro record"
                (fn []
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured
                       (fn [_ _]
                         {:exit-code 0 :output "FEN-MACRO\t1\t1\nmp"}))
                  (let [batch (compiler.compile! [{:module "alpha"
                                                   :path "a.fnl"}])]
                    (assert.are.equal :failed batch.status)
                    (assert.is_truthy (string.find batch.error "invalid header"
                                                   1 true)
                                      (tostring batch.error)))))
            (it "rejects a successful exit with an incomplete batch"
                (fn []
                  (set binary.path (fn [] "/fake/fen"))
                  (set process.run-captured
                       (fn [_ _]
                         {:exit-code 0
                          :output "FEN-COMPILE\t5\t5\t8\t1\nalphaa.fnlreturn 11"}))
                  (let [batch (compiler.compile! [{:module "alpha"
                                                   :path "a.fnl"}
                                                  {:module "beta"
                                                   :path "b.fnl"}])]
                    (assert.are.equal :failed batch.status)
                    (assert.is_truthy (string.find batch.error "omitted beta" 1
                                                   true)
                                      (tostring batch.error)))))
            (it "runs the worker through an explicitly configured fen binary"
                (fn []
                  (let [bin (os.getenv :FEN_BIN)]
                    (if (not bin)
                        (assert.is_true true)
                        (let [tmp (h.make-tmpdir)
                              source (h.write-file (.. tmp
                                                       "/worker_fixture.fnl")
                                                   "{:answer 42}\n")]
                          (set binary.path (fn [] bin))
                          (let [batch (compiler.compile! [{:module "fen.worker_fixture"
                                                           :path source}])]
                            (h.rmtree tmp)
                            (assert.are.equal :ok batch.status
                                              (tostring batch.error))
                            (assert.is_truthy (string.find (. batch.outputs
                                                              :fen.worker_fixture
                                                              :lua)
                                                           "answer" 1 true))
                            (assert.are.equal "{:answer 42}\n"
                                              (. batch.outputs
                                                 :fen.worker_fixture :source))))))))))

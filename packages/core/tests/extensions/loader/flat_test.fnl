(local h (require :fen.testing))

(fn make-tree []
  (let [root (h.make-tmpdir)]
    (h.write-file (.. root "/alpha/manifest.fnl") "{:name :alpha}\n")
    (h.write-file (.. root "/alpha/init.fnl") "{}\n")
    (h.write-file (.. root "/group/beta/manifest.fnl") "{:name :beta}\n")
    root))

;; The flat searcher module is loaded once by the test helper and the launcher; load a
;; fresh copy with lfs hidden so the shell fallback runs, then restore.
(fn with-shell-fallback [stubs thunk]
  (let [names [:lfs :fen.core.extensions.loader.flat :fen.util.process]
        snapshot (h.package-loaded-snapshot names)
        original-popen io.popen]
    (tset package.loaded :lfs {})
    (tset package.loaded :fen.core.extensions.loader.flat nil)
    (each [name value (pairs stubs)]
      (tset package.loaded name value))
    (set io.popen (fn [_] (error "unexpected io.popen")))
    (let [(ok? result) (pcall #(thunk (require :fen.core.extensions.loader.flat)))]
      (set io.popen original-popen)
      (h.restore-package-loaded! snapshot)
      (if ok? result (error result 0)))))

(describe "fen.core.extensions.loader.flat shell fallback"
          (fn []
            (var root nil)
            (before_each (fn [] (set root (make-tree))))
            (after_each (fn [] (when root (h.rmtree root)) (set root nil)))
            (it "enumerates manifests through the fen.util.process seam"
                (fn []
                  (local calls [])
                  (let [map (with-shell-fallback {:fen.util.process {:run-captured (fn [opts]
                                                                                     (table.insert calls
                                                                                                   opts)
                                                                                     ;; find exits nonzero when one subdir is unreadable;
                                                                                     ;; the paths it did print still count.
                                                                                     {:exit-code 1
                                                                                      :output (.. root
                                                                                                  "/alpha/manifest.fnl\n"
                                                                                                  root
                                                                                                  "/group/beta/manifest.fnl\n")})}}
                              (fn [flat] (flat.build-map [root])))]
                    (assert.are.equal 1 (length calls))
                    (assert.is_truthy (string.find (. calls 1 :cmd) "find " 1
                                                   true))
                    (assert.are.equal (.. root "/alpha") map.alpha)
                    (assert.are.equal (.. root "/group/beta") map.beta))))
            (it "finds real manifests with the default process backend"
                (fn []
                  (let [map (with-shell-fallback {}
                              (fn [flat] (flat.build-map [root])))]
                    (assert.are.equal (.. root "/alpha") map.alpha)
                    (assert.are.equal (.. root "/group/beta") map.beta))))))

(describe "fen.core.extensions.loader.flat.build-map"
          (fn []
            (it "treats a root with pattern characters and an ignored-looking ancestor as a plain path"
                (fn []
                  ;; CI temp dirs look like /home/runner/work/_temp/nix-shell.X/tmp.Y:
                  ;; `-` and `.` are Lua pattern characters and `_temp` would be
                  ;; ignored if the root were not stripped from the manifest path.
                  (let [flat (require :fen.core.extensions.loader.flat)
                        tmp (h.make-tmpdir)
                        root (.. tmp "/_temp/nix-shell.a%b/tmp.c")]
                    (h.write-file (.. root "/alpha/manifest.fnl")
                                  "{:name :alpha}\n")
                    (h.write-file (.. root "/_hidden/beta/manifest.fnl")
                                  "{:name :beta}\n")
                    (let [map (flat.build-map [root])]
                      (h.rmtree tmp)
                      (assert.are.equal (.. root "/alpha") map.alpha)
                      (assert.is_nil map.beta)))))))

(describe "fen.core.extensions.loader.flat.source-path"
          (fn []
            (after_each (fn []
                          (h.restore-getenv!)))
            (it "finds flat first-party extension Fennel sources from the extension-root environment"
                (fn []
                  (let [flat (require :fen.core.extensions.loader.flat)
                        tmp (h.make-tmpdir)
                        dir (.. tmp "/adapters/presenters/tui")]
                    (h.write-file (.. dir "/manifest.fnl") "{:name :tui}\n")
                    (h.write-file (.. dir "/panels/transcript.fnl") "{}\n")
                    (h.stub-getenv! (fn [name orig]
                                      (if (= name
                                             :FEN_FIRST_PARTY_EXTENSIONS_PATH)
                                          tmp
                                          (orig name))))
                    (assert.are.equal (.. dir "/panels/transcript.fnl")
                                      (flat.source-path :fen.extensions.tui.panels.transcript))
                    (assert.is_nil (flat.source-path :fen.util.json))
                    (h.rmtree tmp))))))

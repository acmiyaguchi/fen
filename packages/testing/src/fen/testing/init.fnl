;; Shared helpers for Fennel tests.
;; Keep temp path cleanup centralized and shell-quoted; individual tests should
;; not hand-roll `rm -rf` strings.

;; @doc fen.testing.shellquote
;; kind: function
;; signature: (shellquote s) -> string
;; summary: Quote a string for POSIX shell commands used by test filesystem helpers.
;; tags: testing shell paths
(fn shellquote [s]
  (.. "'" (string.gsub (tostring s) "'" "'\\''") "'"))

(fn parent-dir [path]
  (string.match path "(.*)/"))

(local owned-temp-roots {})
(local owned-temp-files {})
(local package-loaded-nil-sentinel {})
;; Captured when fen.testing is loaded by the busted helper, before tests
;; install their own stubs. getenv stubs intentionally do not stack: call
;; restore-getenv! before installing another one.
(local original-getenv os.getenv)

(fn stub-getenv! [resolver]
  "Monkey-patch os.getenv for a test. `resolver` receives (name, original-getenv)
   and should return the desired value or delegate to original-getenv. Stubs do
   not stack; pair with restore-getenv! in after_each."
  (set os.getenv (fn [name] (resolver name original-getenv))))

;; @doc fen.testing.restore-getenv!
;; kind: function
;; signature: (restore-getenv!) -> nil
;; summary: Restore the original os.getenv captured before tests installed any environment stubs.
;; tags: testing env stubs
(fn restore-getenv! []
  (set os.getenv original-getenv))

;; @doc fen.testing.package-loaded-snapshot
;; kind: function
;; signature: (package-loaded-snapshot names) -> table
;; summary: Capture package.loaded entries so tests that stub modules can restore them reliably, including nil entries.
;; tags: testing modules stubs package-loaded
(fn package-loaded-snapshot [names]
  (let [snapshot {}]
    (each [_ name (ipairs (or names []))]
      (let [current (. package.loaded name)]
        (tset snapshot name (if (= current nil) package-loaded-nil-sentinel
                                current))))
    snapshot))

;; @doc fen.testing.restore-package-loaded!
;; kind: function
;; signature: (restore-package-loaded! snapshot) -> nil
;; summary: Restore a package.loaded snapshot captured by package-loaded-snapshot.
;; tags: testing modules stubs package-loaded
(fn restore-package-loaded! [snapshot]
  (each [name value (pairs (or snapshot {}))]
    (tset package.loaded name (if (= value package-loaded-nil-sentinel) nil
                                  value))))

;; @doc fen.testing.with-package-loaded
;; kind: function
;; signature: (with-package-loaded stubs thunk) -> any
;; summary: Temporarily replace package.loaded entries while running a test thunk, then restore them even on failure.
;; tags: testing modules stubs package-loaded
(fn with-package-loaded [stubs thunk]
  (let [names []]
    (each [name _ (pairs (or stubs {}))]
      (table.insert names name))
    (let [snapshot (package-loaded-snapshot names)]
      (each [name value (pairs (or stubs {}))]
        (tset package.loaded name value))
      (let [(ok? result) (pcall thunk)]
        (restore-package-loaded! snapshot)
        (if ok? result (error result))))))

;; @doc fen.testing.reload-module
;; kind: function
;; signature: (reload-module name) -> any
;; summary: Clear package.loaded for one module and require it again so tests can observe module initialization behavior.
;; tags: testing reload modules
(fn reload-module [name]
  (tset package.loaded name nil)
  (require name))

(fn stub-http! [responder]
  "Replace fen.util.http's backend with a stub for the duration of a test.
   `responder` is a function (opts) -> response-table; it receives a shallow
   copy with HTTP timeout defaults applied and must return a table shaped like
   {:status N :body string} or {:error string}. Pair with restore-http! in
   after_each."
  (tset package.loaded :fen.util.http.backend {:request responder})
  (tset package.loaded :fen.util.http nil))

;; @doc fen.testing.restore-http!
;; kind: function
;; signature: (restore-http!) -> nil
;; summary: Remove the stubbed HTTP backend and cached frontend so later tests reload the normal transport.
;; tags: testing http stubs
(fn restore-http! []
  (tset package.loaded :fen.util.http.backend nil)
  (tset package.loaded :fen.util.http nil))

;; @doc fen.testing.stub-log-fallback!
;; kind: function
;; signature: (stub-log-fallback! writer) -> nil
;; summary: Route no-sink log lines to writer for a test. Pair with restore-log-fallback! in after_each.
;; tags: testing logging stubs
(fn stub-log-fallback! [writer]
  (let [log-sink (require :fen.util.log.sink)]
    (log-sink.set-fallback! writer)))

;; @doc fen.testing.restore-log-fallback!
;; kind: function
;; signature: (restore-log-fallback!) -> nil
;; summary: Clear the test log fallback writer so later tests use stderr routing again.
;; tags: testing logging stubs
(fn restore-log-fallback! []
  (let [log-sink (require :fen.util.log.sink)]
    (log-sink.set-fallback! nil)))

(fn stub-path-vfs! [backend]
  "Replace fen.util.path's backend with a stub for the duration of a test.
   `backend` is a table exposing getenv/stat/list-dir/pwd-physical; missing
   fields simply won't be exercised by the helpers under test. Pair with
   restore-path-vfs! in after_each."
  (tset package.loaded :fen.util.path.backend backend)
  (tset package.loaded :fen.util.path nil))

;; @doc fen.testing.restore-path-vfs!
;; kind: function
;; signature: (restore-path-vfs!) -> nil
;; summary: Remove the stubbed path backend and cached frontend so later tests reload the default POSIX backend.
;; tags: testing path vfs stubs
(fn restore-path-vfs! []
  (tset package.loaded :fen.util.path.backend nil)
  (tset package.loaded :fen.util.path.backends.posix nil)
  (tset package.loaded :fen.util.path nil))

(fn stub-clock! [backend]
  "Replace fen.util.clock's backend with a stub for the duration of a test.
   `backend` is a table exposing monotonic-ms/now-ms/sleep-ms; a missing field is
   filled with a function that raises if the code under test calls it. Pair with
   restore-clock! in after_each."
  (each [_ f (ipairs [:monotonic-ms :now-ms :sleep-ms])]
    (when (= (. backend f) nil)
      (tset backend f #(error (.. "stub-clock!: " f " was not stubbed")))))
  (tset package.loaded :fen.util.clock.backend backend)
  (tset package.loaded :fen.util.clock nil))

;; @doc fen.testing.restore-clock!
;; kind: function
;; signature: (restore-clock!) -> nil
;; summary: Remove the stubbed clock backend and cached frontend so later tests reload the default native clock.
;; tags: testing clock stubs
(fn restore-clock! []
  (tset package.loaded :fen.util.clock.backend nil)
  (tset package.loaded :fen.util.clock.backends.native nil)
  (tset package.loaded :fen.util.clock nil))

;; Rebuild fen.util.protect in place, like /reload does: nearly every core
;; module captures the frontend at load, so a fresh table would miss them.
(fn reload-protect-in-place! []
  (let [old (. package.loaded :fen.util.protect)]
    (tset package.loaded :fen.util.protect nil)
    (let [fresh (require :fen.util.protect)]
      (when (and old (not= old fresh))
        (each [k v (pairs fresh)]
          (tset old k v))
        (tset package.loaded :fen.util.protect old)))))

;; @doc fen.testing.stub-protect!
;; kind: function
;; signature: (stub-protect! backend) -> nil
;; summary: Replace fen.util.protect's backend (a table with xpcall) for a test, rebuilding the frontend in place. Pair with restore-protect!.
;; tags: testing protect xpcall stubs
(fn stub-protect! [backend]
  (tset package.loaded :fen.util.protect.backend backend)
  (reload-protect-in-place!))

;; @doc fen.testing.restore-protect!
;; kind: function
;; signature: (restore-protect!) -> nil
;; summary: Restore fen.util.protect's default native backend, rebuilding the frontend in place.
;; tags: testing protect xpcall stubs
(fn restore-protect! []
  (tset package.loaded :fen.util.protect.backend nil)
  (tset package.loaded :fen.util.protect.backends.native nil)
  (reload-protect-in-place!))

;; @doc fen.testing.coroutine-protect-backend
;; kind: function
;; signature: (coroutine-protect-backend ?stats) -> backend
;; summary: A Picotron-style protect backend for tests: runs f in a child coroutine, forwards yields, and calls (handler err dead-co) after unwind. ?stats counts :n calls and :yields forwarded.
;; tags: testing protect xpcall coroutine
(fn coroutine-protect-backend [?stats]
  (let [stats (or ?stats {})]
    {:xpcall (fn [f handler ...]
               (set stats.n (+ (or stats.n 0) 1))
               (let [co (coroutine.create f)]
                 (var r (table.pack (coroutine.resume co ...)))
                 (while (and (. r 1) (not= (coroutine.status co) :dead))
                   (set stats.yields (+ (or stats.yields 0) 1))
                   (set r
                        (table.pack (coroutine.resume co
                                                      (coroutine.yield (table.unpack r
                                                                                     2
                                                                                     r.n))))))
                 (if (. r 1)
                     (table.unpack r 1 r.n)
                     (values false (handler (. r 2) co)))))}))

(fn stub-process! [backend]
  "Replace fen.util.process's backend with a stub for the duration of a test.
   `backend` is a table exposing the subprocess primitives the code under test
   exercises (fileno/set_nonblock/read/close_fd, spawn/spawn_shell/wait_pid/
   kill_process_group, setenv, and EAGAIN/EWOULDBLOCK/SIGTERM/SIGKILL); missing
   fields simply won't be exercised. Pair with restore-process! in after_each."
  (tset package.loaded :fen.util.process.backend backend)
  (tset package.loaded :fen.util.process nil))

;; @doc fen.testing.restore-process!
;; kind: function
;; signature: (restore-process!) -> nil
;; summary: Remove the stubbed process backend and cached frontend so later tests reload the default POSIX subprocess backend.
;; tags: testing process stubs
(fn restore-process! []
  (tset package.loaded :fen.util.process.backend nil)
  (tset package.loaded :fen.util.process.backends.posix nil)
  (tset package.loaded :fen.util.process nil))

(fn stub-random! [backend]
  "Replace fen.util.random's backend with a stub for the duration of a test.
   `backend` is a table exposing `bytes`. Pair with restore-random! in
   after_each."
  (tset package.loaded :fen.util.random.backend backend)
  (tset package.loaded :fen.util.random nil))

;; @doc fen.testing.restore-random!
;; kind: function
;; signature: (restore-random!) -> nil
;; summary: Remove the stubbed random backend and cached frontend so later tests reload the default native CSPRNG.
;; tags: testing random stubs
(fn restore-random! []
  (tset package.loaded :fen.util.random.backend nil)
  (tset package.loaded :fen.util.random.backends.native nil)
  (tset package.loaded :fen.util.random nil))

(fn stub-checksum! [backend]
  "Replace fen.util.checksum's backend with a stub for the duration of a test.
   `backend` is a table exposing file-fingerprint/module-path/module-fingerprint;
   missing fields simply won't be exercised by the code under test. Pair with
   restore-checksum! in after_each."
  (tset package.loaded :fen.util.checksum.backend backend)
  (tset package.loaded :fen.util.checksum nil))

;; @doc fen.testing.restore-checksum!
;; kind: function
;; signature: (restore-checksum!) -> nil
;; summary: Remove the stubbed checksum backend and cached frontend so later tests reload the default io.open/searchpath backend.
;; tags: testing checksum stubs
(fn restore-checksum! []
  (tset package.loaded :fen.util.checksum.backend nil)
  (tset package.loaded :fen.util.checksum.backends.default nil)
  (tset package.loaded :fen.util.checksum nil))

(fn stub-storage! [backend]
  "Replace fen.core.storage's backend with a stub for the duration of a test.
   `backend` is a table exposing read/write!; missing fields simply won't be
   exercised by the code under test. This lets a test round-trip settings and
   serve models.json entirely in memory, with no filesystem. Pair with
   restore-storage! in after_each."
  (tset package.loaded :fen.core.storage.backend backend)
  (tset package.loaded :fen.core.storage nil))

;; @doc fen.testing.restore-storage!
;; kind: function
;; signature: (restore-storage!) -> nil
;; summary: Remove the stubbed storage backend and cached frontend so later tests reload the default XDG-file backend.
;; tags: testing storage config stubs
(fn restore-storage! []
  (tset package.loaded :fen.core.storage.backend nil)
  (tset package.loaded :fen.core.storage.backends.default nil)
  (tset package.loaded :fen.core.storage nil))

(fn stub-discover-enumeration! [backend]
  "Replace fen.core.extensions.loader.discover's enumeration backend with a
   stub for the duration of a test. `backend` is a table exposing `enumerate`
   (explicit-paths ?yield-fn) -> [spec]; this lets a test supply the
   discovered-manifest list with no filesystem or subprocess access. Pair with
   restore-discover-enumeration! in after_each."
  (tset package.loaded :fen.core.extensions.loader.discover.backend backend)
  (tset package.loaded :fen.core.extensions.loader.discover nil))

;; @doc fen.testing.restore-discover-enumeration!
;; kind: function
;; signature: (restore-discover-enumeration!) -> nil
;; summary: Remove the stubbed discovery backend and cached frontend so later tests reload the default POSIX enumeration.
;; tags: testing extensions loader discovery stubs
(fn restore-discover-enumeration! []
  (tset package.loaded :fen.core.extensions.loader.discover.backend nil)
  (tset package.loaded :fen.core.extensions.loader.discover.backends.posix nil)
  (tset package.loaded :fen.core.extensions.loader.discover nil))

;; @doc fen.testing.make-tmpdir
;; kind: function
;; signature: (make-tmpdir) -> string
;; summary: Create and register ownership of a temporary directory that rmtree is allowed to remove.
;; tags: testing temp files
(fn make-tmpdir []
  (let [pipe (io.popen "mktemp -d" :r)
        path (and pipe (pipe:read :*l))]
    (when pipe (pipe:close))
    (assert (and path (not= path "")) "mktemp -d failed")
    ;; lint-allow reload/state: test-helper bookkeeping; test processes never /reload
    (tset owned-temp-roots path true)
    path))

(fn rmtree [path]
  "Remove a temp directory tree created by make-tmpdir.
   This intentionally refuses arbitrary paths; tests should not have a general
   rm -rf primitive. Call make-tmpdir/with-tmpdir, then clean up that exact
   owned root."
  (when (and path (not= path ""))
    (assert (. owned-temp-roots path)
            (.. "refusing to remove unowned temp root: " (tostring path)))
    (assert (not= path "/") "refusing to remove /")
    (assert (string.find path "/" 1 true) "refusing to remove a bare name")
    (assert (os.execute (.. "rm -rf -- " (shellquote path))))
    (tset owned-temp-roots path nil)))

;; @doc fen.testing.write-file
;; kind: function
;; signature: (write-file path content) -> path
;; summary: Create parent directories as needed and write content to a test fixture file.
;; tags: testing files fixtures
(fn write-file [path content]
  (let [dir (parent-dir path)]
    (when (and dir (not= dir ""))
      (assert (os.execute (.. "mkdir -p -- " (shellquote dir))))))
  (let [f (assert (io.open path :w))]
    (f:write (or content ""))
    (f:close))
  path)

;; @doc fen.testing.append-file
;; kind: function
;; signature: (append-file path content) -> path
;; summary: Append content to a test fixture file and return the path for fluent setup code.
;; tags: testing files fixtures
(fn append-file [path content]
  (let [f (assert (io.open path :a))]
    (f:write (or content ""))
    (f:close))
  path)

;; @doc fen.testing.read-file
;; kind: function
;; signature: (read-file path) -> string|nil
;; summary: Read a file if it exists, returning nil instead of failing for optional fixture paths.
;; tags: testing files fixtures
(fn read-file [path]
  (let [f (io.open path :r)]
    (when f
      (let [content (f:read :*a)]
        (f:close)
        content))))

;; @doc fen.testing.read-file!
;; kind: function
;; signature: (read-file! path) -> string
;; summary: Read a required fixture file and fail the test immediately if it cannot be opened.
;; tags: testing files fixtures
(fn read-file! [path]
  (let [f (assert (io.open path :r))
        content (f:read :*a)]
    (f:close)
    content))

;; @doc fen.testing.make-tmpfile
;; kind: function
;; signature: (make-tmpfile content) -> string
;; summary: Create an owned temporary file, write initial content, and return its path for the test.
;; tags: testing temp files
(fn make-tmpfile [content]
  (let [pipe (io.popen "mktemp" :r)
        path (and pipe (pipe:read :*l))]
    (when pipe (pipe:close))
    (assert (and path (not= path "")) "mktemp failed")
    ;; Register ownership before writing, so a failed write still leaves a path
    ;; the test can clean with rm-file.
    ;; lint-allow reload/state: test-helper bookkeeping; test processes never /reload
    (tset owned-temp-files path true)
    (write-file path content)
    path))

;; @doc fen.testing.rm-file
;; kind: function
;; signature: (rm-file path) -> nil
;; summary: Remove an owned temporary file and refuse paths that were not created by make-tmpfile.
;; tags: testing temp files safety
(fn rm-file [path]
  (when path
    (assert (. owned-temp-files path)
            (.. "refusing to remove unowned temp file: " (tostring path)))
    (let [(ok? err) (os.remove path)]
      (assert ok? (.. "failed to remove temp file " (tostring path) ": "
                      (tostring err))))
    (tset owned-temp-files path nil)))

;; @doc fen.testing.assert-no-leaks!
;; kind: function
;; signature: (assert-no-leaks!) -> nil
;; summary: Assert that all owned temporary roots and files have been cleaned up by the test suite.
;; tags: testing temp safety
(fn assert-no-leaks! []
  (let [root (next owned-temp-roots)
        file (next owned-temp-files)]
    (assert (not root) (.. "leaked temp root: " (tostring root)))
    (assert (not file) (.. "leaked temp file: " (tostring file)))))

(fn quint-run-args [opts out]
  (let [env (if (= nil opts.samples-env) :SPEC_REPLAY_TRACES opts.samples-env)
        samples (or (and env (os.getenv env)) opts.samples 1)
        args ["run"
              (.. "--main=" opts.main)
              (.. "--max-samples=" samples)
              (.. "--n-traces=" samples)
              (.. "--max-steps=" opts.max-steps)
              (.. "--seed=" (or (os.getenv :SPEC_SEED) opts.seed "0x5eed"))
              (.. "--out-itf=" out)]]
    (when opts.init (table.insert args (.. "--init=" opts.init)))
    (when opts.step (table.insert args (.. "--step=" opts.step)))
    (when opts.mbt (table.insert args "--mbt"))
    (table.insert args opts.model)
    (table.concat (icollect [_ arg (ipairs args)] (shellquote arg)) " ")))

;; @doc fen.testing.quint-traces
;; kind: function
;; signature: (quint-traces opts finally) -> [string]
;; summary: Generate Quint ITF traces with `quint run` into a temp dir cleaned through finally, or read FEN_SPEC_ITF_INDEX; missing Quint or a failed run fails the test.
;; tags: testing spec quint conformance
(fn quint-traces [opts finally]
  "opts: :model (relative to :cwd, which defaults to \".\"), :main, :max-steps,
   and optional :init, :step, :mbt, :samples (default 1), :seed (default 0x5eed),
   :samples-env (env var overriding :samples, default SPEC_REPLAY_TRACES;
   false for none). :runs is a list of option tables merged over opts, one
   `quint run` each (default: one run of opts). SPEC_SEED overrides the seed
   and QUINT the executable. See spec/README.md."
  (let [index (os.getenv :FEN_SPEC_ITF_INDEX)
        paths []]
    (if index
        (each [line (io.lines index)]
          (when (not= line "") (table.insert paths line)))
        (let [quint (or (os.getenv :QUINT) :quint)
              _ (assert (os.execute (.. "command -v " (shellquote quint)
                                        " >/dev/null 2>&1"))
                        (.. "quint not found on PATH (" quint
                            "); run inside `nix develop`"))
              dir (make-tmpdir)
              log (.. dir "/quint.log")]
          (finally #(rmtree dir))
          (each [i run (ipairs (or opts.runs [{}]))]
            (let [o (collect [k v (pairs opts)] k v)]
              (each [k v (pairs run)] (tset o k v))
              (let [out (.. dir "/run" i "_{seq}.itf.json")
                    cmd (.. "cd " (shellquote (or o.cwd ".")) " && "
                            (shellquote quint) " " (quint-run-args o out) " >"
                            (shellquote log) " 2>&1")
                    (ok? _ code) (os.execute cmd)]
                (assert ok? (.. "quint run failed (" (tostring code) "): "
                                (read-file! log))))))
          (let [pipe (assert (io.popen (.. "find " (shellquote dir)
                                           " -name '*.itf.json' -type f | sort")))]
            (each [path (pipe:lines)] (table.insert paths path))
            (pipe:close))))
    (assert (> (length paths) 0)
            (.. "no ITF traces " (if index (.. "in " index) "from quint run")))
    paths))

;; @doc fen.testing.known-bug
;; kind: function
;; signature: (known-bug issue probe) -> nil
;; summary: Pin a confirmed, still-open bug: `probe` returns true while the buggy behaviour reproduces; once it returns false the test fails, asking for the probe to become a regular regression test.
;; tags: testing modeling regression
(fn known-bug [issue probe]
  "Run `probe`, a function returning true when the bug tracked by GitHub issue
   `issue` still reproduces against the real code. Errors propagate, so a
   broken probe cannot pass by accident. When the probe returns false the bug
   looks fixed: fail and ask for the probe to be turned into an ordinary
   assertion of the correct behaviour (and the issue's spec rows flipped)."
  (let [reproduces? (probe)]
    (when (not= true reproduces?)
      (error (.. "#" (tostring issue)
                 " no longer reproduces: if the fix landed, turn this probe into a regular test of the correct behaviour and flip the issue's spec rows to holds")
             2))))

{: shellquote
 : stub-getenv!
 : restore-getenv!
 : package-loaded-snapshot
 : restore-package-loaded!
 : with-package-loaded
 : reload-module
 : stub-http!
 : restore-http!
 : stub-log-fallback!
 : restore-log-fallback!
 : stub-path-vfs!
 : restore-path-vfs!
 : stub-clock!
 : restore-clock!
 : stub-protect!
 : restore-protect!
 : coroutine-protect-backend
 : stub-process!
 : restore-process!
 : stub-random!
 : restore-random!
 : stub-checksum!
 : restore-checksum!
 : stub-storage!
 : restore-storage!
 : stub-discover-enumeration!
 : restore-discover-enumeration!
 : make-tmpdir
 : rmtree
 : write-file
 : append-file
 : read-file
 : read-file!
 : make-tmpfile
 : rm-file
 : assert-no-leaks!
 : quint-traces
 : known-bug}

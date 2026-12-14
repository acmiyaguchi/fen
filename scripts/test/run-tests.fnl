;; Busted runner for the workspace: builds the native helpers, isolates every
;; run from the developer's real HOME and XDG trees, and spreads multi-file
;; selections across parallel workers.
;;
;;   fennel scripts/test/run-tests.fnl [test-file-or-dir ...]
;;
;; Environment:
;;   BUSTED_ARGS              extra busted options, shell-split on purpose
;;                            (--filter=foo --shuffle); keep paths in arguments
;;   FEN_TEST_JOBS            workers for multi-file runs (default: CPU count);
;;                            1 runs one serial busted process
;;   FEN_INCLUDE_SMOKE_TESTS  1: include opt-in tests/smoke/ suites
;;   FEN_BUILD_PTY_HELPER     1: also build the fen_pty helper
;;   FEN_TEST_COMPILE_CACHE_DIR  shared Fennel compile cache (kept warm)
;;
;; Selections are cut into chunks (four per worker) and each chunk runs as its
;; own busted process with a fresh HOME/XDG tree, as soon as a worker slot is
;; free, so a few slow files cannot pile up behind one another. Each chunk's
;; output prints whole when it finishes, then a combined `run-tests:` total.

(local fennel (require :fennel))
(set fennel.path (.. fennel.path ";./scripts/?.fnl;./scripts/?/init.fnl"))

(local natives (require :build.natives))

(local PTY-TEST :extensions/adapters/presenters/tui/tests/smoke/pty_test.fnl)
(local BUSTED
       (.. "busted --loaders=lua,fennel"
           " --helper=scripts/test/busted-helper.lua --pattern=_test"))

(fn env [name default]
  (let [v (os.getenv name)]
    (if (and v (not= v "")) v default)))

(fn q [s]
  (.. "'" (string.gsub s "'" "'\\''") "'"))

(fn lines-of [cmd]
  (let [p (assert (io.popen cmd :r))
        out (icollect [l (p:lines)] l)]
    (p:close)
    out))

(fn sh-ok? [cmd]
  (= true (os.execute cmd)))

(fn read-file [path]
  (let [f (io.open path :r)]
    (when f
      (let [data (f:read :*a)]
        (f:close)
        data))))

(fn die [code msg]
  (io.stderr:write (.. "run-tests: " msg "\n"))
  (os.exit code))

;; ----- Selection ----------------------------------------------------------

(fn smoke? []
  (= (env :FEN_INCLUDE_SMOKE_TESTS :0) :1))

(fn find-tests [roots]
  "Test files under `roots`, sorted; tests/smoke/ only when opted in."
  (lines-of (.. "find "
                (table.concat (icollect [_ r (ipairs roots)] (q r)) " ")
                " -type f -name '*_test.fnl'"
                (if (smoke?) "" " ! -path '*/tests/smoke/*'") " | sort")))

(fn selection [args]
  "Files to run. A directory argument expands like the default run, so it does
   not pick up opt-in smoke tests; an explicit file always runs."
  (if (= 0 (length args)) (find-tests [:packages :extensions :spec]) (smoke?)
      args (let [out []]
            (each [_ a (ipairs args)]
              (if (sh-ok? (.. "[ -d " (q a) " ]"))
                  (each [_ f (ipairs (find-tests [a]))]
                    (table.insert out f))
                  (table.insert out a)))
            (if (< 0 (length out)) out args))))

;; ----- Isolation ----------------------------------------------------------

(fn isolated-env [root]
  "Shell assignments giving a run its own HOME and XDG tree under `root`."
  (let [dirs {:HOME :home
              :XDG_CONFIG_HOME :config
              :XDG_STATE_HOME :state
              :XDG_DATA_HOME :data
              :XDG_CACHE_HOME :cache}
        names (doto (icollect [k (pairs dirs)] k)
                (table.sort))]
    (os.execute (.. "mkdir -p "
                    (table.concat (icollect [_ k (ipairs names)]
                                    (q (.. root "/" (. dirs k))))
                                  " ")))
    (table.concat (icollect [_ k (ipairs names)]
                    (.. k "=" (q (.. root "/" (. dirs k)))))
                  " ")))

(fn compile-cache-dir [test-home]
  "The shared compile cache, resolved before HOME is replaced. Sandboxed
   builds (Nix: HOME=/homeless-shelter) cannot create it; fall back to a
   per-run cache so workers and fen-src children still share compiled modules."
  (let [dir (env :FEN_TEST_COMPILE_CACHE_DIR
                 (.. (env :XDG_CACHE_HOME (.. (env :HOME :/tmp) :/.cache))
                     :/fen/fennel-compile-cache))]
    (if (sh-ok? (.. "mkdir -p " (q dir) " 2>/dev/null"))
        dir
        (let [fallback (.. test-home :/compile-cache)]
          (os.execute (.. "mkdir -p " (q fallback)))
          fallback))))

;; ----- Running ------------------------------------------------------------

(fn busted-command [base-env files]
  (.. base-env " " BUSTED " " (env :BUSTED_ARGS "") " "
      (table.concat (icollect [_ f (ipairs files)] (q f)) " ")))

(fn default-jobs []
  (or (tonumber (. (lines-of "getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1")
                   1)) 1))

(fn job-count [n-files]
  (let [args (.. " " (env :BUSTED_ARGS "") " ")
        jobs (if ;; A custom output handler (json, junit, TAP) stays one document.
                 (or (string.find args " %-o") (string.find args " %-%-output"))
                 1
                 (or (tonumber (env :FEN_TEST_JOBS "")) (default-jobs)))]
    (math.max 1 (math.min jobs n-files))))

(fn chunk [files n]
  "Deal `files` round-robin into at most `n` non-empty chunks."
  (let [chunks (fcollect [_ 1 n] [])]
    (each [i f (ipairs files)]
      (table.insert (. chunks (+ 1 (% (- i 1) n))) f))
    (icollect [_ c (ipairs chunks)]
      (when (< 0 (length c)) c))))

(local SUMMARY
       "^(%d+) successe?s? / (%d+) failures? / (%d+) errors? / (%d+) pending : ([%d%.]+) seconds")

(fn add-summaries! [total text]
  (each [line (string.gmatch text "[^\n]+")]
    (let [(ok bad err pend secs) (string.match line SUMMARY)]
      (when ok
        (set total.ok (+ total.ok (tonumber ok)))
        (set total.bad (+ total.bad (tonumber bad)))
        (set total.err (+ total.err (tonumber err)))
        (set total.pend (+ total.pend (tonumber pend)))
        (set total.secs (+ total.secs (tonumber secs)))))))

(fn run-parallel [test-home base-env files jobs]
  "Run chunks of `files` on `jobs` slots; returns the exit status."
  (let [chunks (chunk files (* jobs 4))
        running {}
        total {:ok 0 :bad 0 :err 0 :pend 0 :secs 0}]
    (var next-chunk 1)
    (var active 0)
    (var status 0)

    (fn start! [i]
      (let [dir (.. test-home "/chunk-" i)
            cmd (busted-command (.. base-env " " (isolated-env dir))
                                (. chunks i))
            pid (. (lines-of (.. "( " cmd " > " (q (.. dir :.out))
                                 " 2>&1; echo $? > " (q (.. dir :.status))
                                 " ) </dev/null >/dev/null 2>&1 & echo $!"))
                   1)]
        (tset running i pid)
        (set active (+ active 1))))

    (fn reap! []
      (each [i _ (pairs running)]
        (let [dir (.. test-home "/chunk-" i)
              code (read-file (.. dir :.status))]
          (when (and code (string.match code "%d"))
            (tset running i nil)
            (set active (- active 1))
            (let [out (or (read-file (.. dir :.out)) "")]
              (io.write out)
              (io.flush)
              (add-summaries! total out))
            (let [c (tonumber (string.match code "%d+"))]
              (when (not= c 0) (set status c)))))))

    (local (ok? err)
           (pcall (fn []
                    (while (or (<= next-chunk (length chunks)) (< 0 active))
                      (while (and (< active jobs)
                                  (<= next-chunk (length chunks)))
                        (start! next-chunk)
                        (set next-chunk (+ next-chunk 1)))
                      (reap!)
                      (when (< 0 active)
                        (os.execute "sleep 0.05"))))))
    (when (not ok?)
      ;; Interrupted: stop every chunk still running, then report.
      (each [_ pid (pairs running)]
        (os.execute (.. "kill " pid " 2>/dev/null")))
      (error err 0))
    (print (string.format "run-tests: %d successes / %d failures / %d errors / %d pending : %.1f busted-seconds across %d workers"
                          total.ok total.bad total.err total.pend total.secs
                          jobs))
    status))

(fn main [args]
  (when (not (sh-ok? "command -v busted >/dev/null 2>&1"))
    (die 127
         "missing busted; install dev deps (for example: nix develop, or luarocks --lua-version=5.4 install fennel busted lua-cjson luasocket luafilesystem)"))
  (let [pty? (or (= (env :FEN_BUILD_PTY_HELPER "") :1) (smoke?)
                 (accumulate [x false _ a (ipairs args)] (or x (= a PTY-TEST))))]
    (when (not (natives.build! {:include {:fen_pty pty?}
                                :log-prefix :run-tests}))
      (die 1 "native helper build failed")))
  (let [files (selection args)
        test-home (. (lines-of (.. "mktemp -d "
                                   (q (.. (env :TMPDIR :/tmp)
                                          :/fen-test-home.XXXXXX))))
                     1)
        cache (compile-cache-dir test-home)
        base-env (.. "FEN_TEST_HOME=" (q test-home)
                     " FEN_TEST_COMPILE_CACHE_DIR=" (q cache) " "
                     (isolated-env test-home))
        jobs (job-count (length files))
        (ok? result) (pcall #(if (<= jobs 1)
                                 (let [(_ _ code) (os.execute (busted-command base-env
                                                                              files))]
                                   code)
                                 (run-parallel test-home base-env files jobs)))]
    (os.execute (.. "rm -rf " (q test-home)))
    (if ok?
        (os.exit (or result 1))
        (if (string.find (tostring result) "interrupted")
            (os.exit 130)
            (error result 0)))))

(main arg)

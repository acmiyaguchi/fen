;; Process helpers for the workspace's Fennel scripts: environment, quoting,
;; command output, and a parallel job pool. Stock Lua only (io.popen and
;; os.execute), so scripts run under any `fennel` before rocks are installed.
;;
;;   (local proc (require :lib.proc))   ; with ./scripts/?.fnl on fennel.path

(local M {})

(fn M.env [name ?default]
  "Environment variable `name`, or `?default` when unset or empty."
  (let [v (os.getenv name)]
    (if (and v (not= v "")) v ?default)))

(fn M.q [s]
  "Quote `s` as one POSIX shell word."
  (.. "'" (string.gsub (tostring s) "'" "'\\''") "'"))

(fn M.output [cmd]
  "Everything `cmd` writes to stdout, trailing whitespace removed."
  (let [p (assert (io.popen cmd :r))
        out (p:read :*a)]
    (p:close)
    (pick-values 1 (string.gsub out "%s+$" ""))))

(fn M.lines [cmd]
  "The lines `cmd` writes to stdout."
  (let [p (assert (io.popen cmd :r))
        out (icollect [l (p:lines)] l)]
    (p:close)
    out))

(fn M.ok? [cmd]
  "True when `cmd` exits 0."
  (= true (os.execute cmd)))

(fn M.read [path]
  "Contents of `path`, or nil when it cannot be read."
  (let [f (io.open path :r)]
    (when f
      (let [data (f:read :*a)]
        (f:close)
        data))))

(fn M.exists? [path]
  (let [f (io.open path :r)]
    (when f (f:close))
    (not= nil f)))

(fn M.split-lines [text]
  (icollect [l (string.gmatch (or text "") "[^\n]+")]
    l))

(fn M.tail [text n ?keep]
  "The last `n` lines of `text` that `?keep` accepts, each indented 4 spaces,
   as one string (empty when none)."
  (let [kept (icollect [_ l (ipairs (M.split-lines text))]
               (when (or (not ?keep) (?keep l)) l))
        from (math.max 1 (+ 1 (- (length kept) n)))]
    (table.concat (fcollect [i from (length kept)]
                    (.. "    " (. kept i) "\n")))))

(fn M.mktemp-dir [prefix]
  "A fresh directory under TMPDIR named `prefix`.XXXXXX."
  (M.output (.. "mktemp -d "
                (M.q (.. (M.env :TMPDIR :/tmp) "/" prefix :.XXXXXX)))))

(fn M.rm-rf [path]
  (os.execute (.. "rm -rf " (M.q path))))

(fn M.cpu-count [?fallback]
  (or (tonumber (M.output (.. "getconf _NPROCESSORS_ONLN 2>/dev/null || echo "
                              (or ?fallback 1)))) (or ?fallback 1)))

(fn M.pool! [jobs slots]
  "Run `jobs` as background shell commands on `slots` parallel slots.
   A job is {:cmd string-or-(fn [slot] string) :done (fn [code output slot])}.
   `slot` is 1..slots, so a job can use per-slot resources (a server port).
   `done` runs when the job exits, with its exit code and combined
   stdout/stderr; it may return a list of further jobs, which run next.
   Jobs start in order. On error or interrupt every running job is killed and
   the error re-raised."
  (let [work (M.mktemp-dir :fen-pool)
        queue (icollect [_ j (ipairs jobs)] j)
        running {}
        free (fcollect [i slots 1 -1] i)]
    (var seq 0)

    (fn start! [job]
      (set seq (+ seq 1))
      (let [slot (table.remove free)
            base (.. work "/" seq)
            cmd (if (= (type job.cmd) :function) (job.cmd slot) job.cmd)
            ;; The status file appears atomically (mv), so a reader never
            ;; sees it half-written.
            pid (M.output (.. "( ( " cmd " ) </dev/null > "
                              (M.q (.. base :.out)) " 2>&1; echo $? > "
                              (M.q (.. base :.tmp)) " && mv "
                              (M.q (.. base :.tmp)) " " (M.q (.. base :.status))
                              " ) >/dev/null 2>&1 &" " echo $!"))]
        (tset running base {: job : slot : pid})))

    (fn reap! []
      (each [base r (pairs running)]
        (let [status (M.read (.. base :.status))]
          (when status
            (tset running base nil)
            (table.insert free r.slot)
            (let [more (r.job.done (tonumber (string.match status "%d+"))
                                   (or (M.read (.. base :.out)) "") r.slot)]
              (each [i j (ipairs (or more []))]
                (table.insert queue i j)))))))

    (let [(ok? err) (pcall (fn []
                             (while (or (< 0 (length queue)) (next running))
                               (while (and (< 0 (length free))
                                           (< 0 (length queue)))
                                 (start! (table.remove queue 1)))
                               (reap!)
                               (when (next running)
                                 (os.execute "sleep 0.05")))))]
      (when (not ok?)
        (each [_ r (pairs running)]
          (os.execute (.. "kill " r.pid " 2>/dev/null"))))
      (M.rm-rf work)
      (when (not ok?) (error err 0)))))

M

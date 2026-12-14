;; The workspace's native Lua C modules, built in place for tests and dev tools.
;;
;;   fennel scripts/build/natives.fnl [--pty]   # build what is missing or stale
;;   (local natives (require :build.natives))   # from other scripts
;;
;; One definition per module, so the platform rules live here once: Lua C
;; modules resolve lua_* symbols from the host interpreter, which Linux allows
;; in a -shared object and macOS only in a bundle with dynamic lookup.
;; Inputs: CC (default cc), CFLAGS (default -O2 -fPIC -Wall), LUA_INCDIR
;; (default /usr/include/lua5.4), CURL_INCDIR and CURL_LIBDIR (optional).
;; Release builds compile these through the rockspecs and Nix instead.

(local M {})

(fn env [name default]
  (let [v (os.getenv name)]
    (if (and v (not= v "")) v default)))

(fn q [s]
  (.. "'" (string.gsub s "'" "'\\''") "'"))

(fn command-output [cmd]
  (let [p (assert (io.popen cmd :r))
        out (p:read :*a)]
    (p:close)
    (string.gsub out "%s+$" "")))

(fn M.shared-flags []
  "Link flags for a Lua C module on this host."
  (if (= (command-output "uname -s") :Darwin)
      "-bundle -undefined dynamic_lookup"
      "-shared"))

(fn M.modules []
  "Every workspace native module: {:name :out :sources :flags :libs :optional?}.
   :sources lists the C files and headers a rebuild depends on; the first is
   compiled. :optional? modules build only when asked for."
  (let [curl-inc (env :CURL_INCDIR nil)
        curl-lib (env :CURL_LIBDIR nil)
        tui :extensions/adapters/presenters/tui]
    [{:name :termbox2
      :out (.. tui :/dist/termbox2.so)
      :sources [(.. tui :/vendor/lua_termbox2.c) (.. tui :/vendor/termbox2.h)]
      :flags [(.. :-I tui :/vendor)]}
     {:name :fen_http
      :out :packages/util/dist/fen_http.so
      :sources [:packages/util/vendor/fen_http.c]
      :flags (if curl-inc [(.. :-I curl-inc)] [])
      :libs (if curl-lib [(.. :-L curl-lib) :-lcurl] [:-lcurl])}
     {:name :fen_process
      :out :packages/util/dist/fen_process.so
      :sources [:packages/util/vendor/fen_process.c]}
     {:name :fen_random
      :out :packages/util/dist/fen_random.so
      :sources [:packages/util/vendor/fen_random.c]}
     {:name :fen_pty
      :out :packages/testing/dist/fen_pty.so
      :sources [:packages/testing/vendor/fen_pty.c]
      :libs [:-lutil]
      :optional? true}]))

(fn newer? [a b]
  "True when file `a` is newer than file `b` (POSIX test -nt)."
  (= 0 (select 3 (os.execute (.. "[ " (q a) " -nt " (q b) " ]")))))

(fn exists? [path]
  (let [f (io.open path :r)]
    (when f (f:close))
    (not= nil f)))

(fn stale? [m]
  (or (not (exists? m.out))
      (accumulate [hit false _ src (ipairs m.sources)]
        (or hit (newer? src m.out)))))

(fn M.compile-command [m]
  "The compiler command line for module `m`."
  (table.concat (doto [(env :CC :cc)
                       (env :CFLAGS "-O2 -fPIC -Wall")
                       (.. :-I (q (env :LUA_INCDIR :/usr/include/lua5.4)))]
                  (#(each [_ f (ipairs (or m.flags []))]
                      (table.insert $1 (q f))))
                  (table.insert (M.shared-flags))
                  (table.insert (q (. m.sources 1)))
                  (#(each [_ l (ipairs (or m.libs []))]
                      (table.insert $1 (q l))))
                  (table.insert (.. "-o " (q m.out)))) " "))

(fn M.build! [?opts]
  "Build each missing or stale module; optional ones only when named in
   (. opts :include). Returns true when every requested module is built."
  (let [wanted (or (?. ?opts :include) {})
        prefix (or (?. ?opts :log-prefix) :natives)]
    (accumulate [ok true _ m (ipairs (M.modules)) &until (not ok)]
      (if (and (or (not m.optional?) (. wanted m.name)) (stale? m))
          (do
            (io.stderr:write (.. prefix ": building " m.out "\n"))
            (os.execute (.. "mkdir -p " (q (string.match m.out "^(.*)/"))))
            (if (os.execute (M.compile-command m))
                true
                (do
                  (io.stderr:write (.. prefix ": failed to build " m.name "\n"))
                  false)))
          true))))

(when (string.find (or (?. arg 0) "") "natives%.fnl$")
  (let [pty? (accumulate [x false _ a (ipairs arg)] (or x (= a :--pty)))]
    (os.exit (if (M.build! {:include {:fen_pty pty?}}) 0 1))))

M

;; Drive the real reload-core! over two isolated modules at the core pass's
;; yields and compare each swap, failure record and retry with replay.qnt.
(local fennel (require :fennel))
(local testing (require :fen.testing))
(local json (require :fen.util.json))
(local checksum (require :fen.util.checksum))
(local default-checksum (require :fen.util.checksum.backends.default))
(local state (require :fen.core.extensions.state))
(local compiler (require :fen.core.extensions.loader.compiler))
(local lifecycle (require :fen.core.extensions.loader.reloadable))
(local reload (require :fen.core.extensions.loader.reload))
(local corrupt? (= (os.getenv :FEN_SPEC_CONFORM_CORRUPT) "1"))

;; Mirrors replay.qnt: each action's error for the first and second module.
(local CASES {:success [:none :none]
              :failFirst [:exec :none]
              :failSecond [:none :exec]
              :failBoth [:exec :exec]
              :compileError [:compile :none]})

(local IDLE 0)
(local CORE1 4)
(local CORE2 5)
(local AFTERCORE 6)
(local A :fen.spec.reload.a)
(local B :fen.spec.reload.b)
(local KEYS [:pc
             :c1
             :c2
             :dirty
             :outcome
             :holder
             :cancelReq
             :recover
             :registries
             :ext
             :regv])

(fn int [n] (tonumber (. n "#bigint")))

(fn var-of [st name]
  (let [key (.. "replay::reload::" name)
        v (. st key)]
    (assert (not= nil v) (.. "ITF state lacks " key))
    (if (= (type v) :table) (int v) v)))

(fn source [version tag]
  (.. "(when (. _G.FEN_SPEC_RELOAD_FAIL " (fennel.view tag) ")\n"
      "  (error \"injected failure " tag "\"))\n" "{:version " version "}\n"))

(fn install! [finally]
  "Two temp .fnl modules seen as the whole core set, with real fingerprints."
  (let [dir (testing.make-tmpdir)
        files {A (.. dir "/fen/spec/reload/a.fnl")
               B (.. dir "/fen/spec/reload/b.fnl")}
        saved {:fennel-path fennel.path
               :reloadable lifecycle.core-reloadable?
               :fingerprint checksum.module-fingerprint
               :compile compiler.compile!
               :fps state.reload-fingerprints
               :failures state.reload-core-failures}
        env {: dir : files :fail {} :compile-fail? false :compiles 0}]
    (finally (fn []
               (set fennel.path saved.fennel-path)
               (set lifecycle.core-reloadable? saved.reloadable)
               (set checksum.module-fingerprint saved.fingerprint)
               (set compiler.compile! saved.compile)
               (set state.reload-fingerprints saved.fps)
               (set state.reload-core-failures saved.failures)
               (set _G.FEN_SPEC_RELOAD_FAIL nil)
               (tset package.loaded A nil)
               (tset package.loaded B nil)
               (testing.rmtree dir)))
    (set fennel.path (.. dir "/?.fnl;" fennel.path))
    (set _G.FEN_SPEC_RELOAD_FAIL env.fail)
    (set lifecycle.core-reloadable? #(or (= $1 A) (= $1 B)))
    (set checksum.module-fingerprint
         #(let [file (. files $1)]
            (when file (default-checksum.file-fingerprint file))))
    (set compiler.compile!
         (fn [candidates ?yield]
           (set env.compiles (+ env.compiles 1))
           (if env.compile-fail?
               {:status :failed :error "injected compile failure"}
               (saved.compile candidates ?yield))))
    env))

(fn reset! [env]
  "Load version 0 of both modules, baseline their fingerprints, then put
   version 1 on disk for the replayed pass."
  (set state.reload-fingerprints {})
  (set state.reload-core-failures {})
  (each [k (pairs env.fail)] (tset env.fail k nil))
  (set env.compile-fail? false)
  (set env.compiles 0)
  (testing.write-file (. env.files A) (source 0 :a))
  (testing.write-file (. env.files B) (source 0 :b))
  (tset package.loaded A nil)
  (tset package.loaded B nil)
  (set env.a (require A))
  (set env.b (require B))
  (assert.are.equal 0 env.a.version)
  (reload.snapshot-core!)
  (testing.write-file (. env.files A) (source 1 :a))
  (testing.write-file (. env.files B) (source 1 :b)))

(fn committed? [env m]
  (= (. state.reload-fingerprints (.. "module:" m))
     (. (default-checksum.file-fingerprint (. env.files m)) :fingerprint)))

(fn check [env st where compile-failed?]
  (let [pc (var-of st :pc)
        c1 (var-of st :c1)
        c2 (var-of st :c2)
        want-c1 (if (and corrupt? (>= pc CORE2)) 1 c1)
        recorded? (not= nil (next state.reload-core-failures))]
    ;; In-place install keeps each export table's identity.
    (assert.are.equal env.a (. package.loaded A) where)
    (assert.are.equal env.b (. package.loaded B) where)
    (assert.are.equal want-c1 env.a.version (.. where " c1"))
    (assert.are.equal c2 env.b.version (.. where " c2"))
    ;; A fingerprint is committed exactly for a swapped module; a failed one
    ;; stays uncommitted so the next reload retries it.
    (assert.are.equal (= c1 1) (committed? env A) (.. where " fingerprint a"))
    (assert.are.equal (= c2 1) (committed? env B) (.. where " fingerprint b"))
    (assert.are.equal (var-of st :dirty) (or recorded? compile-failed?)
                      (.. where " dirty"))))

(fn replay [path env seen]
  (reset! env)
  (let [states (. (json.decode (testing.read-file! path)) :states)
        action (. states 2 "mbt::actionTaken")
        [first second] (assert (. CASES action)
                               (.. path ": unknown action " (tostring action)))]
    (tset seen action true)
    (var co nil)
    (var result nil)
    (var compile-failed? false)

    (fn finish! [where]
      (let [(ok? count failures summary) (coroutine.resume co)]
        (assert ok? (tostring count))
        (assert.are.equal :dead (coroutine.status co) where)
        (set result {: count : failures : summary})
        (set compile-failed? (= first :compile))))

    (fn step! [prev where]
      (if (= prev IDLE)
          (set co (coroutine.create #(reload.reload-core! coroutine.yield)))
          (= prev CORE1)
          (do
            (set env.compile-fail? (= first :compile))
            (tset env.fail :a (= first :exec))
            (if (= first :compile)
                (finish! where)
                (let [(ok? ev) (coroutine.resume co)]
                  (assert ok? (tostring ev))
                  (assert.are.same {:phase :core :module A} ev where))))
          (= prev CORE2)
          (do
            (tset env.fail :b (= second :exec))
            (let [(ok? ev) (coroutine.resume co)]
              (assert ok? (tostring ev))
              (assert.are.same {:phase :core :module B} ev where)))
          (and (= prev AFTERCORE) (= :suspended (coroutine.status co)))
          (finish! where)))

    (each [i st (ipairs states)]
      (each [_ k (ipairs KEYS)] (var-of st k))
      (assert.are.equal (if (= i 1) :init action) (. st "mbt::actionTaken"))
      (assert.is_false (var-of st :recover))
      (assert.is_false (var-of st :cancelReq))
      (assert.are.equal "" (var-of st :outcome))
      (let [where (string.format "%s %s step %d" path action (- i 1))]
        (when (> i 1)
          (step! (var-of (. states (- i 1)) :pc) where))
        (assert.are.equal (> i 1) (var-of st :holder) where)
        (check env st where compile-failed?)))
    (let [last (. states (length states))
          where (.. path " " action " end")
          dirty? (var-of last :dirty)]
      (when (= :suspended (coroutine.status co)) (finish! where))
      (assert.are.equal 1 env.compiles where)
      (assert.are.equal (+ (var-of last :c1) (var-of last :c2)) result.count
                        where)
      (assert.are.equal dirty? (> (length result.failures) 0) where)
      (assert.are.equal (if (= first :compile) 1
                            (+ (if (= first :exec) 1 0)
                               (if (= second :exec) 1 0)))
                        (length result.failures) where)
      ;; Retry: with the transient failures gone and no file edited, the
      ;; recorded failures alone must make the next pass reload everything.
      (set env.compile-fail? false)
      (tset env.fail :a false)
      (tset env.fail :b false)
      (let [(count failures) (reload.reload-core!)]
        (assert.are.same [] failures (.. where " retry"))
        (assert.are.equal (if dirty? 2 0) count (.. where " retry count"))
        (assert.are.equal 1 env.a.version (.. where " retry a"))
        (assert.are.equal 1 env.b.version (.. where " retry b"))
        (assert.is_true (committed? env A) (.. where " retry fingerprint a"))
        (assert.is_true (committed? env B) (.. where " retry fingerprint b"))
        (assert.is_nil (next state.reload-core-failures)
                       (.. where " retry record"))))))

(describe "reload core pass refinement #slow #spec"
          (fn []
            (it "swaps, records and retries modules as replay.qnt does"
                (fn []
                  (let [env (install! finally)
                        seen {}
                        paths (testing.quint-traces {:cwd "spec/core/reload"
                                                     :model "replay.qnt"
                                                     :main :replay
                                                     :mbt true
                                                     :samples 1
                                                     :samples-env false
                                                     :max-steps 6
                                                     :runs [{:step :success}
                                                            {:step :failFirst}
                                                            {:step :failSecond}
                                                            {:step :failBoth}
                                                            {:step :compileError}]}
                                                    finally)]
                    (assert.are.equal 5 (length paths))
                    (each [_ path (ipairs paths)]
                      (replay path env seen))
                    (each [action (pairs CASES)]
                      (assert (. seen action) (.. "missing case " action))))))))

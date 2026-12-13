;; Seeded property testing for Busted suites.
;;
;; `(prop.check name gen property ?opts)` draws `opts.n` (default 100) values
;; from `gen` and calls `(property value)` on each. A case fails when the
;; property returns false/nil or raises. The failing case is shrunk by
;; regenerating it from the same case seed at smaller sizes, then `check`
;; raises a message with the property name, seed, case index, size, and a
;; fennel.view rendering of the smallest failing input. Success returns true
;; and prints nothing. `prop.run` takes the same arguments and returns the
;; result table instead of raising.
;;
;; Seed: `opts.seed`, else `FEN_PROP_SEED` (read at check time), else a fixed
;; default, so runs are reproducible; rerun a failure with the reported seed.
;; Sizes grow linearly from 0 to `opts.max-size` (default 30) across cases.
;;
;; Generators are plain `(fn [rng size] value)`. `rng` is a portable xorshift32
;; stream (integer ops only, no math.random) with `(rng:int lo hi)` (inclusive,
;; span <= 2^32) and `(rng:float)` in [0, 1). The module holds no state and
;; touches no io/os at load.

(local M {})

(local MASK 0xffffffff)
(local DEFAULT-SEED 0x5eed)

(local Rng {})
(set Rng.__index Rng)

(fn Rng.next [self]
  (var x self.state)
  (set x (band (bxor x (lshift x 13)) MASK))
  (set x (bxor x (rshift x 17)))
  (set x (band (bxor x (lshift x 5)) MASK))
  (set self.state x)
  x)

(fn Rng.int [self lo hi]
  (let [span (+ (- hi lo) 1)]
    (assert (and (<= lo hi) (<= span 0x100000000))
            (.. "prop rng:int bad range " lo " " hi))
    (+ lo (% (self:next) span))))

(fn Rng.float [self]
  (/ (self:next) 4294967296.0))

(fn M.rng [seed]
  "Fresh xorshift32 stream; any integer seed (0 is remapped)."
  (let [s (band (math.tointeger seed) MASK)]
    (setmetatable {:state (if (= s 0) DEFAULT-SEED s)} Rng)))

(fn case-seed [seed i]
  ;; Mix seed and case index so every case is reproducible on its own.
  (let [r (M.rng (bxor seed (band (* i 0x9e3779b9) MASK)))]
    (r:next)
    (r:next)))

;; Generators

(fn M.constant [v] (fn [] v))
(fn M.fmap [f gen]
  (fn [rng size] (f (gen rng size))))

(fn M.int [lo hi] (fn [rng] (rng:int lo hi)))
(fn M.bool []
  (fn [rng] (= 1 (rng:int 0 1))))

(fn M.float [?lo ?hi]
  (let [lo (or ?lo -1000.0)
        hi (or ?hi 1000.0)]
    (fn [rng]
      (+ lo (* (- hi lo) (rng:float))))))

(fn M.choose [xs]
  (fn [rng]
    (. xs (rng:int 1 (length xs)))))

(fn M.one-of [gens]
  (fn [rng size]
    ((. gens (rng:int 1 (length gens))) rng size)))

(fn M.frequency [pairs]
  "pairs: [[weight gen] ...] with positive integer weights."
  (var total 0)
  (each [_ [w] (ipairs pairs)] (set total (+ total w)))
  (fn [rng size]
    (var pick (rng:int 1 total))
    (var out nil)
    (each [_ [w gen] (ipairs pairs) &until out]
      (if (<= pick w) (set out (gen rng size)) (set pick (- pick w))))
    out))

(fn len-for [rng size ?max]
  (rng:int 0 (if ?max (math.min ?max size) size)))

(fn M.list [gen ?max]
  (fn [rng size]
    (fcollect [_ 1 (len-for rng size ?max)] (gen rng size))))

;; Single-character generators for M.string.
(set M.ascii-char (fn [rng] (string.char (rng:int 32 126))))
(set M.byte-char (fn [rng] (string.char (rng:int 0 255))))

(fn utf8-encode [cp]
  (if (< cp 0x80) (string.char cp) (< cp 0x800)
      (string.char (bor 0xc0 (rshift cp 6)) (bor 0x80 (band cp 0x3f)))
      (< cp 0x10000) (string.char (bor 0xe0 (rshift cp 12))
                                 (bor 0x80 (band (rshift cp 6) 0x3f))
                                 (bor 0x80 (band cp 0x3f)))
      (string.char (bor 0xf0 (rshift cp 18))
                   (bor 0x80 (band (rshift cp 12) 0x3f))
                   (bor 0x80 (band (rshift cp 6) 0x3f))
                   (bor 0x80 (band cp 0x3f)))))

(fn M.utf8-char [rng]
  "A valid UTF-8 scalar value, biased toward each encoded length equally."
  (let [cp (case (rng:int 1 4)
             1 (rng:int 0 0x7f)
             2 (rng:int 0x80 0x7ff)
             3 (let [c (rng:int 0x800 0xfffd)]
                 (if (and (<= 0xd800 c) (<= c 0xdfff)) 0xfffd c))
             _ (rng:int 0x10000 0x10ffff))]
    (utf8-encode cp)))

(fn M.string [?char-gen ?max]
  "String of chars from ?char-gen (default printable ASCII)."
  (let [chars (M.list (or ?char-gen M.ascii-char) ?max)]
    (fn [rng size] (table.concat (chars rng size)))))

(fn M.bytes [?max] (M.string M.byte-char ?max))
(fn M.utf8-string [?max] (M.string M.utf8-char ?max))

(fn M.map [key-gen val-gen ?max]
  (fn [rng size]
    (let [out {}]
      (for [_ 1 (len-for rng size ?max)]
        (let [k (key-gen rng size)]
          (when (not= k nil) (tset out k (val-gen rng size)))))
      out)))

(fn M.recursive [leaf branch ?depth]
  "Trees up to ?depth (default 3) levels: `(branch child-gen)` builds a
   container generator from the next-shallower generator."
  (fn at [d]
    (if (<= d 0) leaf (let [inner (branch (at (- d 1)))]
                        (fn [rng size]
                          (if (= 0 (rng:int 0 2)) (leaf rng size)
                              (inner rng size))))))

  (at (or ?depth 3)))

;; Runner

(fn render [v]
  (let [(ok? fennel) (pcall require :fennel)]
    (if ok? (fennel.view v) (tostring v))))

(fn fails? [property value]
  (let [(ok? res) (pcall property value)]
    (if (not ok?) (values true (tostring res))
        (not res) (values true nil)
        false)))

(fn resolve-seed [opts]
  (let [env (and os os.getenv (tonumber (os.getenv :FEN_PROP_SEED)))]
    (or opts.seed (and env (math.tointeger env)) DEFAULT-SEED)))

(fn M.run [name gen property ?opts]
  "Like check, but returns {:ok? :seed ...} with :index :size :value :error
   :original (pre-shrink value) on failure instead of raising."
  (let [opts (or ?opts {})
        n (or opts.n 100)
        max-size (or opts.max-size 30)
        seed (resolve-seed opts)]
    (var result {:ok? true : name : seed})
    (for [i 1 n &until (not result.ok?)]
      (let [cs (case-seed seed i)
            size (// (* (- i 1) max-size) (math.max 1 (- n 1)))
            value (gen (M.rng cs) size)
            (failed? err) (fails? property value)]
        (when failed?
          (set result {:ok? false
                       : name
                       : seed
                       :index i
                       : size
                       : value
                       :error err
                       :original value})
          ;; Shrink: smallest size that still fails from the same case seed.
          (for [s 0 (- size 1) &until (not= result.size size)]
            (let [v (gen (M.rng cs) s)
                  (f? e) (fails? property v)]
              (when f?
                (set result.size s)
                (set result.value v)
                (set result.error e)))))))
    result))

(fn M.check [name gen property ?opts]
  "Run property over generated cases; raise a reproducible report on failure."
  (let [r (M.run name gen property ?opts)]
    (when (not r.ok?)
      (error (string.format "property %q failed (seed %d, case %d, size %d; rerun with FEN_PROP_SEED=%d)\ninput: %s%s"
                            name r.seed r.index r.size r.seed (render r.value)
                            (if r.error (.. "\nerror: " r.error) ""))
             0))
    true))

M

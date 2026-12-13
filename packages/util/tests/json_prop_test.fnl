;; Differential property tests: fen.util.json.pure against lua-cjson (#694).
;; Values are generated as abstract trees and built once per backend (each has its
;; own null/empty_array/array_mt sentinels). Rerun a failure with FEN_PROP_SEED.

(local prop (require :fen.testing.prop))
(local pure (require :fen.util.json.pure))
(local (cjson? cjson) (pcall require :cjson))

(when cjson?
  (cjson.decode_array_with_array_mt true))

(pure.decode_array_with_array_mt true)

(local N 200)

(fn canon [lib v]
  "Backend-independent rendering of a decoded value (any NaN renders alike)."
  (let [tv (type v)]
    (if (= v lib.null) "<null>" (and (= tv :number) (not= v v)) "nan"
        (= tv :number) (.. (math.type v) ":" (string.format "%.17g" v))
        (= tv :string) (string.format "%q" v) (= tv :table)
        (let [keys (icollect [k (pairs v)] k)]
          (table.sort keys #(< (tostring $1) (tostring $2)))
          (.. (if (= (getmetatable v) lib.array_mt) "A{" "{")
              (table.concat (icollect [_ k (ipairs keys)]
                              (.. (canon lib k) "=" (canon lib (. v k))))
                            ",") "}")) (.. tv ":" (tostring v)))))

;;; Value trees

(local INTS [0
             1
             -1
             2147483647
             2147483648
             -2147483648
             -2147483649
             4294967296
             9007199254740991
             9007199254740992
             9007199254740993
             -9007199254740993
             99999999999999
             100000000000000
             math.maxinteger
             math.mininteger])

(local FLOATS [(/ 0 0)
               (/ 1 0)
               (/ -1 0)
               -0.0
               0.0
               5e-324
               2.2250738585072014e-308
               1e300
               1.7976931348623157e308
               0.1
               (/ 1 3)
               123456789012345.0
               2147483648.0
               9007199254740992.0
               1e-7
               -1.5e-300])

;; Integer keys past cjson's C-int index range, alone (mixing them with small
;; integer keys is undefined, iteration-order dependent behaviour in cjson).
(local BIG-KEYS [2147483646
                 2147483647
                 2147483648
                 2147483649
                 4294967296
                 9007199254740992
                 -2147483649
                 0
                 -1
                 1.5])

(local gen-leaf (prop.frequency [[2 (prop.constant [:null])]
                                 [1 (prop.constant [:empty])]
                                 [1 (prop.fmap #[:bool $] (prop.bool))]
                                 [2
                                  (prop.fmap #[:num $]
                                             (prop.int -1000000 1000000))]
                                 [2 (prop.fmap #[:num $] (prop.choose INTS))]
                                 [2
                                  (prop.fmap #[:num $] (prop.float -1e6 1e6))]
                                 [2 (prop.fmap #[:num $] (prop.choose FLOATS))]
                                 [3 (prop.fmap #[:str $] (prop.bytes 12))]
                                 [2 (prop.fmap #[:str $] (prop.utf8-string 8))]
                                 [1
                                  (prop.fmap #[:bigkey $]
                                             (prop.choose BIG-KEYS))]
                                 [1 (prop.constant [:spoof])]]))

(fn gen-key [rng size]
  (if (= 0 (rng:int 0 2)) (rng:int 1 20) ((prop.bytes 6) rng size)))

(local gen-value (prop.recursive gen-leaf
                                 (fn [child]
                                   (prop.one-of [(prop.fmap #[:arr $ false]
                                                            (prop.list child 6))
                                                 (prop.fmap #[:arr $ true]
                                                            (prop.list child 6))
                                                 (fn [rng size]
                                                   [:map
                                                    ((prop.list (fn [r s]
                                                                  [(gen-key r s)
                                                                   (child r s)])
                                                                6) rng size)])]))
                                 4))

(fn build [lib node]
  (case node
    [:null] lib.null
    [:empty] lib.empty_array
    [:bool b] b
    [:num n] n
    [:str s] s
    [:bigkey k] {k true}
    [:spoof] (setmetatable {:a 1} {:__metatable lib.array_mt})
    [:arr items mt?] (let [t (icollect [_ item (ipairs items)]
                               (build lib item))]
                       (if mt? (setmetatable t lib.array_mt) t))
    [:map entries] (let [t {}]
                     (each [_ [k v] (ipairs entries)]
                       (tset t k (build lib v)))
                     t)))

(fn encode-both [node]
  (let [(ok-c out-c) (pcall cjson.encode (build cjson node))
        (ok-p out-p) (pcall pure.encode (build pure node))]
    (values ok-c out-c ok-p out-p)))

(fn report [what a b]
  (error (.. what ":\n  cjson: " (tostring a) "\n  pure:  " (tostring b)) 0))

;;; JSON texts, valid and mutated

(local NUMBER-TOKENS ["0"
                      "-0"
                      "01"
                      "-01"
                      "1."
                      "-1."
                      ".5"
                      "-.5"
                      "+.5"
                      "+1"
                      "+-1"
                      "1e"
                      "1e+"
                      "1E+2"
                      "1e-2"
                      "1.e5"
                      "0.e1"
                      "1e400"
                      "-1e400"
                      "1e-400"
                      "1e99999999999999999999"
                      "0x10"
                      "-0x10"
                      "0x"
                      "0x.8"
                      "0x1p4"
                      "0x1P-2"
                      "0x1p"
                      "0xg"
                      "inf"
                      "-inf"
                      "+inf"
                      "Infinity"
                      "infinit"
                      "NaN"
                      "nan(1_a)"
                      "nan("
                      "-nan"
                      "-"
                      "+"
                      "."
                      "e1"
                      "12345678901234567890"
                      "9007199254740993"
                      "1.7976931348623157e308"
                      "4.9e-324"
                      "123abc"])

(local INSERT-BYTES ["\000"
                     "\001"
                     "\t"
                     "\n"
                     "\r"
                     "\012"
                     "\011"
                     " "
                     "\""
                     "\\"
                     ","
                     ":"
                     "["
                     "]"
                     "{"
                     "}"
                     "-"
                     "+"
                     "."
                     "e"
                     "0"
                     "9"
                     "x"
                     "n"
                     "u"
                     "\127"
                     "\200"
                     "\255"])

(fn mutate [rng text]
  (var t text)
  (for [_ 1 (rng:int 1 3)]
    (let [pos (rng:int 1 (+ (length t) 1))
          before (string.sub t 1 (- pos 1))]
      (case (rng:int 1 4)
        1 (set t
               (.. before ((prop.choose INSERT-BYTES) rng) (string.sub t pos)))
        2 (set t (.. before (prop.byte-char rng) (string.sub t pos)))
        3 (set t (.. before (string.sub t (+ pos 1))))
        _ (set t (.. before ((prop.choose NUMBER-TOKENS) rng)
                     (string.sub t pos))))))
  t)

(fn gen-text [rng size]
  (let [node (gen-value rng size)
        (ok? text) (pcall cjson.encode (build cjson node))
        base (if ok? text "[1,\"a\",null]")]
    (case (rng:int 1 4)
      1 base
      2 (mutate rng base)
      3 ((prop.choose NUMBER-TOKENS) rng)
      _ (.. "[" ((prop.choose NUMBER-TOKENS) rng) ","
            ((prop.choose NUMBER-TOKENS) rng) "]"))))

(describe "util.json.pure differential properties against lua-cjson"
          (fn []
            (if (not cjson?)
                (pending "lua-cjson is not available on this host")
                (do
                  (it "encodes generated values to the same JSON, or both raise"
                      (fn []
                        (prop.check "encode agrees" gen-value
                                    (fn [node]
                                      (let [(ok-c out-c ok-p out-p) (encode-both node)]
                                        (when (not= ok-c ok-p)
                                          (report "encode outcome differs"
                                                  out-c out-p))
                                        (when (and ok-c
                                                   (not= (canon cjson
                                                                (cjson.decode out-c))
                                                         (canon cjson
                                                                (cjson.decode out-p))))
                                          (report "encoded JSON differs" out-c
                                                  out-p))
                                        true))
                                    {:n N})))
                  (it "round-trips decode(encode v) to a fixed point on both backends"
                      (fn []
                        (prop.check "round trip" gen-value
                                    (fn [node]
                                      (each [_ lib (ipairs [cjson pure])]
                                        (let [(ok? text) (pcall lib.encode
                                                                (build lib node))]
                                          (when ok?
                                            (let [once (lib.decode text)
                                                  twice (lib.decode (lib.encode once))]
                                              (when (not= (canon lib once)
                                                          (canon lib twice))
                                                (report "not a fixed point"
                                                        (canon lib once)
                                                        (canon lib twice)))))))
                                      true)
                                    {:n N})))
                  (it "round-trips every byte string exactly"
                      (fn []
                        (prop.check "string round trip" (prop.bytes 40)
                                    (fn [s]
                                      (and (= s (pure.decode (pure.encode s)))
                                           (= s (cjson.decode (pure.encode s)))
                                           (= (cjson.encode s) (pure.encode s))))
                                    {:n N})))
                  (it "decodes generated and mutated texts alike: same accept/reject and value"
                      (fn []
                        (prop.check "decode agrees" gen-text
                                    (fn [text]
                                      (let [(ok-c v-c) (pcall cjson.decode text)
                                            (ok-p v-p) (pcall pure.decode text)]
                                        (when (not= ok-c ok-p)
                                          (report (string.format "decode outcome differs for %q"
                                                                 text)
                                                  v-c v-p))
                                        (when (and ok-c
                                                   (not= (canon cjson v-c)
                                                         (canon pure v-p)))
                                          (report (string.format "decoded value differs for %q"
                                                                 text)
                                                  (canon cjson v-c)
                                                  (canon pure v-p)))
                                        true))
                                    {:n (* 2 N)})))))))

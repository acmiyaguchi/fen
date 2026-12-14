;; Pure-Fennel cjson stand-in that fen.util.json falls back to when lua-cjson is unusable.
;; Mirrors lua-cjson 2.1.0.10 with fen's configuration (default decode_invalid_numbers, so
;; numbers follow C strtod: `+1`, `01`, `1.`, hex, inf/nan are accepted, `.5` is not; a raw
;; NUL ends the input as it does for cjson's C strings). The contract lives at the top of
;; fen/util/json/init.fnl; sentinels and the array_mt flag live in the non-reloadable
;; fen.util.json.state. The encode_*/decode_* tuning knobs fen never calls are not provided.

(local state (require :fen.util.json.state))

(local {: find : byte : sub : format : gsub : char} string)
(local {: floor : huge} math)

;; Raw like cjson's lua_getmetatable so a spoofed __metatable cannot pass for array_mt;
;; hosts without the debug library fall back to getmetatable (spoof honoured there).
(local raw-getmetatable (or (and debug debug.getmetatable) getmetatable))

;; lua-cjson defaults: encode/decode_max_depth, encode_sparse_array ratio/safe.
(local MAX-DEPTH 1000)
(local SPARSE-RATIO 2)
(local SPARSE-SAFE 10)
;; cjson stores the max index in a C int: larger integer keys make the table an object.
(local MAX-INDEX 2147483647)

;;; Encode

;; cjson escapes ", \, / (encode_escape_forward_slash), and every control byte incl. DEL.
(local ESCAPE-PATTERN (.. "[" (char 0) "-" (char 31) "\"\\/" (char 127) "]"))

(local ESCAPES (let [t {"\"" "\\\""
                        "\\" "\\\\"
                        "/" "\\/"
                        (char 8) "\\b"
                        (char 9) "\\t"
                        (char 10) "\\n"
                        (char 12) "\\f"
                        (char 13) "\\r"
                        (char 127) "\\u007f"}]
                 (for [b 0 31]
                   (when (= nil (. t (char b)))
                     (tset t (char b) (format "\\u%04x" b))))
                 t))

(fn fail [msg]
  (error msg 0))

(fn number->string [x]
  (if (and (= (math.type x) :integer) (< -100000000000000 x 100000000000000))
      (tostring x)
      (or (not= x x) (= x huge) (= x (- huge)))
      (fail "Cannot serialise number: must not be NaN or Infinity")
      ;; cjson formats every number as a double with %.14g.
      (format "%.14g" x)))

(fn escape-string [s]
  (if (find s ESCAPE-PATTERN)
      (pick-values 1 (gsub s ESCAPE-PATTERN ESCAPES))
      s))

(fn array-length [t]
  "cjson's lua_array_length: the max key when every key is an integer in
   [1, MAX-INDEX], -1 for an object, error when the array is excessively sparse.
   (cjson's behaviour for keys past MAX-INDEX mixed with small ones is undefined
   and iteration-order dependent; this treats any such key as making an object.)"
  (var max 0)
  (var items 0)
  (var array? true)
  (each [k _ (values next t) &until (not array?)]
    (if (and (= (type k) :number) (>= k 1) (<= k MAX-INDEX) (= (floor k) k))
        (do
          (when (> k max) (set max k))
          (set items (+ items 1)))
        (set array? false)))
  (if (not array?) -1
      (and (> max (* items SPARSE-RATIO)) (> max SPARSE-SAFE)) (fail "Cannot serialise table: excessively sparse array")
      max))

(var encode-value nil)

(fn encode-table [buf n t depth]
  (when (> depth MAX-DEPTH)
    (fail (format "Cannot serialise, excessive nesting (%d)" depth)))
  (let [as-array? (= (raw-getmetatable t) state.array_mt)
        len (if as-array? (rawlen t) (array-length t))]
    (var n n)
    (if (or as-array? (> len 0))
        (do
          (set n (+ n 1))
          (tset buf n "[")
          (for [i 1 len]
            (when (> i 1)
              (set n (+ n 1))
              (tset buf n ","))
            (set n (encode-value buf n (rawget t i) depth)))
          (set n (+ n 1))
          (tset buf n "]"))
        (do
          (set n (+ n 1))
          (tset buf n "{")
          (var first? true)
          (each [k v (values next t)]
            (let [tk (type k)
                  key (if (= tk :string) (escape-string k) (= tk :number)
                          (number->string k)
                          (fail (.. "Cannot serialise " tk
                                    ": table key must be a number or string")))]
              (set n (+ n 1))
              (tset buf n (if first? "\"" ",\""))
              (set first? false)
              (set n (+ n 1))
              (tset buf n key)
              (set n (+ n 1))
              (tset buf n "\":")
              (set n (encode-value buf n v depth))))
          (set n (+ n 1))
          (tset buf n "}")))
    n))

(set encode-value
     (fn [buf n v depth]
       (let [tv (type v)
             piece (if (= tv :string) (.. "\"" (escape-string v) "\"")
                       (= tv :number) (number->string v)
                       (= tv :boolean) (if v :true :false)
                       (or (= v nil) (= v state.null)) :null
                       (= v state.empty_array) "[]"
                       (not= tv :table) (fail (.. "Cannot serialise " tv
                                                  ": type not supported")))]
         (if piece
             (do
               (tset buf (+ n 1) piece)
               (+ n 1))
             (encode-table buf n v (+ depth 1))))))

(fn encode [value]
  (let [buf []
        n (encode-value buf 0 value 0)]
    (if (= n 1) (. buf 1) (table.concat buf "" 1 n))))

;;; Decode

(local NUL (char 0))

(fn decode-fail [what pos]
  (fail (.. "Expected " what " at character " pos)))

(fn skip-ws [s i]
  (let [b (byte s i)]
    (if (and b (<= b 32))
        (let [(_ e) (find s "^[ \t\n\r]*" i)]
          (+ e 1))
        i)))

(fn utf8-char [cp]
  (if (< cp 128) (char cp) (< cp 2048)
      (char (+ 192 (// cp 64)) (+ 128 (% cp 64))) (< cp 65536)
      (char (+ 224 (// cp 4096)) (+ 128 (% (// cp 64) 64)) (+ 128 (% cp 64)))
      (char (+ 240 (// cp 262144)) (+ 128 (% (// cp 4096) 64))
            (+ 128 (% (// cp 64) 64)) (+ 128 (% cp 64)))))

(local SIMPLE-ESCAPES {34 "\""
                       92 "\\"
                       47 "/"
                       98 (char 8)
                       102 (char 12)
                       110 "\n"
                       114 "\r"
                       116 "\t"})

(fn hex4 [s i]
  (when (find s "^%x%x%x%x" i)
    (tonumber (sub s i (+ i 3)) 16)))

(fn unicode-escape [s q]
  "Decode the \\uXXXX (or surrogate pair) whose backslash is at q; return the
   UTF-8 bytes and the index after the escape."
  (let [cp (hex4 s (+ q 2))]
    (if (or (= cp nil) (and (>= cp 56320) (<= cp 57343)))
        (decode-fail "value but found invalid unicode escape code" q)
        (and (>= cp 55296) (<= cp 56319))
        (let [lo (and (= (sub s (+ q 6) (+ q 7)) "\\u") (hex4 s (+ q 8)))]
          (if (and lo (>= lo 56320) (<= lo 57343))
              (values (utf8-char (+ 65536 (* (- cp 55296) 1024) (- lo 56320)))
                      (+ q 12))
              (decode-fail "value but found invalid unicode escape code" q)))
        (values (utf8-char cp) (+ q 6)))))

(fn parse-string [s i]
  "i is the opening quote. Raw bytes (including control bytes and invalid
   UTF-8) pass through untouched, as in cjson."
  (let [start (+ i 1)
        q (find s "[\"\\]" start)]
    (if (= q nil) (decode-fail "value but found unterminated string" i)
        (= (byte s q) 34) (values (sub s start (- q 1)) (+ q 1))
        (let [parts []]
          (var q q)
          (var j start)
          (var n 0)
          (var close nil)
          (while (not close)
            (when (= q nil)
              (decode-fail "value but found unterminated string" i))
            (when (> q j)
              (set n (+ n 1))
              (tset parts n (sub s j (- q 1))))
            (if (= (byte s q) 34)
                (set close q)
                (let [c (byte s (+ q 1))
                      simple (. SIMPLE-ESCAPES c)]
                  (set n (+ n 1))
                  (if simple
                      (do
                        (tset parts n simple)
                        (set j (+ q 2)))
                      (= c 117)
                      (let [(bytes after) (unicode-escape s q)]
                        (tset parts n bytes)
                        (set j after))
                      (decode-fail "value but found invalid escape code" q))
                  (set q (find s "[\"\\]" j)))))
          (values (table.concat parts "" 1 n) (+ close 1))))))

(fn special-number? [s i]
  "inf/nan (any case) at i: tokens cjson hands to strtod even without a sign."
  (or (find s "^[iI][nN][fF]" i) (find s "^[nN][aA][nN]" i)))

(fn strtod [s i]
  "C strtod's longest prefix of s at i: value and end index, or nil when no
   number parses. Every result is a float, as in cjson."
  (let [neg? (= (byte s i) 45)
        p (if (find s "^[+-]" i) (+ i 1) i)
        sign (if neg? "-" "")
        (_ hex-end) (find s "^0[xX]%x*%.?%x*" p)
        hex-digits? (and hex-end (find (sub s (+ p 2) hex-end) "%x"))]
    (if hex-digits?
        (let [(_ exp) (find s "^[pP][+-]?%d+" (+ hex-end 1))
              e (or exp hex-end)]
          ;; "p0" forces a float parse: a bare hex integer would wrap in Lua.
          (values (tonumber (.. sign (sub s p e) (if exp "" "p0"))) e))
        (find s "^[iI][nN][fF]" p)
        (values (if neg? (- huge) huge)
                (if (find (string.lower (sub s p (+ p 7))) "^infinity")
                    (+ p 7)
                    (+ p 2)))
        (find s "^[nN][aA][nN]" p)
        (let [(_ paren) (find s "^%([%w_]*%)" (+ p 3))
              nan (/ 0 0)]
          (values (if neg? (- nan) nan) (or paren (+ p 2))))
        (let [(_ int-end) (find s "^%d*" p)
              (_ frac-end) (find s "^%.%d*" (+ int-end 1))
              m (or frac-end int-end)]
          (when (find (sub s p m) "%d")
            (let [(_ exp) (find s "^[eE][+-]?%d+" (+ m 1))
                  e (or exp m)]
              ;; "e0" makes Lua parse through strtod as a float, keeping -0.
              (values (tonumber (.. (sub s i e) (if exp "" "e0"))) e)))))))

(fn parse-number [s i]
  (let [(n e) (strtod s i)]
    (when (= n nil)
      (decode-fail "value but found invalid number" i))
    (values n (+ e 1))))

(fn literal [s i word value]
  (if (= (sub s i (+ i (length word) -1)) word)
      (values value (+ i (length word)))
      (decode-fail "value but found invalid token" i)))

(var parse-value nil)

(fn tag-array [t]
  (if state.decode-array-mt? (setmetatable t state.array_mt) t))

(fn parse-array [s i depth]
  (when (> depth MAX-DEPTH)
    (fail (.. "Found too many nested data structures (" depth ") at character "
              i)))
  (let [t []
        j (skip-ws s (+ i 1))]
    (if (= (byte s j) 93)
        (values (tag-array t) (+ j 1))
        (do
          (var j j)
          (var n 0)
          (var done? false)
          (while (not done?)
            (let [(v after) (parse-value s j depth)
                  k (skip-ws s after)
                  b (byte s k)]
              (set n (+ n 1))
              (tset t n v)
              (if (= b 44) (set j (skip-ws s (+ k 1))) (= b 93)
                  (do
                    (set j k)
                    (set done? true))
                  (decode-fail "comma or array end" k))))
          (values (tag-array t) (+ j 1))))))

(fn parse-object [s i depth]
  (when (> depth MAX-DEPTH)
    (fail (.. "Found too many nested data structures (" depth ") at character "
              i)))
  (let [t {}
        j (skip-ws s (+ i 1))]
    (if (= (byte s j) 125)
        (values t (+ j 1))
        (do
          (var j j)
          (var done? false)
          (while (not done?)
            (when (not= (byte s j) 34)
              (decode-fail "object key string" j))
            (let [(key after-key) (parse-string s j)
                  colon (skip-ws s after-key)]
              (when (not= (byte s colon) 58)
                (decode-fail "colon" colon))
              (let [(v after) (parse-value s (skip-ws s (+ colon 1)) depth)
                    k (skip-ws s after)
                    b (byte s k)]
                (tset t key v)
                (if (= b 44) (set j (skip-ws s (+ k 1))) (= b 125)
                    (do
                      (set j k)
                      (set done? true))
                    (decode-fail "comma or object end" k)))))
          (values t (+ j 1))))))

(set parse-value
     (fn [s i depth]
       (let [b (byte s i)]
         (if (= b 34) (parse-string s i) (= b 123)
             (parse-object s i (+ depth 1)) (= b 91)
             (parse-array s i (+ depth 1))
             (or (= b 45) (= b 43) (and b (>= b 48) (<= b 57)))
             (parse-number s i) (= b 116) (literal s i :true true) (= b 102)
             (literal s i :false false)
             (and (= b 110) (= (sub s i (+ i 3)) :null))
             (values state.null (+ i 4)) (special-number? s i)
             (parse-number s i) (= b nil)
             (decode-fail "value but found T_END" i)
             (decode-fail "value but found invalid token" i)))))

(fn decode [text]
  (when (not= (type text) :string)
    (error (.. "bad argument #1 to 'decode' (string expected, got " (type text)
               ")")))
  (when (and (>= (length text) 2) (or (= (byte text 1) 0) (= (byte text 2) 0)))
    (fail "JSON parser does not support UTF-16 or UTF-32"))
  ;; cjson reads a C string: a raw NUL ends the input (inside a string literal that
  ;; leaves it unterminated, so it raises; `\u0000` escapes still decode).
  (let [nul (find text NUL 1 true)
        text (if nul (sub text 1 (- nul 1)) text)
        (value after) (parse-value text (skip-ws text 1) 0)
        k (skip-ws text after)]
    (when (<= k (length text))
      (decode-fail "the end but found invalid token" k))
    value))

(fn decode_array_with_array_mt [?enabled]
  "Match cjson: tag decoded arrays with array_mt when enabled; return the setting."
  (when (not= ?enabled nil)
    (set state.decode-array-mt? (not (not ?enabled))))
  state.decode-array-mt?)

{: encode
 : decode
 :null state.null
 :empty_array state.empty_array
 :array_mt state.array_mt
 : decode_array_with_array_mt}

;; fen.util.json.pure against lua-cjson: same encode bytes, same decoded shapes,
;; same failures; plus the fallback selection in fen.util.json (#694).

(local pure (require :fen.util.json.pure))
(local backends (require :fen.testing.json_backends))
(local reloadable (require :fen.core.extensions.loader.reloadable))
(local (cjson? cjson) (pcall require :cjson))

(when cjson?
  (cjson.decode_array_with_array_mt true))

(pure.decode_array_with_array_mt true)

(fn canon [lib v]
  "Backend-independent rendering of a decoded value: number subtype and exact
   value, sentinels, array tags, and sorted object keys."
  (let [tv (type v)]
    (if (= v lib.null) "<null>" (and (= tv :number) (not= v v)) "nan"
        (= tv :number) (.. (math.type v) ":" (string.format "%.17g" v))
        (= tv :string) (string.format "%q" v) (= tv :table)
        (let [keys []]
          (each [k (pairs v)]
            (table.insert keys k))
          (table.sort keys (fn [a b] (< (tostring a) (tostring b))))
          (.. (if (= (getmetatable v) lib.array_mt) "A{" "{")
              (table.concat (icollect [_ k (ipairs keys)]
                              (.. (canon lib k) "=" (canon lib (. v k))))
                            ",") "}")) (.. tv ":" (tostring v)))))

(fn deep [n]
  (let [root {}]
    (var cur root)
    (for [_ 1 n]
      (tset cur 1 {})
      (set cur (. cur 1)))
    root))

(fn nest [open close n inner]
  (.. (string.rep open n) inner (string.rep close n)))

(fn read-lines [path]
  (icollect [line (io.lines path)]
    line))

;; Values built per backend: f receives {:null :empty-array :array-mt}.
;; Positive integer keys past INT_MAX are left out: cjson's lua_array_length
;; stores the key in a C int, which is undefined behaviour there (x86 wraps to
;; an object, arm64 saturates to a sparse-array error). The standalone tests pin
;; the pure backend's answer for them instead.
(local ENCODE-CORPUS [(fn [_] 1)
                      (fn [_] 1.0)
                      (fn [_] -0.0)
                      (fn [_] 0.1)
                      (fn [_] (/ 1 3))
                      (fn [_] 1e300)
                      (fn [_] 5e-324)
                      (fn [_] (^ 2 53))
                      (fn [_] 99999999999999)
                      (fn [_] 100000000000000)
                      (fn [_] -100000000000000)
                      (fn [_] math.maxinteger)
                      (fn [_] math.mininteger)
                      (fn [_] 123456789012345.0)
                      (fn [_] 3.14159265358979)
                      (fn [_] (/ 0 0))
                      (fn [_] (/ 1 0))
                      (fn [_] (/ -1 0))
                      (fn [_] "")
                      (fn [_] "a/b")
                      (fn [_] "\000\001\031\127")
                      (fn [_] "\b\f\n\r\t\"\\")
                      (fn [_] "é€😀")
                      (fn [_] "\255\254 invalid utf-8")
                      (fn [_]
                        true)
                      (fn [_]
                        false)
                      (fn [_] nil)
                      (fn [s] s.null)
                      (fn [s] s.empty-array)
                      (fn [s] [s.null 1 s.empty-array {:x s.null}])
                      (fn [_] {})
                      (fn [_] [1 2 nil 4])
                      (fn [_] {1 1 3 3})
                      (fn [_] {1 1 10 3})
                      (fn [_] {1 1 11 3})
                      (fn [_] {1 1 :x 2})
                      (fn [_] {1.5 1})
                      (fn [_] {0 1})
                      (fn [_] {true 1})
                      (fn [_] {2147483647 true})
                      (fn [_] {-2147483649 1})
                      (fn [s] (setmetatable {:a 1} {:__metatable s.array-mt}))
                      (fn [_]
                        {:a {:b [[] {}]}})
                      (fn [s] (setmetatable [1 2] s.array-mt))
                      (fn [s] (setmetatable {:x 1} s.array-mt))
                      (fn [s]
                        {:outer (setmetatable {} s.array-mt)})
                      (fn [_] print)
                      (fn [_] {:f print})
                      (fn [_] (deep 999))
                      (fn [_] (deep 1000))])

(local DECODE-CORPUS ["1"
                      "1.0"
                      "-0"
                      "-0.0"
                      "1e2"
                      "1E+2"
                      "-1.5e-3"
                      "12345678901234567890"
                      "9007199254740993"
                      "1e400"
                      "-1e400"
                      "\"\\u00e9\\u20ac\\ud83d\\ude00\""
                      "\"\\ud83d\""
                      "\"\\ude00\""
                      "\"\\ud83d\\u0041\""
                      "\"\\u0000\""
                      "\"\\u00\""
                      "\"\\/\\b\\f\\n\\r\\t\\\"\\\\\""
                      "\"raw\ttab\""
                      "\"\255 invalid utf-8\""
                      "\"\\x\""
                      "\"unterminated"
                      "[]"
                      "{}"
                      " [ ] "
                      "[null]"
                      "[true,false,null]"
                      "{\"a\":null,\"b\":[null,1],\"c\":{\"d\":[]}}"
                      "{\"a\":1,\"a\":2}"
                      "{\"1\":2}"
                      "[1,2,]"
                      "{\"a\":1,}"
                      "[1 2]"
                      "{\"a\" 1}"
                      "{\"a\"}"
                      "{1:2}"
                      "[,]"
                      "{,}"
                      "[1] x"
                      "true false"
                      "truex"
                      "nul"
                      ""
                      "   "
                      "-"
                      ".5"
                      "-.5"
                      "+.5"
                      "+1"
                      "+-1"
                      "[+1]"
                      "01"
                      "-01"
                      "1."
                      "1.e5"
                      "0.e1"
                      "1e+"
                      "1e-400"
                      "1e99999999999999999999"
                      "0x10"
                      "-0x10"
                      "0x"
                      "0x.8"
                      "0x1.8p1"
                      "0x1p"
                      "0x123456789abcdef0123"
                      "Infinity"
                      "-inf"
                      "infinit"
                      "NaN"
                      "nan(123)"
                      "nan("
                      "nul"
                      "\"a\000b\""
                      "\"ab\\\000\""
                      "1\000"
                      "\000"
                      "[1]\000garbage"
                      "\"a\"\000"
                      "[1,\000 2]"
                      "\0121"
                      "1e"
                      "["
                      "'a'"
                      "\239\187\191[1]"
                      "{not valid json"
                      (nest "[" "]" 1000 "")
                      (nest "[" "]" 1001 "")
                      (nest "{\"a\":" "}" 1001 "1")])

(fn realistic-payload [s]
  "An OpenAI Responses-shaped request with the shapes providers rely on."
  {:model :gpt-5.5
   :instructions "You are fen. Use tools when helpful.\nPaths: /tmp/x"
   :stream true
   :store false
   :include [:reasoning.encrypted_content]
   :tool_choice :auto
   :parallel_tool_calls true
   :reasoning {:effort :low :summary :auto}
   :input [{:role :user
            :content [{:type :input_text
                       :text "Read README.md — ünïcödé 😀"}]}
           {:type :reasoning
            :id :rs_1
            :summary s.empty-array
            :encrypted_content "gAAAA+/=="}
           {:type :function_call
            :call_id :call_1
            :name :read
            :arguments "{\"path\":\"README.md\",\"limit\":200}"}
           {:type :function_call_output
            :call_id :call_1
            :output "line 1\n\tline \"2\"\r\n\000end"}
           {:role :assistant
            :content [{:type :output_text
                       :text "Done."
                       :annotations s.empty-array}]}]
   :tools [{:type :function
            :name :read
            :description "Read a file."
            :strict false
            :parameters {:type :object
                         :properties {:path {:type :string}
                                      :limit {:type :integer :minimum 1}}
                         :required [:path]}}
           {:type :function
            :name :fen_docs
            :parameters {:type :object :properties {} :required s.empty-array}}]
   :metadata {:session s.null :temperature 0.2 :max_output_tokens 32000}})

(fn sentinels [lib]
  {:null lib.null :empty-array lib.empty_array :array-mt lib.array_mt})

(describe "util.json.pure"
          (fn []
            (describe "matches lua-cjson"
                      (fn []
                        (if (not cjson?)
                            (pending "lua-cjson is not available on this host")
                            (do
                              (it "encodes the tricky-value corpus to identical bytes or both raise"
                                  (fn []
                                    (each [i build (ipairs ENCODE-CORPUS)]
                                      (let [(ok-c out-c) (pcall cjson.encode
                                                                (build (sentinels cjson)))
                                            (ok-p out-p) (pcall pure.encode
                                                                (build (sentinels pure)))]
                                        (assert.are.equal ok-c ok-p
                                                          (.. "encode outcome differs for corpus #"
                                                              i ": "
                                                              (tostring out-c)
                                                              " vs "
                                                              (tostring out-p)))
                                        (when ok-c
                                          (assert.are.equal out-c out-p
                                                            (.. "corpus #" i)))))))
                              (it "decodes the tricky-text corpus to the same shapes or both raise"
                                  (fn []
                                    (each [_ text (ipairs DECODE-CORPUS)]
                                      (let [(ok-c v-c) (pcall cjson.decode text)
                                            (ok-p v-p) (pcall pure.decode text)
                                            label (string.format "%q"
                                                                 (string.sub text
                                                                             1
                                                                             60))]
                                        (assert.are.equal ok-c ok-p
                                                          (.. "decode outcome differs for "
                                                              label ": "
                                                              (tostring v-c)
                                                              " vs "
                                                              (tostring v-p)))
                                        (when ok-c
                                          (assert.are.equal (canon cjson v-c)
                                                            (canon pure v-p)
                                                            label))))))
                              (it "agrees on every wire fixture line and its nested payloads"
                                  (fn []
                                    (each [_ file (ipairs [:events.jsonl
                                                           :invalid.jsonl
                                                           :controls.jsonl])]
                                      (each [_ line (ipairs (read-lines (.. "./packages/util/tests/fixtures/wire/"
                                                                            file)))]
                                        (let [v-c (cjson.decode line)
                                              v-p (pure.decode line)]
                                          (assert.are.equal (canon cjson v-c)
                                                            (canon pure v-p))
                                          (assert.are.equal (cjson.encode v-c)
                                                            (pure.encode v-p))
                                          (when (= (type v-p.line) :string)
                                            (let [(ok-c n-c) (pcall cjson.decode
                                                                    v-c.line)
                                                  (ok-p n-p) (pcall pure.decode
                                                                    v-p.line)]
                                              (assert.are.equal ok-c ok-p)
                                              (when ok-c
                                                (assert.are.equal (canon cjson
                                                                         n-c)
                                                                  (canon pure
                                                                         n-p))))))))))
                              (it "round-trips a realistic provider request identically"
                                  (fn []
                                    (let [text-c (cjson.encode (realistic-payload (sentinels cjson)))
                                          back-c (cjson.decode text-c)
                                          back-p (pure.decode text-c)]
                                      (assert.are.equal (canon cjson back-c)
                                                        (canon pure back-p))
                                      (assert.are.equal (cjson.encode back-c)
                                                        (pure.encode back-p))
                                      (assert.are.equal "[]"
                                                        (pure.encode (. back-p
                                                                        :tools 2
                                                                        :parameters
                                                                        :required)))
                                      (assert.are.equal pure.null
                                                        back-p.metadata.session))))))))
            (describe "standalone behaviour"
                      (fn []
                        (it "uses non-table sentinels that survive deep copies and type gates"
                            (fn []
                              (assert.are_not.equal :table (type pure.null))
                              (assert.are_not.equal :table
                                                    (type pure.empty_array))
                              (assert.has_error (fn [] (. pure.null :x)))
                              (assert.are.equal "[null,[]]"
                                                (pure.encode [pure.null
                                                              pure.empty_array]))))
                        (it "keeps its sentinels across /reload in a non-reloadable state module"
                            (fn []
                              (assert.is_false (reloadable.core-reloadable? :fen.util.json.state))
                              (assert.is_true (reloadable.core-reloadable? :fen.util.json.pure))
                              (let [state (require :fen.util.json.state)]
                                (assert.are.equal state.null pure.null)
                                (assert.are.equal state.empty_array
                                                  pure.empty_array)
                                (assert.are.equal state.array_mt pure.array_mt))
                              ;; Re-running the module (what /reload does) keeps decoded data valid.
                              (let [before (pure.decode "[null]")
                                    saved (. package.loaded :fen.util.json.pure)]
                                (tset package.loaded :fen.util.json.pure nil)
                                (let [fresh (require :fen.util.json.pure)]
                                  (tset package.loaded :fen.util.json.pure
                                        saved)
                                  (assert.are_not.equal saved fresh)
                                  (assert.is_true (fresh.decode_array_with_array_mt))
                                  (assert.are.equal fresh.null (. before 1))
                                  (assert.are.equal "[null]"
                                                    (fresh.encode before))))))
                        (it "decodes surrogate pairs and passes raw UTF-8 through"
                            (fn []
                              (assert.are.equal "😀"
                                                (pure.decode "\"\\ud83d\\ude00\""))
                              (assert.are.equal "é€😀"
                                                (pure.decode "\"é€😀\""))
                              (assert.are.equal "\"é€😀\""
                                                (pure.encode "é€😀"))))
                        (it "raises on malformed input and trailing garbage"
                            (fn []
                              (each [_ text (ipairs ["{not valid json"
                                                     "[1] x"
                                                     "[1,]"
                                                     ""
                                                     "\"\\ud83d\""])]
                                (assert.has_error (fn [] (pure.decode text))))))
                        (it "encodes tables keyed past INT_MAX as objects"
                            (fn []
                              (assert.are.equal "{\"2147483648\":true}"
                                                (pure.encode {2147483648 true}))
                              (assert.are.equal "{\"2147483648\":true}"
                                                (pure.encode {2147483648.0 true}))
                              (assert.are.equal "{\"4294967301\":true}"
                                                (pure.encode {4294967301 true}))
                              (assert.are.equal "{\"9.007199254741e+15\":1}"
                                                (pure.encode {(^ 2 53) 1}))
                              (let [out (pure.encode {1 1 2147483648 1})]
                                (assert.is_truthy (out:find "\"2147483648\":1"
                                                            1 true))
                                (assert.are.equal "{" (out:sub 1 1)))))
                        (it "decodes numbers as floats like cjson"
                            (fn []
                              (assert.are.equal :float
                                                (math.type (pure.decode "2")))
                              (assert.are.equal "-0.0"
                                                (tostring (pure.decode "-0")))))
                        (it "round-trips a ~100 KB payload"
                            (fn []
                              (let [items []]
                                (for [i 1 400]
                                  (table.insert items
                                                (realistic-payload (sentinels pure))))
                                (let [text (pure.encode items)
                                      back (pure.decode text)]
                                  (assert.is_true (> (length text) 100000))
                                  (assert.is_true (= (canon pure back)
                                                     (canon pure
                                                            (pure.decode (pure.encode back)))))))))))
            (describe "fen.util.json backend selection"
                      (fn []
                        (it "falls back to the pure backend silently when cjson is absent"
                            (fn []
                              (let [saved-cjson (. package.loaded :cjson)
                                    saved-json (. package.loaded :fen.util.json)
                                    saved-preload (. package.preload :cjson)
                                    saved-searchers package.searchers
                                    json (backends.load-json :absent)]
                                (assert.are.equal :pure json.backend-name)
                                (assert.is_nil json.fallback-reason)
                                (assert.are.equal saved-searchers
                                                  package.searchers)
                                ;; package state is restored for the rest of the suite
                                (assert.are.equal saved-cjson
                                                  (. package.loaded :cjson))
                                (assert.are.equal saved-json
                                                  (. package.loaded
                                                     :fen.util.json))
                                (assert.are.equal saved-preload
                                                  (. package.preload :cjson))
                                (assert.are.equal pure.null json.null)
                                (assert.are.equal pure.empty_array
                                                  json.empty-array)
                                (assert.is_true (json.null? (. (json.decode "[null]")
                                                               1)))
                                (assert.are.equal pure.array_mt
                                                  (getmetatable (json.decode "[]")))
                                (assert.are.equal "{\"a\":[null,[]],\"b\":{\"c\":1}}"
                                                  (json.encode-deterministic {:b {:c 1}
                                                                              :a [json.null
                                                                                  json.empty-array]}))
                                (assert.are.equal "[]"
                                                  (json.encode-deterministic (json.decode "[]"))))))
                        (it "falls back with a reason when cjson is present but fails to load"
                            (fn []
                              (let [json (backends.load-json #(error "boom: bad cjson.so"))]
                                (assert.are.equal :pure json.backend-name)
                                (assert.are.equal pure.null json.null)
                                (assert.truthy (string.find json.fallback-reason
                                                            "cjson failed to load: .*boom: bad cjson.so")))))
                        (it "falls back with a reason when cjson lacks part of the surface"
                            (fn []
                              (let [incomplete {:encode #""
                                                :decode #nil
                                                :null {}}
                                    json (backends.load-json #incomplete)]
                                (assert.are.equal :pure json.backend-name)
                                (assert.are.equal "cjson lacks array_mt, decode_array_with_array_mt, empty_array"
                                                  json.fallback-reason)
                                (assert.are.equal "[null]"
                                                  (json.encode (json.decode "[null]"))))))
                        (it "pins the selected backend across /reload"
                            (fn []
                              (let [state (require :fen.util.json.state)
                                    saved-name state.backend-name
                                    saved-reason state.fallback-reason
                                    saved-json (. package.loaded :fen.util.json)
                                    reload #(do
                                              (tset package.loaded
                                                    :fen.util.json nil)
                                              (require :fen.util.json))]
                                (assert.is_false (reloadable.core-reloadable? :fen.util.json.state))
                                (assert.is_true (reloadable.core-reloadable? :fen.util.json))
                                ;; A session that started without cjson keeps pure even once cjson loads.
                                (set state.backend-name :pure)
                                (let [(ok? json) (pcall reload)]
                                  (set state.backend-name saved-name)
                                  (set state.fallback-reason saved-reason)
                                  (tset package.loaded :fen.util.json
                                        saved-json)
                                  (assert ok? json)
                                  (assert.are.equal :pure json.backend-name)
                                  (assert.are.equal pure.null json.null)
                                  (assert.are.equal "[null,[]]"
                                                    (json.encode [pure.null
                                                                  (pure.decode "[]")]))))))
                        (when cjson?
                          (it "prefers lua-cjson when it is available"
                              (fn []
                                (let [json (backends.load-json)]
                                  (assert.are.equal :cjson json.backend-name)
                                  (assert.is_nil json.fallback-reason)
                                  (assert.are.equal cjson.null json.null)
                                  (assert.are.equal cjson.empty_array
                                                    json.empty-array)))))))))

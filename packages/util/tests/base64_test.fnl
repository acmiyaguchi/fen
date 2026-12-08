(local base64 (require :fen.util.base64))

(local CHARS "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(fn reference-encode [bytes]
  "The pre-chunking one-slot-per-character encoder, kept as the oracle."
  (let [out []
        at #(string.sub CHARS (+ $1 1) (+ $1 1))
        len (length bytes)
        full (math.floor (/ len 3))]
    (for [block 0 (- full 1)]
      (let [i (+ (* block 3) 1)
            n (+ (* (string.byte bytes i) 65536)
                 (* (string.byte bytes (+ i 1)) 256) (string.byte bytes (+ i 2)))]
        (table.insert out (at (math.floor (/ n 262144))))
        (table.insert out (at (% (math.floor (/ n 4096)) 64)))
        (table.insert out (at (% (math.floor (/ n 64)) 64)))
        (table.insert out (at (% n 64)))))
    (let [rem (- len (* full 3))
          i (+ (* full 3) 1)]
      (when (= rem 1)
        (let [n (* (string.byte bytes i) 65536)]
          (table.insert out (at (math.floor (/ n 262144))))
          (table.insert out (at (% (math.floor (/ n 4096)) 64)))
          (table.insert out "==")))
      (when (= rem 2)
        (let [n (+ (* (string.byte bytes i) 65536)
                   (* (string.byte bytes (+ i 1)) 256))]
          (table.insert out (at (math.floor (/ n 262144))))
          (table.insert out (at (% (math.floor (/ n 4096)) 64)))
          (table.insert out (at (% (math.floor (/ n 64)) 64)))
          (table.insert out "="))))
    (table.concat out)))

(fn pseudo-bytes [n seed]
  (let [out []]
    (var x seed)
    (for [_ 1 n]
      (set x (% (+ (* x 1103515245) 12345) 2147483648))
      (table.insert out (string.char (% (math.floor (/ x 65536)) 256))))
    (table.concat out)))

(describe "util.base64"
          (fn []
            (it "decodes standard base64 with full padding"
                (fn []
                  (assert.are.equal "hello" (base64.decode-standard "aGVsbG8="))
                  (assert.are.equal "hi" (base64.decode-standard "aGk="))
                  (assert.are.equal "" (base64.decode-standard ""))))
            (it "decodes base64url without padding"
                (fn []
                  (assert.are.equal "hello" (base64.decode-url "aGVsbG8"))
                  (assert.are.equal "subjects?"
                                    (base64.decode-url "c3ViamVjdHM_"))))
            (it "encodes standard base64 with full padding"
                (fn []
                  (assert.are.equal "" (base64.encode-standard ""))
                  (assert.are.equal "Zg==" (base64.encode-standard "f"))
                  (assert.are.equal "Zm8=" (base64.encode-standard "fo"))
                  (assert.are.equal "Zm9v" (base64.encode-standard "foo"))
                  (assert.are.equal "Zm9vYg==" (base64.encode-standard "foob"))
                  (assert.are.equal "Zm9vYmE=" (base64.encode-standard "fooba"))
                  (assert.are.equal "Zm9vYmFy"
                                    (base64.encode-standard "foobar"))))
            (it "encodes base64url without padding and with `-`/`_`"
                (fn []
                  (assert.are.equal "c3ViamVjdHM_"
                                    (base64.encode-url "subjects?"))
                  (assert.are.equal "Zm9vYg" (base64.encode-url "foob"))))
            (it "round-trips arbitrary binary through encode-url / decode-url"
                (fn []
                  (let [raw (string.char 0 1 2 3 251 252 253 254 255 128 64 32
                                         16 8 4 2 1)]
                    (assert.are.equal raw
                                      (base64.decode-url (base64.encode-url raw))))))
            (it "encode-url maps + and / to - and _"
                (fn []
                  (assert.are.equal "____"
                                    (base64.encode-url (string.char 255 255 255)))
                  (assert.are.equal "-_-_"
                                    (base64.encode-url (string.char 0xfb 0xff
                                                                    0xbf)))))
            (it "chunked encode-standard matches the one-slot encoder byte for byte"
                (fn []
                  ;; Sizes straddle the 12288-byte chunk boundary and every padding remainder.
                  (each [_ n (ipairs [0
                                      1
                                      2
                                      3
                                      4
                                      5
                                      12287
                                      12288
                                      12289
                                      12290
                                      24576
                                      40000
                                      40001
                                      40002])]
                    (let [raw (pseudo-bytes n (+ n 7))]
                      (assert.are.equal (reference-encode raw)
                                        (base64.encode-standard raw))))))
            (it "encode-standard calls the yield fn between chunks only"
                (fn []
                  (var yields 0)
                  (let [raw (pseudo-bytes 40000 3)
                        out (base64.encode-standard raw
                                                    #(set yields (+ yields 1)))]
                    (assert.are.equal (reference-encode raw) out)
                    ;; 40000 bytes = 4 chunks of <= 12288, so 3 yields between them.
                    (assert.are.equal 3 yields))
                  (set yields 0)
                  (base64.encode-standard "abc" #(set yields (+ yields 1)))
                  (assert.are.equal 0 yields)))))

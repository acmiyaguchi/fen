;; Pure-Lua base64/base64url codec; deliberately no crypto dep on the small-device target.

(local CHARS "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
(local LOOKUP {})
(for [i 1 (length CHARS)]
  (tset LOOKUP (string.byte CHARS i) (- i 1)))

(local PAD-BYTE 61)

; ASCII '='

(fn lookup-byte [b]
  (or (. LOOKUP b) 0))

(fn decode-standard [s]
  "Decode a standard base64 string (with optional `=` padding) to its raw
   byte string. Invalid characters silently map to 0 — the caller has
   already screened the input shape (JWT segment, base64url-converted)."
  (let [out []
        len (length s)]
    (var i 1)
    (while (<= i (- len 3))
      (let [b1 (string.byte s i)
            b2 (string.byte s (+ i 1))
            b3 (string.byte s (+ i 2))
            b4 (string.byte s (+ i 3))
            v1 (lookup-byte b1)
            v2 (lookup-byte b2)
            v3 (if (= b3 PAD-BYTE) 0 (lookup-byte b3))
            v4 (if (= b4 PAD-BYTE) 0 (lookup-byte b4))
            n (+ (* v1 262144) (* v2 4096) (* v3 64) v4)]
        (table.insert out (string.char (math.floor (/ n 65536))))
        (when (not= b3 PAD-BYTE)
          (table.insert out (string.char (% (math.floor (/ n 256)) 256))))
        (when (and (not= b3 PAD-BYTE) (not= b4 PAD-BYTE))
          (table.insert out (string.char (% n 256)))))
      (set i (+ i 4)))
    (table.concat out)))

(fn decode-url [s]
  "Decode a base64url string (no padding required, uses `-` and `_`)
   to its raw byte string."
  (when s
    (let [step1 (string.gsub s "%-" "+")
          step2 (string.gsub step1 "_" "/")
          rem (% (length step2) 4)
          padding (if (= rem 0) "" (string.rep "=" (- 4 rem)))]
      (decode-standard (.. step2 padding)))))

(fn char-at [index]
  (string.sub CHARS (+ index 1) (+ index 1)))

;; Two output characters per 12-bit value, so a 3-byte group encodes with two lookups.
(local PAIRS {})
(for [v 0 4095]
  (tset PAIRS v (.. (char-at (math.floor (/ v 64))) (char-at (% v 64)))))

;; Raw bytes per chunk: a multiple of 3, so only the final chunk can need padding.
(local CHUNK-BYTES (* 3 4096))

(fn encode-groups [bytes from to]
  "Encode the full 3-byte groups of bytes[from..to] (to - from + 1 is a
   multiple of 3) as one base64 string."
  (let [out []]
    (for [i from (- to 2) 3]
      (let [(b1 b2 b3) (string.byte bytes i (+ i 2))
            n (+ (* b1 65536) (* b2 256) b3)]
        (table.insert out (. PAIRS (math.floor (/ n 4096))))
        (table.insert out (. PAIRS (% n 4096)))))
    (table.concat out)))

(fn encode-tail [bytes start rem]
  "Encode the final 1 or 2 bytes at `start` with `=` padding."
  (if (= rem 1)
      (let [n (* (string.byte bytes start) 65536)]
        (.. (. PAIRS (math.floor (/ n 4096))) "=="))
      (let [n (+ (* (string.byte bytes start) 65536)
                 (* (string.byte bytes (+ start 1)) 256))]
        (.. (. PAIRS (math.floor (/ n 4096)))
            (char-at (% (math.floor (/ n 64)) 64)) "="))))

;; @doc fen.util.base64.encode-standard
;; kind: function
;; signature: (encode-standard bytes ?yield-fn) -> string
;; summary: Encode a raw byte string as standard base64 with `=` padding. Works in bounded 3-byte-aligned chunks joined with table.concat; ?yield-fn, when given, is called between chunks so large inputs (images) stay cooperative.
;; tags: util base64
(fn encode-standard [bytes ?yield-fn]
  "Encode a raw byte string as standard base64 with `=` padding."
  (let [len (length bytes)
        full-end (* 3 (math.floor (/ len 3)))
        chunks []]
    (var from 1)
    (while (<= from full-end)
      (let [to (math.min full-end (+ from CHUNK-BYTES -1))]
        (table.insert chunks (encode-groups bytes from to))
        (set from (+ to 1))
        (when (and ?yield-fn (<= from full-end))
          (?yield-fn))))
    (let [rem (- len full-end)]
      (when (> rem 0)
        (table.insert chunks (encode-tail bytes (+ full-end 1) rem))))
    (table.concat chunks)))

(fn encode-url [bytes]
  "Encode a raw byte string as base64url: standard alphabet with `+`→`-`,
   `/`→`_`, and the trailing `=` padding stripped (RFC 7636 PKCE form)."
  (when bytes
    (let [std (encode-standard bytes)
          step1 (string.gsub std "%+" "-")
          step2 (string.gsub step1 "/" "_")
          step3 (string.gsub step2 "=" "")]
      step3)))

{: decode-standard : decode-url : encode-standard : encode-url}

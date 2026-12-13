;; uuidv7: time-sortable IDs; the timestamp is second-grained so a per-second counter disambiguates.

(local clock (require :fen.util.clock))
(local random (require :fen.util.random))

(local M {})

(var last-sec nil)
(var per-sec-counter 0)

(fn bytes-to-hex [s]
  (let [parts []]
    (for [i 1 (length s)]
      (table.insert parts (string.format "%02x" (string.byte s i))))
    (table.concat parts "")))

(fn M.random-hex [n]
  "Return n random hexadecimal characters."
  (let [byte-count (math.ceil (/ n 2))
        hex (bytes-to-hex (random.bytes byte-count))]
    (string.sub hex 1 n)))

(fn timestamp-ms-ish []
  "Return a locally monotonic millisecond-ish timestamp.
   Seconds come from the clock seam; IDs within the same second use a counter
   in the low millisecond field, preserving local sort order."
  (let [sec (clock.now-s)]
    (if (= sec last-sec)
        ;; lint-allow reload/state: sort counter; ids keep their random bits, a reset only unorders ids minted in the /reload's second
        (set per-sec-counter (% (+ per-sec-counter 1) 1000))
        (do
          ;; lint-allow reload/state: sort counter; ids keep their random bits, a reset only unorders ids minted in the /reload's second
          (set last-sec sec)
          (set per-sec-counter 0)))
    (+ (* sec 1000) per-sec-counter)))

(fn M.uuidv7 []
  "Return a UUIDv7-shaped, time-sortable identifier string."
  (let [ts (timestamp-ms-ish)
        rand (M.random-hex 20)
        time-hex (string.format "%012x" ts)
        rand-a (string.sub rand 1 3)
        ;; RFC4122 variant: top two bits 10 -> one of 8,9,a,b.
        variant-nibble (. ["8" "9" "a" "b"] (+ (% (string.byte rand 4) 4) 1))
        rest (string.sub rand 5 20)]
    (.. (string.sub time-hex 1 8) "-" (string.sub time-hex 9 12) "-" "7" rand-a
        "-" variant-nibble (string.sub rest 1 3) "-" (string.sub rest 4 15))))

M

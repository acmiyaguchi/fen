;; fen.util.time is pure calendar arithmetic; os.date is only the test oracle.

(local prop (require :fen.testing.prop))
(local time (require :fen.util.time))

;; 1970-01-01 .. 2400-12-31 as whole days, plus a second within the day.
(local MAX-DAY (time.days-from-civil 2400 12 31))

(local gen-epoch
       (fn [rng]
         (+ (* (rng:int 0 MAX-DAY) 86400) (rng:int 0 86399))))

(fn leap? [y]
  (and (= 0 (% y 4)) (or (not= 0 (% y 100)) (= 0 (% y 400)))))

(local MONTH-DAYS [31 28 31 30 31 30 31 31 30 31 30 31])

(fn month-days [y m]
  (if (and (= m 2) (leap? y)) 29 (. MONTH-DAYS m)))

;; Valid civil dates, biased toward century/leap boundaries and Feb/Mar edges.
(local gen-civil
       (prop.one-of [(fn [rng]
                       (let [y (rng:int -100000 100000)
                             m (rng:int 1 12)]
                         [y m (rng:int 1 (month-days y m))]))
                     (fn [rng]
                       (let [y (+ (* 100 (rng:int -40 40)) (rng:int -1 1))
                             m (rng:int 1 3)]
                         [y m (if (= 0 (rng:int 0 1)) 1 (month-days y m))]))]))

(describe "fen.util.time calendar arithmetic"
          (fn []
            (it "pins known dates and leap-year boundaries"
                (fn []
                  (assert.are.equal 0 (time.days-from-civil 1970 1 1))
                  (assert.are.equal -1 (time.days-from-civil 1969 12 31))
                  (assert.are.equal 10957 (time.days-from-civil 2000 1 1))
                  (assert.are.same [2000 2 29]
                                   [(time.civil-from-days (+ 10957 59))])
                  (assert.are.same [1900 3 1]
                                   [(time.civil-from-days (+ (time.days-from-civil 1900
                                                                                   2
                                                                                   28)
                                                             1))])
                  (assert.are.same [2100 3 1]
                                   [(time.civil-from-days (+ (time.days-from-civil 2100
                                                                                   2
                                                                                   28)
                                                             1))])))
            (it "civil-from-days inverts days-from-civil over generated days"
                (fn []
                  (prop.check "days round-trip" (prop.int -40000000 40000000)
                              (fn [d]
                                (= d
                                   (time.days-from-civil (time.civil-from-days d))))
                              {:n 500})))
            (it "days-from-civil inverts civil-from-days over generated dates"
                (fn []
                  (prop.check "civil round-trip" gen-civil
                              (fn [[y m d]]
                                (let [(y2 m2 d2) (time.civil-from-days (time.days-from-civil y
                                                                                             m
                                                                                             d))]
                                  (and (= y y2) (= m m2) (= d d2))))
                              {:n 500})))
            (it "the day after the last of a month is the first of the next"
                (fn []
                  (prop.check "month rollover" gen-civil
                              (fn [[y m]]
                                (let [last (time.days-from-civil y m
                                                                 (month-days y
                                                                             m))
                                      (y2 m2 d2) (time.civil-from-days (+ last
                                                                          1))]
                                  (and (= d2 1)
                                       (if (= m 12)
                                           (and (= y2 (+ y 1)) (= m2 1))
                                           (and (= y2 y) (= m2 (+ m 1)))))))
                              {:n 300})))))

(describe "fen.util.time.iso8601-utc"
          (fn []
            (it "matches os.date's UTC rendering for generated times 1970-2400"
                (fn []
                  (prop.check "iso8601 vs os.date" gen-epoch
                              (fn [t]
                                (= (time.iso8601-utc t)
                                   (os.date "!%Y-%m-%dT%H:%M:%SZ" t)))
                              {:n 500})))
            (it "floors fractional seconds"
                (fn []
                  (assert.are.equal "1970-01-01T00:00:01Z"
                                    (time.iso8601-utc 1.999))))))

(local MONTH-NAMES [:Jan
                    :Feb
                    :Mar
                    :Apr
                    :May
                    :Jun
                    :Jul
                    :Aug
                    :Sep
                    :Oct
                    :Nov
                    :Dec])

(fn reference-imf [t]
  ;; Built from os.date("!*t") fields so the oracle is timezone-independent.
  (let [f (os.date "!*t" t)]
    (string.format "%s, %02d %s %04d %02d:%02d:%02d GMT" (os.date "!%a" t)
                   f.day (. MONTH-NAMES f.month) f.year f.hour f.min f.sec)))

(fn mutate [s rng]
  (case (rng:int 1 10)
    1 (string.gsub s " %a%a%a (%d%d%d%d)" " Foo %1")
    2 (string.gsub s "^(%a%a%a), %d%d" "%1, 32")
    3 (string.gsub s "^(%a%a%a), %d%d" "%1, 00")
    4 (string.gsub s " GMT$" "")
    5 (string.gsub s " GMT$" " UTC")
    6 (string.gsub s " %d%d:" " 24:" 1)
    7 (string.gsub s ":%d%d:" ":60:")
    8 (string.gsub s "^%a%a%a" "Xyz")
    9 (.. s " trailing")
    _ (let [y (* 4 (rng:int 400 600))
            non-leap (+ y (rng:int 1 3))]
        (if (= 0 (rng:int 0 1))
            (string.format "Mon, 30 Feb %04d 00:00:00 GMT" y)
            (string.format "Mon, 29 Feb %04d 00:00:00 GMT" non-leap)))))

(describe "fen.util.time HTTP-date"
          (fn []
            (it "parses the RFC 7231 example"
                (fn []
                  (assert.are.equal 1445412480
                                    (time.parse-http-date "Wed, 21 Oct 2015 07:28:00 GMT"))))
            (it "formats like os.date and parse(format(t)) == t"
                (fn []
                  (prop.check "http-date round-trip" gen-epoch
                              (fn [t]
                                (let [s (time.http-date t)]
                                  (and (= s (reference-imf t))
                                       (= t (time.parse-http-date s)))))
                              {:n 500})))
            (it "parses the timezone-independent reference string back to t"
                (fn []
                  (prop.check "http-date vs os.date fields" gen-epoch
                              (fn [t]
                                (= t (time.parse-http-date (reference-imf t))))
                              {:n 300})))
            (it "rejects generated malformed dates without raising"
                (fn []
                  (prop.check "malformed http-date"
                              (fn [rng]
                                (mutate (time.http-date (gen-epoch rng)) rng))
                              (fn [s]
                                (let [(ok? v) (pcall time.parse-http-date s)]
                                  (and ok? (= v nil))))
                              {:n 500})))
            (it "rejects arbitrary strings and non-strings without raising"
                (fn []
                  (prop.check "junk http-date" (prop.string)
                              (fn [s]
                                (let [(ok? v) (pcall time.parse-http-date s)]
                                  (and ok? (= v nil)))))
                  (each [_ v (ipairs [42 {} true])]
                    (assert.is_nil (time.parse-http-date v)))
                  (assert.is_nil (time.parse-http-date nil))))))

;; Pure UTC calendar arithmetic over epoch seconds: no os.*, so embedded hosts
;; without `os` can render timestamps and parse HTTP dates. Civil<->day
;; conversion is Howard Hinnant's proleptic-Gregorian days-from-civil algorithm.

(local M {})

(local SECONDS-PER-DAY 86400)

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

(local MONTHS (collect [i name (ipairs MONTH-NAMES)] name i))
;; Index 1 is Sunday; epoch day 0 (1970-01-01) was a Thursday.
(local DAY-NAMES [:Sun :Mon :Tue :Wed :Thu :Fri :Sat])
(local DAYS (collect [_ name (ipairs DAY-NAMES)] name
              true))

;; @doc fen.util.time.days-from-civil
;; kind: function
;; signature: (days-from-civil year month day) -> integer
;; summary: Return days since 1970-01-01 for a proleptic-Gregorian UTC date (Hinnant's algorithm); month is 1-12.
;; tags: util time calendar
(fn M.days-from-civil [year month day]
  (let [y (if (<= month 2) (- year 1) year)
        era (// y 400)
        yoe (- y (* era 400))
        mp (% (+ month 9) 12)
        doy (+ (// (+ (* 153 mp) 2) 5) (- day 1))
        doe (+ (* yoe 365) (// yoe 4) (- (// yoe 100)) doy)]
    (+ (* era 146097) doe -719468)))

;; @doc fen.util.time.civil-from-days
;; kind: function
;; signature: (civil-from-days days) -> (year month day)
;; summary: Inverse of days-from-civil: return the proleptic-Gregorian year, month (1-12) and day for days since 1970-01-01.
;; tags: util time calendar
(fn M.civil-from-days [days]
  (let [z (+ days 719468)
        era (// z 146097)
        doe (- z (* era 146097))
        yoe (// (+ (- doe (// doe 1460)) (// doe 36524) (- (// doe 146096)))
                365)
        doy (- doe (+ (* 365 yoe) (// yoe 4) (- (// yoe 100))))
        mp (// (+ (* 5 doy) 2) 153)
        day (+ (- doy (// (+ (* 153 mp) 2) 5)) 1)
        month (if (< mp 10) (+ mp 3) (- mp 9))
        year (+ yoe (* era 400) (if (<= month 2) 1 0))]
    (values year month day)))

(fn leap? [y]
  (and (= 0 (% y 4)) (or (not= 0 (% y 100)) (= 0 (% y 400)))))

(fn days-in-month [y m]
  (if (= m 2) (if (leap? y) 29 28)
      (or (= m 4) (= m 6) (= m 9) (= m 11)) 30
      31))

(fn split [t]
  (let [s (math.floor t)
        days (// s SECONDS-PER-DAY)
        secs (- s (* days SECONDS-PER-DAY))
        (year month day) (M.civil-from-days days)]
    (values days year month day (// secs 3600) (// (% secs 3600) 60)
            (% secs 60))))

;; @doc fen.util.time.iso8601-utc
;; kind: function
;; signature: (iso8601-utc epoch-seconds) -> string
;; summary: Format epoch seconds (fraction floored) as "YYYY-MM-DDTHH:MM:SSZ" in UTC without os.date.
;; tags: util time format
(fn M.iso8601-utc [t]
  (let [(_ y mo d h mi s) (split t)]
    (string.format "%04d-%02d-%02dT%02d:%02d:%02dZ" y mo d h mi s)))

;; @doc fen.util.time.http-date
;; kind: function
;; signature: (http-date epoch-seconds) -> string
;; summary: Format epoch seconds as an RFC 7231 IMF-fixdate, e.g. "Wed, 21 Oct 2015 07:28:00 GMT".
;; tags: util time format http
(fn M.http-date [t]
  (let [(days y mo d h mi s) (split t)]
    (string.format "%s, %02d %s %04d %02d:%02d:%02d GMT"
                   (. DAY-NAMES (+ 1 (% (+ days 4) 7))) d (. MONTH-NAMES mo) y h
                   mi s)))

;; @doc fen.util.time.parse-http-date
;; kind: function
;; signature: (parse-http-date s) -> integer|nil
;; summary: Parse an RFC 7231 IMF-fixdate (GMT) into epoch seconds; returns nil for any other shape or an out-of-range field, never raises.
;; tags: util time parse http
(fn M.parse-http-date [s]
  (when (= (type s) :string)
    (let [(wday day mon year hour min sec) (string.match s
                                                         "^(%a%a%a),%s+(%d%d?)%s+(%a%a%a)%s+(%d%d%d%d)%s+(%d%d):(%d%d):(%d%d)%s+GMT$")
          month (and mon (. MONTHS mon))]
      (when (and month (. DAYS wday))
        (let [y (tonumber year)
              d (tonumber day)
              h (tonumber hour)
              mi (tonumber min)
              sc (tonumber sec)]
          (when (and (<= 1 d (days-in-month y month)) (< h 24) (< mi 60)
                     (<= sc 60))
            (+ (* (M.days-from-civil y month d) SECONDS-PER-DAY) (* h 3600)
               (* mi 60) sc)))))))

M

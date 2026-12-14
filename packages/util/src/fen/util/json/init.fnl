;; Single JSON seam. The backend is lua-cjson when `(require :cjson)` loads a module with
;; the full surface below, else fen.util.json.pure, a pure-Fennel stand-in for hosts
;; without C modules (fen-web, Picotron). The choice is made on first load and pinned in
;; the non-reloadable fen.util.json.state for the session: values decoded under one
;; backend carry its sentinels, so /reload must not switch. cjson that is simply absent
;; falls back silently; a cjson that fails to load or lacks part of the surface also falls
;; back, and `fallback-reason` says why. Contract is exercised against both backends by
;; packages/util/tests/json_contract_test.fnl (#470, #694):
;;   encode: null -> null; array_mt/empty_array -> []; empty table -> {}.
;;   decode: null -> truthy null sentinel (never nil/false, #482); arrays keep
;;     array_mt so [] re-encodes as []; malformed input must RAISE.
;;   json.null? is the one predicate for decoded-null checks: the sentinel is
;;     truthy and indexing it raises, so bare truthiness tests misfire (#482).
;;   Required surface: encode, decode, decode_array_with_array_mt (functions),
;;     null and empty_array (non-nil), array_mt (table).
(local state (require :fen.util.json.state))

;; Ordered (field kind) pairs, reported in this order.
(local SURFACE [[:array_mt :table]
                [:decode :function]
                [:decode_array_with_array_mt :function]
                [:empty_array :any]
                [:encode :function]
                [:null :any]])

(fn missing-surface [lib]
  "Names (alphabetical) of required fields `lib` lacks, or nil when complete."
  (if (not= (type lib) :table)
      [(.. "module table (got " (type lib) ")")]
      (let [missing (icollect [_ [field kind] (ipairs SURFACE)]
                      (let [v (. lib field)]
                        (when (or (= v nil)
                                  (and (not= kind :any) (not= (type v) kind)))
                          field)))]
        (when (> (length missing) 0)
          missing))))

(fn select-backend! []
  (let [(ok? lib) (pcall require :cjson)
        missing (and ok? (missing-surface lib))]
    (if (and ok? (not missing)) (set state.backend-name :cjson)
        (do
          (set state.backend-name :pure)
          (set state.fallback-reason
               (if missing
                   (.. "cjson lacks " (table.concat missing ", "))
                   ;; Absent cjson is the expected case on C-less hosts: no reason.
                   (not (string.find (tostring lib) "^module 'cjson' not found"))
                   (.. "cjson failed to load: " (tostring lib))))))))

(when (= state.backend-name nil)
  (select-backend!))

;; Re-required by name each load so /reload picks up edits to fen.util.json.pure.
(local backend (if (= state.backend-name :cjson) (require :cjson)
                   (require :fen.util.json.pure)))

(backend.decode_array_with_array_mt true)

;; Raw like cjson's lua_getmetatable so a spoofed __metatable cannot make a table an
;; array; hosts without the debug library fall back to getmetatable (spoof honoured).
(local raw-getmetatable (or (and debug debug.getmetatable) getmetatable))

(fn null? [value]
  "True iff `value` is the decoded JSON null sentinel (backend null). The
   sentinel is truthy and errors when indexed, so callers that must treat an
   explicit JSON null as absent route the check through this one predicate
   instead of scattering `(not= x backend.null)` comparisons. See issue #482."
  (= value backend.null))

;; @doc fen.util.json.encode
;; kind: function
;; signature: (encode value) -> string
;; summary: Encode a Lua value to JSON using the selected backend (lua-cjson, else the pure fallback) shared by providers, sessions, and docs tooling.
;; tags: util json
;; @doc fen.util.json.decode
;; kind: function
;; signature: (decode text) -> any
;; summary: Decode JSON text using the selected backend with empty-array metadata enabled so provider payload arrays round-trip safely.
;; tags: util json
;; @doc fen.util.json.null
;; kind: data
;; signature: backend null sentinel
;; summary: Re-export the backend's null sentinel for callers that need to preserve explicit JSON null values in Lua tables.
;; tags: util json
;; @doc fen.util.json.encode-deterministic
;; kind: function
;; signature: (encode-deterministic value) -> string
;; summary: Encode a Lua value to JSON with object keys sorted lexicographically for cache-friendly wire payloads.
;; tags: util json cache
(fn is-array? [t]
  (or (= t backend.empty_array) (= (raw-getmetatable t) backend.array_mt)
      (let [n (length t)]
        (when (> n 0)
          (var ok? true)
          (var count 0)
          (each [k _ (pairs t)]
            (set count (+ count 1))
            (when (or (not= (type k) :number) (< k 1) (> k n)
                      (not= k (math.floor k)))
              (set ok? false)))
          (and ok? (= count n))))))

;; Total order on table keys: by tostring, then type (1 before "1"), then
;; numeric value (distinct floats can print alike). Keys still tied are equal,
;; or non-scalar keys with a colliding __tostring, whose JSON keys collide anyway.
(fn key-before? [a b]
  (let [as (tostring a)
        bs (tostring b)
        at (type a)
        bt (type b)]
    (if (not= as bs) (< as bs)
        (not= at bt) (< at bt)
        (= at :number) (< a b)
        false)))

(fn encode-deterministic [v]
  (if (or (= v nil) (= v backend.null))
      "null"
      (= v backend.empty_array)
      "[]"
      (let [tv (type v)]
        (if (or (= tv :boolean) (= tv :number) (= tv :string))
            (backend.encode v)
            (= tv :table)
            (if (is-array? v)
                (let [parts []]
                  (for [i 1 (length v)]
                    (table.insert parts (encode-deterministic (. v i))))
                  (.. "[" (table.concat parts ",") "]"))
                (let [keys []]
                  (each [k _ (pairs v)]
                    (table.insert keys k))
                  (table.sort keys key-before?)
                  (let [parts []]
                    (each [_ k (ipairs keys)]
                      (table.insert parts
                                    (.. (backend.encode (tostring k)) ":"
                                        (encode-deterministic (. v k)))))
                    (.. "{" (table.concat parts ",") "}"))))
            (error (.. "json: unsupported type: " tv))))))

;; @doc fen.util.json.empty-array
;; kind: data
;; signature: backend empty_array sentinel
;; summary: Sentinel table that serializes as [] instead of {}, used when provider wire payloads require literal empty arrays.
;; tags: util json
;; @doc fen.util.json.backend-name
;; kind: data
;; signature: :cjson | :pure
;; summary: Backend pinned for the session on first load: lua-cjson when it loads with the full surface, else the pure-Fennel fallback.
;; tags: util json
;; @doc fen.util.json.fallback-reason
;; kind: data
;; signature: string | nil
;; summary: Why a present lua-cjson was rejected (load error or missing surface) in favour of the pure fallback; nil when cjson was used or simply absent.
;; tags: util json
{:encode backend.encode
 :encode-deterministic encode-deterministic
 :decode backend.decode
 :backend-name state.backend-name
 :fallback-reason state.fallback-reason
 :null backend.null
 :null? null?
 ;; Sentinel that always encodes as `[]`; a bare {} is indistinguishable from an empty object.
 :empty-array backend.empty_array}

;; Non-reloadable sentinels for fen.util.json.pure: decoded data holding `null`/`empty_array`
;; and array_mt-tagged tables must keep matching them across /reload.
;; Functions, not tables: like cjson's lightuserdata they are truthy, raise when indexed,
;; are not `:table` (so type gates and deep copies leave them alone), and cannot be iterated.

{:null (fn [] nil)
 :empty_array (fn [] nil)
 :array_mt {}
 :decode-array-mt? false}

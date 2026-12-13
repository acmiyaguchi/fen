;; Non-reloadable JSON state that must outlive /reload.
;; :backend-name pins the backend fen.util.json selected on first load (:cjson or :pure)
;; for the session, with :fallback-reason when a present cjson was rejected; reselecting
;; mid-session would orphan values decoded under the other backend's sentinels.
;; :null/:empty_array/:array_mt/:decode-array-mt? belong to fen.util.json.pure: decoded
;; data holding them must keep matching across /reload. The sentinels are functions, not
;; tables: like cjson's lightuserdata they are truthy, raise when indexed, are not `:table`
;; (so type gates and deep copies leave them alone), and cannot be iterated.

{:backend-name nil
 :fallback-reason nil
 :null (fn [] nil)
 :empty_array (fn [] nil)
 :array_mt {}
 :decode-array-mt? false}

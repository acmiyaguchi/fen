;; Non-reloadable protect state: in-flight protected calls keep their logical
;; owner across /reload, so this table's identity must survive it.

;; Weak-keyed: a protect child coroutine -> {:co owner :main? bool}.
{:owners (setmetatable {} {:__mode :k})}

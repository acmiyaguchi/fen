;; Shared scaffolding for owner-tagged array contribution registries.

(local util (require :fen.core.extensions.util))
(local contrib (require :fen.core.extensions.contrib))
(local sort (require :fen.util.sort))

(local M {})

(fn owner-key [r] (tostring (or r.__owner r.owner "")))
(fn name-key [r] (tostring (or r.name "")))

;; @doc fen.core.extensions.register.contribution.by-owner-name
;; kind: function
;; signature: (by-owner-name a b) -> boolean
;; summary: Strict weak order on registry records by owner, then name; sort with fen.util.sort.stable! so records it ties (one owner registering a name twice) keep fold order.
;; tags: extensions register contribution sort
(fn M.by-owner-name [a b]
  (let [ao (owner-key a)
        bo (owner-key b)]
    (if (not= ao bo)
        (< ao bo)
        (< (name-key a) (name-key b)))))

;; @doc fen.core.extensions.register.contribution.by-order
;; kind: function
;; signature: (by-order default-order) -> (fn [a b] boolean)
;; summary: Strict weak order on registry records by :order (missing = default-order), then owner, then name.
;; tags: extensions register contribution sort
(fn M.by-order [default-order]
  (fn [a b]
    (let [ao (or a.order default-order)
          bo (or b.order default-order)]
      (if (not= ao bo)
          (< ao bo)
          (M.by-owner-name a b)))))

(fn apply-defaults! [record defaults]
  (each [k v (pairs (or defaults {}))]
    (when (= (. record k) nil)
      (tset record k v))))

;; @doc fen.core.extensions.register.contribution.register
;; kind: function
;; signature: (register opts spec owner handle-result) -> register-result
;; summary: Validate, default, and add one owner-tagged array contribution to opts.view.
;; tags: extensions register contribution
(fn M.register [opts spec owner handle-result]
  (when (or (not spec) (not spec.name))
    (error (.. "register :" (tostring opts.kind) " requires {:name ...}")))
  (when opts.validate
    (opts.validate spec))
  (let [spec* (util.deep-copy spec)]
    (apply-defaults! spec* opts.defaults)
    (let [(record unregister) (contrib.add! owner opts.view nil spec*)]
      (handle-result opts.kind record.name owner unregister))))

;; @doc fen.core.extensions.register.contribution.list
;; kind: function
;; signature: (list opts) -> table
;; summary: Return introspection records copied from an owner-tagged array registry bucket.
;; tags: extensions register contribution introspection
(fn M.list [opts]
  (let [out []]
    (each [_ rec (ipairs opts.bucket)]
      (let [item {:name rec.name :owner rec.__owner}]
        (each [_ field (ipairs (or opts.list-fields []))]
          (tset item field (. rec field)))
        (table.insert out item)))
    (when opts.sort-by-order?
      (sort.stable! out (M.by-order 50)))
    out))

M

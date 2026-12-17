;; Canonical provider visibility, shared with token accounting. History and
;; executable tool records remain intact; only their projection is sent.

(fn message-visible? [m]
  ;; Failed streams can contain malformed partial calls. Cancellation adds
  ;; an empty diagnostic marker, but nonempty aborted replies are replayable.
  (not (and (= m.role :assistant)
            (or (= m.stop-reason :error)
                (and (= m.stop-reason :aborted)
                     (= 0 (length (or m.content []))))))))

(fn tool-visible? [tool active-tool-names]
  (or (not= tool.exposure :search)
      (= true (. (or active-tool-names {}) (tostring tool.name)))))

(fn tool-descriptor [tool]
  {:name tool.name :description tool.description :parameters tool.parameters})

{: message-visible? : tool-visible? : tool-descriptor}

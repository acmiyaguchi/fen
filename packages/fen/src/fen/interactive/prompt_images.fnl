;; Host-side `@path` / `@{path with spaces}` image references in user prompts.
;; Installed as the agent's :user-content hook, so every delivery path (idle
;; submit, steering, `>` follow-up, a start delayed behind an exclusive job,
;; and every presenter) attaches images where the line becomes a UserMessage.

(local types (require :fen.core.types))
(local image (require :fen.util.image))

(local M {})

(local TRAILING-PUNCT "[%.,;:!%?%)%]'\"]+$")

(fn reference-at [text s]
  "The reference starting at the `@` at S as (values ref end), or nil."
  (if (= (string.sub text (+ s 1) (+ s 1)) "{")
      (let [close (string.find text "}" (+ s 2) true)]
        (when close
          (values {:ref (string.sub text s close)
                   :raw (string.sub text (+ s 2) (- close 1))
                   :braced? true} close)))
      (let [word (string.match text "^[^%s]+" (+ s 1))]
        (when word
          (values {:ref (.. "@" word) :raw word :braced? false}
                  (+ s (length word)))))))

(fn candidates [text]
  "Return each @reference in TEXT as {:ref :raw :braced?}: `@{...}` takes
   everything up to the closing brace; bare `@word` runs to the next
   whitespace. A reference starts the text or follows whitespace, so
   `a@b.com` is not one."
  (let [out []]
    (var i 1)
    (var done? false)
    (while (not done?)
      (let [s (string.find text "@" i true)]
        (if (not s)
            (set done? true)
            (let [prev (if (> s 1) (string.sub text (- s 1) (- s 1)) " ")
                  (c e) (when (string.find prev "^%s$")
                          (reference-at text s))]
              (when c (table.insert out c))
              (set i (+ (or e s) 1))))))
    out))

(fn resolve [c cwd]
  "Return (values file-path info) for a candidate that names an image file,
   else nil. A bare reference may end in sentence punctuation."
  (let [try (fn [raw]
              (when (not= raw "")
                (let [p (image.resolve-path raw (cwd))
                      info (image.probe p)]
                  (when info (values p info)))))
        (p info) (try c.raw)]
    (if p (values p info)
        (not c.braced?) (try (string.gsub c.raw TRAILING-PUNCT ""))
        nil)))

;; @doc fen.interactive.prompt_images.expand
;; kind: function
;; signature: (expand text ?opts) -> content, [note]
;; summary: Turn a prompt line into UserMessage content. Each `@path` or `@{path with spaces}` that resolves (~ expanded, relative to opts.cwd) to a regular image file appends an ImageContent block after the unchanged prompt text, in reference order; anything else stays literal and the line stays a plain string. An image over the cap is not attached: its reference stays literal and a note naming the cap is appended to the text and returned. opts: {:cwd (fn [] dir) :yield-fn fn}.
;; tags: images prompt user-content
(fn M.expand [text ?opts]
  (let [opts (or ?opts {})
        cwd-fn (or opts.cwd #nil)
        cwd (do
              (var memo nil)
              (fn []
                (when (= memo nil)
                  (set memo (or (cwd-fn) false)))
                (or memo nil)))
        blocks []
        notes []]
    (when (and (= (type text) :string) (string.find text "@" 1 true))
      (each [_ c (ipairs (candidates text))]
        (let [(p) (resolve c cwd)]
          (when p
            (let [(img err) (image.load p opts.yield-fn)]
              (if img
                  (table.insert blocks
                                (types.image-block img.mime-type img.data))
                  err
                  (table.insert notes (.. "[image not attached: " err "]"))))))))
    (let [body (if (> (length notes) 0)
                   (.. text "\n\n" (table.concat notes "\n"))
                   text)]
      (if (= (length blocks) 0)
          (values body notes)
          (let [content [(types.text-block body)]]
            (each [_ b (ipairs blocks)]
              (table.insert content b))
            (values content notes))))))

M

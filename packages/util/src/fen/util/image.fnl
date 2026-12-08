;; Host-side local image loading: magic-byte sniffing, size cap, base64 payloads, display labels.
;; Used by the read tool, prompt @path expansion, and the TUI paste check; core never requires it.

(local base64 (require :fen.util.base64))
(local path (require :fen.util.path))

(local M {})

;; @doc fen.util.image.MAX-BYTES
;; kind: constant
;; signature: number
;; summary: Hard raw-size cap for one image (3.75 MB), so its base64 stays under Anthropic's 5 MB per-image limit.
;; tags: util images limits
(set M.MAX-BYTES 3750000)

(local READ-CHUNK-BYTES 65536)

(local SIGNATURES [{:prefix "\137PNG\r\n\026\n" :mime-type "image/png"}
                   {:prefix "\255\216\255" :mime-type "image/jpeg"}
                   {:prefix "GIF87a" :mime-type "image/gif"}
                   {:prefix "GIF89a" :mime-type "image/gif"}])

;; @doc fen.util.image.sniff
;; kind: function
;; signature: (sniff head) -> mime-type|nil
;; summary: Identify PNG, JPEG, GIF, or WebP from a file's first 12 bytes; nil for anything else, whatever its name.
;; tags: util images
(fn M.sniff [head]
  (when (= (type head) :string)
    (var found nil)
    (each [_ sig (ipairs SIGNATURES)]
      (when (and (not found) (= (string.sub head 1 (length sig.prefix))
                                sig.prefix))
        (set found sig.mime-type)))
    (or found (when (and (= (string.sub head 1 4) "RIFF")
                         (= (string.sub head 9 12) "WEBP"))
                "image/webp"))))

;; @doc fen.util.image.format-size
;; kind: function
;; signature: (format-size bytes) -> string
;; summary: Human byte size for image labels and errors: "512 B", "412 KB", "3.8 MB" (decimal units).
;; tags: util images display
(fn M.format-size [bytes]
  (let [n (or (tonumber bytes) 0)]
    (if (< n 1000) (.. (math.floor n) " B") (< n 1000000)
        (.. (math.floor (+ (/ n 1000) 0.5)) " KB")
        (string.format "%.1f MB" (/ n 1000000)))))

(fn file-size [f]
  (let [size (f:seek :end)]
    (f:seek :set 0)
    size))

;; @doc fen.util.image.probe
;; kind: function
;; signature: (probe file-path) -> {:mime-type :size}|nil
;; summary: Return the image type and byte size of an existing regular file whose magic bytes identify an image; nil for a missing, non-regular, or non-image file.
;; tags: util images filesystem
(fn M.probe [file-path]
  (when (and (= (type file-path) :string) (not= file-path "")
             ;; Regular files only: opening a FIFO or device could block or never end.
             (path.file-exists? file-path))
    (let [f (io.open file-path :rb)]
      (when f
        (let [head (f:read 12)
              mime-type (M.sniff head)
              size (when mime-type (file-size f))]
          (f:close)
          (when mime-type {: mime-type : size}))))))

;; @doc fen.util.image.cap-error
;; kind: function
;; signature: (cap-error file-path size) -> string
;; summary: The error for an image over MAX-BYTES: names the file, its size, the cap, and how to shrink it.
;; tags: util images limits
(fn M.cap-error [file-path size]
  (.. file-path " is " (M.format-size size) ", over the "
      (string.format "%.2f MB" (/ M.MAX-BYTES 1000000))
      " image cap; downscale it first (e.g. with bash: magick in.png -resize 50% out.png)"))

(fn read-all [f ?yield-fn]
  (let [chunks []]
    (var done? false)
    (while (not done?)
      (let [chunk (f:read READ-CHUNK-BYTES)]
        (if chunk
            (do
              (table.insert chunks chunk)
              (when ?yield-fn (?yield-fn)))
            (set done? true))))
    (table.concat chunks)))

;; @doc fen.util.image.load
;; kind: function
;; signature: (load file-path ?yield-fn) -> {:mime-type :data :size}|nil, err|nil
;; summary: Load an image file as padded standard base64. Returns nil, nil for a file that is not an image (see probe), and nil plus cap-error for one over MAX-BYTES. Reading and encoding yield through ?yield-fn.
;; tags: util images filesystem
(fn M.load [file-path ?yield-fn]
  (let [info (M.probe file-path)]
    (if (not info) (values nil nil) (> info.size M.MAX-BYTES)
        (values nil (M.cap-error file-path info.size))
        (let [(f err) (io.open file-path :rb)]
          (if (not f)
              (values nil err)
              (let [raw (read-all f ?yield-fn)]
                (f:close)
                {:mime-type info.mime-type
                 :size (length raw)
                 :data (base64.encode-standard raw ?yield-fn)}))))))

;; @doc fen.util.image.resolve-path
;; kind: function
;; signature: (resolve-path raw cwd) -> string
;; summary: Expand a leading ~ to HOME and resolve a relative path against cwd; absolute paths are returned as is.
;; tags: util images paths
(fn M.resolve-path [raw cwd]
  (if (or (= raw "~") (= (string.sub raw 1 2) "~/"))
      (.. (path.home) (string.sub raw 2))
      (= (string.sub raw 1 1) "/")
      raw
      (.. (or cwd (path.cwd)) "/" raw)))

(fn data-bytes [data]
  "Raw byte count of a padded base64 payload, without decoding it."
  (let [s (or data "")
        pad (if (= (string.sub s -2) "==") 2
                (= (string.sub s -1) "=") 1
                0)]
    (- (* 3 (math.floor (/ (length s) 4))) pad)))

;; @doc fen.util.image.label
;; kind: function
;; signature: (label block) -> string
;; summary: Display label for an ImageContent block, e.g. "[image: image/png 412 KB]". Display, compaction, and wire paths use it so base64 never leaves the message history.
;; tags: util images display
(fn M.label [block]
  (.. "[image: " (tostring (or block.mime-type "image")) " "
      (M.format-size (data-bytes block.data)) "]"))

;; @doc fen.util.image.content-text
;; kind: function
;; signature: (content-text content) -> string
;; summary: Display text of user or tool-result content: a string as is, else its text blocks joined, followed by one label line per image block. Never includes base64.
;; tags: util images display
(fn M.content-text [content]
  (if (= (type content) :string) content (= (type content) :table)
      (let [parts []
            labels []]
        (each [_ b (ipairs content)]
          (if (and (= (?. b :type) :text) b.text) (table.insert parts b.text)
              (= (?. b :type) :image) (table.insert labels (M.label b))))
        (let [text (table.concat parts "")]
          (if (= (length labels) 0) text (= text "") (table.concat labels "\n")
              (.. text "\n" (table.concat labels "\n"))))) ""))

M

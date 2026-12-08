(local image (require :fen.util.image))
(local base64 (require :fen.util.base64))

(local PNG (. (require :fen.testing.images) :PNG))

(fn write-tmp [bytes]
  (let [p (os.tmpname)
        f (io.open p :wb)]
    (f:write bytes)
    (f:close)
    p))

(describe "fen.util.image"
          (fn []
            (it "sniffs PNG, JPEG, GIF, and WebP magic bytes"
                (fn []
                  (assert.are.equal "image/png" (image.sniff PNG))
                  (assert.are.equal "image/jpeg"
                                    (image.sniff "\255\216\255\224\000\016JFIF"))
                  (assert.are.equal "image/gif" (image.sniff "GIF87a\001\000"))
                  (assert.are.equal "image/gif" (image.sniff "GIF89a\001\000"))
                  (assert.are.equal "image/webp"
                                    (image.sniff "RIFF\036\000\000\000WEBPVP8 "))
                  (assert.is_nil (image.sniff "RIFF\036\000\000\000WAVEfmt "))
                  (assert.is_nil (image.sniff "\000\001\002\003\255\254"))
                  (assert.is_nil (image.sniff ""))
                  (assert.is_nil (image.sniff nil))))
            (it "loads a PNG as padded standard base64 with its type and size"
                (fn []
                  (let [p (write-tmp PNG)
                        (img err) (image.load p)]
                    (os.remove p)
                    (assert.is_nil err)
                    (assert.are.equal "image/png" img.mime-type)
                    (assert.are.equal (length PNG) img.size)
                    (assert.are.equal (base64.encode-standard PNG) img.data))))
            (it "treats a non-image named .png and a non-image binary as not images"
                (fn []
                  (let [fake (.. (os.tmpname) ".png")
                        f (io.open fake :wb)]
                    (f:write "just text, not a picture")
                    (f:close)
                    (assert.is_nil (image.probe fake))
                    (let [(img err) (image.load fake)]
                      (assert.is_nil img)
                      (assert.is_nil err))
                    (os.remove fake))
                  (let [bin (write-tmp "\000\001\002\003\004\005\006\007\008\009\010\011\012")]
                    (assert.is_nil (image.probe bin))
                    (os.remove bin))))
            (it "refuses an image over the cap with an error naming the cap and a downscale hint"
                (fn []
                  (let [p (write-tmp (.. PNG
                                         (string.rep "\000"
                                                     (+ image.MAX-BYTES 1))))
                        (img err) (image.load p)]
                    (os.remove p)
                    (assert.is_nil img)
                    (assert.truthy (string.find err "3.75 MB image cap" 1 true))
                    (assert.truthy (string.find err "downscale" 1 true))
                    (assert.truthy (string.find err p 1 true)))))
            (it "ignores missing paths, directories, and FIFOs"
                (fn []
                  (assert.is_nil (image.probe "/nonexistent/fen/image.png"))
                  (assert.is_nil (image.probe "/tmp"))
                  (let [fifo (.. (os.tmpname) ".fifo")]
                    (when (os.execute (.. "mkfifo '" fifo "'"))
                      ;; Must return without opening (which would block).
                      (assert.is_nil (image.probe fifo))
                      (os.remove fifo)))))
            (it "yields while loading through the optional yield fn"
                (fn []
                  (var yields 0)
                  (let [p (write-tmp (.. PNG (string.rep "\000" 200000)))
                        img (image.load p #(set yields (+ yields 1)))]
                    (os.remove p)
                    (assert.are.equal "image/png" img.mime-type)
                    (assert.is_true (> yields 2)))))
            (it "resolves ~ and relative paths"
                (fn []
                  (let [home (os.getenv :HOME)]
                    (assert.are.equal (.. home "/a.png")
                                      (image.resolve-path "~/a.png" "/w"))
                    (assert.are.equal "/w/b c.png"
                                      (image.resolve-path "b c.png" "/w"))
                    (assert.are.equal "/abs.png"
                                      (image.resolve-path "/abs.png" "/w")))))
            (it "labels an image block by type and decoded size"
                (fn []
                  (assert.are.equal "[image: image/png 69 B]"
                                    (image.label {:type :image
                                                  :mime-type "image/png"
                                                  :data (base64.encode-standard PNG)}))
                  (assert.are.equal "[image: image/jpeg 412 KB]"
                                    (image.label {:type :image
                                                  :mime-type "image/jpeg"
                                                  :data (string.rep "A"
                                                                    (* 4
                                                                       (/ 411999
                                                                          3)))}))))))

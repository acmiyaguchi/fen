;; Dropping or pasting an image file path into the draft inserts an `@{path}` reference.

(local tui-test (require :fen.testing.tui))
(tui-test.install-termbox-stub!)
(tui-test.install-markdown-stub!)

(local state (require :fen.extensions.tui.state))
(local input (require :fen.extensions.tui.input))
(local images (require :fen.testing.images))
(local h (require :fen.testing))

(var dir nil)

(fn write-file [p bytes]
  (let [f (assert (io.open p :wb))]
    (f:write bytes)
    (f:close)
    p))

(fn paste [text]
  (set state.input-buf "")
  (set state.input-cursor 0)
  (set state.pastes {})
  (input.handle-paste text)
  state.input-buf)

(describe "tui paste of an image file path"
          (fn []
            (before_each (fn []
                           (tui-test.reset-state!)
                           (set dir (h.make-tmpdir))
                           (write-file (.. dir "/shot.png") images.PNG)
                           (write-file (.. dir "/my shot.png") images.PNG)
                           (write-file (.. dir "/notes.png") "plain text")))
            (after_each (fn [] (h.rmtree dir)))
            (it "turns a plain image path into an @{} reference"
                (fn []
                  (assert.are.equal (.. "@{" dir "/shot.png} ")
                                    (paste (.. dir "/shot.png")))))
            (it "unwraps quoted, shell-escaped, and file:// paths"
                (fn []
                  (let [want (.. "@{" dir "/my shot.png} ")]
                    (assert.are.equal want (paste (.. "'" dir "/my shot.png'")))
                    (assert.are.equal want
                                      (paste (.. "\"" dir "/my shot.png\"\n")))
                    (assert.are.equal want (paste (.. dir "/my\\ shot.png")))
                    (assert.are.equal want
                                      (paste (.. "file://" dir "/my%20shot.png"))))))
            (it "leaves other pastes unchanged"
                (fn []
                  (assert.are.equal (.. dir "/notes.png")
                                    (paste (.. dir "/notes.png")))
                  (assert.are.equal "/no/such/file.png"
                                    (paste "/no/such/file.png"))
                  (assert.are.equal "hello world" (paste "hello world"))
                  (let [two (.. dir "/shot.png\n" dir "/shot.png")]
                    (assert.are.equal two (paste two)))))))

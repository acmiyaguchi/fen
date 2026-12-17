;; Check distinct Fennel observations as ground assertions against a self-contained Quint module.
(local testing (require :fen.testing))

(fn verify [edges source module-name finally ?chunk]
  "Assert each distinct claim in `edges` against `source`. With ?chunk above
   one, each claim becomes its own small definition and that many share a run:
   Quint typechecks many small definitions far faster than a few large ones,
   and runs much larger than a few hundred names slow down again. A failure
   names the run; the report lists every claim with its tag."
  (let [chunk (or ?chunk 1)
        dir (testing.make-tmpdir)
        file (.. dir "/observed.qnt")
        lines ["module observed {"
               (string.format "  import %s.* from %q" module-name "./subject")]]
    (finally #(testing.rmtree dir))
    (testing.write-file (.. dir "/subject.qnt") (testing.read-file! source))
    (let [sorted (doto (icollect [e (pairs edges)] e)
                   (table.sort))]
      (if (= chunk 1)
          (each [i edge (ipairs sorted)]
            (table.insert lines
                          (.. "  run edge" i "Test = assert(" edge ") // "
                              (tostring (. edges edge)))))
          (do
            (each [i edge (ipairs sorted)]
              (table.insert lines
                            (.. "  pure val claim" i " = " edge " // "
                                (tostring (. edges edge)))))
            (for [first 1 (length sorted) chunk]
              (table.insert lines (.. "  run claims" first
                                      "Test = assert(and { "
                                      (table.concat (fcollect [i first (math.min (length sorted)
                                                                                 (+ first
                                                                                    chunk
                                                                                    -1))]
                                                      (.. :claim i))
                                                    ", ")
                                      " })"))))))
    (table.insert lines "}")
    (testing.write-file file (table.concat lines "\n"))
    (let [log (.. dir "/report")
          ok (os.execute (.. (testing.shellquote (or (os.getenv :QUINT) :quint))
                             " test " (testing.shellquote file) " >"
                             (testing.shellquote log) " 2>&1"))]
      (when (not ok)
        (error (.. (testing.read-file! log) "\n" (table.concat lines "\n")))))))

{: verify}

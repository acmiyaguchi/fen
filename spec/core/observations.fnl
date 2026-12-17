;; Check distinct Fennel observations as ground assertions against a self-contained Quint module.
(local testing (require :fen.testing))

(fn verify [edges source module-name finally]
  (let [dir (testing.make-tmpdir)
        file (.. dir "/observed.qnt")
        lines ["module observed {"
               (string.format "  import %s.* from %q" module-name "./subject")]]
    (finally #(testing.rmtree dir))
    (testing.write-file (.. dir "/subject.qnt") (testing.read-file! source))
    (each [i edge (ipairs (doto (icollect [e (pairs edges)] e)
                            (table.sort)))]
      (table.insert lines
                    (.. "  run edge" i "Test = assert(" edge ") // "
                        (tostring (. edges edge)))))
    (table.insert lines "}")
    (testing.write-file file (table.concat lines "\n"))
    (let [log (.. dir "/report")
          ok (os.execute (.. (testing.shellquote (or (os.getenv :QUINT) :quint))
                             " test " (testing.shellquote file) " >"
                             (testing.shellquote log) " 2>&1"))]
      (when (not ok)
        (error (.. (testing.read-file! log) "\n" (table.concat lines "\n")))))))

{: verify}

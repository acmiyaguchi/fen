;; rockspec/installs: a rock's hand-maintained build.install.lua list matches
;; its sources exactly. Every source module is installed, every installed
;; module has a source, and each entry points at the .lrbuild/ path the build
;; writes (fen.core.extensions.build lrbuild-output-path). A missing or
;; mis-pathed entry compiles fine in the workspace but breaks a clean
;; `luarocks install` with "module not found" (#164).

(local M {})

(fn M.check [facts]
  "facts: {:rocks [{:rockspec path
                    :entries {module {:path lrbuild-path :line n}}
                    :sources {module {:src path :expected lrbuild-path}}
                    :exceptions {module true}}]}"
  (let [findings []]
    (each [_ rock (ipairs facts.rocks)]
      (let [skip (or rock.exceptions {})]
        (each [mod s (pairs rock.sources)]
          (let [e (. rock.entries mod)]
            (if (and (not e) (not (. skip mod)))
                (table.insert findings
                              {:rule :rockspec/installs
                               :path rock.rockspec
                               :line 1
                               :message (.. "missing install entry for " mod
                                            " (source " s.src ")")})
                (and e (not= e.path s.expected) (not (. skip mod)))
                (table.insert findings
                              {:rule :rockspec/installs
                               :path rock.rockspec
                               :line e.line
                               :message (.. "install entry " mod " points at "
                                            e.path "; the build writes "
                                            s.expected)}))))
        (each [mod e (pairs rock.entries)]
          (when (and (not (. rock.sources mod)) (not (. skip mod))
                     (string.find e.path "%.lua$"))
            (table.insert findings
                          {:rule :rockspec/installs
                           :path rock.rockspec
                           :line e.line
                           :message (.. "install entry " mod
                                        " has no .fnl source")})))))
    (table.sort findings #(if (= $1.path $2.path) (< $1.line $2.line)
                              (< $1.path $2.path)))
    findings))

M

;; Shared application of declarative fen.cli.flags parse records.

(local M {})

(fn M.option-token? [token]
  (= (string.sub (tostring token) 1 1) "-"))

(fn M.valid-choice? [flag value]
  "True when FLAG declares no `:parse :choices` list or VALUE is one of them."
  (let [choices (?. flag :parse :choices)]
    (if (not choices)
        true
        (do
          (var found? false)
          (each [_ choice (ipairs choices)]
            (when (= choice value)
              (set found? true)))
          found?))))

(fn choice-error [flag value]
  (.. "invalid " flag.name ": " (tostring value) " (expected "
      (table.concat flag.parse.choices ", ") ")"))

(fn apply-value! [opts flag value]
  (let [parse flag.parse
        action parse.action]
    (if (not (M.valid-choice? flag value))
        (values false (choice-error flag value))
        (= action :read-file)
        (let [f (io.open value :r)]
          (if (not f)
              (values false (.. (or parse.read-error
                                    (.. "cannot read " flag.name))
                                ": " value))
              (do
                (tset opts parse.dest (f:read :*a))
                (f:close)
                (values true nil))))
        (do
          (case action
            :set-value (tset opts parse.dest
                             (if (= parse.value-kind :number) (tonumber value)
                                 value))
            :append-value (table.insert (. opts parse.dest) value)
            _ (error (.. "unsupported value flag action: " (tostring action))))
          (when parse.mark
            (tset opts parse.mark true))
          (values true nil)))))

(fn M.consume! [opts flag argv i]
  "Apply FLAG at argv index I. Returns next-index,error-message."
  (let [parse flag.parse
        action parse.action]
    (if (= action :help-all)
        (do
          (set opts.help? true)
          (set opts.help-all? true)
          (values (+ i 1) nil))
        (= flag.arg :value)
        (let [value (. argv (+ i 1))]
          (if (or (not value)
                  (and parse.value-must-not-look-like-flag?
                       (M.option-token? value)))
              (values nil
                      (or parse.missing-message
                          (.. flag.name " requires a value")))
              (let [(ok? err) (apply-value! opts flag value)]
                (if ok?
                    (values (+ i 2) nil)
                    (values nil err)))))
        (do
          (case action
            :set-true (tset opts parse.dest true)
            :set-const (tset opts parse.dest parse.const)
            _ (error (.. "unsupported flag action: " (tostring action))))
          (when parse.mark
            (tset opts parse.mark true))
          (values (+ i 1) nil)))))

;; @doc fen.cli.parse.scan
;; kind: function
;; signature: (scan argv start context opts ?claim) -> positionals, error-message|nil
;; summary: Walk ARGV from START: ?CLAIM (token i) sees each token first and returns the next index to take it, nil and a message to stop, or nil to pass; then a flag CONTEXT accepts is applied into OPTS, another context's flag or an unknown flag stops with its message, and any other token is positional.
;; tags: cli flags parse
(fn M.scan [argv start context opts ?claim]
  (let [flags (require :fen.cli.flags)
        positionals []]
    (var i start)
    (var err nil)
    (while (and (not err) (<= i (length argv)))
      (let [token (. argv i)
            (claimed claim-err) (when ?claim (?claim token i))]
        (if claim-err (set err claim-err)
            claimed (set i claimed)
            (M.option-token? token) (let [known (flags.find-any token)
                                          flag (and known
                                                    (flags.find token context))]
                                      (if flag
                                          (let [(next-index parse-err) (M.consume! opts
                                                                                   flag
                                                                                   argv
                                                                                   i)]
                                            (if parse-err
                                                (set err parse-err)
                                                (set i next-index)))
                                          known
                                          (set err
                                               (flags.invalid-message known
                                                                      context))
                                          (set err
                                               (flags.unknown-message token
                                                                      context))))
            (do
              (table.insert positionals token)
              (set i (+ i 1))))))
    (values positionals err)))

M

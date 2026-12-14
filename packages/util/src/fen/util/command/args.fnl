;; Whitespace-delimited slash-command argument parsing; deliberately not a shell parser.

(local M {})

;; @doc fen.util.command.args.nth-arg
;; kind: function
;; signature: (nth-arg args n) -> string|nil
;; summary: Extract the nth whitespace-delimited argument from a slash-command argument string.
;; tags: util args commands
(fn M.nth-arg [args n]
  (when (and (= (type n) :number) (>= n 1))
    (let [pat (.. (string.rep "%S+%s+" (- (math.floor n) 1)) "(%S+)")]
      (string.match (or args "") pat))))

;; @doc fen.util.command.args.first-arg
;; kind: function
;; signature: (first-arg args) -> string|nil
;; summary: Extract the first whitespace-delimited argument from a slash-command argument string.
;; tags: util args commands
(fn M.first-arg [args]
  (M.nth-arg args 1))

;; @doc fen.util.command.args.rest-args
;; kind: function
;; signature: (rest-args args) -> string
;; summary: Return everything after the first whitespace-delimited argument, trimmed; nil and missing rest become "".
;; tags: util args commands
(fn M.rest-args [args]
  (or (string.match (or args "") "^%s*%S+%s*(.-)%s*$") ""))

M

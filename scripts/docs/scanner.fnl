;; Lightweight Fennel-source scanner shared by gen-docs and doc-coverage.
;;
;; The scanner is text-based on purpose: it doesn't execute application
;; code, it just reads forms structurally. Coverage of dynamic registration
;; patterns is best-effort.
;;
;; Scanned shapes:
;;   - exported functions   (fn M.foo ...) / (set M.foo ...) / trailing
;;                          export table {: foo : bar}
;;   - register sites       (api.register :kind {...}) — :name extracted
;;                          when it's a literal keyword/string
;;   - emitted events       (...emit {:type :foo ...}) across emit verbs
;;   - module dependencies  literal (require :fen.foo) / import-macros forms
;;   - inline doc blocks    ;; @doc <id>  /  ;; key: value
;;   - docstrings           (fn M.foo [x] "Summary.\n  tags: a, b" ...)
;;
;; Doc precedence: a Fennel docstring on a function export wins over an
;; adjacent/id-matched `;; @doc` block (the comment-block format remains
;; the fallback during migration, and stays canonical for data exports
;; and register-site annotations, which have no docstring position).
;;
;; Module-id derivation
;;   packages/<pkg>/src/<rel>.fnl    -> dotted <rel> (drop trailing .init)
;;   extensions/**/<rel>.fnl         -> manifest :entry-module plus <rel>
;;     where the extension root is the nearest ancestor containing manifest.fnl

(local M {})

(local SOURCE-FIND
       (.. "find packages extensions -name '*.fnl' -type f"
           " -not -path '*/dist/*'" " -not -path '*/tests/*'"
           " -not -path '*/vendor/*'" " -not -path '*/.lrbuild/*'"
           " -not -path 'extensions/*/manifest.fnl'" " | sort"))

(fn read-file [path]
  (let [f (assert (io.open path :r))
        data (f:read :*a)]
    (f:close)
    data))

(fn command-lines [cmd]
  (let [p (assert (io.popen cmd :r))
        out []]
    (each [line (p:lines)]
      (table.insert out line))
    (p:close)
    out))

(fn split-lines [text]
  (let [out []]
    (each [line (string.gmatch (.. text "\n") "([^\n]*)\n")]
      (table.insert out line))
    out))

;; Manifest cache keyed by extension package dir.
(local manifest-info-cache {})

(fn parse-manifest-info [text]
  {:name (or (string.match text ":name%s+:([%w_%-]+)")
             (string.match text ":name%s+\"([^\"]+)\""))
   :entry-module (or (string.match text ":entry%-module%s+:([%w%._%-]+)")
                     (string.match text ":entry%-module%s+\"([^\"]+)\""))})

(fn read-manifest-info [pkg-dir]
  (when (= nil (. manifest-info-cache pkg-dir))
    (let [path (.. pkg-dir "/manifest.fnl")
          f (io.open path :r)]
      (if f
          (let [data (f:read :*a)]
            (f:close)
            (tset manifest-info-cache pkg-dir (parse-manifest-info data)))
          (tset manifest-info-cache pkg-dir false))))
  (let [v (. manifest-info-cache pkg-dir)]
    (if v v nil)))

(fn read-manifest-name [pkg-dir]
  (let [info (read-manifest-info pkg-dir)]
    (?. info :name)))

(fn dirname [path]
  (or (string.match path "^(.+)/[^/]+$") "."))

(fn starts-with? [s prefix]
  (= (string.sub (tostring s) 1 (length prefix)) prefix))

(fn extension-root-for-path [path]
  "Return nearest ancestor containing manifest.fnl for a file under extensions/."
  (when (string.match path "^extensions/")
    (var dir (dirname path))
    (var found nil)
    (while (and (not found) (starts-with? dir "extensions/")
                (not= dir "extensions"))
      (let [f (io.open (.. dir "/manifest.fnl") :r)]
        (if f
            (do
              (f:close)
              (set found dir))
            (set dir (dirname dir)))))
    found))

(fn module-from-path [path]
  "Return {:module \"fen.core...\" :pkg \"core\"} or nil for unknown layouts."
  (let [(pkg rel) (string.match path "^packages/([^/]+)/src/(.+)%.fnl$")]
    (if (and pkg rel)
        (let [dotted (string.gsub rel "/" ".")
              cleaned (or (string.match dotted "^(.+)%.init$") dotted)]
          {:module cleaned :pkg pkg :scope :package})
        (let [ext-root (extension-root-for-path path)]
          (when ext-root
            (let [info (read-manifest-info ext-root)
                  suffix (string.sub path (+ (length ext-root) 2))
                  rel (string.match suffix "^(.+)%.fnl$")
                  dotted (let [d (string.gsub (or rel "") "/" ".")]
                           (or (string.match d "^(.+)%.init$") d))
                  base (or (?. info :entry-module)
                           (and (?. info :name)
                                (.. "fen.extensions." info.name)))]
              (when (and base rel)
                {:module (if (= dotted "init") base (.. base "." dotted))
                 :pkg ext-root
                 :scope :extension})))))))

;; ----- Doc-block parsing ---------------------------------------------------

(fn parse-doc-line [s]
  "Parse `;; key: value` into [key value], or nil."
  (let [(k v) (string.match s "^%s*;;%s+([%w%-_]+)%s*:%s*(.*)$")]
    (when (and k (not (= k :doc)))
      (values k (or v "")))))

(fn parse-tags [csv]
  (let [out []]
    (each [t (string.gmatch (or csv "") "[^,%s]+")]
      (table.insert out t))
    out))

(fn parse-doc-block [lines start-idx]
  "Parse a ;; @doc block beginning at lines[start-idx]. Returns
   {:id :kind :signature :summary :tags :line :end-line :see-also} where
   :line is start-idx (1-based) and :end-line is the last consumed comment."
  (let [head (. lines start-idx)
        id (string.match head "^%s*;;%s+@doc%s+(%S+)")]
    (when id
      (let [doc {:id id :line start-idx :end-line start-idx :tags []}]
        (var i (+ start-idx 1))
        (var stop? false)
        (while (and (not stop?) (<= i (length lines)))
          (let [line (. lines i)]
            (if (and (string.match line "^%s*;;")
                     (not (string.match line "^%s*;;%s+@doc%s")))
                (do
                  (let [(k v) (parse-doc-line line)]
                    (when k
                      (if (= k :tags) (tset doc :tags (parse-tags v))
                          (= k :see-also) (tset doc :see-also (parse-tags v))
                          (tset doc k v))))
                  (set doc.end-line i)
                  (set i (+ i 1)))
                (set stop? true))))
        doc))))

(fn collect-doc-blocks [lines]
  "Walk lines for `;; @doc ...` openers; return list of parsed blocks
   in source order."
  (let [out []]
    (var i 1)
    (while (<= i (length lines))
      (let [line (. lines i)]
        (if (string.match line "^%s*;;%s+@doc%s+%S+")
            (let [doc (parse-doc-block lines i)]
              (table.insert out doc)
              (set i (+ doc.end-line 1)))
            (set i (+ i 1)))))
    out))

(fn doc-block-for-line [docs target-line]
  "Find the @doc block whose end-line is target-line - 1
   (i.e. the comment block immediately above the form)."
  (var found nil)
  (each [_ doc (ipairs docs)]
    (when (= doc.end-line (- target-line 1))
      (set found doc)))
  found)

(fn doc-block-by-id [docs id]
  "Find the @doc block whose declared id exactly matches. Useful when a
   constructor/constant is exported through a trailing table and the
   block sits at the definition site, not above the export form."
  (var found nil)
  (each [_ doc (ipairs docs)]
    (when (= doc.id id)
      (set found doc)))
  found)

;; ----- Export detection ----------------------------------------------------

(fn scan-fn-exports [lines]
  "Detect (fn M.foo ...) and (set M.foo ...) exports, classified as
   :function (callable) or :data (table/value re-export). A
   `(set M.foo (fn ...))` counts as :function; otherwise set-exports
   are :data."
  (let [out []]
    (each [i line (ipairs lines)]
      (let [fn-name (string.match line "^%(fn%s+M%.([%w%-_!?]+)")
            set-name (string.match line "^%(set%s+M%.([%w%-_!?]+)")]
        (if fn-name
            (let [sig (string.match line "^%(fn%s+M%.[^%s]+%s+(%[[^%]]*%])")]
              (table.insert out {:name fn-name
                                 :line i
                                 :signature sig
                                 :kind :function
                                 :src :fn-form}))
            set-name
            (let [fn-rhs? (string.match line "^%(set%s+M%.[^%s]+%s+%(fn[%s%[]")
                  kind (if fn-rhs? :function :data)]
              (table.insert out {:name set-name
                                 :line i
                                 :kind kind
                                 :src :fn-form})))))
    out))

(fn scan-trailing-exports [text]
  "Extract names exported via a trailing `{: foo : bar}` literal returned
   from the module body. Conservative: looks at the LAST top-level form
   beginning with `{:` or `{ :` at column 0."
  (let [last-open (string.find text "\n({[%s\n]*:[^}]+})%s*$")
        out []]
    (when last-open
      (let [body (string.match text "\n({[%s\n]*:[^}]+})%s*$")]
        (when body
          ;; Shorthand `: name` -> exports as <name>.
          (each [name (string.gmatch body ":%s*([%w%-_!?]+)")]
            (table.insert out {:name name :shorthand? true})))))
    out))

(fn classify-trailing-name [text name]
  "Look back into the file to see how `name` was bound. Returns
   :function | :data | :unknown."
  (let [ident (string.gsub name "[%-]" "%%-")
        ident (string.gsub ident "[!?]" "%%%1")
        fn-pat (.. "%(fn%s+" ident "%s*%[")
        local-fn-pat (.. "%(local%s+" ident "%s+%(fn[%s%[]")
        local-pat (.. "%(local%s+" ident "%s")]
    (if (string.find text fn-pat) :function
        (string.find text local-fn-pat) :function
        (string.find text local-pat) :data
        :unknown)))

(fn scan-trailing-export-form [text lines]
  "Robust trailing-table walker: locate the final {...} form that ends
   the file and parse top-level keys."
  ;; Scan from the end backward to find the start of the final balanced
  ;; `{...}` (or `(... )`) form. We support `{:foo bar : baz ...}` and
  ;; `(values ...)`-style returns are ignored (only literal tables count).
  (let [out []
        n (length text)]
    ;; Walk forward maintaining depth. Track every `{` as a candidate
    ;; opening for the trailing form; remember the last one whose match
    ;; closes at end-of-text (modulo trailing whitespace).
    (var i 1)
    (var depth 0)
    (var last-table-start nil)
    (var last-table-end nil)
    (var in-string false)
    (var string-char nil)
    (var in-line-comment false)
    (while (<= i n)
      (let [ch (string.sub text i i)]
        (if in-line-comment
            (when (= ch "\n") (set in-line-comment false))
            in-string
            (do
              (when (= ch "\\")
                (set i (+ i 1)))
              (when (= ch string-char)
                (set in-string false)
                (set string-char nil)))
            (= ch ";")
            (set in-line-comment true)
            (= ch "\"")
            (do
              (set in-string true)
              (set string-char "\""))
            (or (= ch "(") (= ch "[") (= ch "{"))
            (do
              (when (and (= ch "{") (= depth 0))
                (set last-table-start i))
              (set depth (+ depth 1)))
            (or (= ch ")") (= ch "]") (= ch "}"))
            (do
              (set depth (- depth 1))
              (when (and (= ch "}") (= depth 0))
                (set last-table-end i))))
        (set i (+ i 1))))
    (when (and last-table-start last-table-end)
      ;; Ensure this table is the trailing form: only whitespace/comments
      ;; allowed after `last-table-end` until EOF.
      (let [tail (string.sub text (+ last-table-end 1))
            tail-trimmed (string.gsub tail "%s+" "")
            comment-stripped (string.gsub tail-trimmed ";[^\n]*" "")]
        (when (= comment-stripped "")
          (let [body (string.sub text last-table-start last-table-end)
                ;; Compute starting line of body for source-line attribution.
                preamble (string.sub text 1 (- last-table-start 1))
                start-line (+ 1 (select 2 (string.gsub preamble "\n" "")))]
            ;; Walk body for top-level `: name` shorthand and `:name expr`.
            (var j 2) ; skip leading `{`
            (var bdepth 1)
            (var b-in-string false)
            (var b-string-char nil)
            (var b-in-comment false)
            (let [bn (length body)]
              (while (<= j bn)
                (let [bc (string.sub body j j)]
                  (if b-in-comment
                      (when (= bc "\n") (set b-in-comment false))
                      b-in-string
                      (do
                        (when (= bc "\\") (set j (+ j 1)))
                        (when (= bc b-string-char)
                          (set b-in-string false)
                          (set b-string-char nil)))
                      (= bc ";")
                      (set b-in-comment true)
                      (= bc "\"")
                      (do
                        (set b-in-string true)
                        (set b-string-char "\""))
                      (or (= bc "(") (= bc "[") (= bc "{"))
                      (set bdepth (+ bdepth 1))
                      (or (= bc ")") (= bc "]") (= bc "}"))
                      (set bdepth (- bdepth 1))
                      (and (= bdepth 1) (= bc ":"))
                      ;; Only top-level `:` is a key. Allow optional
                      ;; whitespace before the name (shorthand `:  foo`
                      ;; never appears in practice but consistent forms
                      ;; like `: make-agent` always do).
                      (let [rest (string.sub body (+ j 1))
                            ;; Allow Fennel arrow/comparison identifiers such as
                            ;; `blank->nil` by accepting `<`/`>` in export names.
                            (lead sname after) (string.match rest
                                                             "^(%s*)([%w%-_!?<>]+)(.*)$")]
                        (when sname
                          (let [trimmed (string.match (or after "")
                                                      "^%s*(.-)%s*$")
                                next-ch (string.sub trimmed 1 1)
                                shorthand? (or (= next-ch ":") (= next-ch "}")
                                               (= next-ch ""))
                                kind (classify-trailing-name text sname)]
                            (table.insert out
                                          {:name sname
                                           :shorthand? shorthand?
                                           :line start-line
                                           :kind kind
                                           :src :trailing}))
                          (set j (+ j (length (or lead "")) (length sname))))))
                  (set j (+ j 1))))))))) ; close while/let/let
    out))

(fn merge-exports [fn-exports trailing-exports]
  "Combine fn-export and trailing-export records, deduped by name."
  (let [seen {}
        out []]
    (each [_ e (ipairs fn-exports)]
      (when (not (. seen e.name))
        (tset seen e.name true)
        (table.insert out e)))
    (each [_ e (ipairs trailing-exports)]
      (when (not (. seen e.name))
        (tset seen e.name true)
        (table.insert out e)))
    out))

;; ----- Register-site detection --------------------------------------------

(fn line-of [text byte-pos]
  (+ 1 (select 2 (string.gsub (string.sub text 1 byte-pos) "\n" ""))))

(fn strip-non-code [text]
  "Replace string-literal contents and line comments with spaces while
   preserving byte offsets and newlines. The result is safe for plain
   regex find against code positions."
  (let [chars []
        n (length text)]
    (var i 1)
    (var in-string false)
    (var string-char nil)
    (var in-comment false)
    (var skip-next false)
    (while (<= i n)
      (let [ch (string.sub text i i)]
        (if skip-next
            (do
              (set skip-next false)
              (table.insert chars (if (= ch "\n") "\n" " ")))
            (= ch "\n")
            (do
              (table.insert chars "\n")
              (when in-comment (set in-comment false)))
            in-comment
            (table.insert chars " ")
            in-string
            (do
              (table.insert chars " ")
              (if (= ch "\\") (set skip-next true)
                  (= ch string-char) (do
                                       (set in-string false)
                                       (set string-char nil))))
            (= ch ";")
            (do
              (set in-comment true)
              (table.insert chars " "))
            (= ch "\"")
            (do
              (set in-string true)
              (set string-char "\"")
              (table.insert chars " "))
            (table.insert chars ch)))
      (set i (+ i 1)))
    (table.concat chars)))

(fn extract-spec-field [body field-pat]
  "Pull a literal field value from the spec table body. Supports
   :keyword, \"string\", and ignores complex expressions."
  (let [(_ _ kw) (string.find body (.. field-pat ":([%w%-_!?]+)"))
        (_ _ str) (string.find body (.. field-pat "\"([^\"]*)\""))]
    (or kw str)))

(fn scan-register-sites [text]
  "Find every `(api.register :kind {...})` and panel-toggle install call. Returns
   [{:kind :name :description :path :line}]."
  (let [code (strip-non-code text)
        out []
        n (length code)]
    (var pos 1)
    (while pos
      (let [(register-s register-e register-kind) (string.find code
                                                               "%(api%.register%s+:([%w%-_]+)"
                                                               pos)
            (toggle-s toggle-e) (string.find code
                                             "%(panel%-toggle%.install!%s+" pos)
            (s e kind) (if (and toggle-s
                                (or (not register-s) (< toggle-s register-s)))
                           (values toggle-s toggle-e "panel")
                           (values register-s register-e register-kind))]
        (if (not s)
            (set pos nil)
            (do
              ;; Walk forward through `code` (string-stripped) to find
              ;; the spec-table extent, then read the matching slice from
              ;; `text` so descriptions/string-typed values come back
              ;; with their original contents.
              (var i e)
              (var depth 1) ; inside the (api.register ...
              (var spec-start nil)
              (var spec-end nil)
              (var sd 0)
              (var found-spec? false)
              (while (and (<= i n) (= depth 1))
                (set i (+ i 1))
                (let [ch (string.sub code i i)]
                  (if (and (not found-spec?) (= ch "{"))
                      (do
                        (set spec-start i)
                        (set sd 1)
                        (set found-spec? true))
                      (and found-spec? (not spec-end)
                           (or (= ch "{") (= ch "(") (= ch "[")))
                      (set sd (+ sd 1))
                      (and found-spec? (not spec-end)
                           (or (= ch "}") (= ch ")") (= ch "]")))
                      (do
                        (set sd (- sd 1))
                        (when (= sd 0) (set spec-end i)))
                      (= ch "(")
                      (set depth (+ depth 1))
                      (= ch ")")
                      (set depth (- depth 1)))))
              (let [body (if (and spec-start spec-end)
                             (string.sub text spec-start spec-end)
                             "")
                    code-body (if (and spec-start spec-end)
                                  (string.sub code spec-start spec-end)
                                  "")
                    name (or (extract-spec-field body ":name%s+")
                             (extract-spec-field code-body ":name%s+"))
                    description (extract-spec-field body ":description%s+")
                    has-description? (not= nil
                                           (string.find code-body
                                                        "[%s{]:description[%s}]"))]
                (table.insert out
                              {:kind kind
                               :name name
                               :description description
                               :has-description? has-description?
                               :line (line-of code s)}))
              (set pos (+ e 1))))))
    out))

(fn register-site-doc-parts [doc]
  (when doc
    (let [(kind name) (string.match (or doc.id "")
                                    "^register%-site:([^:]+):(.+)$")]
      (when (and kind name)
        (values kind name)))))

(fn attach-register-site-docs! [register-sites docs]
  "Attach an immediately preceding `;; @doc register-site:<kind>:<name>`
   block to dynamic register sites. The annotation supplies a stable name and
   summary when the spec is built by helper functions or loops that the static
   scanner intentionally does not execute."
  (each [_ r (ipairs register-sites)]
    (let [doc (doc-block-for-line docs r.line)
          (doc-kind doc-name) (register-site-doc-parts doc)]
      (when (and doc-kind doc-name (= doc-kind (tostring r.kind)))
        (tset r :doc doc)
        (when (not r.name) (tset r :name doc-name))
        (when (and (not r.description) doc.summary)
          (tset r :description doc.summary)
          (tset r :has-description? true)))))
  register-sites)

;; ----- Emit-call detection -------------------------------------------------

(local EMIT-CALL-PATTERNS ["%(events%.emit%s"
                           "%(extensions%.emit%s"
                           "%(api%.emit%s"
                           "%(M%.emit%s"
                           "%(emit%s+agent"
                           "%(emit%s+{"])

(fn scan-emit-types [text]
  "Find every `(.../emit ... {:type :foo ...})` and capture :foo. Returns
   [{:type :foo :line N}]."
  (let [code (strip-non-code text)
        out []
        n (length code)]
    (each [_ pat (ipairs EMIT-CALL-PATTERNS)]
      (var pos 1)
      (while pos
        (let [(s e) (string.find code pat pos)]
          (if (not s)
              (set pos nil)
              (do
                ;; Find next :type :foo within reasonable lookahead and
                ;; before the matching close-paren of this call.
                (var i e)
                (var depth 1)
                (var hit nil)
                (while (and (<= i n) (> depth 0) (not hit))
                  (set i (+ i 1))
                  (let [ch (string.sub code i i)]
                    (if (or (= ch "(") (= ch "[") (= ch "{"))
                        (set depth (+ depth 1))
                        (or (= ch ")") (= ch "]") (= ch "}"))
                        (set depth (- depth 1))))
                  (when (and (> depth 0) (not hit))
                    (let [(_ _ t) (string.find code "^:type%s+:([%w%-_]+)" i)]
                      (when t (set hit t)))))
                (when hit
                  (table.insert out {:type hit :line (line-of code s)}))
                (set pos (+ e 1)))))))
    out))

;; ----- Dependency detection ------------------------------------------------

(fn line-prefix-before [text pos]
  (var start 1)
  (var search 1)
  (while search
    (let [nl (string.find text "\n" search true)]
      (if (and nl (< nl pos))
          (do
            (set start (+ nl 1))
            (set search (+ nl 1)))
          (set search nil))))
  (string.sub text start (- pos 1)))

(local FUNCTION-HEADS {:fn true :lambda true "λ" true :macro true})

(fn function-spans [code]
  "Byte spans of function-like forms (`fn`, `lambda`, `macro`, `#(...)`) in
   `code` from `strip-non-code`. A require inside one runs late, at call
   time; anywhere else it runs when the module loads, however indented."
  (let [spans []
        stack []]
    (for [i 1 (length code)]
      (let [ch (string.sub code i i)]
        (if (= ch "(")
            (let [head (string.match code "^%s*([^%s%(%)%[%]{}]+)" (+ i 1))]
              (table.insert stack
                            {:start i
                             :fn? (or (= "#" (string.sub code (- i 1) (- i 1)))
                                      (. FUNCTION-HEADS (or head "")))}))
            (or (= ch "[") (= ch "{"))
            (table.insert stack {:start i})
            (or (= ch ")") (= ch "]") (= ch "}"))
            (let [open (table.remove stack)]
              (when (and open open.fn?)
                (table.insert spans [open.start i]))))))
    spans))

(fn scan-dependencies [text]
  "Find literal Fennel module dependencies. Best-effort and text-based;
   dynamic module expressions are intentionally ignored."
  (let [out []
        seen {}
        spans (function-spans (strip-non-code text))]
    (fn inside-function? [pos]
      (accumulate [inside? false _ [start end] (ipairs spans) &until inside?]
        (and (<= start pos) (< pos end))))

    (fn optional-require-context? [pos]
      (let [ctx (string.sub text (math.max 1 (- pos 16)) (+ pos 32))]
        (not= nil (string.find ctx "pcall%s+require"))))

    (fn add! [kind mod pos]
      (let [kind (if (and (= kind :require) (inside-function? pos))
                     :late-require
                     kind)]
        (when (and mod
                   (not (and (or (= kind :require) (= kind :late-require))
                             (optional-require-context? pos)))
                   (not (. seen (.. kind "\0" mod))))
          (tset seen (.. kind "\0" mod) true)
          (table.insert out {:kind kind :module mod :line (line-of text pos)}))))

    (each [_ spec (ipairs [{:kind :optional-require
                            :pat "%(pcall%s+require%s+:([%w%._%-]+)"
                            :source :code}
                           {:kind :optional-require
                            :pat "%(pcall%s+require%s+\"([^\"]+)\""
                            :source :text}
                           {:kind :require
                            :pat "[%(%s]require%s+:([%w%._%-]+)"
                            :source :code}
                           {:kind :require
                            :pat "[%(%s]require%s+\"([^\"]+)\""
                            :source :text}
                           {:kind :macro
                            :pat "%(%s*import%-macros%s+:([%w%._%-]+)"
                            :source :code}
                           {:kind :macro
                            :pat "%(%s*import%-macros%s+\"([^\"]+)\""
                            :source :text}])]
      (let [haystack (if (= spec.source :code) (strip-non-code text) text)]
        (var pos 1)
        (while pos
          (let [(s e mod) (string.find haystack spec.pat pos)]
            (if s
                (do
                  ;; Avoid obvious commented-out forms. This is not a parser,
                  ;; but keeps docs prose and disabled forms out of the graph.
                  (let [prefix (line-prefix-before text s)]
                    (when (not (string.find prefix ";"))
                      (add! spec.kind mod s)))
                  (set pos (+ e 1)))
                (set pos nil))))))
    out))

;; ----- Docstring parsing ---------------------------------------------------
;;
;; Function exports may carry a Fennel docstring: the first string literal
;; after the arglist, followed by at least one more body form (a lone
;; trailing string is the return value, not a docstring — same rule as
;; Fennel itself). Layout inside the docstring:
;;   line 1                 -> summary
;;   `kind:`/`tags:`/`see-also:` lines -> metadata (same keys as @doc)
;;   anything else          -> extended prose (kept in :prose)
;; The signature derives from the arglist, so no `signature:` key exists.

(local DOCSTRING-META-KEYS {:kind true :tags true :see-also true})

(fn line-offsets-of [text]
  "1-based byte offset of the start of each line."
  (let [out [1]]
    (var pos (string.find text "\n" 1 true))
    (while pos
      (table.insert out (+ pos 1))
      (set pos (string.find text "\n" (+ pos 1) true)))
    out))

(fn skip-ws-and-comments [text pos]
  "Advance past whitespace and `;` line comments; return the next code position."
  (let [n (length text)]
    (var i pos)
    (var done? false)
    (while (and (not done?) (<= i n))
      (let [ch (string.sub text i i)]
        (if (string.match ch "%s")
            (set i (+ i 1))
            (= ch ";")
            (let [nl (string.find text "\n" i true)]
              (set i (if nl (+ nl 1) (+ n 1))))
            (set done? true))))
    i))

(fn parse-string-literal [text pos]
  "Parse a double-quoted string literal starting at pos. Handles escaped
   quotes/backslashes and literal newlines (multi-line strings). Returns
   (values decoded-string end-pos) or nil when pos is not a string."
  (when (= (string.sub text pos pos) "\"")
    (let [n (length text)
          out []]
      (var i (+ pos 1))
      (var close nil)
      (while (and (not close) (<= i n))
        (let [ch (string.sub text i i)]
          (if (= ch "\\")
              (let [nxt (string.sub text (+ i 1) (+ i 1))]
                (table.insert out (if (= nxt "n") "\n"
                                      (= nxt "t") "\t"
                                      nxt))
                (set i (+ i 2)))
              (= ch "\"")
              (set close i)
              (do
                (table.insert out ch)
                (set i (+ i 1))))))
      (when close
        (values (table.concat out) close)))))

(fn find-arglist-span [text pos]
  "From pos, locate the first `[` and its balanced matching `]`.
   Returns (values open close) or nil."
  (let [open (string.find text "%[" pos)]
    (when open
      (let [n (length text)]
        (var i open)
        (var depth 0)
        (var close nil)
        (while (and (not close) (<= i n))
          (let [ch (string.sub text i i)]
            (if (= ch "[") (set depth (+ depth 1)) (= ch "]")
                (do
                  (set depth (- depth 1))
                  (when (= depth 0) (set close i)))))
          (set i (+ i 1)))
        (when close (values open close))))))

(fn extract-docstring [text fn-pos]
  "Given the byte position of a `(fn ...`/`(set M.x (fn ...` form, return
   (values raw-docstring arglist-body def-line) when the first body form is
   a string literal followed by at least one more form."
  (let [(open close) (find-arglist-span text fn-pos)]
    (when close
      (let [after (skip-ws-and-comments text (+ close 1))
            (s send) (parse-string-literal text after)]
        (when s
          (let [nxt (skip-ws-and-comments text (+ send 1))
                nxt-ch (string.sub text nxt nxt)]
            ;; A string immediately before the closing paren is the
            ;; function's return value, not a docstring.
            (when (not= nxt-ch ")")
              (let [body (string.sub text (+ open 1) (- close 1))
                    arglist (string.match (string.gsub body "%s+" " ")
                                          "^%s*(.-)%s*$")]
                (values s arglist (line-of text fn-pos))))))))))

(fn parse-docstring [s]
  "Split a docstring into summary (first line), metadata, and prose.
   Returns nil when the summary line is empty."
  (let [lines (split-lines s)
        summary (string.match (or (. lines 1) "") "^%s*(.-)%s*$")]
    (when (not= summary "")
      (let [doc {:summary summary :tags []}
            prose []]
        (for [i 2 (length lines)]
          (let [line (string.match (. lines i) "^%s*(.-)%s*$")
                (k v) (string.match line "^([%w%-_]+)%s*:%s*(.*)$")]
            (if (and k (. DOCSTRING-META-KEYS k))
                (if (= k :tags) (tset doc :tags (parse-tags v))
                    (= k :see-also) (tset doc :see-also (parse-tags v))
                    (tset doc k v))
                (when (not= line "") (table.insert prose line)))))
        (when (> (length prose) 0)
          (tset doc :prose (table.concat prose "\n")))
        doc))))

(fn find-local-fn-pos [text name]
  "Byte position of the (fn name ...) / (local name (fn ...)) definition
   for a name exported via the trailing table, or nil."
  (let [ident (string.gsub name "[%-]" "%%-")
        ident (string.gsub ident "[!?]" "%%%1")]
    (or (string.find text (.. "%(fn%s+" ident "[%s%[]"))
        (string.find text (.. "%(local%s+" ident "%s+%(fn[%s%[]")))))

(fn docstring-doc-for-export [text line-offsets e]
  "Build a doc record from a function export's Fennel docstring, or nil.
   The record carries the same fields as an @doc block (:summary
   :signature :tags :see-also :kind :line) plus :source :docstring."
  (when (= e.kind :function)
    (let [pos (if (= e.src :trailing)
                  (find-local-fn-pos text e.name)
                  (and e.line (. line-offsets e.line)))]
      (when pos
        (let [(raw arglist def-line) (extract-docstring text pos)
              doc (and raw (parse-docstring raw))]
          (when doc
            (tset doc :id e.id)
            (tset doc :line def-line)
            (tset doc :source :docstring)
            (tset doc :signature
                  (if (= arglist "")
                      (.. "(" e.name ")")
                      (.. "(" e.name " " arglist ")")))
            (when (not doc.kind) (tset doc :kind :function))
            doc))))))

;; ----- Per-file scan -------------------------------------------------------

(fn scan-file [path]
  "Return a record describing the public surface, register sites, and
   events of one Fennel source file."
  (let [text (read-file path)
        lines (split-lines text)
        modinfo (module-from-path path)
        docs (collect-doc-blocks lines)
        fn-exports (scan-fn-exports lines)
        trailing (scan-trailing-export-form text lines)
        merged (merge-exports fn-exports trailing)
        register-sites (attach-register-site-docs! (scan-register-sites text)
                                                   docs)
        emit-types (scan-emit-types text)
        dependencies (scan-dependencies text)
        line-offsets (line-offsets-of text)
        docstring-docs []]
    (each [_ e (ipairs merged)]
      (when modinfo
        (tset e :id (.. modinfo.module "." e.name))
        (tset e :module modinfo.module))
      (tset e :path path)
      (let [ds-doc (docstring-doc-for-export text line-offsets e)]
        (when ds-doc (table.insert docstring-docs ds-doc))
        ;; Docstring wins; @doc comment blocks are the fallback.
        (tset e :doc
              (or ds-doc (and e.id (doc-block-by-id docs e.id))
                  (and e.line (doc-block-for-line docs e.line))))))
    {:path path
     :module-info modinfo
     :doc-blocks docs
     :docstring-docs docstring-docs
     :exports merged
     :register-sites register-sites
     :emit-types emit-types
     :dependencies dependencies}))

(fn M.source-paths []
  "Paths of every documented Fennel source under packages/ and extensions/."
  (command-lines SOURCE-FIND))

(fn M.scan-tree []
  "Scan every Fennel source under packages/ and extensions/. Returns
   {:files [scan-result] :sources [paths]}."
  (let [paths (M.source-paths)
        files []]
    (each [_ p (ipairs paths)]
      (table.insert files (scan-file p)))
    {:files files :sources paths}))

(fn M.aggregate [tree]
  "Roll the per-file scans into top-level inventories."
  (let [exports []
        register-sites []
        emit-types {}
        doc-blocks []
        docstring-docs []
        dependencies []]
    (each [_ file (ipairs tree.files)]
      (each [_ e (ipairs file.exports)]
        (table.insert exports e))
      (each [_ r (ipairs file.register-sites)]
        (tset r :path file.path)
        (table.insert register-sites r))
      (each [_ ev (ipairs file.emit-types)]
        (let [bucket (or (. emit-types ev.type) [])]
          (table.insert bucket {:path file.path :line ev.line})
          (tset emit-types ev.type bucket)))
      (each [_ d (ipairs file.doc-blocks)]
        (tset d :path file.path)
        (table.insert doc-blocks d))
      (each [_ d (ipairs (or file.docstring-docs []))]
        (tset d :path file.path)
        (table.insert docstring-docs d))
      (each [_ dep (ipairs file.dependencies)]
        (tset dep :path file.path)
        (when file.module-info
          (tset dep :from file.module-info.module))
        (table.insert dependencies dep)))
    {:exports exports
     :register-sites register-sites
     :emit-types emit-types
     :doc-blocks doc-blocks
     :docstring-docs docstring-docs
     :dependencies dependencies}))

(var flat-searcher-installed? false)

(fn M.read-contracts []
  "Load fen.extensions.docs.contracts. The contracts data lives in the docs
   extension, so install the flat-extension searcher (idempotently) to map the
   `fen.extensions.<snake>` namespace to the flat source tree before requiring."
  (when (not flat-searcher-installed?)
    (let [flat (require :fen.core.extensions.loader.flat)]
      (flat.install! {:roots [:extensions]
                      :fennel (require :fennel)
                      :position 2}))
    (set flat-searcher-installed? true))
  (require :fen.extensions.docs.contracts))

(set M.module-from-path module-from-path)
(set M.scan-file scan-file)
(set M.read-file read-file)
(set M.split-lines split-lines)
(set M.scan-dependencies scan-dependencies)
(set M.module-from-path module-from-path)

M

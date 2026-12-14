;; A renamed module left behind in a plain require, an optional require, and a
;; test mock; a made-up test module is exempt.
{:known {:fen.util.json true :fen.util.json.schema true}
 :refs [{:path :a.fnl :line 2 :module :fen.util.json_schema :kind :require}
        {:path :a.fnl :line 5 :module :fen.util.jsonl :kind :optional-require}
        {:path :b_test.fnl
         :line 9
         :module :fen.util.json_schema
         :kind "package.loaded mock"}
        {:path :b_test.fnl
         :line 12
         :module :fen.test.made-up
         :kind "package.loaded mock"}]}

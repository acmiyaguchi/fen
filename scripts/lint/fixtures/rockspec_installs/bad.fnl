;; x has no entry, y points at a stale path, z has no source; gen is exempt.
{:rocks [{:rockspec :fen-util.rockspec
          :exceptions {:fen.util.gen true}
          :entries {:fen.util.y {:path ".lrbuild/util/y_old.lua" :line 4}
                    :fen.util.z {:path ".lrbuild/util/z.lua" :line 5}
                    :fen.util.gen {:path ".lrbuild/util/gen.lua" :line 6}}
          :sources {:fen.util.x {:src :packages/util/src/fen/util/x.fnl
                                 :expected ".lrbuild/util/x.lua"}
                    :fen.util.y {:src :packages/util/src/fen/util/y/init.fnl
                                 :expected ".lrbuild/util/y/init.lua"}}}]}

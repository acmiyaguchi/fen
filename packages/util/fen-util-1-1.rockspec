package = "fen-util"
version = "1-1"
rockspec_format = "3.0"

source = {
   url = "git+https://github.com/acmiyaguchi/fen.git",
   dir = "fen/packages/util",
}

description = {
   summary = "fen utility modules",
   license = "MIT",
}

dependencies = {
   "lua >= 5.4",
   "luasocket >= 3.0",
   "fennel >= 1.4",
}

external_dependencies = {
   LUA = { header = "lua.h" },
   CURL = { header = "curl/curl.h" },
}

test_dependencies = {
   "busted >= 2.0",
}

build = {
   type = "command",
   build_command = [[
set -eu
# fen ext build compiles in process and drops this marker so we skip the
# bootstrap compile. A standalone `luarocks make` (no fen) sets FEN_WORKSPACE to
# reach the shared build driver; see docs/extensions.md.
[ -f .lrbuild/.fen-precompiled ] || "${FENNEL:-fennel}" "${FEN_WORKSPACE:?set FEN_WORKSPACE to build this rock without fen}/scripts/build/fennel-build.fnl" --lrbuild
# Native modules are always compiled here; the in-process precompile only
# covers Fennel sources.
mkdir -p .lrbuild
$(CC) $(CFLAGS) -I$(LUA_INCDIR) -I$(CURL_INCDIR) -shared vendor/fen_http.c -L$(CURL_LIBDIR) -lcurl -o .lrbuild/fen_http.so
$(CC) $(CFLAGS) -I$(LUA_INCDIR) -shared vendor/fen_random.c -o .lrbuild/fen_random.so
   ]],
   install = {
      lua = {
         ["fen.util.base64"] = ".lrbuild/util/base64.lua",
         ["fen.util.checksum"] = ".lrbuild/util/checksum/init.lua",
         ["fen.util.checksum.backend"] = ".lrbuild/util/checksum/backend.lua",
         ["fen.util.checksum.backends.default"] = ".lrbuild/util/checksum/backends/default.lua",
         ["fen.util.clock"] = ".lrbuild/util/clock/init.lua",
         ["fen.util.clock.backend"] = ".lrbuild/util/clock/backend.lua",
         ["fen.util.clock.backends.native"] = ".lrbuild/util/clock/backends/native.lua",
         ["fen.util.command.args"] = ".lrbuild/util/command/args.lua",
         ["fen.util.command.subcommands"] = ".lrbuild/util/command/subcommands.lua",
         ["fen.util.coroutines"] = ".lrbuild/util/coroutines.lua",
         ["fen.util.file_mutex"] = ".lrbuild/util/file_mutex/init.lua",
         ["fen.util.file_mutex.durable"] = ".lrbuild/util/file_mutex/durable.lua",
         ["fen.util.file_mutex.state"] = ".lrbuild/util/file_mutex/state.lua",
         ["fen.util.http"] = ".lrbuild/util/http/init.lua",
         ["fen.util.http.backend"] = ".lrbuild/util/http/backend.lua",
         ["fen.util.http.backends.native"] = ".lrbuild/util/http/backends/native.lua",
         ["fen.util.http.sse"] = ".lrbuild/util/http/sse.lua",
         ["fen.util.id"] = ".lrbuild/util/id.lua",
         ["fen.util.image"] = ".lrbuild/util/image.lua",
         ["fen.util.json"] = ".lrbuild/util/json/init.lua",
         ["fen.util.json.lines"] = ".lrbuild/util/json/lines.lua",
         ["fen.util.json.pure"] = ".lrbuild/util/json/pure.lua",
         ["fen.util.json.schema"] = ".lrbuild/util/json/schema.lua",
         ["fen.util.json.state"] = ".lrbuild/util/json/state.lua",
         ["fen.util.log"] = ".lrbuild/util/log/init.lua",
         ["fen.util.log.sink"] = ".lrbuild/util/log/sink.lua",
         ["fen.util.machine.fennel"] = ".lrbuild/util/machine/fennel.lua",
         ["fen.util.machine.ir"] = ".lrbuild/util/machine/ir.lua",
         ["fen.util.machine.macros"] = "src/fen/util/machine/macros.fnl",
         ["fen.util.machine.quint"] = ".lrbuild/util/machine/quint.lua",
         ["fen.util.macro_deps"] = ".lrbuild/util/macro_deps.lua",
         ["fen.util.panel"] = ".lrbuild/util/panel/init.lua",
         ["fen.util.panel.toggle"] = ".lrbuild/util/panel/toggle.lua",
         ["fen.util.path"] = ".lrbuild/util/path/init.lua",
         ["fen.util.path.backend"] = ".lrbuild/util/path/backend.lua",
         ["fen.util.path.backends.posix"] = ".lrbuild/util/path/backends/posix.lua",
         ["fen.util.process"] = ".lrbuild/util/process/init.lua",
         ["fen.util.process.backend"] = ".lrbuild/util/process/backend.lua",
         ["fen.util.process.backends.posix"] = ".lrbuild/util/process/backends/posix.lua",
         ["fen.util.protect"] = ".lrbuild/util/protect/init.lua",
         ["fen.util.protect.backend"] = ".lrbuild/util/protect/backend.lua",
         ["fen.util.protect.backends.native"] = ".lrbuild/util/protect/backends/native.lua",
         ["fen.util.protect.state"] = ".lrbuild/util/protect/state.lua",
         ["fen.util.random"] = ".lrbuild/util/random/init.lua",
         ["fen.util.random.backend"] = ".lrbuild/util/random/backend.lua",
         ["fen.util.random.backends.native"] = ".lrbuild/util/random/backends/native.lua",
         ["fen.util.redact"] = ".lrbuild/util/redact.lua",
         ["fen.util.sha256"] = ".lrbuild/util/sha256.lua",
         ["fen.util.sort"] = ".lrbuild/util/sort.lua",
         ["fen.util.text"] = ".lrbuild/util/text/init.lua",
         ["fen.util.text.bitap"] = ".lrbuild/util/text/bitap.lua",
         ["fen.util.text.chunks"] = ".lrbuild/util/text/chunks.lua",
         ["fen.util.text.frontmatter"] = ".lrbuild/util/text/frontmatter.lua",
         ["fen.util.text.fuzzy"] = ".lrbuild/util/text/fuzzy.lua",
         ["fen.util.time"] = ".lrbuild/util/time.lua",
         ["fen.util.turn.progress"] = ".lrbuild/util/turn/progress.lua",
         ["fen.util.wire"] = ".lrbuild/util/wire/init.lua",
         ["fen.util.wire.session"] = ".lrbuild/util/wire/session.lua",
      },
      lib = {
         ["fen_http"] = ".lrbuild/fen_http.so",
         ["fen_random"] = ".lrbuild/fen_random.so",
      },
   },
}

package = "fen"
version = "1-1"
rockspec_format = "3.0"

source = {
   url = "git+https://github.com/acmiyaguchi/fen.git",
   dir = "fen/packages/fen",
}

description = {
   summary = "Kitchen-sink fen CLI rock",
   license = "MIT",
}

dependencies = {
   "lua >= 5.4",
   "fen-core >= 1-1",
   "fen-util >= 1-1",
   "fen-ext-provider-openai >= 1-1",
   "fen-ext-provider-anthropic >= 1-1",
   "fen-ext-builtin-tools >= 1-1",
   "fen-ext-essentials >= 1-1",
   "fen-ext-sessions >= 1-1",
   "fen-ext-status >= 1-1",
   "fen-ext-profiler >= 1-1",
   "fen-ext-queue >= 1-1",
   "fen-ext-prompt >= 1-1",
   "fen-ext-extensions-inspector >= 1-1",
   "fen-ext-default-prompt >= 1-1",
   "fen-ext-tui >= 1-1",
   "fen-ext-web >= 1-1",
   "fen-ext-mem >= 1-1",
   "fen-ext-todo >= 1-1",
   "fen-ext-plan >= 1-1",
   "fen-ext-session-jsonl >= 1-1",
   "fen-ext-skills >= 1-1",
   "fen-ext-agent-state >= 1-1",
   "fen-ext-compact >= 1-1",
   "fen-ext-handoff >= 1-1",
   "fen-ext-steering >= 1-1",
   "fen-ext-subagent >= 1-1",
}

test_dependencies = {
   "busted >= 2.0",
}

build = {
   type = "command",
   build_command = [[
set -eu
# The kitchen-sink fen rock is built by the packaging path, never `fen ext
# build`; a standalone `luarocks make` sets FEN_WORKSPACE to reach the shared
# build driver. See docs/distribution.md.
"${FENNEL:-fennel}" "${FEN_WORKSPACE:?set FEN_WORKSPACE to build this rock without fen}/scripts/build/fennel-build.fnl" --lrbuild
mkdir -p .lrbuild
printf 'return "%s"\n' "${FEN_VERSION:-unknown}" > .lrbuild/version.lua
   ]],
   install = {
      lua = {
         ["fen.cli.flags"] = ".lrbuild/cli/flags.lua",
         ["fen.cli.help"] = ".lrbuild/cli/help.lua",
         ["fen.cli.parse"] = ".lrbuild/cli/parse.lua",
         ["fen.cli.prompt_source"] = ".lrbuild/cli/prompt_source.lua",
         ["fen.cli.providers"] = ".lrbuild/cli/providers.lua",
         ["fen.interactive"] = ".lrbuild/interactive/init.lua",
         ["fen.interactive.prompt_images"] = ".lrbuild/interactive/prompt_images.lua",
         ["fen.interactive.run_state"] = ".lrbuild/interactive/run_state.lua",
         ["fen.main"] = ".lrbuild/main.lua",
         ["fen.script.discovery"] = ".lrbuild/script/discovery.lua",
         ["fen.script.runner"] = ".lrbuild/script/runner.lua",
         ["fen.session.cli"] = ".lrbuild/session/cli.lua",
         ["fen.session.control"] = ".lrbuild/session/control.lua",
         ["fen.session.lifecycle"] = ".lrbuild/session/lifecycle.lua",
         ["fen.update"] = ".lrbuild/update.lua",
         ["fen.version"] = ".lrbuild/version.lua",
      },
      bin = {
         ["fen"] = "bin/fen.lua",
      },
   },
}

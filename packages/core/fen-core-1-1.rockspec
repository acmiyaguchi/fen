package = "fen-core"
version = "1-1"
rockspec_format = "3.0"

source = {
   url = "git+https://github.com/acmiyaguchi/fen.git",
   dir = "fen/packages/core",
}

description = {
   summary = "fen core agent, prompt, session, LLM, and extension APIs",
   license = "MIT",
}

dependencies = {
   "lua >= 5.4",
   "fen-util >= 1-1",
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
   ]],
   install = {
      lua = {
         ["fen.core.agent"] = ".lrbuild/core/agent.lua",
         ["fen.core.binary"] = ".lrbuild/core/binary.lua",
         ["fen.core.batch.machine"] = ".lrbuild/core/batch/machine.lua",
         ["fen.core.batch.plan"] = ".lrbuild/core/batch/plan.lua",
         ["fen.core.context"] = ".lrbuild/core/context.lua",
         ["fen.core.diagnostics"] = ".lrbuild/core/diagnostics.lua",
         ["fen.core.extensions.build"] = ".lrbuild/core/extensions/build.lua",
         ["fen.core.extensions.contrib"] = ".lrbuild/core/extensions/contrib.lua",
         ["fen.core.extensions.dev_overlay"] = ".lrbuild/core/extensions/dev_overlay.lua",
         ["fen.core.extensions.events"] = ".lrbuild/core/extensions/events.lua",
         ["fen.core.extensions.loader"] = ".lrbuild/core/extensions/loader/init.lua",
         ["fen.core.extensions.loader.api"] = ".lrbuild/core/extensions/loader/api.lua",
         ["fen.core.extensions.loader.compiler"] = ".lrbuild/core/extensions/loader/compiler.lua",
         ["fen.core.extensions.loader.discover"] = ".lrbuild/core/extensions/loader/discover/init.lua",
         ["fen.core.extensions.loader.discover.backend"] = ".lrbuild/core/extensions/loader/discover/backend.lua",
         ["fen.core.extensions.loader.discover.backends.posix"] = ".lrbuild/core/extensions/loader/discover/backends/posix.lua",
         ["fen.core.extensions.loader.flat"] = ".lrbuild/core/extensions/loader/flat.lua",
         ["fen.core.extensions.loader.manifest"] = ".lrbuild/core/extensions/loader/manifest.lua",
         ["fen.core.extensions.loader.reload"] = ".lrbuild/core/extensions/loader/reload.lua",
         ["fen.core.extensions.loader.reloadable"] = ".lrbuild/core/extensions/loader/reloadable.lua",
         ["fen.core.extensions.logs"] = ".lrbuild/core/extensions/logs.lua",
         ["fen.core.extensions.register"] = ".lrbuild/core/extensions/register/init.lua",
         ["fen.core.extensions.register.action"] = ".lrbuild/core/extensions/register/action.lua",
         ["fen.core.extensions.register.auth_backend"] = ".lrbuild/core/extensions/register/auth_backend.lua",
         ["fen.core.extensions.register.command"] = ".lrbuild/core/extensions/register/command.lua",
         ["fen.core.extensions.register.contribution"] = ".lrbuild/core/extensions/register/contribution.lua",
         ["fen.core.extensions.register.control"] = ".lrbuild/core/extensions/register/control.lua",
         ["fen.core.extensions.register.hook"] = ".lrbuild/core/extensions/register/hook.lua",
         ["fen.core.extensions.register.input"] = ".lrbuild/core/extensions/register/input.lua",
         ["fen.core.extensions.register.introspect"] = ".lrbuild/core/extensions/register/introspect.lua",
         ["fen.core.extensions.register.panel"] = ".lrbuild/core/extensions/register/panel.lua",
         ["fen.core.extensions.register.presenter"] = ".lrbuild/core/extensions/register/presenter.lua",
         ["fen.core.extensions.register.prompt"] = ".lrbuild/core/extensions/register/prompt.lua",
         ["fen.core.extensions.register.provider"] = ".lrbuild/core/extensions/register/provider.lua",
         ["fen.core.extensions.register.session_backend"] = ".lrbuild/core/extensions/register/session_backend.lua",
         ["fen.core.extensions.register.status"] = ".lrbuild/core/extensions/register/status.lua",
         ["fen.core.extensions.register.tool"] = ".lrbuild/core/extensions/register/tool.lua",
         ["fen.core.extensions.rocks"] = ".lrbuild/core/extensions/rocks.lua",
         ["fen.core.extensions.state"] = ".lrbuild/core/extensions/state.lua",
         ["fen.core.extensions.util"] = ".lrbuild/core/extensions/util.lua",
         ["fen.core.llm"] = ".lrbuild/core/llm/init.lua",
         ["fen.core.llm.models"] = ".lrbuild/core/llm/models.lua",
         ["fen.core.prompt"] = ".lrbuild/core/prompt.lua",
         ["fen.core.reload_request"] = ".lrbuild/core/reload_request.lua",
         ["fen.core.runtime_recovery"] = ".lrbuild/core/runtime_recovery.lua",
         ["fen.core.settings"] = ".lrbuild/core/settings.lua",
         ["fen.core.storage"] = ".lrbuild/core/storage/init.lua",
         ["fen.core.storage.backend"] = ".lrbuild/core/storage/backend.lua",
         ["fen.core.storage.backends.default"] = ".lrbuild/core/storage/backends/default.lua",
         ["fen.core.tasks"] = ".lrbuild/core/tasks.lua",
         ["fen.core.tasks.fence"] = ".lrbuild/core/tasks/fence.lua",
         ["fen.core.tasks.machine"] = ".lrbuild/core/tasks/machine.lua",
         ["fen.core.tasks.plan"] = ".lrbuild/core/tasks/plan.lua",
         ["fen.core.tasks.runtime"] = ".lrbuild/core/tasks/runtime.lua",
         ["fen.core.tasks.state"] = ".lrbuild/core/tasks/state.lua",
         ["fen.core.thinking"] = ".lrbuild/core/thinking.lua",
         ["fen.core.tokens"] = ".lrbuild/core/tokens.lua",
         ["fen.core.tool_policy"] = ".lrbuild/core/tool_policy.lua",
         ["fen.core.tools"] = ".lrbuild/core/tools.lua",
         ["fen.core.turn.lifecycle"] = ".lrbuild/core/turn/lifecycle.lua",
         ["fen.core.turn.machine"] = ".lrbuild/core/turn/machine.lua",
         ["fen.core.turn.result"] = ".lrbuild/core/turn/result.lua",
         ["fen.core.turn.submit"] = ".lrbuild/core/turn/submit.lua",
         ["fen.core.types"] = ".lrbuild/core/types.lua",
         ["fen.core.usage"] = ".lrbuild/core/usage/init.lua",
         ["fen.core.usage.ledger"] = ".lrbuild/core/usage/ledger.lua",
      },
   },
}

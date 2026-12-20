-- Run from the repository root. Only the host harness sees stock Lua.
local fennel = require "fennel"
for _, pkg in ipairs{"testing", "core", "util", "fen"} do
    local root = "./packages/" .. pkg .. "/src/"
    fennel.path = root .. "?.fnl;" .. root .. "?/init.fnl;" .. fennel.path
end
fennel.install()
local host = require "fen.testing.minimal_host"
local backends = {
    ["fen.util.protect.backend"] = {xpcall = xpcall},
    ["fen.util.clock.backend"] = {["now-ms"] = function() return 1800000000000 end,
        ["sleep-ms"] = error, ["monotonic-ms"] = function() return 100 end},
    ["fen.util.path.backend"] = {stat = error, ["pwd-physical"] = function() return "/host" end, ["list-dir"] = error, getenv = function() end},
}
local boot = {}
local observed = host.run({backends = backends}, function(req, env)
    local types = req "fen.core.types"
    local agent = req "fen.core.agent"
    local provider = req "fen.core.extensions.register.provider"
    local requests, calls = 0, 0
    provider.register({name = "fixture", api = "fixture", complete = function(model, ctx)
        requests = requests + 1
        local first = requests == 1
        if first then
            assert(ctx.messages[1].role == "user")
        else
            local result = ctx.messages[3]
            assert(result.role == "tool-result" and result["tool-call-id"] == "id")
            assert(result.content[1].text == "echo:hello", result.content[1].text)
        end
        return types["assistant-message"]{api = "fixture", provider = "fixture", model = model,
            content = {first and types["tool-call-block"]("id", "echo", {value = "hello"})
                or types["text-block"]("done")},
            ["stop-reason"] = first and "tool-use" or "stop"}
    end}, "fixture", function() end)
    local tool = {name = "echo", description = "echo", parameters = {type = "object"},
        execute = function(args)
            calls = calls + 1
            return {content = {types["text-block"]("echo:" .. args.value)}}
        end}
    local a = agent["make-agent"]{["provider-name"] = "fixture", model = "model",
        ["api-key"] = "unused", tools = {tool}}
    if arg[1] == "--negative" then req "fen.core.storage" end
    for name in pairs(env.package.loaded) do boot[name] = true end
    local reply = agent.step(a, "hello")
    assert(reply == "done" and requests == 2 and calls == 1, tostring(reply))
end)
assert(#observed.violations == 0, table.concat(observed.violations, ","))
for _, name in ipairs(observed.misses) do
    assert(name == "cjson", name)
    print("optional", name)
end
for _, name in ipairs(observed.loads) do
    assert(name ~= "fen.core.storage.backends.default", "filesystem dependency " .. name)
    assert(name:match("^fen%.core%.") or name:match("^fen%.util%."), "application dependency " .. name)
    print(boot[name] and "boot" or "turn", name)
end

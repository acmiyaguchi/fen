-- Reuse the architecture check's scanner. Emit sorted, diffable TSV.
local fennel = require "fennel"
fennel.path = "./scripts/?.fnl;" .. fennel.path
fennel.install()
local scanner = require "docs.scanner"
local modules, edges, rows = {}, {}, {}
local function row(...)
    rows[#rows + 1] = table.concat({...}, "\t")
end
local function core(name)
    return name:match("^fen%.core%.") ~= nil
end
local function metrics()
    return {lines = 0, files = 0, modules = 0, functions = 0, edges = 0}
end
local totals, kernel = metrics(), metrics()
local function count(iscore, key, n)
    totals[key] = totals[key] + n
    if iscore then kernel[key] = kernel[key] + n end
end
local tree = scanner["scan-tree"]()
for _, file in ipairs(tree.files) do
    if not file.path:match("^packages/testing/") then
        local name = assert(file["module-info"], file.path).module
        local text = scanner["read-file"](file.path)
        local _, n = text:gsub("\n", "")
        if text ~= "" and text:sub(-1) ~= "\n" then n = n + 1 end
        count(core(name), "lines", n)
        count(core(name), "files", 1)
        if not modules[name] then count(core(name), "modules", 1) end
        modules[name] = true
        row("source", name, file.path, n)
        for _, e in ipairs(file.exports) do
            if e.kind == "function" then
                count(core(name), "functions", 1)
                row("function", name, e.name)
            end
        end
    end
end
local inventory = scanner.aggregate(tree)
local events, kinds = {}, {}
for _, file in ipairs(tree.files) do
    if not file.path:match("^packages/testing/") then
        for _, e in ipairs(file["emit-types"]) do events[e.type] = true end
        for _, r in ipairs(file["register-sites"]) do kinds[r.kind] = true end
    end
end
for ev in pairs(events) do row("emit", ev) end
for kind in pairs(kinds) do row("register", kind) end
for _, dep in ipairs(inventory.dependencies) do
    local a, b = dep.from, dep.module
    if modules[a] and modules[b] then
        edges[a] = edges[a] or {}
        if not edges[a][b] then
            count(core(a), "edges", 1)
            row("edge", a, b)
            if core(a) ~= core(b) then row("boundary", a, b) end
        end
        edges[a][b] = true
        row("import", a, b, dep.kind)
    end
end
local function closure(label, ...)
    local seen = {}
    local function visit(name)
        if seen[name] then return end
        assert(modules[name], name)
        seen[name] = true
        row(label, name)
        for target in pairs(edges[name] or {}) do visit(target) end
    end
    for _, name in ipairs{...} do visit(name) end
end
closure("headless", "fen.core.agent", "fen.core.types", "fen.core.extensions.register.provider")
closure("interactive", "fen.main")
for key, n in pairs(totals) do row("total", key, kernel[key], n) end
table.sort(rows)
for _, line in ipairs(rows) do print(line) end

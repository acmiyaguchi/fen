-- Count both sides of moves under their own paths, including cross-package moves.
local function git(...)
    local args = {...}
    for i, s in ipairs(args) do args[i] = "'" .. s:gsub("'", "'\\''") .. "'" end
    local p = assert(io.popen("git " .. table.concat(args, " ")))
    local text = p:read("a")
    assert(p:close(), "git failed; check refs and fetch missing history")
    return text
end
local base = git("merge-base", "--", arg[1] or "origin/main", "HEAD"):match("^%x+")
assert(base, "no merge base")
print("base", base)
local totals = {}
local function add(group, a, d)
    local t = totals[group] or {0, 0}
    t[1], t[2] = t[1] + a, t[2] + d
    totals[group] = t
end
local function group(path)
    if path:find("/dist/") or path:match("^docs/graphs/") then return "generated" end
    if path:match("^spec/") then return "specs" end
    if path:find("/tests/") or path:match("^packages/testing/") then return "tests" end
    if path:match("^docs/") or path:match("%.md$") then return "docs" end
    if path:match("%.fnl$") and not path:find("/vendor/") and not path:find("/%.lrbuild/")
        and (path:match("^extensions/") or path:match("^packages/[^/]+/src/")) then
        return "production"
    end
    return "other"
end
for a, d, path in git("diff", "--no-renames", "--numstat", "-z", base, "HEAD", "--")
    :gmatch("([^\t]+)\t([^\t]+)\t([^%z]+)%z") do
    local category = group(path)
    if a == "-" then
        assert(category ~= "production", "binary production file " .. path)
        print("binary", path)
    else
        add(category, tonumber(a), tonumber(d))
        if category == "production" and path:match("^packages/core/src/") then
            add("core", tonumber(a), tonumber(d))
        end
    end
end
print("group", "added", "deleted", "net")
for _, group in ipairs{"core", "production", "tests", "specs", "docs", "generated", "other"} do
    local t = totals[group] or {0, 0}
    print(group, t[1], t[2], t[1] - t[2])
end

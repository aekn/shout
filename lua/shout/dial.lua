local M = {}

local dials = {}

function M.set(name, command)
    assert(type(name) == "string" and name:match("^[%w_-]+$"),
        "invalid dial name")
    assert(type(command) == "string" and command:find("%S"),
        "invalid dial command")

    dials[name] = command
end

function M.expand(command)
    local name, rest = command:match("^@([%w_-]+)(.*)$")
    if not name then
        return command
    end

    if rest ~= "" and not rest:find("^%s") then
        return command
    end

    local expansion = dials[name]
    if not expansion then
        return nil, "unknown dial @" .. name
    end

    return expansion .. rest
end

function M.complete(prefix)
    local name = prefix:match("^@([%w_-]*)$")
    if not name then
        return {}
    end

    local expansion = dials[name]
    if expansion then
        return { expansion }
    end

    local matches = {}
    for candidate in pairs(dials) do
        if candidate:sub(1, #name) == name then
            matches[#matches + 1] = "@" .. candidate
        end
    end

    table.sort(matches)
    return matches
end

return M

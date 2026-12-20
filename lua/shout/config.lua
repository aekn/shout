local stream = require("shout.stream")

local M = {}

local run_defaults = {
    max_lines = 12000,
    max_bytes = 8 * 1024 * 1024,
    max_line_bytes = 8 * 1024,
    builtin_recognizers = true,
    recognizers = {},
}

local defaults = vim.tbl_extend("force", run_defaults, { max_buffers = 8 })
local current = defaults

local min_limits = {
    max_buffers = 1,
    max_lines = 1,
    max_bytes = 1,
    max_line_bytes = stream.min_limit,
}

local function valid_integer(value, min)
    return type(value) == "number"
        and value >= min
        and value <= 2147483647
        and value % 1 == 0
end

function M.check_buf(buf)
    assert(valid_integer(buf, 1), "shout: expected positive buffer number")
end

local function validate_shell(value)
    assert(type(value) == "table" and vim.islist(value) and #value > 0,
        "shout: invalid shell")

    for _, arg in ipairs(value) do
        assert(type(arg) == "string" and not arg:find("%z"),
            "shout: invalid shell argument")
    end

    assert(value[1] ~= "", "shout: invalid shell executable")
    return vim.list_slice(value)
end

local function validate_recognizers(value)
    assert(type(value) == "table" and vim.islist(value), "shout: expected recognizer list")

    for _, fn in ipairs(value) do
        assert(type(fn) == "function", "shout: invalid recognizer")
    end

    return vim.list_slice(value)
end

local function validate(opts, global)
    local result = {}

    for key, value in pairs(opts) do
        local min = min_limits[key]

        if min and (global or run_defaults[key] ~= nil) then
            assert(valid_integer(value, min), "shout: invalid " .. key)
        elseif key == "builtin_recognizers" then
            assert(type(value) == "boolean", "shout: invalid builtin_recognizers")
        elseif key == "recognizers" then
            value = validate_recognizers(value)
        elseif global and key == "shell" then
            value = validate_shell(value)
        elseif not global and key == "buf" then
            M.check_buf(value)
        elseif not global and key == "cwd" then
            assert(
                type(value) == "string"
                    and value:sub(1, 1) == "/"
                    and not value:find("%z"),
                "shout: expected absolute cwd"
            )
        elseif not global and key == "hidden" then
            assert(type(value) == "boolean", "shout: expected boolean hidden")
        else
            error("shout: unknown option: " .. tostring(key), 2)
        end

        result[key] = value
    end

    return result
end

function M.setup(opts)
    assert(opts == nil or type(opts) == "table", "shout: expected configuration table")

    current = vim.tbl_extend("force", defaults, validate(opts or {}, true))
end

function M.max_buffers()
    return current.max_buffers
end

function M.run_options(opts)
    assert(opts == nil or type(opts) == "table", "shout: expected options table")
    return validate(opts or {}, false)
end

function M.resolve(opts, inherited)
    local overrides = {}

    for key in pairs(run_defaults) do
        if opts[key] ~= nil then
            overrides[key] = opts[key]
        elseif inherited then
            overrides[key] = inherited[key]
        end
    end

    return overrides, vim.tbl_extend("force", current, overrides)
end

return M

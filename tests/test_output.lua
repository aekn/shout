package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

local buffers = {}
local next_buf = 0
local namespaces = 0
local cursor
local extmarks = {}
local keymap

local function offset(n, i)
    return i < 0 and n + 1 + i or i
end

local api = {
    nvim_create_namespace = function()
        namespaces = namespaces + 1
        return namespaces
    end,
    nvim_set_hl = function() end,
    nvim_create_autocmd = function() end,
    nvim_create_buf = function()
        next_buf = next_buf + 1
        buffers[next_buf] = { "" }
        return next_buf
    end,
    nvim_buf_is_valid = function(buf)
        return buffers[buf] ~= nil
    end,
    nvim_buf_set_name = function() end,
    nvim_buf_clear_namespace = function(_, ns)
        extmarks[ns] = {}
    end,
    nvim_buf_set_extmark = function(_, ns, row, col, opts)
        extmarks[ns] = extmarks[ns] or {}
        extmarks[ns][#extmarks[ns] + 1] = {
            row = row, col = col, finish = opts.end_col, group = opts.hl_group,
        }
    end,
    nvim_get_current_tabpage = function() return 1 end,
    nvim_tabpage_list_wins = function() return {} end,
    nvim_open_win = function() return 3 end,
    nvim_win_set_cursor = function(_, pos) cursor = pos end,
    nvim_buf_line_count = function(buf)
        return #buffers[buf]
    end,
    nvim_buf_get_lines = function(buf, start, finish)
        local lines = buffers[buf]
        start = offset(#lines, start)
        finish = offset(#lines, finish)

        local result = {}
        for i = start + 1, finish do
            result[#result + 1] = lines[i]
        end
        return result
    end,
    nvim_buf_set_lines = function(buf, start, finish, _, replacement)
        local lines = buffers[buf]
        start = offset(#lines, start)
        finish = offset(#lines, finish)

        local result = {}
        for i = 1, start do
            result[#result + 1] = lines[i]
        end
        for _, line in ipairs(replacement) do
            assert(not line:find("\n", 1, true),
                "replacement string item contains newlines")
            result[#result + 1] = line
        end
        for i = finish + 1, #lines do
            result[#result + 1] = lines[i]
        end

        buffers[buf] = result
    end,
}

local previous_vim = vim
vim = {
    api = api,
    bo = setmetatable({}, {
        __index = function(t, key)
            local value = {}
            rawset(t, key, value)
            return value
        end,
    }),
    fn = { win_findbuf = function() return {} end },
    keymap = {
        set = function(mode, lhs, rhs, opts)
            keymap = { mode = mode, lhs = lhs, rhs = rhs, opts = opts }
        end,
    },
    wo = setmetatable({}, { __index = function() return {} end }),
}

local output = dofile("lua/shout/output.lua")

output.begin("make test", "/project")
assert(keymap.mode == "n" and keymap.lhs == "<CR>")
assert(keymap.rhs == "<Cmd>Shg<CR>" and keymap.opts.buffer == output.buffer())

local first = output.append({ "source.c:1:1: error", "second" }, "partial")
assert(first == 1)
assert(output.row_for(1) == 5)
assert(output.row_for(2) == 6)
assert(output.id_at_row(5) == 1)
assert(output.id_at_row(4) == nil)
assert(buffers[output.buffer()][7] == "partial")

local lines = {}
for i = 1, 12020 do
    lines[i] = "line " .. i
end

first = output.append(lines, "tail")
assert(first == 3)

output.trim()

local removed = output.first_retained() - 1
local last_id = first + #lines - 1

assert(output.first_retained() > 1)
assert(output.row_for(1) == nil)
assert(output.row_for(last_id) == 4 + last_id - removed)
assert(output.id_at_row(output.row_for(last_id)) == last_id)
assert(buffers[output.buffer()][4] == "[earlier output truncated]")

output.finish("Finished: 2026-11-24 23:00 (0.01s, exit 0)", true)

local body = buffers[output.buffer()]
assert(body[#body] == "Finished: 2026-11-24 23:00 (0.01s, exit 0)")
local footer = extmarks[1]
local label = footer[#footer - 1]
local code = footer[#footer]
assert(label.row == #body - 1 and label.group == "ShoutMeta")
assert(body[#body]:sub(label.col + 1, label.finish) == "Finished:")
assert(code.group == "ShoutSuccess")
assert(body[#body]:sub(code.col + 1, code.finish) == "exit 0")

output.show(true, last_id)
assert(cursor[1] == output.row_for(last_id))

output.begin("make test", "/project")
local source = "  src/é.c:12:4: warning: test"
local first_id = output.append({ source }, "")
output.mark_location(first_id, {
    link_start = 2,
    link_end = #"  src/é.c:12:4:",
    severity = "warning",
    severity_start = #"  src/é.c:12:4: ",
    severity_end = #"  src/é.c:12:4: warning:",
})
local marks = extmarks[1]
local link = marks[#marks - 1]
local warning = marks[#marks]
assert(link.row == output.row_for(first_id) - 1)
assert(source:sub(link.col + 1, link.finish) == "src/é.c:12:4:")
assert(link.group == "ShoutLocation")
assert(source:sub(warning.col + 1, warning.finish) == "warning:")
assert(warning.group == "ShoutWarning")

output.begin("printf 'first\nsecond'", "/project\nsubdir")
local header = buffers[output.buffer()]
assert(header[1] == "Command:   printf 'first\\nsecond'")
assert(header[2] == "Directory: /project\\nsubdir")

output.finish("Failed: first\nsecond", false)
assert(buffers[output.buffer()][#buffers[output.buffer()]]
    == "Failed: first\\nsecond")

output.begin("lots of output", "/project")
local long_lines = {}
for i = 1, 1100 do
    long_lines[i] = string.rep("x", 8192)
end
output.append(long_lines, "")
local trimmed = output.trim()
assert(trimmed > 0)
assert(output.first_retained() == trimmed + 1)
assert(output.row_for(1) == nil)
local remaining = api.nvim_buf_get_lines(output.buffer(), 4, -2)
local bytes = 0
for _, line in ipairs(remaining) do
    bytes = bytes + #line + 1
end
assert(bytes <= 8 * 1024 * 1024)

vim = previous_vim

print("output tests passed")

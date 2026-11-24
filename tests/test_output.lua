package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

local buffers = {}
local next_buf = 0
local namespaces = 0
local cursor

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
    nvim_buf_clear_namespace = function() end,
    nvim_buf_set_extmark = function() end,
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
    wo = setmetatable({}, { __index = function() return {} end }),
}

local output = dofile("lua/shout/output.lua")

output.begin("make test", "/project")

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

output.finish("Finished: exit 0", true)

local body = buffers[output.buffer()]
assert(body[#body] == "Finished: exit 0")

output.show(true, last_id)
assert(cursor[1] == output.row_for(last_id))

output.begin("printf 'first\nsecond'", "/project\nsubdir")
local header = buffers[output.buffer()]
assert(header[1] == "Command:   printf 'first\\nsecond'")
assert(header[2] == "Directory: /project\\nsubdir")

output.finish("Failed: first\nsecond", false)
assert(buffers[output.buffer()][#buffers[output.buffer()]]
    == "Failed: first\\nsecond")

vim = previous_vim

print("output tests passed")

package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

require("shout.dial")
require("shout.location")
require("shout.stream")

local scheduled = {}
local callbacks
local starts = {}
local lines = {}
local last_footer
local marked
local cwd = "/project"
local exists = true
local current_win = 10
local win_buf = { [10] = 1, [11] = 99 }
local positions = {}

package.loaded["shout.process"] = {
    start = function(run, on_data, on_exit)
        if run.command == "cannot-start" then
            return nil, "spawn failed"
        end
        callbacks = { data = on_data, exit = on_exit }
        starts[#starts + 1] = { command = run.command, cwd = run.cwd }
        return { pid = 1 }
    end,
    stop = function(run)
        assert(run.state == "stopping")
    end,
    terminate = function() end,
}

package.loaded["shout.output"] = {
    buffer = function() return 99 end,
    begin = function()
        lines = {}
        last_footer = nil
    end,
    show = function() return 11 end,
    append = function(batch)
        local first = #lines + 1
        for _, line in ipairs(batch) do
            lines[#lines + 1] = line
        end
        return first
    end,
    trim = function() return 0 end,
    first_retained = function() return 1 end,
    mark_location = function(id, item) marked = { id = id, item = item } end,
    clear_selection = function() end,
    select = function() end,
    id_at_row = function(row) return row - 4 end,
    finish = function(text) last_footer = text end,
}

local api = {
    nvim_create_autocmd = function() end,
    nvim_echo = function() end,
    nvim_get_current_win = function() return current_win end,
    nvim_get_current_buf = function() return win_buf[current_win] end,
    nvim_win_get_buf = function(win) return win_buf[win] end,
    nvim_win_set_buf = function(win, buf) win_buf[win] = buf end,
    nvim_win_call = function(_, fn) fn() end,
    nvim_win_is_valid = function() return true end,
    nvim_win_get_tabpage = function() return 1 end,
    nvim_get_current_tabpage = function() return 1 end,
    nvim_tabpage_list_wins = function() return { 10, 11 } end,
    nvim_buf_line_count = function() return 2 end,
    nvim_buf_get_lines = function() return { "test" } end,
    nvim_win_set_cursor = function(win, pos) positions[win] = pos end,
    nvim_win_get_cursor = function(win)
        return positions[win == 0 and current_win or win] or { 5, 0 }
    end,
    nvim_set_current_win = function(win) current_win = win end,
}

local previous_vim = vim
vim = {
    api = api,
    uv = {
        hrtime = function() return 1000000000 end,
        fs_stat = function(path)
            return exists and path == "/project/src/a.c" and { type = "file" } or nil
        end,
    },
    fs = {
        normalize = function(path) return path end,
    },
    fn = {
        getcwd = function() return cwd end,
        bufadd = function() return 2 end,
        bufload = function() end,
    },
    trim = function(text) return text:match("^%s*(.-)%s*$") end,
    cmd = function() end,
    schedule = function(fn) scheduled[#scheduled + 1] = fn end,
    defer_fn = function() end,
}

local shout = dofile("lua/shout/init.lua")

assert(not shout.rerun())
assert(not shout.rerun("extra argument"))
assert(shout.status().state == "idle")

shout.dial("cc", "clang -Wall")
assert(shout.run("@cc src/a.c"))
assert(shout.status().state == "running")
assert(shout.status().command == "clang -Wall src/a.c")
assert(not shout.run("other command"))
assert(not shout.rerun())

callbacks.data("src/a.c:1:1: error: sample\n")
for _, fn in ipairs(scheduled) do
    fn()
end
assert(#lines == 1)
assert(marked.id == 1)
assert(marked.item.link_start == 0)
assert(marked.item.link_end == #"src/a.c:1:1:")
assert(marked.item.severity == "error")

exists = false
assert(not shout.next())

exists = true
assert(shout.next())
assert(positions[10][1] == 1)

current_win = 11
positions[11] = { 5, 0 }
assert(shout.goto_line())
assert(current_win == 10)

current_win = 11
positions[11] = { 4, 0 }
assert(not shout.goto_line())
current_win = 10

assert(shout.stop())
assert(shout.status().state == "stopping")

callbacks.exit({ code = 130, signal = 2 })
assert(shout.status().state == "finished")
assert(shout.status().outcome == "stopped")
assert(last_footer:find("Stopped:", 1, true))

cwd = "/other"
shout.dial("cc", "clang -Wextra")
local old_callbacks = callbacks
assert(shout.rerun())
assert(shout.status().state == "running")
assert(shout.status().command == "clang -Wall src/a.c")
assert(shout.status().cwd == "/project")
assert(starts[#starts].cwd == "/project")
assert(not shout.rerun("extra argument"))
assert(not shout.rerun())
old_callbacks.data("ignored from old process\n")
old_callbacks.exit({ code = 3, signal = 0 })
assert(shout.status().state == "running")
callbacks.exit({ code = 0, signal = 0 })
assert(shout.status().outcome == "success")

assert(not shout.run())
assert(not shout.run("   "))
assert(shout.status().cwd == "/project")
assert(shout.status().command == "clang -Wall src/a.c")

assert(shout.run("printf 'new command\n'"))
assert(shout.status().cwd == "/other")
callbacks.exit({ code = 0, signal = 0 })
assert(shout.status().outcome == "success")

cwd = "/project"
assert(shout.run("printf 'src/a.c:1:1: error: without newline'"))
callbacks.data("src/a.c:1:1: error: without newline")
callbacks.exit({ code = 1, signal = 0 })
assert(shout.status().outcome == "failure")
assert(shout.next())
assert(positions[10][1] == 1)

assert(not shout.run("cannot-start"))
assert(shout.status().state == "finished")
assert(shout.status().outcome == "spawn_error")
assert(shout.run("printf recovered"))
callbacks.exit({ code = 0, signal = 0 })
assert(shout.status().outcome == "success")

print("session tests passed")

vim = previous_vim

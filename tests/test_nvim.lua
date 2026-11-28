vim.opt.runtimepath:prepend(vim.fn.getcwd())
dofile("plugin/shout.lua")

local api = vim.api
local shout = require("shout")

local function wait_finished()
    assert(vim.wait(15000, function()
        return shout.status().state == "finished"
    end, 10), "shell command did not finish")
end

local function output_buf()
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_valid(buf)
            and api.nvim_buf_get_name(buf):match("%[Shout%]$")
        then
            return buf
        end
    end
end

local function transcript()
    local buf = assert(output_buf(), "Shout output buffer not found")
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local source_win = api.nvim_get_current_win()

assert(shout.run("printf 'hello from shout\\n'"))
assert(api.nvim_get_current_win() == source_win)
assert(not shout.rerun())
wait_finished()

assert(shout.status().outcome == "success")
assert(shout.rerun())
wait_finished()
assert(shout.status().command == "printf 'hello from shout\\n'")
local text = transcript()
assert(text:find("hello from shout", 1, true))
assert(text:find("Finished:", 1, true))

assert(shout.run("printf 'stderr from shout\\n' >&2"))
wait_finished()
assert(transcript():find("stderr from shout", 1, true))

vim.cmd("Sho")
assert(api.nvim_get_current_buf() == output_buf())
local enter = vim.fn.maparg("<CR>", "n", false, true)
assert(enter.buffer == 1 and enter.rhs == "<Cmd>Shg<CR>")
api.nvim_win_set_cursor(0, { 2, 0 })
vim.cmd("close")
assert(api.nvim_buf_is_valid(output_buf()))
vim.cmd("Sho")
assert(api.nvim_win_get_cursor(0)[1] == 2)
vim.cmd("close")

vim.cmd("Sh!")
wait_finished()
local previous_run = shout.status()
vim.cmd("Sh! echo should-not-run")
assert(vim.deep_equal(shout.status(), previous_run))

shout.dial("example", "printf 'dial expansion\\n'")
assert(shout.run("@example"))
wait_finished()
assert(shout.status().command == "printf 'dial expansion\\n'")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
vim.fn.writefile({ "abc", "abcdef" }, tmp .. "/source file.c")

local old_cwd = vim.fn.getcwd()
api.nvim_set_current_dir(tmp)
local tmp_cwd = vim.fn.getcwd()

assert(shout.run("printf 'source file.c:2:3: error: test\\n'"))
wait_finished()

assert(shout.next())
assert(api.nvim_buf_get_name(0):find("source file.c", 1, true))
assert(api.nvim_win_get_cursor(0)[1] == 2)
vim.cmd("Sho")
assert(shout.goto_line(), "Shg could not follow a source location")
assert(not shout.next())

assert(shout.run("printf 'source file.c:2:3: error: no newline'"))
wait_finished()
assert(shout.next(), "final output without a newline was not indexed")

api.nvim_set_current_dir(old_cwd)
vim.cmd("Sh!")
wait_finished()
assert(shout.status().cwd == tmp_cwd)
local previous = shout.status()
assert(previous.cwd == tmp_cwd)
vim.cmd("Sh")
assert(not shout.run())
assert(vim.deep_equal(shout.status(), previous))

local multiline = "printf 'new command\n'"
assert(shout.run(multiline))
wait_finished()
assert(shout.status().cwd == old_cwd)
assert(shout.status().command == multiline)
assert(transcript():find("Command:   printf 'new command\\n'", 1, true))
assert(transcript():find("new command", 1, true))

api.nvim_set_current_dir(tmp)

local command = [[awk 'BEGIN { for (i = 1; i <= 12020; i++) print "noise"; ]]
    .. [[print "source file.c:2:3: error: last" }']]

assert(shout.run(command))
wait_finished()
assert(transcript():find("[earlier output truncated]", 1, true))

assert(shout.next())
local current = api.nvim_get_current_win()
vim.cmd("Sho")
assert(api.nvim_get_current_line():find("source file.c:2:3: error: last", 1, true))
assert(shout.goto_line(), "Shg failed after output truncation")
assert(api.nvim_get_current_win() == current)

vim.cmd("Sho")
local output_win = api.nvim_get_current_win()
api.nvim_win_set_cursor(output_win, { 10, 0 })
vim.cmd("close")
vim.cmd("Sho")
assert(api.nvim_win_get_cursor(0)[1] == 10)
api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(0), 0 })
vim.cmd("close")
assert(shout.run("printf 'a new log\\n'"))
wait_finished()
vim.cmd("Sho")
assert(api.nvim_win_get_cursor(0)[1] == api.nvim_buf_line_count(0))
vim.cmd("close")

assert(shout.run("sleep 10"))
assert(not shout.run("printf 'should not run\\n'"))
assert(shout.stop())
wait_finished()
assert(shout.status().outcome == "stopped")

api.nvim_set_current_dir(old_cwd)
vim.fn.delete(tmp, "rf")

print("Neovim integration tests passed")

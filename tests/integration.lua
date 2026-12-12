local api, fn = vim.api, vim.fn
local root = fn.getcwd()
vim.opt.runtimepath:prepend(root)
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
vim.o.switchbuf = "useopen,usetab"
dofile("plugin/shout.lua")

local helpers = dofile("tests/helpers.lua")

local dir = fn.tempname()
fn.mkdir(dir .. "/local", "p")
dir = assert(vim.uv.fs_realpath(dir))
local function command(buf, name)
    vim.cmd(tostring(buf) .. name)
end
local function finished(buf, expected)
    helpers.wait_footer(buf, "Finished:")
    local text = helpers.text(buf)
    assert(text:find("\n" .. expected .. "\n", 1, true), text)
end
local function only_view(buf)
    local wins = fn.win_findbuf(buf)
    assert(#wins == 1)
    return wins[1]
end
local function test()
    vim.cmd.tcd(fn.fnameescape(dir))
    vim.cmd.lcd(fn.fnameescape(dir .. "/local"))
    local source = api.nvim_get_current_win()
    vim.o.splitbelow = false
    vim.cmd("Sh pwd")
    assert(api.nvim_get_current_win() == source)
    local buf
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if win ~= source then
            buf = api.nvim_win_get_buf(win)
        end
    end
    assert(buf)
    finished(buf, dir .. "/local")
    local out = only_view(buf)
    assert(api.nvim_win_get_position(out)[1] < api.nvim_win_get_position(source)[1])
    vim.cmd("botright " .. buf .. "Sho")
    local bottom = api.nvim_get_current_win()
    assert(bottom ~= out and api.nvim_get_current_buf() == buf)
    assert(api.nvim_win_get_position(bottom)[1] > api.nvim_win_get_position(source)[1])
    api.nvim_win_close(bottom, false)
    api.nvim_set_current_win(source)
    vim.cmd("topleft vertical " .. buf .. "Sho")
    local left = api.nvim_get_current_win()
    assert(api.nvim_get_current_buf() == buf)
    assert(api.nvim_win_get_position(left)[2] < api.nvim_win_get_position(source)[2])
    api.nvim_win_close(left, false)
    api.nvim_set_current_win(out)
    vim.cmd("wincmd T")
    assert(api.nvim_get_current_buf() == buf and #api.nvim_list_tabpages() == 2)
    vim.cmd("tabclose")
    assert(api.nvim_buf_is_loaded(buf) and #fn.win_findbuf(buf) == 0)
    api.nvim_set_current_win(source)
    vim.cmd.lcd(fn.fnameescape(dir))
    command(buf, "Sh")
    finished(buf, dir .. "/local")
    assert(#fn.win_findbuf(buf) == 0)
    command(buf, "Sh pwd")
    finished(buf, dir)
    command(buf, "Sho")
    assert(api.nvim_get_current_buf() == buf)
    assert(vim.o.switchbuf == "useopen,usetab" and not vim.o.splitbelow)
    command(buf, "bw")
    print("PASS local directory scope, placement, native tab move and hidden reuse")

    api.nvim_set_current_win(source)
    local name = "space #name.txt"
    fn.writefile({ "completed literal filename" }, dir .. "/" .. name)
    local matches = fn.getcompletion("Sh cat space", "cmdline")
    assert(#matches == 1, vim.inspect(matches))
    vim.cmd("vertical Sh cat " .. matches[1])
    local completed = api.nvim_get_current_buf()
    finished(completed, "completed literal filename")
    local addressed = fn.getcompletion(tostring(completed) .. "Sh pri", "cmdline")
    assert(vim.tbl_contains(addressed, "printf"), vim.inspect(addressed))
    command(completed, "bw")
    print("PASS native completion with literal filename and explicit address")

    local events = 0
    local group = api.nvim_create_augroup("ShoutTestModifiers", { clear = true })
    api.nvim_create_autocmd({ "FileType", "WinNew" }, {
        group = group,
        callback = function()
            events = events + 1
        end,
    })

    vim.cmd("noautocmd Sh printf quiet")
    assert(events == 0, "noautocmd did not suppress synchronous events")
    assert(api.nvim_get_current_win() == source)

    local quiet
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if win ~= source then
            quiet = api.nvim_win_get_buf(win)
        end
    end
    assert(quiet)
    finished(quiet, "quiet")
    api.nvim_del_augroup_by_id(group)
    command(quiet, "bw")
    print("PASS noautocmd on synchronous allocation and placement")
end
local ok, err = xpcall(test, debug.traceback)
vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")
assert(ok, err)
print("native integration tests passed")

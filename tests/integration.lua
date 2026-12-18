local api, fn = vim.api, vim.fn
local h = dofile("tests/helpers.lua")

h.run(function(dir)
    local local_dir = dir .. "/local"
    assert(fn.mkdir(local_dir) == 1)
    vim.cmd.tcd(fn.fnameescape(dir))
    vim.cmd.lcd(fn.fnameescape(local_dir))

    local source = api.nvim_get_current_win()
    vim.o.splitbelow = false
    vim.o.switchbuf = "useopen,usetab"

    vim.cmd("Sh pwd")
    assert(api.nvim_get_current_win() == source)

    local wins = api.nvim_tabpage_list_wins(0)
    local out = wins[1] == source and wins[2] or wins[1]
    local buf = api.nvim_win_get_buf(out)

    h.wait_footer(buf)
    assert(h.text(buf):find("\n" .. local_dir .. "\n", 1, true))
    assert(api.nvim_win_get_position(out)[1] < api.nvim_win_get_position(source)[1])

    vim.cmd("topleft vertical " .. buf .. "Sho")
    local left = api.nvim_get_current_win()
    assert(api.nvim_get_current_buf() == buf and left ~= out)
    assert(api.nvim_win_get_position(left)[2] < api.nvim_win_get_position(source)[2])

    vim.cmd("1tab " .. buf .. "Sho")
    assert(#api.nvim_list_tabpages() == 2 and api.nvim_get_current_buf() == buf)

    vim.cmd("tabclose")
    api.nvim_set_current_win(source)
    vim.cmd(buf .. "Sho")
    assert(api.nvim_get_current_buf() == buf)
    vim.cmd(buf .. "bw")

    print("PASS window placement, local cwd, view reuse")

    api.nvim_set_current_win(source)
    vim.cmd.bcd(fn.fnameescape(dir))
    fn.writefile({ "literal filename" }, dir .. "/space #name.txt")

    local matches = fn.getcompletion("Sh cat space", "cmdline")
    assert(#matches == 1, vim.inspect(matches))

    buf = h.start("cat " .. matches[1])
    h.wait_footer(buf)
    assert(h.text(buf):find("\nliteral filename\n", 1, true))
    assert(h.text(buf):find("Directory: " .. dir .. "\n", 1, true))
    vim.cmd(buf .. "bw")

    print("PASS buffer-local cwd, shell completion")

    local fired = false
    api.nvim_create_autocmd("FileType", {
        pattern = "shout",
        callback = function()
            fired = true
        end,
    })

    vim.cmd("noautocmd vertical Sh true")
    assert(not fired)
    h.wait_footer(api.nvim_get_current_buf())

    print("PASS noautocmd modifier")
end)

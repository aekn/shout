local api, fn = vim.api, vim.fn
local h = dofile("tests/helpers.lua")

h.run(function(dir, root)
    local source = api.nvim_get_current_win()

    h.reject("Sh", "buffer address required")
    h.reject("vertical Shh", "unexpected placement")

    vim.cmd([[Sh printf '%s\n' '%' '#' 'a|b'; printf tail]])
    assert(api.nvim_get_current_win() == source)

    local wins = api.nvim_tabpage_list_wins(0)
    assert(#wins == 2)

    local out = wins[1] == source and wins[2] or wins[1]
    local a = api.nvim_win_get_buf(out)

    h.wait_footer(a)
    assert(h.text(a):find("\n%\n#\na|b\ntail\n", 1, true))
    assert(vim.bo[a].buflisted and not vim.bo[a].modifiable)
    assert(vim.bo[a].buftype == "nofile" and vim.bo[a].filetype == "shout")

    vim.cmd(a ..
        [[Sh printf '%s\n' ready; while [ ! -f gate ]; do sleep 0.05; done; pwd]])
    h.wait_for(a, "\nready\n")

    api.nvim_win_close(out, false)
    fn.writefile({}, dir .. "/gate")
    h.wait_footer(a)
    assert(h.text(a):find("\n" .. dir .. "\n", 1, true))

    vim.cmd(a .. "Sh pwd")
    h.wait_footer(a)
    vim.cmd.cd(fn.fnameescape(root))
    vim.cmd(a .. "Sh")
    h.wait_footer(a)
    assert(h.text(a):find("\n" .. dir .. "\n", 1, true))
    assert(#fn.win_findbuf(a) == 0 and api.nvim_get_current_win() == source)

    vim.cmd(a .. "Sho")
    assert(api.nvim_get_current_buf() == a)

    vim.cmd("file retained-output")
    vim.bo[a].buflisted = false
    vim.cmd(".Sh pwd")
    h.wait_footer(a)
    assert(h.text(a):find("\n" .. root .. "\n", 1, true))

    print("PASS command execution, buffer reuse, cwd")

    local shout = require("shout")
    shout.setup({ max_buffers = 2 })

    local b = h.start("printf independent")
    h.wait_footer(b)
    assert(a ~= b and h.text(b):find("independent", 1, true))
    assert(h.text(a):find("\n" .. root .. "\n", 1, true))

    h.reject("Sh true", "buffer limit reached")
    h.reject("Sho", "buffer address required")

    vim.cmd(b .. "bd")
    h.reject(b .. "Sho", "not a Shout buffer")

    local c = h.start("true")
    h.wait_footer(c)
    vim.cmd(c .. "bw")

    print("PASS buffer isolation, limits, release")

    local shell = { "/bin/sh", "-c" }
    shout.setup({ shell = shell })
    shell[1] = "/missing-shell"

    vim.cmd(a .. "Sh printf configured")
    h.wait_footer(a)
    assert(h.text(a):find("\nconfigured\n", 1, true))

    vim.cmd(a .. "Sh exit 7")
    h.wait_footer(a, "Failed:")
    assert(h.text(a):match("exit 7%)$"))

    shout.setup({ shell = { dir .. "/missing-shell", "-c" } })
    h.reject(a .. "Sh true", "not executable")
    h.wait_footer(a, "Failed:")

    shout.setup()
    vim.cmd(a .. "Sh printf recovered")
    h.wait_footer(a)
    assert(h.text(a):find("\nrecovered\n", 1, true))

    print("PASS shell configuration, exit status, recovery")
end)

local api = vim.api

local function shout()
    return require("shout")
end

local function complete(arglead, cmdline, cursorpos)
    local typed = cmdline:sub(1, cursorpos)
    if typed:match("^%s*Sh!") then
        return {}
    end

    local args = typed:match("^%s*Sh%s+(.*)$") or ""

    if args:match("^@[%w_-]*$") then
        return require("shout.dial").complete(arglead)
    end

    local kind = args:find("%s") and "file" or "shellcmd"
    return vim.fn.getcompletion(arglead, kind)
end

api.nvim_create_user_command("Sh", function(opts)
    if opts.bang then
        shout().rerun(opts.args)
    else
        shout().run(opts.args)
    end
end, { nargs = "*", bang = true, complete = complete, desc = "Run a shell command", force = false })

api.nvim_create_user_command("Shh", function()
    shout().stop()
end, { desc = "Stop the running command", force = false })

api.nvim_create_user_command("Sho", function()
    shout().show()
end, { desc = "Show or focus shell output", force = false })

api.nvim_create_user_command("Shn", function()
    shout().next()
end, { desc = "Next source location in shell output", force = false })

api.nvim_create_user_command("Shp", function()
    shout().prev()
end, { desc = "Previous source location in shell output", force = false })

api.nvim_create_user_command("Shg", function()
    shout().goto_line()
end, { desc = "Go to source location under cursor", force = false })

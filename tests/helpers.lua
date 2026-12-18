local api, fn = vim.api, vim.fn
local M = {}

function M.run(test)
    local root = fn.getcwd()
    vim.opt.runtimepath:prepend(root)
    vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
    vim.o.splitbelow, vim.o.splitright = true, true

    dofile("plugin/shout.lua")

    local dir = fn.tempname()
    assert(fn.mkdir(dir, "p") == 1)
    dir = assert(vim.uv.fs_realpath(dir))
    vim.cmd.cd(fn.fnameescape(dir))

    local ok, err = xpcall(function()
        test(dir, root)
    end, debug.traceback)

    vim.cmd.cd(fn.fnameescape(root))
    fn.delete(dir, "rf")
    assert(ok, err)
end

function M.start(command)
    vim.cmd("vertical Sh " .. command)
    return api.nvim_get_current_buf()
end

function M.reject(command, reason)
    local ok, err = pcall(vim.cmd, command)

    assert(not ok, "expected command failure: " .. command)
    assert(tostring(err):find(reason, 1, true), tostring(err))
end

function M.lines(buf)
    return api.nvim_buf_get_lines(buf, 0, -1, false)
end

function M.text(buf)
    return table.concat(M.lines(buf), "\n")
end

function M.equal(actual, expected)
    assert(
        vim.deep_equal(actual, expected),
        "expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual)
    )
end

function M.wait_footer(buf, label)
    label = label or "Finished:"

    assert(vim.wait(5000, function()
        if not api.nvim_buf_is_loaded(buf) then
            return false
        end

        local lines = api.nvim_buf_get_lines(buf, -3, -1, false)

        return #lines == 2
            and lines[1] == ""
            and lines[2]:sub(1, #label) == label
            and not vim.bo[buf].modifiable
    end, 10), "missing footer: " .. label .. " in buffer " .. buf)
end

function M.wait_for(buf, pattern)
    assert(vim.wait(5000, function()
        return api.nvim_buf_is_loaded(buf)
            and M.text(buf):find(pattern) ~= nil
    end, 10), "missing output: " .. pattern)
end

return M

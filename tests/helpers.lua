local M = {}

function M.reject(command, reason)
    local ok, err = pcall(vim.cmd, command)

    assert(not ok, "expected command failure: " .. command)
    assert(tostring(err):find(reason, 1, true), tostring(err))
end

local function has_footer(buf, label)
    if not vim.api.nvim_buf_is_loaded(buf) then
        return false
    end

    local lines = vim.api.nvim_buf_get_lines(buf, -3, -1, false)

    return #lines == 2 and lines[1] == ""
        and lines[2]:sub(1, #label) == label
        and not vim.bo[buf].modifiable
end

function M.text(buf)
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

function M.wait_footer(buf, label)
    assert(vim.wait(5000, function()
        return has_footer(buf, label)
    end, 10), "missing footer: " .. label)
end

function M.wait_for(buf, pattern)
    assert(vim.wait(5000, function()
        return vim.api.nvim_buf_is_loaded(buf)
            and M.text(buf):find(pattern) ~= nil
    end, 10), "missing output: " .. pattern)
end

return M

local M = {}
local api = vim.api

local marks = api.nvim_create_namespace("shout")
local selection = api.nvim_create_namespace("shout.selection")
local view = api.nvim_create_namespace("shout.view")

local bufnr
local first_line = 1
local line_count = 0
local byte_count = 0
local follow_hidden = false

local header_lines = 4
local max_lines = 12000
local max_bytes = 8 * 1024 * 1024

local links = {
    ShoutMeta = "Comment",
    ShoutCommand = "Statement",
    ShoutLocation = "Underlined",
    ShoutSelected = "Visual",
    ShoutSuccess = "DiagnosticOk",
    ShoutFailure = "DiagnosticError",
    ShoutWarning = "DiagnosticWarn",
}

local function set_highlights()
    for name, link in pairs(links) do
        api.nvim_set_hl(0, name, { default = true, link = link })
    end
end

set_highlights()
api.nvim_create_autocmd("ColorScheme", { callback = set_highlights })

local function valid()
    return bufnr ~= nil and api.nvim_buf_is_valid(bufnr)
end

local function windows()
    return valid() and vim.fn.win_findbuf(bufnr) or {}
end

local function remember_view()
    for _, win in ipairs(windows()) do
        if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == bufnr then
            local cursor = api.nvim_win_get_cursor(win)
            follow_hidden = cursor[1] == api.nvim_buf_line_count(bufnr)
            api.nvim_buf_set_extmark(bufnr, view, cursor[1] - 1, cursor[2], {
                id = 1,
                right_gravity = false,
            })
            return
        end
    end
end

local function ensure()
    if valid() then
        return bufnr
    end

    bufnr = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(bufnr, "[Shout]")

    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].bufhidden = "hide"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].undolevels = -1
    vim.bo[bufnr].modifiable = false

    vim.keymap.set("n", "<CR>", "<Cmd>Shg<CR>", {
        buffer = bufnr,
        desc = "Follow source location",
    })
    vim.bo[bufnr].filetype = "shout"
    api.nvim_create_autocmd("BufWinLeave", {
        buffer = bufnr,
        callback = remember_view,
    })

    return bufnr
end

local function write(start, finish, lines)
    local buf = ensure()
    vim.bo[buf].modifiable = true

    local ok, err = pcall(api.nvim_buf_set_lines, buf, start, finish, false, lines)

    vim.bo[buf].modifiable = false
    if not ok then
        error(err)
    end
end

local function display_line(text)
    return (text:gsub("\r", "\\r"):gsub("\n", "\\n"))
end

local function following()
    local positions = {}
    local last = api.nvim_buf_line_count(bufnr)

    for _, win in ipairs(windows()) do
        if api.nvim_win_is_valid(win) then
            positions[win] = api.nvim_win_get_cursor(win)[1] == last
        end
    end

    return positions
end

local function restore_follow(positions)
    local last = api.nvim_buf_line_count(bufnr)

    for win, follow in pairs(positions) do
        if follow and api.nvim_win_is_valid(win) then
            api.nvim_win_set_cursor(win, { last, 0 })
        end
    end
end

local function mark(row, group, start_col, end_col)
    api.nvim_buf_set_extmark(bufnr, marks, row - 1, start_col, {
        end_col = end_col,
        hl_group = group,
    })
end

function M.buffer()
    return valid() and bufnr or nil
end

function M.first_retained()
    return first_line
end

function M.row_for(id)
    if id < first_line or id >= first_line + line_count then
        return nil
    end

    return header_lines + id - first_line + 1
end

function M.id_at_row(row)
    local id = first_line + row - header_lines - 1
    return M.row_for(id) == row and id or nil
end

function M.begin(command, cwd)
    ensure()
    first_line, line_count, byte_count = 1, 0, 0

    api.nvim_buf_clear_namespace(bufnr, marks, 0, -1)
    api.nvim_buf_clear_namespace(bufnr, selection, 0, -1)
    api.nvim_buf_clear_namespace(bufnr, view, 0, -1)
    follow_hidden = false

    local header = {
        "Command:   " .. display_line(command),
        "Directory: " .. display_line(cwd),
        "Started:   " .. os.date("%Y-%m-%d %H:%M:%S"),
        "",
        "",
    }

    write(0, -1, header)
    mark(1, "ShoutMeta", 0, #"Command:")
    mark(1, "ShoutCommand", #"Command:   ", #header[1])
    mark(2, "ShoutMeta", 0, #"Directory:")
    mark(3, "ShoutMeta", 0, #"Started:")

    local last = api.nvim_buf_line_count(bufnr)
    for _, win in ipairs(windows()) do
        api.nvim_win_set_cursor(win, { last, 0 })
    end
end

function M.append(lines, tail)
    if not valid() then
        return nil
    end

    local first = first_line + line_count
    local follow = following()
    local replacement = {}
    local bytes = 0

    local dropped = math.max(0, #lines - max_lines)

    for i = dropped + 1, #lines do
        local line = lines[i]
        replacement[#replacement + 1] = line
        bytes = bytes + #line + 1
    end

    replacement[#replacement + 1] = tail

    if dropped > 0 then
        api.nvim_buf_clear_namespace(bufnr, marks, header_lines, -1)
        api.nvim_buf_clear_namespace(bufnr, selection, header_lines, -1)

        write(header_lines, -1, replacement)
        write(header_lines - 1, header_lines, { "[earlier output truncated]" })

        first_line = first + dropped
        line_count = max_lines
        byte_count = bytes
    else
        write(-2, -1, replacement)

        line_count = line_count + #lines
        byte_count = byte_count + bytes
    end

    restore_follow(follow)
    return first
end

function M.trim()
    if not valid() then
        return 0
    end

    local count = math.max(0, line_count - max_lines)
    local bytes = byte_count

    if count == 0 and bytes <= max_bytes then
        return 0
    end

    if count > 0 then
        local removed = api.nvim_buf_get_lines(
            bufnr, header_lines, header_lines + count, false
        )

        for _, line in ipairs(removed) do
            bytes = bytes - #line - 1
        end
    end

    if bytes > max_bytes then
        local remaining = api.nvim_buf_get_lines(
            bufnr, header_lines + count, -2, false
        )

        for _, line in ipairs(remaining) do
            count = count + 1
            bytes = bytes - #line - 1

            if bytes <= max_bytes * 0.875 then
                break
            end
        end
    end

    if count == 0 then
        return 0
    end

    local follow = following()

    write(header_lines, header_lines + count, {})
    write(header_lines - 1, header_lines, { "[earlier output truncated]" })

    first_line = first_line + count
    line_count = line_count - count
    byte_count = bytes

    restore_follow(follow)
    return count
end

function M.finish(text, success)
    if not valid() then
        return
    end

    local follow = following()
    text = display_line(text)

    local footer = line_count > 0 and { "", text } or { text }
    local row = api.nvim_buf_line_count(bufnr) - 1 + #footer
    write(-2, -1, footer)

    local label_end = text:find(":", 1, true)
    if label_end then
        mark(row, "ShoutMeta", 0, label_end)
    end

    local start_col, end_col = text:find("exit %-?%d+%)$")
    if not start_col then
        start_col, end_col = text:find("signal %-?%d+%)$")
    end
    if start_col then
        mark(row, success and "ShoutSuccess" or "ShoutFailure",
            start_col - 1, end_col - 1)
    end

    restore_follow(follow)
end

function M.mark_location(id, item)
    if not valid() then
        return
    end

    local row = M.row_for(id)
    if not row then
        return
    end

    mark(row, "ShoutLocation", item.link_start, item.link_end)
    if item.severity then
        local group = item.severity == "warning" and "ShoutWarning" or "ShoutFailure"
        mark(row, group, item.severity_start, item.severity_end)
    end
end

function M.clear_selection()
    if valid() then
        api.nvim_buf_clear_namespace(bufnr, selection, 0, -1)
    end
end

function M.select(id)
    if not valid() then
        return
    end

    api.nvim_buf_clear_namespace(bufnr, selection, 0, -1)

    local row = M.row_for(id)
    if not row then
        return
    end

    api.nvim_buf_set_extmark(bufnr, selection, row - 1, 0, {
        line_hl_group = "ShoutSelected",
    })

    local tab = api.nvim_get_current_tabpage()
    for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
        if api.nvim_win_get_buf(win) == bufnr then
            api.nvim_win_set_cursor(win, { row, 0 })
            break
        end
    end
end

function M.show(focus)
    local buf = M.buffer()
    if not buf then
        return nil
    end

    local tab = api.nvim_get_current_tabpage()
    for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
        if api.nvim_win_get_buf(win) == buf then
            if focus then
                api.nvim_set_current_win(win)
            end
            return win
        end
    end

    local win = api.nvim_open_win(buf, focus, {
        split = "below",
        win = -1,
        height = 12,
    })

    vim.wo[win].wrap = false

    local saved = api.nvim_buf_get_extmark_by_id(buf, view, 1, {})
    if follow_hidden or #saved == 0 then
        api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })
    else
        local row = math.min(saved[1] + 1, api.nvim_buf_line_count(buf))
        local line = api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
        api.nvim_win_set_cursor(win, { row, math.min(saved[2], #line) })
    end
    return win
end

return M

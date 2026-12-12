local api = vim.api

local M = {}

function M.placement(mods)
    return mods.vertical
        or mods.horizontal
        or mods.split ~= ""
        or mods.tab >= 0
end

local function displays(win, buf, focus)
    return win > 0
        and api.nvim_win_is_valid(win)
        and api.nvim_win_get_buf(win) == buf
        and (not focus or api.nvim_get_current_win() == win)
end

local function find(buf)
    local current = api.nvim_get_current_win()

    if api.nvim_win_get_buf(current) == buf then
        return current
    end

    local tab = api.nvim_get_current_tabpage()
    local other

    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        if api.nvim_win_get_tabpage(win) == tab then
            return win
        end

        other = other or win
    end

    return other
end

function M.show(buf, mods, focus)
    if not M.placement(mods) then
        local win = find(buf)

        if win then
            if focus then
                api.nvim_set_current_win(win)

                if not displays(win, buf, true) then
                    error("cannot open window", 0)
                end
            end

            return
        end

        local opened = api.nvim_open_win(buf, focus, {
            vertical = false,
            noautocmd = mods.noautocmd,
        })

        if not displays(opened, buf, focus) then
            error("cannot open window", 0)
        end

        return
    end

    local origin = api.nvim_get_current_win()
    local original_buf = api.nvim_get_current_buf()
    local existing = {}

    for _, win in ipairs(api.nvim_list_wins()) do
        existing[win] = true
    end

    api.nvim_cmd({ cmd = "split", mods = mods }, {})

    local win = api.nvim_get_current_win()

    if existing[win] then
        error("cannot open window", 0)
    end

    local ok, err = pcall(function()
        if api.nvim_win_get_buf(win) ~= original_buf then
            error("cannot open window", 0)
        end

        api.nvim_win_set_buf(win, buf)

        if not displays(win, buf, true) then
            error("cannot open window", 0)
        end
    end)

    if not ok then
        if api.nvim_win_is_valid(win) then
            local shown = api.nvim_win_get_buf(win)

            if shown == buf or shown == original_buf then
                pcall(api.nvim_win_close, win, false)
            end
        end

        if api.nvim_win_is_valid(origin) then
            pcall(api.nvim_set_current_win, origin)
        end

        error(err, 0)
    end
end

function M.capture(buf)
    local result = {}
    local last = api.nvim_buf_line_count(buf)

    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        local pos = api.nvim_win_get_cursor(win)

        result[#result + 1] = {
            win = win,
            pos = pos,
            follow = pos[1] == last,
        }
    end

    return result
end

function M.restore(buf, windows, body_start, removed, inserted, reset)
    local last = api.nvim_buf_line_count(buf)

    for _, view in ipairs(windows) do
        if displays(view.win, buf, false) then
            local row, col = unpack(view.pos)

            if reset or view.follow then
                row, col = last, 0
            elseif row > body_start then
                row = math.max(body_start + 1, row - removed) + inserted
            end

            api.nvim_win_set_cursor(view.win, { math.min(row, last), col })
        end
    end
end

local function suitable(win, dest, mods)
    if not win
        or not api.nvim_win_is_valid(win)
        or api.nvim_win_get_config(win).relative ~= ""
    then
        return false
    end

    local buf = api.nvim_win_get_buf(win)

    if vim.bo[buf].buftype ~= "" then
        return false
    end

    if buf == dest then
        return true
    end

    if vim.wo[win].winfixbuf then
        return false
    end

    if not vim.bo[buf].modified or #vim.fn.win_findbuf(buf) > 1 then
        return true
    end

    local hidden = vim.bo[buf].bufhidden

    return hidden == "hide"
        or (hidden == "" and (vim.o.hidden or (mods and mods.hide)))
end

function M.source()
    local win = api.nvim_get_current_win()

    return suitable(win, api.nvim_get_current_buf()) and win or nil
end

function M.jump(item, preferred, mods)
    local stat = vim.uv.fs_stat(item.path)

    if not stat or stat.type ~= "file" then
        error(item.path .. ": file not found", 0)
    end

    local dest = vim.fn.bufadd(item.path)

    if dest <= 0
        or not api.nvim_buf_is_valid(dest)
        or vim.bo[dest].buftype ~= ""
    then
        error("source buffer unavailable", 0)
    end

    local win = api.nvim_get_current_win()

    if not suitable(win, dest, mods) then
        win = nil

        for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_buf(candidate) == dest
                and suitable(candidate, dest, mods)
            then
                win = candidate
                break
            end
        end

        if not win and suitable(preferred, dest, mods) then
            win = preferred
        end
    end

    if win then
        api.nvim_set_current_win(win)

        if not suitable(win, dest, mods)
            or api.nvim_get_current_win() ~= win
        then
            error("source window unavailable", 0)
        end

        if not (mods and mods.keepjumps) then
            vim.cmd("normal! m'")
        end

        if api.nvim_get_current_buf() ~= dest then
            local switch_mods = vim.tbl_extend("force", mods or {}, {
                hide = vim.bo[api.nvim_get_current_buf()].modified
                    or (mods and mods.hide)
                    or false,
            })

            api.nvim_cmd({
                cmd = "buffer",
                args = { tostring(dest) },
                mods = switch_mods,
            }, {})
        end
    else
        win = api.nvim_open_win(dest, true, {
            vertical = false,
            noautocmd = mods and mods.noautocmd or false,
        })
    end

    if not displays(win, dest, true) then
        error("source window unavailable", 0)
    end

    vim.bo[dest].buflisted = true

    if not displays(win, dest, true) or vim.bo[dest].buftype ~= "" then
        error("source window unavailable", 0)
    end

    local row = math.min(item.line, api.nvim_buf_line_count(dest))
    local text = api.nvim_buf_get_lines(dest, row - 1, row, true)[1]
    local col = math.min(item.col - 1, #text)

    while col > 0 do
        local byte = text:byte(col + 1)

        if not byte or byte < 128 or byte >= 192 then
            break
        end

        col = col - 1
    end

    api.nvim_win_set_cursor(win, { row, col })

    return win
end

return M

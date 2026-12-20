local api, fn = vim.api, vim.fn

local M = {}

function M.placement(mods)
    return mods ~= nil and (
        mods.vertical
        or mods.horizontal
        or mods.split ~= ""
        or mods.tab >= 0
    )
end

local function displays(win, buf, focus)
    return win > 0
        and api.nvim_win_is_valid(win)
        and api.nvim_win_get_buf(win) == buf
        and (not focus or api.nvim_get_current_win() == win)
end

function M.find(buf, tab_only)
    local current = api.nvim_get_current_win()

    if api.nvim_win_get_buf(current) == buf then
        return current
    end

    local tab = api.nvim_get_current_tabpage()
    local other

    for _, win in ipairs(fn.win_findbuf(buf)) do
        if api.nvim_win_get_tabpage(win) == tab then
            return win
        end

        other = other or win
    end

    return not tab_only and other or nil
end

function M.show(buf, mods, focus, check)
    if not M.placement(mods) then
        local win = M.find(buf)

        if win then
            if focus and api.nvim_get_current_win() ~= win then
                api.nvim_set_current_win(win)
                check()

                if not displays(win, buf, true) then
                    error("cannot open window", 0)
                end
            end

            return
        end

        local opened = api.nvim_open_win(buf, focus, {
            vertical = false,
            noautocmd = mods and mods.noautocmd or false,
        })

        check()

        if not displays(opened, buf, focus) then
            error("cannot open window", 0)
        end

        return
    end

    local origin_win = api.nvim_get_current_win()
    local origin_buf = api.nvim_get_current_buf()
    local existing_wins = api.nvim_list_wins()

    api.nvim_cmd({ cmd = "split", mods = mods })
    check()

    local win = api.nvim_get_current_win()

    if vim.tbl_contains(existing_wins, win) then
        error("cannot open window", 0)
    end

    local ok, err

    if displays(win, origin_buf, true) then
        ok, err = pcall(api.nvim_win_set_buf, win, buf)
        check()

        if ok and displays(win, buf, true) then
            return
        end
    end

    if api.nvim_win_is_valid(win) then
        local shown = api.nvim_win_get_buf(win)

        if shown == buf or shown == origin_buf then
            pcall(api.nvim_win_close, win, false)
        end
    end

    if api.nvim_win_is_valid(origin_win) then
        pcall(api.nvim_set_current_win, origin_win)
    end

    if ok == false then
        error(err, 0)
    end

    error("cannot open window", 0)
end

function M.sync(buf, win, pos)
    if win and displays(win, buf, false) then
        pcall(api.nvim_win_set_cursor, win, { pos[1] + 1, pos[2] })
    end
end

function M.capture(buf, last)
    local views = fn.win_findbuf(buf)

    for i, win in ipairs(views) do
        local pos = last and api.nvim_win_get_cursor(win)

        views[i] = {
            win = win,
            pos = pos,
            follow = not pos or pos[1] == last,
        }
    end

    return views
end

function M.restore(buf, views, last, body_start, removed, inserted)
    for _, view in ipairs(views) do
        local win = view.win

        if displays(win, buf, false) then
            if view.follow then
                api.nvim_win_set_cursor(win, { last, 0 })
            else
                local row, col = unpack(view.pos)
                local discarded = row > body_start and row <= body_start + removed

                if row > body_start then
                    row = math.max(body_start + 1, row - removed) + inserted
                end

                row = math.min(row, last)

                local pos = api.nvim_win_get_cursor(win)

                if discarded or pos[1] ~= row or pos[2] ~= col then
                    api.nvim_win_set_cursor(win, { row, col })
                end
            end
        end
    end
end

local function source_buffer(win)
    if not win or fn.win_gettype(win) ~= "" then
        return
    end

    local buf = api.nvim_win_get_buf(win)

    if vim.bo[buf].buftype == "" then
        return buf
    end
end

local function reusable_buffer(win, dest, mods)
    local buf = source_buffer(win)

    if not buf then
        return
    end

    if buf == dest then
        return buf
    end

    if vim.wo[win].winfixbuf then
        return
    end

    if not vim.bo[buf].modified or #fn.win_findbuf(buf) > 1 then
        return buf
    end

    local hidden = vim.bo[buf].bufhidden

    if hidden == "hide"
        or (hidden == "" and (vim.o.hidden or (mods and mods.hide)))
    then
        return buf
    end
end

function M.source()
    local win = api.nvim_get_current_win()
    return source_buffer(win) and win or nil
end

function M.jump(loc, preferred, mods, check_location)
    local stat = vim.uv.fs_stat(loc.filename)

    if not stat or stat.type ~= "file" then
        error(loc.filename .. ": file not found", 0)
    end

    local dest = fn.bufadd(loc.filename)

    if dest <= 0
        or not api.nvim_buf_is_valid(dest)
        or vim.bo[dest].buftype ~= ""
    then
        error("source buffer unavailable", 0)
    end

    check_location()

    local current = api.nvim_get_current_win()
    local win = current
    local shown = reusable_buffer(win, dest, mods)

    if not shown then
        win = nil

        local tab = api.nvim_get_current_tabpage()

        for _, candidate in ipairs(fn.win_findbuf(dest)) do
            if api.nvim_win_get_tabpage(candidate) == tab
                and reusable_buffer(candidate, dest, mods)
            then
                win, shown = candidate, dest
                break
            end
        end

        if not win then
            shown = reusable_buffer(preferred, dest, mods)

            if shown then
                win = preferred
            end
        end
    end

    if win then
        if win ~= current then
            api.nvim_set_current_win(win)
            check_location()

            shown = reusable_buffer(win, dest, mods)

            if not shown or api.nvim_get_current_win() ~= win then
                error("source window unavailable", 0)
            end
        end

        if not (mods and mods.keepjumps) then
            vim.cmd("normal! m'")
        end

        if shown ~= dest then
            local switch_mods = vim.tbl_extend("force", mods or {}, {
                hide = vim.bo[shown].modified or (mods and mods.hide) or false,
            })

            api.nvim_cmd({
                cmd = "buffer",
                args = { tostring(dest) },
                mods = switch_mods,
            })
        end
    else
        win = api.nvim_open_win(dest, true, {
            vertical = false,
            noautocmd = mods and mods.noautocmd or false,
        })
    end

    local function check_destination()
        check_location()

        if api.nvim_get_current_win() ~= win or source_buffer(win) ~= dest then
            error("source window unavailable", 0)
        end
    end

    check_destination()

    if not vim.bo[dest].buflisted then
        vim.bo[dest].buflisted = true
        check_destination()
    end

    local row = math.min(loc.lnum, api.nvim_buf_line_count(dest))
    local text = api.nvim_buf_get_lines(dest, row - 1, row, true)[1]
    local col = math.min(loc.col - 1, #text)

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

local api = vim.api

local M = {}

local location_ns = api.nvim_create_namespace("shout.locations")
local selection_ns = api.nvim_create_namespace("shout.selected")
local diagnostic_ns = api.nvim_create_namespace("shout.diagnostics")

function M.new()
    return { marks = {} }
end

function M.clear(buf)
    api.nvim_buf_clear_namespace(buf, location_ns, 0, -1)
    api.nvim_buf_clear_namespace(buf, selection_ns, 0, -1)
    api.nvim_buf_clear_namespace(buf, diagnostic_ns, 0, -1)
end

function M.trim(buf, state, first, last)
    if not next(state.marks) then
        return
    end

    local marks = api.nvim_buf_get_extmarks(buf, location_ns, { first, 0 }, { last - 1, -1 })

    for _, mark in ipairs(marks) do
        local id = mark[1]
        state.marks[id] = nil

        if state.selected == id then
            state.selected = nil
            api.nvim_buf_del_extmark(buf, selection_ns, 1)
        end
    end

    api.nvim_buf_clear_namespace(buf, location_ns, first, last)
    api.nvim_buf_clear_namespace(buf, diagnostic_ns, first, last)
end

function M.append(buf, state, locs)
    if not locs then
        return
    end

    for _, loc in ipairs(locs) do
        local id = api.nvim_buf_set_extmark(buf, location_ns, loc.row, loc.start_col, {
            end_col = loc.end_col,
            hl_group = "ShoutLocation",
            undo_restore = false,
        })

        if loc.label_hl then
            api.nvim_buf_set_extmark(buf, diagnostic_ns, loc.row, loc.label_start, {
                end_col = loc.label_end,
                hl_group = loc.label_hl,
                undo_restore = false,
            })
        end

        state.marks[id] = {
            filename = loc.filename,
            lnum = loc.lnum,
            col = loc.col,
        }
    end
end

function M.find(buf, state, count, from_cursor)
    local limit = math.max(1, math.abs(count))

    if limit > 1 and limit > api.nvim_buf_line_count(buf) then
        return
    end

    local row

    if from_cursor then
        row = api.nvim_win_get_cursor(0)[1] - 1
    elseif state.selected then
        row = api.nvim_buf_get_extmark_by_id(buf, location_ns, state.selected)[1]
    end

    local first, last

    if count == 0 then
        if not from_cursor then
            return
        end

        first, last = { row, 0 }, { row, -1 }
    elseif count > 0 then
        if row and row >= api.nvim_buf_line_count(buf) - 1 then
            return
        end

        first, last = row and { row + 1, 0 } or 0, -1
    else
        if row == 0 then
            return
        end

        first, last = row and { row - 1, -1 } or -1, 0
    end

    local marks = api.nvim_buf_get_extmarks(buf, location_ns, first, last, {
        limit = limit,
    })
    local mark = marks[limit]
    local id = mark and mark[1]

    return id, id and state.marks[id]
end

function M.list(buf, state, run_id)
    local result = {}
    local prefix = ("%d:%d:"):format(buf, run_id)

    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, location_ns, 0, -1)) do
        local id = mark[1]
        local loc = state.marks[id]

        if loc then
            result[#result + 1] = {
                filename = loc.filename,
                lnum = loc.lnum,
                col = loc.col,
                output_lnum = mark[2] + 1,
                output_col = mark[3] + 1,
                ref = prefix .. id,
            }
        end
    end

    return result
end

function M.position(buf, state, id)
    if not state.marks[id] then
        return
    end

    local pos = api.nvim_buf_get_extmark_by_id(buf, location_ns, id)

    if #pos > 0 then
        return pos
    end
end

function M.resolve(buf, state, run_id, ref)
    local ref_buf, ref_run, ref_mark = ref:match("^(%d+):(%d+):(%d+)$")

    if tonumber(ref_buf) ~= buf or tonumber(ref_run) ~= run_id then
        return
    end

    local id = tonumber(ref_mark)

    if M.position(buf, state, id) then
        return id, state.marks[id]
    end
end

function M.select(buf, state, id)
    local pos = M.position(buf, state, id)

    if not pos then
        return
    end

    api.nvim_buf_set_extmark(buf, selection_ns, pos[1], 0, {
        id = 1,
        line_hl_group = "ShoutSelected",
    })

    state.selected = id
    return pos
end

return M

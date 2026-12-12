local api = vim.api
local location = require("shout.location")
local window = require("shout.window")

local M = {}

local ns = api.nvim_create_namespace("shout.metadata")

local header_lines = 4
local max_lines = 12000
local max_bytes = 8 * 1024 * 1024

function M.initialize(buf, entry)
    local function check()
        if not entry.run or not api.nvim_buf_is_loaded(buf) then
            error("buffer released", 0)
        end
    end

    local options = {
        { "buftype", "nofile" },
        { "bufhidden", "hide" },
        { "swapfile", false },
        { "undolevels", -1 },
        { "modeline", false },
        { "modifiable", false },
    }

    for _, opt in ipairs(options) do
        if vim.bo[buf][opt[1]] ~= opt[2] then
            vim.bo[buf][opt[1]] = opt[2]
            check()
        end
    end

    api.nvim_buf_set_name(buf, ("[Shout %d]"):format(buf))
    check()

    vim.bo[buf].buflisted = true
    check()

    vim.bo[buf].filetype = "shout"
    check()
end

local function edit(buf, entry, fn)
    local run = entry.run

    if not run or not api.nvim_buf_is_loaded(buf) then
        error("buffer released", 0)
    end

    if entry.editing then
        error("reentrant transcript edit", 0)
    end

    entry.editing = "options"

    local ok, err = pcall(function()
        api.nvim_set_option_value("modifiable", true, { buf = buf })

        if entry.run ~= run or not api.nvim_buf_is_loaded(buf) then
            error("buffer released", 0)
        end

        entry.editing = "writing"
        fn(run)
    end)

    entry.editing = "options"

    local restored, restore_err = true, nil

    if entry.run == run and api.nvim_buf_is_loaded(buf) then
        restored, restore_err = pcall(
            api.nvim_set_option_value,
            "modifiable",
            false,
            { buf = buf }
        )
    end

    entry.editing = nil

    if not ok then
        error(err, 0)
    end

    if not restored then
        error(restore_err, 0)
    end
end

local function metadata(text)
    return (text:gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("%z", "\\0"))
end

local function mark(buf, row, first, last, group)
    api.nvim_buf_set_extmark(buf, ns, row, first, {
        end_col = last,
        hl_group = group,
        undo_restore = false,
    })
end

function M.clear(buf)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    location.clear(buf)
end

function M.begin(buf, entry)
    edit(buf, entry, function(run)
        M.clear(buf)

        local lines = {
            "Command:   " .. metadata(run.command),
            "Directory: " .. metadata(run.cwd),
            "Started:   " .. os.date("%Y-%m-%d %H:%M:%S"),
            "",
            "",
        }

        api.nvim_buf_set_lines(buf, 0, -1, false, lines)

        mark(buf, 0, 0, #"Command:", "ShoutMeta")
        mark(buf, 0, #"Command:   ", #lines[1], "ShoutCommand")
        mark(buf, 1, 0, #"Directory:", "ShoutMeta")
        mark(buf, 2, 0, #"Started:", "ShoutMeta")

        window.restore(buf, window.capture(buf), header_lines, 0, 0, true)
    end)
end

local function retention(buf, row, lines, body_start)
    local skip, bytes = #lines, 0

    while skip > 0 and #lines - skip < max_lines do
        local size = #lines[skip] + 1

        if bytes + size > max_bytes then
            break
        end

        bytes = bytes + size
        skip = skip - 1
    end

    if skip > 0 then
        return row - body_start, skip
    end

    local finish = api.nvim_buf_get_offset(buf, row)
    local lo = math.max(body_start, row - (max_lines - #lines))
    local available = max_bytes - bytes

    if finish - api.nvim_buf_get_offset(buf, lo) > available then
        local hi = row

        while lo < hi do
            local mid = math.floor((lo + hi) / 2)

            if finish - api.nvim_buf_get_offset(buf, mid) > available then
                lo = mid + 1
            else
                hi = mid
            end
        end
    end

    return lo - body_start, 0
end

function M.append(buf, entry, lines, tail, truncated)
    local row = api.nvim_buf_line_count(buf) - 1

    if #lines == 0
        and api.nvim_buf_get_lines(buf, row, row + 1, true)[1] == tail
    then
        return
    end

    edit(buf, entry, function(run)
        local views = window.capture(buf)
        local row = api.nvim_buf_line_count(buf) - 1
        local body_start = header_lines + (run.truncated and 1 or 0)
        local removed, skip, inserted = 0, 0, 0

        if #lines > 0 then
            removed, skip = retention(buf, row, lines, body_start)
        end

        if removed > 0 then
            location.trim(buf, run.locations, body_start, body_start + removed)
            api.nvim_buf_set_lines(
                buf,
                body_start,
                body_start + removed,
                false,
                {}
            )
        end

        if (removed > 0 or skip > 0) and not run.truncated then
            run.truncated = true
            inserted = 1

            api.nvim_buf_set_lines(buf, header_lines, header_lines, false, {
                "[earlier output truncated]",
            })
        end

        local kept = {}

        for i = skip + 1, #lines do
            kept[#kept + 1] = lines[i]
        end

        kept[#kept + 1] = tail

        local start = row - removed + inserted

        api.nvim_buf_set_lines(buf, start, -1, false, kept)
        location.append(buf, run.locations, lines, start, skip, truncated)
        window.restore(buf, views, body_start, removed, inserted, false)
    end)
end

function M.finish(buf, entry, code, err, elapsed, stopped)
    local label = err and "Failed:"
        or stopped and "Stopped:"
        or code == 0 and "Finished:"
        or "Failed:"

    local status = not err and ("exit %d"):format(code) or nil
    local detail = err or ("%s (%.2fs, %s)"):format(
        os.date("%Y-%m-%d %H:%M:%S"),
        elapsed,
        status
    )
    local text = ("%-11s%s"):format(label, detail)

    edit(buf, entry, function()
        local views = window.capture(buf)
        local row = api.nvim_buf_line_count(buf)

        api.nvim_buf_set_lines(buf, -2, -1, false, { "", text })
        mark(buf, row, 0, #label, "ShoutMeta")

        if status then
            mark(
                buf,
                row,
                #text - #status - 1,
                #text - 1,
                code == 0 and "ShoutSuccess" or "ShoutFailure"
            )
        end

        window.restore(buf, views, header_lines, 0, 0, false)
    end)
end

local function highlights()
    local links = {
        ShoutMeta = "Comment",
        ShoutCommand = "Normal",
        ShoutLocation = "Underlined",
        ShoutSelected = "Visual",
        ShoutSuccess = "DiagnosticOk",
        ShoutFailure = "DiagnosticError",
        ShoutWarning = "DiagnosticWarn",
    }

    for name, link in pairs(links) do
        api.nvim_set_hl(0, name, { default = true, link = link })
    end
end

highlights()
api.nvim_create_autocmd("ColorScheme", { callback = highlights })

return M

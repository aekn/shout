local api = vim.api
local location = require("shout.location")
local recognize = require("shout.recognize")
local window = require("shout.window")

local M = {}

local ns = api.nvim_create_namespace("shout.metadata")
local header_lines = 4

local function owns_buffer(buf, entry, run)
    return entry.run == run and api.nvim_buf_is_loaded(buf)
end

function M.initialize(buf, entry, is_default)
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
        local name, value = opt[1], opt[2]

        if vim.bo[buf][name] ~= value then
            vim.bo[buf][name] = value
            check()
        end
    end

    local name = ("[Shout %d]"):format(buf)

    if is_default and vim.fn.bufexists("[Shout]") == 0 then
        name = "[Shout]"
    end

    api.nvim_buf_set_name(buf, name)
    check()

    vim.bo[buf].buflisted = true
    check()

    vim.bo[buf].filetype = "shout"
    check()
end

local function update(buf, entry, fn, ...)
    if entry.update then
        error("reentrant transcript edit", 0)
    end

    entry.update = "updating"
    fn(buf, entry, ...)
    entry.update = nil
end

local function write(buf, entry, run, old_last, fn)
    if entry.run ~= run then
        return
    end

    local function set_lines(first, last, lines)
        api.nvim_buf_set_lines(buf, first, last, true, lines)
        return entry.run == run
    end

    local views
    local ok, err = pcall(function()
        api.nvim_set_option_value("modifiable", true, { buf = buf })

        if not owns_buffer(buf, entry, run) then
            return
        end

        views = window.capture(buf, old_last)
        entry.update = "writing"
        fn(set_lines)
    end)

    entry.update = "updating"

    local restored, restore_err = true, nil

    if owns_buffer(buf, entry, run) then
        restored, restore_err = pcall(api.nvim_set_option_value, "modifiable", false, {
            buf = buf,
        })
    end

    if not ok then
        error(err, 0)
    end

    if not restored then
        error(restore_err, 0)
    end

    if owns_buffer(buf, entry, run) then
        return views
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

local function begin_transcript(buf, entry)
    local run = entry.run
    local lines = {
        "Command:   " .. metadata(run.command),
        "Directory: " .. metadata(run.cwd),
        "Started:   " .. os.date("%Y-%m-%d %H:%M:%S"),
        "",
        "",
    }

    local views = write(buf, entry, run, nil, function(set_lines)
        M.clear(buf)

        if not set_lines(0, -1, lines) then
            return
        end

        mark(buf, 0, 0, #"Command:", "ShoutMeta")
        mark(buf, 0, #"Command:   ", #lines[1], "ShoutCommand")
        mark(buf, 1, 0, #"Directory:", "ShoutMeta")
        mark(buf, 2, 0, #"Started:", "ShoutMeta")
    end)

    if views then
        window.restore(buf, views, #lines)
    end
end

function M.begin(buf, entry)
    local run = entry.run
    update(buf, entry, begin_transcript)

    if not owns_buffer(buf, entry, run) then
        return
    end

    return api.nvim_buf_call(buf, function()
        local ok, err = pcall(api.nvim_cmd, {
            cmd = "bcd",
            args = { run.cwd },
            magic = { file = false, bar = false },
            mods = { silent = true },
        })

        if not ok then
            if owns_buffer(buf, entry, run) and api.nvim_get_current_buf() == buf then
                api.nvim_cmd({ cmd = "bcd", bang = true, mods = { silent = true } })
            end

            return tostring(err)
        end
    end)
end

local function retention(buf, row, lines, body_start, limits)
    local max_lines, max_bytes = limits.max_lines, limits.max_bytes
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

local function footer(result)
    local code, err = result.exit_code, result.error
    local label = "Failed:"
    local status, detail = nil, err

    if not err then
        if result.stopped then
            label = "Stopped:"
        elseif code == 0 then
            label = "Finished:"
        end

        status = ("exit %d"):format(code)
        detail = ("%s (%.2fs, %s)"):format(
            os.date("%Y-%m-%d %H:%M:%S"), result.elapsed, status
        )
    end

    return ("%-11s%s"):format(label, detail), label, status
end

local function append_transcript(buf, entry, row, lines, tail, truncated, result)
    local run = entry.run
    local body_start = header_lines + (run.trimmed and 1 or 0)
    local removed, skip = 0, 0

    if #lines > 0 then
        removed, skip = retention(buf, row, lines, body_start, run.settings)
    end

    local insert_notice = not run.trimmed and (removed > 0 or skip > 0)
    local inserted = insert_notice and 1 or 0
    local start = row - removed + inserted
    local finish = start + #lines - skip

    local locs

    if run.recognition and #lines > 0 then
        local owned

        if #run.settings.recognizers > 0 then
            owned = function()
                return owns_buffer(buf, entry, run)
            end
        end

        locs = recognize.batch(
            run.recognition, run.settings, lines, skip, truncated, start, owned
        )

        if entry.run ~= run then
            return
        end
    end

    local kept = skip > 0 and vim.list_slice(lines, skip + 1) or lines

    local text, label, status

    if result then
        text, label, status = footer(result)
        kept[#kept + 1] = ""
        kept[#kept + 1] = text
    else
        kept[#kept + 1] = tail
    end

    local views = write(buf, entry, run, row + 1, function(set_lines)
        if removed > 0 then
            location.trim(buf, run.locations, body_start, body_start + removed)
        end

        if removed > 0 or insert_notice then
            local prefix = insert_notice and { "[earlier output truncated]" } or {}

            if not set_lines(body_start, body_start + removed, prefix) then
                return
            end
        end

        if not set_lines(start, -1, kept) then
            return
        end

        location.append(buf, run.locations, locs)

        if result then
            mark(buf, finish + 1, 0, #label, "ShoutMeta")

            if status then
                local group = result.exit_code == 0 and "ShoutSuccess" or "ShoutFailure"

                mark(buf, finish + 1, #text - #status - 1, #text - 1, group)
            end
        end
    end)

    if not views then
        return
    end

    local last = finish + (result and 2 or 1)
    window.restore(buf, views, last, body_start, removed, inserted)

    if entry.run == run then
        run.trimmed = run.trimmed or insert_notice
        run.line_truncated = run.line_truncated or truncated ~= nil
    end
end

function M.append(buf, entry, lines, tail, truncated, result)
    local row = api.nvim_buf_line_count(buf) - 1

    if not result
        and #lines == 0
        and api.nvim_buf_get_lines(buf, row, row + 1, true)[1] == tail
    then
        return
    end

    update(buf, entry, append_transcript, row, lines, tail, truncated, result)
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

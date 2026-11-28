local dial = require("shout.dial")
local location = require("shout.location")
local output = require("shout.output")
local process = require("shout.process")
local stream = require("shout.stream")

local M = {}
local api = vim.api

local session = {
    run = nil,
    source_win = nil,
}

local max_pending = 512 * 1024
local omission = "\n[output omitted: excessive throughput]\n"

local function message(text, group)
    api.nvim_echo({ { "shout: " .. text, group or "WarningMsg" } }, false, {})
end

local function active(run)
    return run ~= nil and run.state ~= "finished"
end

local function append_output(run, lines, tail)
    if not output.buffer() then
        output.begin(run.command, run.cwd)
        run.locations:clear()
    end

    local first_id = output.append(lines, tail)
    if not first_id then
        return
    end

    output.trim()
    local first_retained = output.first_retained()

    for i, line in ipairs(lines) do
        local id = first_id + i - 1
        local item = run.locations:feed(line, id)
        if item and id >= first_retained then
            output.mark_location(id, item)
        end
    end

    local selected = run.locations.selected
    run.locations:trim(first_retained)
    if selected and not run.locations.selected then
        output.clear_selection()
    end
end

local function flush(run)
    run.scheduled = false
    if run ~= session.run or #run.pending == 0 then
        return
    end

    local chunks = run.pending
    run.pending = {}
    run.pending_bytes = 0

    local lines = {}
    for _, chunk in ipairs(chunks) do
        local complete = run.decoder:feed(chunk)
        for _, line in ipairs(complete) do
            lines[#lines + 1] = line
        end
    end

    append_output(run, lines, run.decoder.tail)
end

local function on_data(run, data)
    if run ~= session.run or run.state == "finished" then
        return
    end

    if #data > max_pending then
        data = omission .. data:sub(-max_pending / 2)
        run.pending = {}
        run.pending_bytes = 0
        run.decoder = stream.new()
    end

    if run.pending_bytes + #data > max_pending then
        run.pending = { omission }
        run.pending_bytes = #omission
        run.decoder = stream.new()
    end

    run.pending[#run.pending + 1] = data
    run.pending_bytes = run.pending_bytes + #data

    if not run.scheduled then
        run.scheduled = true
        vim.schedule(function()
            flush(run)
        end)
    end
end

local function format_status(label, detail)
    return string.format("%-11s%s", label .. ":", detail)
end

local function finish(run, result)
    if run ~= session.run or run.state == "finished" then
        return
    end

    flush(run)
    if run.decoder.tail ~= "" then
        append_output(run, { run.decoder.tail }, "")
        run.decoder.tail = ""
    end

    local stopped = run.state == "stopping"
    local elapsed = (vim.uv.hrtime() - run.started) / 1e9

    run.exit_code = result.code
    run.signal = result.signal

    local status
    if stopped then
        run.outcome = "stopped"
        status = "Stopped"
    elseif result.code == 0 then
        run.outcome = "success"
        status = "Finished"
    else
        run.outcome = "failure"
        status = "Failed"
    end

    run.state = "finished"

    local reason = "exit " .. result.code
    if result.signal and result.signal ~= 0 then
        reason = "signal " .. result.signal
    end

    local detail = string.format(
        "%s (%.2fs, %s)", os.date("%Y-%m-%d %H:%M:%S"), elapsed, reason
    )

    output.finish(format_status(status, detail), run.outcome == "success")
end

local function can_start()
    if active(session.run) then
        message("command already running")
        return false
    end
    return true
end

local function start(command, cwd)
    local run = {
        command = command,
        cwd = cwd,
        state = "starting",
        decoder = stream.new(),
        locations = location.new(cwd),
        pending = {},
        pending_bytes = 0,
        scheduled = false,
        started = vim.uv.hrtime(),
    }
    session.run = run

    local win = api.nvim_get_current_win()
    if api.nvim_win_get_buf(win) ~= output.buffer() then
        session.source_win = win
    end

    output.begin(command, cwd)

    local ok, err = pcall(output.show, false)
    if not ok then
        message("cannot open output: " .. tostring(err), "ErrorMsg")
    end

    local proc, start_err = process.start(run, function(data)
        on_data(run, data)
    end, function(result)
        finish(run, result)
    end)

    if not proc then
        run.state = "finished"
        run.outcome = "spawn_error"
        run.error = start_err

        output.finish(format_status("Failed", start_err), false)
        message("cannot start shell: " .. start_err, "ErrorMsg")
        return false
    end

    run.state = "running"
    return true
end

function M.run(command)
    if not can_start() then
        return false
    end
    if type(command) ~= "string" or not command:find("%S") then
        message("command required")
        return false
    end

    local expanded, err = dial.expand(vim.trim(command))
    if not expanded then
        message(err, "ErrorMsg")
        return false
    end

    return start(expanded, vim.fn.getcwd())
end

function M.rerun(args)
    if args and args:find("%S") then
        message("rerun takes no arguments")
        return false
    end
    if not can_start() then
        return false
    end

    local previous = session.run
    if not previous then
        message("no previous command")
        return false
    end

    return start(previous.command, previous.cwd)
end

function M.stop()
    local run = session.run
    if not active(run) then
        message("no running command")
        return false
    end

    if run.state == "stopping" then
        message("stop already requested")
        return false
    end

    if run.state ~= "running" then
        message("command is starting")
        return false
    end

    run.state = "stopping"
    process.stop(run)
    return true
end

function M.show()
    if not output.buffer() then
        message("no output")
        return false
    end

    output.show(true)
    return true
end

local function source_window()
    local buf = output.buffer()
    local current = api.nvim_get_current_win()

    if api.nvim_win_get_buf(current) ~= buf then
        return current
    end

    local tab = api.nvim_get_current_tabpage()
    local remembered = session.source_win

    if remembered
        and api.nvim_win_is_valid(remembered)
        and api.nvim_win_get_tabpage(remembered) == tab
        and api.nvim_win_get_buf(remembered) ~= buf
    then
        return remembered
    end

    for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
        if api.nvim_win_get_buf(win) ~= buf then
            return win
        end
    end

    return api.nvim_open_win(0, true, { split = "above", win = current })
end

local function jump(item)
    local stat = vim.uv.fs_stat(item.path)
    if not stat or stat.type ~= "file" then
        message("cannot open " .. item.path .. ": not a file", "ErrorMsg")
        return false
    end

    local win = source_window()
    local ok, err = pcall(function()
        local target = vim.fn.bufadd(item.path)
        vim.fn.bufload(target)

        api.nvim_win_call(win, function()
            vim.cmd("normal! m'")
        end)

        api.nvim_win_set_buf(win, target)

        local count = api.nvim_buf_line_count(target)
        local row = math.min(item.line, count)
        local line = api.nvim_buf_get_lines(target, row - 1, row, false)[1] or ""
        local col = math.min(math.max(0, item.column - 1), #line)

        while col > 0 do
            local byte = line:byte(col + 1)
            if not byte or byte < 0x80 or byte >= 0xc0 then
                break
            end
            col = col - 1
        end

        api.nvim_win_set_cursor(win, { row, col })
    end)

    if not ok then
        message("cannot open " .. item.path .. ": " .. tostring(err), "ErrorMsg")
        return false
    end

    api.nvim_set_current_win(win)
    session.source_win = win
    output.select(item.id)
    return true
end

local function navigate(direction)
    local run = session.run
    if not run or not output.buffer() then
        message("no output")
        return false
    end

    local index, item = run.locations:step(direction)
    if not item then
        message(direction > 0 and "no next location" or "no previous location")
        return false
    end

    if not jump(item) then
        return false
    end

    run.locations:select(index)
    return true
end

function M.next()
    return navigate(1)
end

function M.prev()
    return navigate(-1)
end

function M.goto_line()
    local buf = output.buffer()
    if not buf or api.nvim_get_current_buf() ~= buf then
        message("not in shout output")
        return false
    end

    local run = session.run
    local row = api.nvim_win_get_cursor(0)[1]
    local id = output.id_at_row(row)
    local index, item = run.locations:at(id)

    if not item then
        message("no location on this line")
        return false
    end

    if not jump(item) then
        return false
    end

    run.locations:select(index)
    return true
end

function M.dial(name, command)
    dial.set(name, command)
end

function M.status()
    local run = session.run
    if not run then
        return { state = "idle" }
    end

    return {
        state = run.state,
        outcome = run.outcome,
        command = run.command,
        cwd = run.cwd,
        exit_code = run.exit_code,
        signal = run.signal,
        error = run.error,
    }
end

api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
        if active(session.run) then
            process.terminate(session.run)
        end
    end,
})

return M

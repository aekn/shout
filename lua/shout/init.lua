local api, fn, uv = vim.api, vim.fn, vim.uv
local buffer = require("shout.buffer")
local job = require("shout.job")
local location = require("shout.location")
local config = require("shout.config")
local recognize = require("shout.recognize")
local window = require("shout.window")

local M = {}

local buffers = {}
local default_buf
local allocating = false
local next_run_id = 0

local function diagnostic(buf, reason)
    local prefix = buf and ("buffer %d: "):format(buf) or ""
    reason = tostring(reason):gsub("[\r\n]+", " ")

    return "shout: " .. prefix .. reason
end

local function message(buf, reason)
    api.nvim_echo({ { diagnostic(buf, reason), "ErrorMsg" } }, true)
end

local function reject(buf, reason)
    api.nvim_echo({ { diagnostic(buf, reason) } }, true, { err = true })
end

local function emit(event, data)
    local buf = data.bufnr
    local ok, err = pcall(api.nvim_exec_autocmds, "User", {
        pattern = event,
        modeline = false,
        data = data,
    })

    if not ok then
        message(buf, event .. ": " .. tostring(err))
    end
end

local function owned_entry(buf, run)
    local entry = buffers[buf]

    if entry and (not run or entry.run == run) and api.nvim_buf_is_loaded(buf) then
        return entry
    end
end

local function dispose_job(buf, handle)
    job.dispose(handle, function(err)
        message(buf, err)
    end)
end

local function release(buf, entry)
    if buffers[buf] ~= entry then
        return
    end

    buffers[buf] = nil

    if default_buf == buf then
        default_buf = nil
    end

    local run = entry.run
    local id = run.id
    entry.run = nil

    if run.job then
        local handle = run.job
        run.job = nil
        dispose_job(buf, handle)
    end

    vim.schedule(function()
        if api.nvim_buf_is_valid(buf) then
            for _, map in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
                if entry.follow_mapping and map.callback == entry.follow_mapping then
                    pcall(vim.keymap.del, "n", "<CR>", { buffer = buf })
                    break
                end
            end

            if api.nvim_buf_is_loaded(buf) then
                buffer.clear(buf)
            end
        end

        emit("ShoutRelease", { bufnr = buf, id = id })
    end)
end

local function attach(buf, entry)
    local attached = api.nvim_buf_attach(buf, false, {
        on_detach = function()
            release(buf, entry)
        end,
        on_lines = function()
            if entry.update ~= "writing" or buffers[buf] ~= entry then
                release(buf, entry)
                return true
            end
        end,
    })

    assert(attached, "cannot attach buffer")
end

local function lookup(buf)
    local entry = owned_entry(buf)

    if entry then
        return entry
    end

    if buffers[buf] then
        release(buf, buffers[buf])
    end

    return nil, "not a Shout buffer"
end

local function readable_run(entry, need_locations)
    local run = entry.run

    if run.phase == "preparing" or run.phase == "finishing" then
        return nil, "run " .. run.phase
    end

    if need_locations and entry.update then
        return nil, "transcript busy"
    end

    return run
end

local function allocate(run)
    local count = 0

    for buf in pairs(buffers) do
        if lookup(buf) then
            count = count + 1
        end
    end

    local limit = config.max_buffers()

    if count >= limit then
        return nil, ("buffer limit reached (%d)"):format(limit)
    end

    if allocating then
        return nil, "allocation in progress"
    end

    allocating = true
    local ok, buf = pcall(api.nvim_create_buf, false, true)
    allocating = false

    if not ok then
        return nil, buf
    end

    if buf <= 0 or not api.nvim_buf_is_loaded(buf) then
        return nil, "buffer released"
    end

    if api.nvim_buf_get_name(buf) ~= ""
        or vim.bo[buf].buflisted
        or vim.bo[buf].filetype ~= ""
        or vim.bo[buf].buftype ~= "nofile"
        or api.nvim_buf_line_count(buf) ~= 1
        or api.nvim_buf_get_lines(buf, 0, 1, true)[1] ~= ""
    then
        return nil, "buffer released"
    end

    local entry = { run = run }
    buffers[buf] = entry

    return buf, entry
end

local function fail(buf, run, err)
    local entry = buffers[buf]

    if entry and entry.run == run then
        release(buf, entry)
    end

    message(buf, err)
end

local function snapshot(buf, run)
    local result = run.result
    local status = run.phase == "finished" and "finished" or job.status(run.job)

    return {
        bufnr = buf,
        id = run.id,
        command = run.command,
        cwd = run.cwd,
        status = status,
        exit_code = result and result.exit_code,
        error = result and result.error,
        elapsed = result and result.elapsed,
        stopped = (result and result.stopped) or status == "stopping",
        truncated = not not (run.trimmed or run.line_truncated),
    }
end

local function finish(buf, entry, result, lines, truncated)
    local run = entry.run
    run.phase = "finishing"
    run.job = nil
    result.elapsed = (uv.hrtime() - run.started) / 1e9

    buffer.append(buf, entry, lines or {}, nil, truncated, result)

    if owned_entry(buf, run) then
        run.recognition = nil
        run.settings = nil
        run.started = nil
        run.result = result
        run.phase = "finished"

        emit("ShoutFinish", snapshot(buf, run))
    end
end

local function launch(buf, run)
    local callbacks = {
        output = function(lines, tail, truncated)
            local entry = owned_entry(buf, run)

            if entry then
                buffer.append(buf, entry, lines, tail, truncated)
            end
        end,
        exit = function(result, lines, truncated, cleanup)
            local entry = owned_entry(buf, run)

            if entry then
                finish(buf, entry, result, lines, truncated)
            end

            if cleanup then
                message(buf, cleanup)
            end
        end,
        error = function(reason)
            fail(buf, run, reason)
        end,
    }

    local settings = run.settings
    local handle, err = job.start(
        run.command, run.cwd, settings.shell, settings.max_line_bytes, callbacks
    )

    if not handle then
        local entry = owned_entry(buf, run)

        if entry then
            local ok, reason = pcall(finish, buf, entry, {
                error = err,
                stopped = false,
            })

            if not ok then
                fail(buf, run, reason)
            end
        end

        return nil, err
    end

    if not owned_entry(buf, run) then
        dispose_job(buf, handle)
        return nil, "buffer released"
    end

    run.job = handle
    run.phase = "running"

    return true
end

local function jump(buf, target, mods)
    local entry, err = lookup(buf)

    if not entry then
        return nil, err
    end

    if entry.jumping then
        return nil, "navigation in progress"
    end

    local run
    run, err = readable_run(entry, true)

    if not run then
        return nil, err
    end

    local id, loc

    if type(target) == "table" then
        id, loc = location.resolve(buf, run.locations, run.id, target.ref)

        if not loc then
            return nil, "location released"
        end
    else
        local current = api.nvim_get_current_buf() == buf
        id, loc = location.find(buf, run.locations, target, current)

        if not loc then
            local reason = target == 0 and "no location"
                or target > 0 and "no next location"
                or "no previous location"

            return nil, reason
        end
    end

    local origin = window.find(buf, true)

    local function check_location()
        if not owned_entry(buf, run) or not location.position(buf, run.locations, id) then
            error("location released", 0)
        end
    end

    entry.jumping = true
    local ok, win = pcall(window.jump, loc, run.source_win, mods, check_location)
    entry.jumping = nil

    if not ok then
        return nil, tostring(win)
    end

    if not owned_entry(buf, run) then
        return nil, "location released"
    end

    local pos = location.select(buf, run.locations, id)

    if not pos then
        return nil, "location released"
    end

    run.source_win = win
    window.sync(buf, origin, pos)

    return true
end

local function prepare(buf, entry, create, mods, hidden)
    local run = entry.run

    if create then
        attach(buf, entry)

        entry.follow_mapping = function()
            if api.nvim_get_current_buf() == buf and buffers[buf] == entry then
                local ok, err = jump(buf, 0)

                if not ok then
                    message(buf, err)
                end
            end
        end

        vim.keymap.set("n", "<CR>", entry.follow_mapping, {
            buffer = buf,
            desc = "Follow source location",
        })

        buffer.initialize(buf, entry, buf == default_buf)
    end

    local function check()
        if not owned_entry(buf, run) then
            error("buffer released", 0)
        end
    end

    check()

    if not hidden then
        local placement = window.placement(mods)

        if create or placement then
            window.show(buf, mods, placement, check)
        end
    end
end

local function run(command, opts, mods)
    assert(command == nil or not command:find("%z"), "shout: invalid command")

    local buf = opts.buf
    local repeat_run = command == nil or not command:find("%S")

    if repeat_run and not buf then
        return nil, opts.default and "no default buffer" or "buffer address required"
    end

    local create = not repeat_run and buf == nil
    local entry, err

    if not create then
        entry, err = lookup(buf)

        if not entry then
            return nil, err
        end
    end

    local previous = entry and entry.run

    if previous and previous.phase ~= "finished" then
        local reason = previous.phase == "running"
            and "job " .. job.status(previous.job)
            or "run " .. previous.phase

        return nil, reason
    end

    local overrides, settings = config.resolve(
        opts, repeat_run and previous.overrides or nil
    )
    local cwd = opts.cwd or (repeat_run and previous.cwd or fn.getcwd())

    next_run_id = next_run_id + 1

    local run = {
        id = next_run_id,
        command = repeat_run and previous.command or command,
        cwd = cwd,
        overrides = overrides,
        settings = settings,
        source_win = window.source() or (previous and previous.source_win),
        phase = "preparing",
        locations = location.new(),
    }

    if settings.builtin_recognizers or #settings.recognizers > 0 then
        run.recognition = recognize.new(cwd)
    end

    if create then
        buf, entry = allocate(run)

        if not buf then
            return nil, entry
        end

        if opts.default then
            default_buf = buf
        end
    else
        entry.run = run
    end

    local ok
    ok, err = pcall(prepare, buf, entry, create, mods, opts.hidden)

    if not ok then
        if owned_entry(buf, run) then
            if create then
                release(buf, entry)
                pcall(api.nvim_buf_delete, buf, { force = true })
            else
                entry.run = previous
            end
        end

        return nil, tostring(err)
    end

    run.started = uv.hrtime()

    local directory_error
    ok, directory_error = pcall(buffer.begin, buf, entry)

    if not ok then
        if entry.run == run then
            release(buf, entry)
        end

        return nil, tostring(directory_error)
    end

    if not owned_entry(buf, run) then
        return nil, "buffer released"
    end

    ok, err = launch(buf, run)

    if not ok then
        if owned_entry(buf, run)
            and run.phase == "finished"
            and run.result.error == err
        then
            return nil, err, buf
        end

        return nil, err
    end

    if directory_error then
        message(buf, directory_error)
    end

    return buf
end

local function show(buf, mods)
    local entry, err = lookup(buf)

    if not entry then
        return nil, err
    end

    if entry.run.phase == "preparing" then
        return nil, "run preparing"
    end

    local ok
    ok, err = pcall(window.show, buf, mods, true, function()
        if owned_entry(buf) ~= entry then
            error("buffer released", 0)
        end
    end)

    if not ok then
        return nil, tostring(err)
    end

    return true
end

local function stop(buf)
    local entry, err = lookup(buf)

    if not entry then
        return nil, err
    end

    local run = entry.run

    if run.phase ~= "running" then
        return nil, "no running job"
    end

    return job.stop(run.job)
end

function M.run(command, opts)
    assert(command == nil or type(command) == "string", "shout: expected command string")

    return run(command, config.run_options(opts))
end

function M.show(buf)
    config.check_buf(buf)
    return show(buf)
end

function M.stop(buf)
    config.check_buf(buf)
    return stop(buf)
end

function M.jump(buf, target)
    config.check_buf(buf)

    assert(
        (
            type(target) == "number"
            and math.abs(target) <= 2147483647
            and target % 1 == 0
        ) or (
            type(target) == "table"
            and type(target.ref) == "string"
        ),
        "shout: expected integer location count or location"
    )

    return jump(buf, target)
end

function M.get_default_buf()
    if default_buf and owned_entry(default_buf) then
        return default_buf
    end

    return nil
end

function M.list_bufs()
    local result = {}

    for buf in pairs(buffers) do
        if owned_entry(buf) then
            result[#result + 1] = buf
        end
    end

    table.sort(result)
    return result
end

local function inspect(buf, need_locations)
    config.check_buf(buf)

    local entry = owned_entry(buf)

    if not entry then
        return nil, "not a Shout buffer"
    end

    return readable_run(entry, need_locations)
end

function M.get_run(buf)
    local run, err = inspect(buf)

    if not run then
        return nil, err
    end

    return snapshot(buf, run)
end

function M.get_locations(buf)
    local run, err = inspect(buf, true)

    if not run then
        return nil, err
    end

    return location.list(buf, run.locations, run.id)
end

function M.command(name, args)
    if args.range > 1 then
        return reject(nil, "expected one buffer address")
    end

    local buf = args.range == 1 and args.line1 or nil
    local mods = args.smods
    local use_default = not buf and not args.bang

    if name ~= "Sh" and name ~= "Sho" and window.placement(mods) then
        return reject(buf, "unexpected placement")
    end

    if args.bang then
        if buf then
            return reject(buf, "unexpected buffer address")
        end

        if not args.args:find("%S") then
            return reject(nil, "command required")
        end
    elseif use_default then
        buf = M.get_default_buf()
    end

    local ok, err, failed_buf

    if name == "Sh" then
        ok, err, failed_buf = run(
            args.args, { buf = buf, default = use_default }, mods
        )
    elseif not buf then
        return reject(nil, "no default buffer")
    elseif name == "Sho" then
        ok, err = show(buf, mods)
    elseif name == "Shn" or name == "Shp" then
        ok, err = jump(buf, name == "Shn" and 1 or -1, mods)
    else
        ok, err = stop(buf)
    end

    if not ok then
        reject(failed_buf or buf, err)
    end
end

M.setup = config.setup

return M

local api = vim.api
local buffer = require("shout.buffer")
local job = require("shout.job")
local location = require("shout.location")
local window = require("shout.window")

local M = {}

local buffers = {}
local config = { max_buffers = 8 }
local allocating = false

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

local function owned_entry(buf, run)
    local entry = buffers[buf]

    if entry and entry.run == run and api.nvim_buf_is_loaded(buf) then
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

    local handle = entry.run and entry.run.job
    entry.run = nil

    if handle then
        dispose_job(buf, handle)
    end

    vim.schedule(function()
        if api.nvim_buf_is_valid(buf) then
            for _, map in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
                if entry.follow_mapping
                    and map.callback == entry.follow_mapping
                then
                    pcall(vim.keymap.del, "n", "<CR>", { buffer = buf })
                    break
                end
            end

            if api.nvim_buf_is_loaded(buf) then
                buffer.clear(buf)
            end
        end
    end)
end

local function attach(buf, entry)
    assert(api.nvim_buf_attach(buf, false, {
        on_detach = function()
            release(buf, entry)
        end,
        on_reload = function()
            release(buf, entry)
            return true
        end,
        on_lines = function()
            if entry.editing ~= "writing" or buffers[buf] ~= entry then
                release(buf, entry)
                return true
            end
        end,
    }), "cannot attach buffer")
end

local function lookup(buf)
    local entry = buffers[buf]

    if entry and not api.nvim_buf_is_loaded(buf) then
        release(buf, entry)
        return nil
    end

    return entry
end

local function resolve(address)
    if not address then
        return nil, "buffer address required"
    end

    local entry = lookup(address)

    if not entry then
        return nil, "not a Shout buffer"
    end

    return entry
end

local function allocate(run)
    local count = 0

    for buf in pairs(buffers) do
        if lookup(buf) then
            count = count + 1
        end
    end

    if count >= config.max_buffers then
        return nil, ("buffer limit reached (%d)"):format(config.max_buffers)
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

local function guarded(buf, run, fn, ...)
    local entry = owned_entry(buf, run)

    if not entry then
        return
    end

    local ok, err = pcall(fn, buf, entry, ...)

    if not ok then
        if entry.run == run then
            release(buf, entry)
        end

        message(buf, err)
    end
end

local function finish(buf, entry, code, err, stopped, lines, truncated)
    local run = entry.run
    run.phase = "finishing"
    run.job = nil

    if lines then
        buffer.append(buf, entry, lines, "", truncated)
    end

    if not owned_entry(buf, run) then
        return
    end

    local elapsed = (vim.uv.hrtime() - run.started) / 1e9
    buffer.finish(buf, entry, code, err, elapsed, stopped)

    if owned_entry(buf, run) then
        location.finish(run.locations)
        run.started = nil
        run.phase = "finished"
    end
end

local function launch(buf, run, shell)
    local handle, err = job.start(
        run.command,
        run.cwd,
        shell,
        function(lines, tail, truncated)
            guarded(buf, run, buffer.append, lines, tail, truncated)
        end,
        function(code, stopped, cleanup, lines, truncated)
            guarded(buf, run, finish, code, nil, stopped, lines, truncated)

            if cleanup then
                message(buf, cleanup)
            end
        end
    )

    if not handle then
        guarded(buf, run, finish, nil, err)
        return nil, err
    end

    if not owned_entry(buf, run) then
        dispose_job(buf, handle)
        return nil, "buffer released"
    end

    if run.phase == "preparing" then
        run.job = handle
        run.phase = "running"
    end

    return true
end

local function prepare(buf, entry, create, mods, placement)
    local run = entry.run

    if create then
        attach(buf, entry)

        entry.follow_mapping = function()
            M.follow(buf)
        end

        vim.keymap.set("n", "<CR>", entry.follow_mapping, {
            buffer = buf,
            desc = "Follow source location",
        })

        buffer.initialize(buf, entry)
    end

    if not owned_entry(buf, run) then
        error("buffer released", 0)
    end

    if create or placement then
        window.show(buf, mods, placement)
    end

    if not owned_entry(buf, run) then
        error("buffer released", 0)
    end
end

local function execute(address, args)
    local fresh = args.args:find("%S") ~= nil
    local placement = window.placement(args.smods)
    local create = fresh and address == nil
    local buf, entry = address, nil

    if not create then
        local reason
        entry, reason = resolve(buf)

        if not entry then
            return nil, reason, buf
        end
    end

    local previous = entry and entry.run

    if previous and previous.phase ~= "finished" then
        local reason = previous.phase == "running"
            and job.status(previous.job)
            or "run " .. previous.phase

        return nil, reason, buf
    end

    local run = {
        command = fresh and args.args or previous.command,
        cwd = fresh and vim.fn.getcwd() or previous.cwd,
        source_win = window.source() or (previous and previous.source_win),
        phase = "preparing",
    }

    run.locations = location.new(run.cwd)

    local shell = config.shell

    if create then
        buf, entry = allocate(run)

        if not buf then
            return nil, entry
        end
    else
        entry.run = run
    end

    local ok, err = pcall(prepare, buf, entry, create, args.smods, placement)

    if not ok then
        if owned_entry(buf, run) then
            if create then
                release(buf, entry)
                pcall(api.nvim_buf_delete, buf, { force = true })
            else
                entry.run = previous
            end
        end

        return nil, tostring(err), buf
    end

    run.started = vim.uv.hrtime()
    ok, err = pcall(buffer.begin, buf, entry)

    if not ok then
        if entry.run == run then
            release(buf, entry)
        end

        return nil, tostring(err), buf
    end

    if not owned_entry(buf, run) then
        return nil, "buffer released", buf
    end

    ok, err = launch(buf, run, shell)

    return ok, err, buf
end

local function navigate(buf, entry, direction, mods)
    local run = entry.run

    if run.phase == "preparing" or run.phase == "finishing" then
        return nil, "run " .. run.phase
    end

    local current = api.nvim_get_current_buf() == buf
    local origin = current and api.nvim_get_current_win() or nil
    local id, item = location.find(buf, run.locations, direction, current)

    if not item then
        return nil, direction == 0 and "no location"
            or direction > 0 and "no next location"
            or "no previous location"
    end

    local ok, win = pcall(window.jump, item, run.source_win, mods)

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

    if origin
        and api.nvim_win_is_valid(origin)
        and api.nvim_win_get_buf(origin) == buf
    then
        api.nvim_win_set_cursor(origin, { pos[1] + 1, pos[2] })
    end

    return true
end

function M.follow(buf)
    if api.nvim_get_current_buf() ~= buf then
        return
    end

    local entry = lookup(buf)

    if not entry then
        return
    end

    local ok, err = navigate(buf, entry, 0)

    if not ok then
        message(buf, err)
    end
end

function M.command(name, args)
    if args.range > 1 then
        return reject(nil, "expected one buffer address")
    end

    local address = args.range == 1 and args.line1 or nil

    if name ~= "Sh" and name ~= "Sho" and window.placement(args.smods) then
        return reject(address, "unexpected placement")
    end

    local ok, err, buf

    if name == "Sh" then
        ok, err, buf = execute(address, args)
    else
        buf = address
        local entry
        entry, err = resolve(buf)

        if entry then
            local run = entry.run

            if name == "Sho" and run.phase == "preparing" then
                err = "run preparing"
            elseif name == "Sho" then
                ok, err = pcall(window.show, buf, args.smods, true)

                if ok and not lookup(buf) then
                    ok, err = false, "buffer released"
                end
            elseif name == "Shn" or name == "Shp" then
                ok, err = navigate(
                    buf,
                    entry,
                    name == "Shn" and 1 or -1,
                    args.smods
                )
            elseif run.phase ~= "running" or not run.job then
                err = "no running job"
            else
                ok, err = job.stop(run.job)
            end
        end
    end

    if not ok then
        reject(buf, err)
    end
end

function M.setup(opts)
    if opts == nil then
        opts = {}
    end

    assert(type(opts) == "table", "shout: expected configuration table")

    for key in pairs(opts) do
        assert(
            key == "max_buffers" or key == "shell",
            "shout: unknown option: " .. tostring(key)
        )
    end

    local limit = opts.max_buffers

    if limit == nil then
        limit = 8
    end

    assert(
        type(limit) == "number"
            and limit >= 1
            and limit < math.huge
            and limit % 1 == 0,
        "shout: invalid max_buffers"
    )

    local shell = opts.shell

    if shell ~= nil then
        assert(
            type(shell) == "table"
                and vim.islist(shell)
                and #shell > 0,
            "shout: invalid shell"
        )

        for _, arg in ipairs(shell) do
            assert(type(arg) == "string", "shout: invalid shell argument")
        end

        assert(shell[1] ~= "", "shout: invalid shell executable")
    end

    config = {
        max_buffers = limit,
        shell = shell and vim.list_slice(shell),
    }
end

return M

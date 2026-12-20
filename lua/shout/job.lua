local api, fn, uv = vim.api, vim.fn, vim.uv
local stream = require("shout.stream")

local M = {}

local active_jobs = {}
local closing = false

local function kill_group(job)
    local pid = job.pid
    job.pid = nil

    if not pid then
        return
    end

    local ok, err, name = uv.kill(-pid, "sigkill")

    if ok or name == "ESRCH" then
        return
    end

    if name == "EPERM" and uv.os_uname().sysname == "Darwin" then
        return
    end

    return err or "cannot kill process group"
end

local function request_stop(job)
    local ok, accepted = pcall(fn.jobstop, job.id)

    if not ok then
        return false, "cannot stop job: " .. tostring(accepted)
    end

    if accepted ~= 1 then
        return false
    end

    job.stopping = true
    return true
end

function M.status(job)
    return job.stopping and "stopping" or "running"
end

function M.stop(job)
    if not active_jobs[job] then
        return nil, "no running job"
    end

    if job.stopping then
        return nil, "job stopping"
    end

    local accepted, err = request_stop(job)

    if not accepted then
        return nil, err or "cannot stop job"
    end

    return true
end

local function cancel(job, force)
    if not active_jobs[job] then
        return
    end

    local accepted, err = true, nil

    if not job.stopping then
        accepted, err = request_stop(job)
    end

    if force or not accepted then
        local cleanup = kill_group(job)
        return err or cleanup
    end
end

function M.dispose(job, on_error)
    if not job.callbacks then
        return
    end

    job.callbacks = nil

    vim.schedule(function()
        local err = cancel(job)

        if err then
            on_error(err)
        end
    end)
end

local function launch_error(value)
    local text = tostring(value):gsub("[\r\n]+", " ")
    local executable = text:match(
        "^Vim:E475: Invalid value for argument cmd: '(.*)' is not executable$"
    )

    return executable and executable .. ": not executable" or text
end

local function deliver(callbacks, handler, ...)
    local ok, err = pcall(handler, callbacks, ...)

    if not ok then
        callbacks.error(err)
    end

    return ok
end

function M.start(command, cwd, shell, limit, callbacks)
    if closing then
        return nil, "editor exiting"
    end

    local cmd = "exec 2>&1\n" .. command

    if shell then
        cmd = vim.list_extend(vim.list_slice(shell), { cmd })
    end

    local job = { callbacks = callbacks }
    local stdout, stderr = stream.new(limit), stream.new(limit)

    local function report_output(callbacks, decoder, data)
        local lines, truncated = stream.feed(decoder, data)
        local tail = stream.preview(stdout)

        callbacks.output(lines, tail ~= "" and tail or stream.preview(stderr), truncated)
    end

    local function receiver(decoder)
        return function(_, data)
            local callbacks = job.callbacks

            if not callbacks or closing or (#data == 1 and data[1] == "") then
                return
            end

            deliver(callbacks, report_output, decoder, data)
        end
    end

    local function report_exit(callbacks, code, cleanup)
        local lines, truncated = {}, nil

        for _, decoder in ipairs({ stderr, stdout }) do
            local line, cut = stream.flush(decoder)

            if line then
                lines[#lines + 1] = line

                if cut then
                    truncated = truncated or {}
                    truncated[#lines] = true
                end
            end
        end

        callbacks.exit(
            { exit_code = code, stopped = job.stopping == true },
            lines, truncated, cleanup
        )
    end

    local function finish(_, code)
        active_jobs[job] = nil

        local callbacks = job.callbacks
        job.callbacks = nil

        local cleanup

        if job.stopping or not callbacks then
            cleanup = kill_group(job)
        end

        job.pid = nil

        if closing then
            return
        end

        local delivered = callbacks and deliver(callbacks, report_exit, code, cleanup)

        if cleanup and not delivered then
            api.nvim_echo({ { "shout: " .. cleanup, "ErrorMsg" } }, true)
        end
    end

    local ok, id = pcall(fn.jobstart, cmd, {
        cwd = cwd,
        stdin = "null",
        on_stdout = receiver(stdout),
        on_stderr = receiver(stderr),
        on_exit = finish,
    })

    if not ok or id <= 0 then
        return nil, ok and "cannot start shell" or launch_error(id)
    end

    job.id = id

    local found, pid = pcall(fn.jobpid, id)

    if found and pid > 0 then
        job.pid = pid
    end

    active_jobs[job] = true
    return job
end

api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
        closing = true

        for job in pairs(active_jobs) do
            local err = cancel(job, true)

            if err then
                api.nvim_echo({ { "shout: " .. err, "ErrorMsg" } }, true)
            end
        end
    end,
})

return M

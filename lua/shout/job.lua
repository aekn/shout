local api, fn, uv = vim.api, vim.fn, vim.uv
local stream = require("shout.stream")

local M = {}

local active = {}
local closing = false

local function kill_group(job)
    local pid = job.pid
    job.pid = nil

    if pid then
        local ok, err, name = uv.kill(-pid, "sigkill")

        if not ok and name ~= "ESRCH" then
            return err or "cannot kill process group"
        end
    end
end

function M.status(job)
    return job and job.stopping and "job stopping" or "job running"
end

function M.stop(job)
    if not job.id then
        return nil, "no running job"
    end

    if job.stopping then
        return nil, "job stopping"
    end

    local ok, accepted = pcall(fn.jobstop, job.id)

    if not ok or accepted ~= 1 then
        return nil, "cannot stop job"
    end

    job.stopping = true
    return true
end

local function cancel(job)
    if not job.id or job.stopping then
        return true
    end

    return M.stop(job)
end

function M.dispose(job, on_error)
    if job.disowned then
        return
    end

    job.disowned = true
    job.output, job.exit = nil, nil

    vim.schedule(function()
        local ok, err = cancel(job)

        if not ok then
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

function M.start(command, cwd, shell, output, exit)
    if closing then
        return nil, "editor exiting"
    end

    local script = "exec 2>&1\n" .. command

    if shell then
        script = vim.list_extend(vim.list_slice(shell), { script })
    end

    local job = { output = output, exit = exit }
    output, exit = nil, nil

    local stdout, stderr = stream.new(), stream.new()

    local function receive(decoder)
        return function(_, data)
            if not job.output or closing or (#data == 1 and data[1] == "") then
                return
            end

            local lines, truncated = stream.feed(decoder, data)
            local tail = stream.preview(stdout)

            job.output(
                lines,
                tail ~= "" and tail or stream.preview(stderr),
                truncated
            )
        end
    end

    local function finish(_, code)
        active[job] = nil
        job.id = nil

        local cleanup = (job.stopping or job.disowned) and kill_group(job)
            or nil
        job.pid = nil

        local notify = job.exit
        job.output, job.exit = nil, nil

        if closing then
            return
        end

        if not notify then
            if cleanup then
                api.nvim_echo({ { "shout: " .. cleanup, "ErrorMsg" } }, true)
            end

            return
        end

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

        notify(code, job.stopping, cleanup, lines, truncated)
    end

    local ok, id = pcall(fn.jobstart, script, {
        cwd = cwd,
        stdin = "null",
        on_stdout = receive(stdout),
        on_stderr = receive(stderr),
        on_exit = finish,
    })

    if not ok or id <= 0 then
        return nil, ok and "cannot start shell" or launch_error(id)
    end

    if not job.exit then
        return job
    end

    job.id = id

    local found, pid = pcall(fn.jobpid, id)

    if found and pid > 0 then
        job.pid = pid
    end

    active[job] = true
    return job
end

api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
        closing = true

        for job in pairs(active) do
            local ok, err = cancel(job)
            local cleanup = kill_group(job)

            if cleanup or not ok then
                api.nvim_echo(
                    { { "shout: " .. (cleanup or err), "ErrorMsg" } },
                    true
                )
            end
        end
    end,
})

return M

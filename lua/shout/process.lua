local M = {}

local function signal(run, name)
    local proc = run.process
    if not proc then
        return
    end

    local ok = vim.uv.kill(-proc.pid, name)
    if not ok then
        pcall(proc.kill, proc, name)
    end
end

local function close(run)
    local proc = run.process
    if proc and proc.close then
        proc:close()
    end
end

function M.start(run, on_data, on_exit)
    local shell = vim.o.shell
    if shell == "" then
        shell = "/bin/sh"
    end

    local script = "exec 2>&1\n" .. run.command

    local ok, proc = pcall(vim.system, { shell, "-c", script }, {
        cwd = run.cwd,
        stdin = "",
        stderr = false,
        detach = true,
        stdout = function(err, data)
            if data then
                on_data(data)
            end
            if err then
                on_data("\n[stdout: " .. err .. "]\n")
            end
        end,
    }, function(result)
        vim.schedule(function()
            on_exit(result)
        end)
    end)

    if not ok then
        return nil, tostring(proc)
    end
    if not proc then
        return nil, "failed to start shell"
    end

    run.process = proc
    return proc
end

function M.stop(run)
    if not run.process then
        return
    end

    signal(run, "sigint")

    vim.defer_fn(function()
        if run.state == "stopping" then
            signal(run, "sigterm")
        end
    end, 1200)

    vim.defer_fn(function()
        if run.state == "stopping" then
            signal(run, "sigkill")
            close(run)
        end
    end, 3500)
end

function M.terminate(run)
    if not run.process then
        return
    end

    signal(run, "sigkill")
    close(run)
end

return M

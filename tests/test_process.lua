local previous_vim = vim
local captured
local timers = {}
local signals = {}
local received = {}
local exited
local closed = 0

local job = {
    pid = 123,
    close = function()
        closed = closed + 1
    end,
    kill = function()
        error("direct kill should not be needed")
    end,
}

vim = {
    o = { shell = "/bin/sh" },
    uv = {
        kill = function(pid, signal)
            assert(pid == -123)
            signals[#signals + 1] = signal
            return true
        end,
    },
    system = function(argv, opts, on_exit)
        captured = { argv = argv, opts = opts, on_exit = on_exit }
        return job
    end,
    schedule = function(fn) fn() end,
    defer_fn = function(fn, delay)
        timers[delay] = fn
    end,
}

local process = dofile("lua/shout/process.lua")
local run = { command = "printf hi", cwd = "/project", state = "running" }
local proc, err = process.start(run, function(data)
    received[#received + 1] = data
end, function(result)
    exited = result
end)
assert(proc == job and not err)
assert(run.process == job)
assert(captured.argv[1] == "/bin/sh" and captured.argv[2] == "-c")
assert(captured.argv[3] == "exec 2>&1\nprintf hi")
assert(captured.opts.cwd == "/project")
assert(captured.opts.detach and captured.opts.stderr == false)
assert(captured.opts.stdin == "")

captured.opts.stdout(nil, "hello")
assert(received[1] == "hello")
captured.on_exit({ code = 0, signal = 0 })
assert(exited.code == 0)

run.state = "stopping"
process.stop(run)
assert(signals[1] == "sigint")
run.state = "finished"
timers[1200]()
timers[3500]()
assert(#signals == 1 and closed == 0)

run.state = "stopping"
process.stop(run)
timers[1200]()
timers[3500]()
assert(signals[2] == "sigint")
assert(signals[3] == "sigterm")
assert(signals[4] == "sigkill")
assert(closed == 1)

process.terminate(run)
assert(signals[5] == "sigkill" and closed == 2)

vim.system = function()
    error("spawn failed")
end
proc, err = process.start({ command = "bad", cwd = "/project" }, function() end,
    function() end)
assert(proc == nil and err:find("spawn failed", 1, true))

vim = previous_vim
print("process lifecycle tests passed")

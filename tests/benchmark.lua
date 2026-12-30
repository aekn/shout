-- make bench [SHOUT_SAMPLES=11] [SHOUT_RUNTIME=/path/to/checkout]

local api, fn, uv = vim.api, vim.fn, vim.uv
local root, dir = fn.getcwd(), fn.tempname()
local runtime = fn.fnamemodify(vim.env.SHOUT_RUNTIME or root, ":p")
local samples = tonumber(vim.env.SHOUT_SAMPLES or "11")
assert(samples and samples >= 3 and samples % 1 == 0, "expected at least 3 samples")
assert(fn.filereadable(runtime .. "/lua/shout/init.lua") == 1, "invalid SHOUT_RUNTIME")
vim.opt.runtimepath:prepend(runtime)
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
local shout = require("shout")

local function median(values)
    table.sort(values)
    local n = #values
    return (values[math.ceil(n / 2)] + values[math.floor(n / 2) + 1]) / 2
end

local function benchmark(name, measure)
    local total, cpu, start, lag = {}, {}, {}, {}
    for _ = 1, 2 do
        collectgarbage("collect")
        measure()
    end
    for i = 1, samples do
        collectgarbage("collect")
        total[i], cpu[i], start[i], lag[i] = measure()
    end

    local ms = median(total)
    for i, value in ipairs(total) do
        total[i] = math.abs(value - ms)
    end
    print(("%-24s %8s %9.2f %7.2f %9.2f %8s"):format(
        name, start[1] and ("%.2f"):format(median(start)) or "-",
        ms, median(total), median(cpu), lag[1] and ("%.2f"):format(median(lag)) or "-"
    ))
end

local function run(command, opts)
    local last, finish, cpu_end
    local gap = 0
    local function tick(now)
        gap = math.max(gap, now - last)
        last = now
    end

    api.nvim_create_autocmd("User", {
        pattern = "ShoutFinish",
        once = true,
        callback = function()
            finish, cpu_end = uv.hrtime(), os.clock()
            tick(finish)
        end,
    })
    local timer = assert(uv.new_timer())
    uv.update_time()
    timer:start(5, 5, vim.schedule_wrap(function()
        if not finish then
            tick(uv.hrtime())
        end
    end))

    local cpu, begin = os.clock(), uv.hrtime()
    last = begin
    local buf = assert(shout.run(command, opts))
    local started = uv.hrtime()
    local ok = vim.wait(60000, function() return finish ~= nil end, 10)
    timer:close()
    assert(ok, "timed out waiting for ShoutFinish")

    local result = assert(shout.get_run(buf))
    assert(result.exit_code == 0 and not result.stopped, result.command)
    return buf, (finish - begin) / 1e6, (cpu_end - cpu) * 1000,
        (started - begin) / 1e6, math.max(0, gap / 1e6 - 5)
end

local function discard(buf)
    api.nvim_buf_delete(buf, { force = true })
    local done = false
    vim.schedule(function() done = true end)
    assert(vim.wait(1000, function() return done end, 1))
end

local function job(name, case)
    local buf
    local views = case.opts and case.opts.hidden and 0 or 1
    benchmark(name, function()
        local command, opts = case.command or "cat input", case.opts
        if buf then
            command, opts = nil, { buf = buf }
        end
        local b, total, cpu, start, lag = run(command, opts)

        local first = api.nvim_buf_get_lines(b, 4, 5, true)[1]
        local trimmed = first == "[earlier output truncated]"
        local lines = api.nvim_buf_line_count(b) - 6 - (trimmed and 1 or 0)
        assert(trimmed == (case.trimmed or false), name .. ": retention")
        assert(lines == case.lines, name .. ": line count")
        if case.last then
            assert(api.nvim_buf_get_lines(b, -4, -3, true)[1] == case.last, name .. ": final line")
        end
        assert(#shout.get_locations(b) == (case.locations or 0), name .. ": locations")
        assert(#fn.win_findbuf(b) == views, name .. ": layout")

        if case.repeat_run then
            buf = b
        else
            discard(b)
        end
        return total, cpu, start, lag
    end)
    if buf then
        discard(buf)
    end
end

local function write(path, count, line)
    local file = assert(io.open(path, "w"))
    for i = 1, count do
        assert(file:write(line(i), "\n"))
    end
    assert(file:close())
end

local function suite()
    vim.cmd.cd(fn.fnameescape(dir))
    print(fn.execute("version"):match("[^\r\n]+"), jit.version, runtime)
    print(("2 warmups + %d samples, medians in ms, lag above 5 ms"):format(samples))
    print(("%-24s %8s %9s %7s %9s %8s"):format("workload", "start", "total", "MAD", "CPU", "lag"))

    job("no output", { command = ":", lines = 0 })

    write("main.c", 40000, function(i) return ("int item_%d;"):format(i) end)
    write("input", 1000, function(i)
        if i % 50 == 1 then
            return ("main.c:%d:5: \27[33mwarning:\27[0m unused variable"):format(i)
        end
        return ("cc -O2 -Wall -c unit%d.c"):format(i)
    end)
    local build = { lines = 1000, locations = 20, last = "cc -O2 -Wall -c unit1000.c" }
    job("build 1k", build)
    build.repeat_run = true
    job("build 1k repeat", build)

    local grep = "LC_ALL=C grep -n 'int item_.*0;' main.c /dev/null"
    job("grep 4k", {
        command = grep, lines = 4000, locations = 4000,
        last = "main.c:40000:int item_40000;",
    })

    local buf = run(grep)
    assert(shout.jump(buf, 1))
    benchmark("100 next + 100 prev", function()
        local cpu, begin = os.clock(), uv.hrtime()
        for _ = 1, 100 do
            assert(shout.jump(buf, 1))
        end
        for _ = 1, 100 do
            assert(shout.jump(buf, -1))
        end
        local elapsed, used = uv.hrtime() - begin, os.clock() - cpu
        assert(api.nvim_win_get_cursor(0)[1] == 10)
        return elapsed / 1e6, used * 1000
    end)
    discard(buf)

    write("input", 100000, function(i)
        return ("processed record %d"):format(i)
    end)
    local log = { lines = 25000, trimmed = true, last = "processed record 100000" }
    job("log 100k", log)
    log.opts = { hidden = true }
    job("log 100k hidden", log)

    write("input", 100000, function(i) return ("\tprocessed record %d"):format(i) end)
    job("tabbed log 100k", { lines = 25000, trimmed = true, last = "\tprocessed record 100000" })

    local function diagnostic(i)
        return ("main.c:%d:5: error: bad token"):format(i)
    end

    write("input", 10000, diagnostic)
    local errors = { lines = 10000, last = diagnostic(10000) }
    errors.opts = { builtin_recognizers = false }
    job("errors 10k / off", errors)
    errors.opts = nil
    assert(uv.fs_rename("main.c", "saved.c"))
    job("errors 10k / missing", errors)
    assert(uv.fs_rename("saved.c", "main.c"))
    errors.locations = 10000
    job("errors 10k", errors)
    errors.repeat_run = true
    job("errors 10k repeat", errors)

    write("input", 40000, diagnostic)
    job("errors 40k / trim", { lines = 25000, locations = 25000, trimmed = true, last = diagnostic(40000) })

    local wide = ("x"):rep(2047)
    write("input", 5120, function() return wide end)
    job("wide 10 MiB", { lines = 4096, trimmed = true, last = wide })

    local progress = {}
    for i = 1, 50000 do
        progress[i] = ("\rprocessed %d"):format(i)
    end
    assert(fn.writefile({ table.concat(progress) }, "input", "b") == 0)
    job("progress 50k", { lines = 1, last = "processed 50000" })
end

assert(fn.mkdir(dir, "p") == 1)
local ok, err = xpcall(suite, debug.traceback)
vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")
assert(ok, err)

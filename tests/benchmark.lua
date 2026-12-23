-- make bench [SHOUT_SAMPLES=5] [SHOUT_RUNTIME=/path/to/checkout]

local api, fn, uv = vim.api, vim.fn, vim.uv
local root = fn.getcwd()
local runtime = fn.fnamemodify(vim.env.SHOUT_RUNTIME or root, ":p")
local samples = tonumber(vim.env.SHOUT_SAMPLES or "5")
assert(samples and samples >= 3 and samples % 1 == 0, "expected at least 3 samples")

vim.opt.runtimepath:prepend(runtime)
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
local shout = require("shout")
local mib = 1024 * 1024
local dir = fn.tempname()
local source = api.nvim_get_current_win()

local function median(values)
    table.sort(values)
    local n = #values
    return (values[math.ceil(n / 2)] + values[math.floor(n / 2) + 1]) / 2
end

local pending, finish, cpu_end
api.nvim_create_autocmd("User", {
    pattern = "ShoutFinish",
    callback = function()
        pending = pending - 1
        if pending == 0 then
            finish, cpu_end = uv.hrtime(), os.clock()
        end
    end,
})

local function measure(case)
    local jobs = case.jobs or 1
    local buffers = {}
    local function launch(buf)
        if buf then
            return assert(shout.run(nil, { buf = buf }))
        end

        return assert(shout.run("cat input", { hidden = case.hidden }))
    end

    local function wait()
        assert(vim.wait(120000, function()
            return pending == 0
        end, 10), case.name .. " timed out")
    end

    if case.repeat_run then
        pending = 1
        buffers[1] = launch()
        wait()
        assert(shout.get_run(buffers[1]).exit_code == 0)
    end

    collectgarbage("collect")
    local heap = collectgarbage("count")
    local rss = uv.resident_set_memory()
    local timer = assert(uv.new_timer())
    local gap, last = 0, nil
    pending = jobs
    timer:start(5, 5, vim.schedule_wrap(function()
        if last and pending > 0 then
            local now = uv.hrtime()
            gap = math.max(gap, now - last)
            last = now
        end
    end))

    local cpu, start = os.clock(), uv.hrtime()
    last = start
    for i = 1, jobs do
        buffers[i] = launch(buffers[i])
        if case.split then
            vim.cmd("vertical sbuffer " .. buffers[i])
        end
    end
    wait()
    gap = math.max(gap, finish - last)
    last = nil
    timer:close()

    collectgarbage("collect")
    local live = (collectgarbage("count") - heap) / 1024
    local resident = (uv.resident_set_memory() - rss) / mib

    api.nvim_set_current_win(source)
    for _, buf in ipairs(buffers) do
        local views = case.hidden and 0 or case.split and 2 or 1
        assert(#fn.win_findbuf(buf) == views, case.name .. " layout")
        local run = assert(shout.get_run(buf))
        assert(run.exit_code == 0 and not run.stopped, case.name)
        local lines = api.nvim_buf_get_lines(buf, 4, -3, true)
        if lines[1] == "[earlier output truncated]" then
            table.remove(lines, 1)
        end
        assert(#lines == (case.lines or 12000), case.name .. " retention")
        assert(lines[#lines] == case.last, case.name .. " final line")
        assert(#shout.get_locations(buf) == (case.locations or 0), case.name .. " locations")
        api.nvim_buf_delete(buf, { force = true })
    end

    local drained = false
    vim.schedule(function() drained = true end)
    assert(vim.wait(1000, function() return drained end, 1))
    return (finish - start) / 1e6, (cpu_end - cpu) * 1000, gap / 1e6, live, resident
end

local function benchmark(case)
    local bytes = assert(uv.fs_stat("input")).size * (case.jobs or 1)
    local wall, cpu, gap, live, rss = {}, {}, {}, {}, {}
    measure(case)
    for i = 1, samples do
        wall[i], cpu[i], gap[i], live[i], rss[i] = measure(case)
    end

    local ms = median(wall)
    for i, value in ipairs(wall) do
        wall[i] = math.abs(value - ms)
    end
    print(("%-22s %9.2f %8.2f %9.2f %8.1f %8.2f %9.3f %8.2f"):format(
        case.name, ms, median(wall), median(cpu), bytes / mib * 1000 / ms,
        median(gap), median(live), median(rss)
    ))
end

local function generate(script)
    fn.system({ "awk", "BEGIN {" .. script .. " > \"input\"}" })
    assert(vim.v.shell_error == 0, script)
end

local function numbered(n, format)
    generate(('for(i=1;i<=%d;i++) printf "%s\\n",i'):format(n, format))
end

local function run()
    vim.cmd.cd(fn.fnameescape(dir))
    assert(fn.writefile({ "source" }, "foo.c") == 0)
    print(fn.execute("version"):match("[^\r\n]+"), jit.version, runtime)
    print(("1 warmup + %d samples | medians | ms | gap at 5 ms | memory deltas in MiB"):format(samples))
    print("workload                    wall      MAD       CPU    MiB/s  max gap       Lua      RSS")

    numbered(100000, "%016d")
    local last = ("%016d"):format(100000)
    benchmark { name = "100k visible", last = last }
    benchmark { name = "100k hidden", last = last, hidden = true }
    benchmark { name = "100k two views", last = last, split = true }
    benchmark { name = "4 x 100k hidden", last = last, hidden = true, jobs = 4 }

    numbered(1000000, "%016d")
    benchmark { name = "1M short", last = ("%016d"):format(1000000) }

    local diag = "foo.c:%06d:1: warning: example"
    local plain = diag:gsub(":", " ")
    local missing = "bar" .. diag:sub(4)
    numbered(100000, plain)
    benchmark { name = "100k plain", last = plain:format(100000) }
    numbered(100000, missing)
    benchmark { name = "100k missing", last = missing:format(100000) }
    numbered(100000, diag)
    benchmark { name = "100k diagnostics", last = diag:format(100000), locations = 12000 }
    benchmark {
        name = "100k rerun", last = diag:format(100000),
        locations = 12000, repeat_run = true,
    }

    local mixed = table.concat({
        "foo.c:%d:1: warning: example",
        "In file included from foo.c:%d:1,",
        "  --> foo.c:%d:1",
        "#0 0x123 in f foo.c:%d:1",
        "make: *** [foo.c:%d: test] Error 1",
    }, "\\n")
    generate(('for(i=1;i<=20000;i++) printf "%s\\n",i,i,i,i,i'):format(mixed))
    benchmark {
        name = "100k mixed", locations = 12000,
        last = "make: *** [foo.c:20000: test] Error 1",
    }

    numbered(100000, [[\033[31m%016d\033[0m]])
    benchmark { name = "100k ANSI", last = last }
    generate([[for(i=0;i<10000;i++) printf "%2048s\n","x"]])
    benchmark {
        name = "10k wide", lines = math.floor(8 * mib / 2049),
        last = (" "):rep(2047) .. "x",
    }
    generate([[for(i=0;i<8192;i++) printf "%4096s",""]])
    local marker = " [line truncated]"
    benchmark {
        name = "32 MiB single line", lines = 1,
        last = (" "):rep(8192 - #marker) .. marker,
    }
    generate([[for(i=1;i<=500000;i++) printf "\r%06d",i]])
    benchmark { name = "500k progress", lines = 1, last = "500000" }
end

assert(fn.mkdir(dir, "p") == 1)
local ok, err = xpcall(run, debug.traceback)
vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")
assert(ok, err)

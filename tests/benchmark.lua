local api, fn, uv = vim.api, vim.fn, vim.uv
local mib = 1024 * 1024
local root = fn.getcwd()
local runtime = fn.fnamemodify(vim.env.SHOUT_RUNTIME or root, ":p")

vim.opt.runtimepath:prepend(runtime)
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
vim.o.splitbelow, vim.o.splitright = true, true

dofile(runtime .. "/plugin/shout.lua")
require("shout")

local ns = api.nvim_create_namespace("shout.locations")
local source = api.nvim_get_current_win()
local dir = fn.tempname()

fn.mkdir(dir, "p")
fn.writefile({ "source" }, dir .. "/foo.c")

local function heap()
    return collectgarbage("count") / 1024
end

local function rss()
    return uv.resident_set_memory() / mib
end

local function numbered(fmt, n, locations)
    return {
        command = ([[awk 'BEGIN {for(i=1;i<=%d;i++) printf "%s\n",i}']])
            :format(n, fmt),
        bytes = n * (#fmt:format(n) + 1),
        lines = math.min(n, 12000),
        locations = locations,
    }
end

local function measure(name, work, layout, jobs, runs)
    jobs, runs = jobs or 1, runs or 1
    local buffers, edits = {}, 0

    local attach = api.nvim_create_autocmd("FileType", {
        pattern = "shout",
        callback = function(event)
            assert(api.nvim_buf_attach(event.buf, false, {
                on_lines = function()
                    edits = edits + 1
                end,
            }))
        end,
    })

    collectgarbage("collect")

    local base_rss, base_heap = rss(), heap()
    local peak_rss, peak_heap = base_rss, base_heap
    local timer = assert(uv.new_timer())
    local active, gap, samples = true, 0, 0
    local cpu, start = os.clock(), uv.hrtime()
    local last = start

    local function sample()
        if not active then
            return
        end

        local now = uv.hrtime()
        gap = math.max(gap, (now - last) / 1e6)
        last, samples = now, samples + 1

        peak_rss = math.max(peak_rss, rss())
        peak_heap = math.max(peak_heap, heap())
    end

    local function wait()
        assert(vim.wait(120000, function()
            for _, buf in ipairs(buffers) do
                local footer = api.nvim_buf_get_lines(buf, -2, -1, true)[1]
                assert(
                    not footer:match("^Failed:") and not footer:match("^Stopped:"),
                    footer
                )

                if not footer:match("^Finished:") or vim.bo[buf].modifiable then
                    return false
                end
            end

            return true
        end, 5), "benchmark timeout: " .. name)
    end

    timer:start(5, 5, vim.schedule_wrap(sample))

    local ok, err = xpcall(function()
        for _ = 1, jobs do
            api.nvim_set_current_win(source)
            vim.cmd("vert Sh " .. work.command)

            local buf = api.nvim_get_current_buf()
            assert(vim.bo[buf].filetype == "shout")
            buffers[#buffers + 1] = buf

            if layout == "hidden" then
                api.nvim_win_close(0, false)
            elseif layout == "two views" then
                vim.cmd("vert " .. buf .. "Sho")
            end
        end

        wait()

        for _ = 2, runs do
            for _, buf in ipairs(buffers) do
                vim.cmd(buf .. "Sh")
            end

            wait()
        end

        sample()
    end, debug.traceback)

    local elapsed, cpu_ms =
        (uv.hrtime() - start) / 1e9, (os.clock() - cpu) * 1000

    active = false
    timer:stop()
    timer:close()
    api.nvim_del_autocmd(attach)
    assert(ok, err)

    collectgarbage("collect")

    local live_heap = heap() - base_heap
    local retained, bytes, locations = 0, 0, 0

    for _, buf in ipairs(buffers) do
        local first = api.nvim_buf_get_lines(buf, 4, 5, true)[1]
            == "[earlier output truncated]" and 5 or 4
        local last_row = api.nvim_buf_line_count(buf) - 2
        local n = last_row - first
        local size = api.nvim_buf_get_offset(buf, last_row)
            - api.nvim_buf_get_offset(buf, first)
        local marks = #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})

        assert(n == work.lines and size <= 8 * mib, name)
        assert(marks == (work.locations and n or 0), name)

        if work.last then
            assert(
                api.nvim_buf_get_lines(buf, last_row - 1, last_row, true)[1]
                    == work.last,
                name
            )
        end

        retained, bytes, locations = retained + n, bytes + size, locations + marks
        vim.cmd(buf .. "bw!")
    end

    local drained = false
    vim.schedule(function()
        drained = true
    end)
    assert(vim.wait(1000, function()
        return drained
    end, 1))

    if name == "warmup" then
        return
    end

    print((
        "%-23s %8.1f %8.1f %8.1f %7.1f %7d %6d %7d %8.2f %7d %8.2f %8.2f %8.2f"
    ):format(
        name, elapsed * 1000, cpu_ms, work.bytes * jobs * runs / mib / elapsed,
        gap, samples, edits, retained, bytes / mib, locations,
        peak_rss - base_rss, peak_heap - base_heap, live_heap
    ))
end

local ok, err = xpcall(function()
    vim.cmd.cd(fn.fnameescape(dir))

    print("Neovim " .. tostring(vim.version()) .. " | " .. runtime)
    print((
        "%-23s %8s %8s %8s %7s %7s %6s %7s %8s %7s %8s %8s %8s"
    ):format(
        "workload", "wall ms", "CPU ms", "MiB/s", "gap ms", "samples",
        "edits", "lines", "out MiB", "locs", "RSS+MiB", "heap+MiB", "live+MiB"
    ))

    local short = numbered("%016d", 100000)
    local diag = "foo.c:%06d:1: warning: example"
    local valid = numbered(diag, 100000, true)

    measure("warmup", short)

    measure("100k visible", short)
    measure("100k hidden", short, "hidden")
    measure("100k two views", short, "two views")
    measure("1M short", numbered("%016d", 1000000))

    measure("100k plain", numbered((diag:gsub(":", " ")), 100000))
    measure("100k missing file", numbered("bar" .. diag:sub(4), 100000))
    measure("100k diagnostics", valid)

    measure("100k ANSI", {
        command = [[awk 'BEGIN {for(i=1;i<=100000;i++) printf "\033[31m%016d\033[0m\n",i}']],
        bytes = 100000 * 26,
        lines = 12000,
    })

    measure("10k wide (2 KiB)", {
        command = [[awk 'BEGIN {for(i=0;i<2048;i++) s=s "x"; ]]
            .. [[for(i=0;i<10000;i++) print s}']],
        bytes = 10000 * 2049,
        lines = math.floor(8 * mib / 2049),
    })

    measure("32 MiB single line", {
        command = [[awk 'BEGIN {for(i=0;i<4096;i++) s=s "x"; ]]
            .. [[for(i=0;i<8192;i++) printf "%s",s}']],
        bytes = 32 * mib,
        lines = 1,
        last = string.rep("x", 8192 - #" [line truncated]") .. " [line truncated]",
    })

    measure("500k progress", {
        command = [[awk 'BEGIN {for(i=1;i<=500000;i++) printf "\r%06d",i; print ""}']],
        bytes = 500000 * 7 + 1,
        lines = 1,
        last = "500000",
    })

    measure("4 concurrent jobs", short, "hidden", 4)
    measure("5 diagnostic reruns", valid, "hidden", 1, 5)
end, debug.traceback)

vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")
assert(ok, err)

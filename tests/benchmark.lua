local api, fn, uv = vim.api, vim.fn, vim.uv

local runtime = vim.env.SHOUT_RUNTIME or fn.getcwd()

vim.opt.runtimepath:prepend(fn.fnamemodify(runtime, ":p"))
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
vim.o.splitbelow, vim.o.splitright = true, true

dofile(runtime .. "/plugin/shout.lua")

local root, dir = fn.getcwd(), fn.tempname()

fn.mkdir(dir, "p")
fn.writefile({ "source" }, dir .. "/foo.c")

local source = api.nvim_get_current_win()

local function rss()
    return uv.resident_set_memory() / (1024 * 1024)
end

local function measure(name, commands, layout)
    collectgarbage("collect")

    local initial_rss = rss()
    local peak_rss, peak_lua = initial_rss, collectgarbage("count")
    local start = uv.hrtime()
    local last, max_gap, ticks = start, 0, 0
    local active = true
    local timer = assert(uv.new_timer())

    local function sample()
        if not active then
            return
        end

        local now = uv.hrtime()

        max_gap = math.max(max_gap, (now - last) / 1e6)
        last, ticks = now, ticks + 1
        peak_rss = math.max(peak_rss, rss())
        peak_lua = math.max(peak_lua, collectgarbage("count"))
    end

    timer:start(10, 10, vim.schedule_wrap(sample))

    local buffers, edits = {}, 0

    local ok, err = xpcall(function()
        for _, command in ipairs(commands) do
            api.nvim_set_current_win(source)
            vim.cmd("vert Sh " .. command)

            local buf = api.nvim_get_current_buf()
            assert(vim.bo[buf].filetype == "shout")

            buffers[#buffers + 1] = buf

            api.nvim_buf_attach(buf, false, {
                on_lines = function()
                    edits = edits + 1
                end,
            })

            if layout == "hidden" then
                api.nvim_win_close(0, false)
            elseif layout == "multiple" then
                vim.cmd("vert " .. buf .. "Sho")
            end
        end

        assert(vim.wait(120000, function()
            for _, buf in ipairs(buffers) do
                local footer = api.nvim_buf_get_lines(buf, -2, -1, true)[1]

                if not footer:match("^Finished:") then
                    assert(not footer:match("^Failed:"), footer)
                    return false
                end
            end

            return true
        end, 10), "benchmark timeout: " .. name)

        sample()
    end, debug.traceback)

    active = false
    timer:stop()
    timer:close()

    local elapsed = (uv.hrtime() - start) / 1e9
    local retained = 0

    for _, buf in ipairs(buffers) do
        local notice = api.nvim_buf_get_lines(buf, 4, 5, false)[1]
            == "[earlier output truncated]"

        retained = retained + api.nvim_buf_line_count(buf) - 6
            - (notice and 1 or 0)

        vim.cmd(tostring(buf) .. "bw!")
    end

    assert(ok, err)

    print(("%-24s %7.3fs %7d edits %6d lines %7.1fms gap %7.1f MiB RSS delta %7.1f MiB Lua heap (%d samples)")
        :format(
            name,
            elapsed,
            edits,
            retained,
            max_gap,
            peak_rss - initial_rss,
            peak_lua / 1024,
            ticks
        ))
end

local ok, err = xpcall(function()
    vim.cmd.cd(fn.fnameescape(dir))

    print("Neovim " .. tostring(vim.version()) .. " | " .. runtime)
    print("Wall time; observed buffer edits; retained body lines; sampled event-loop gap and memory (not exact peaks).")

    local short = [[awk 'BEGIN {for(i=1;i<=100000;i++) print i}']]

    measure("100k short, visible", { short })
    measure("100k short, hidden", { short }, "hidden")
    measure("100k short, two views", { short }, "multiple")

    measure("1M short", {
        [[awk 'BEGIN {for(i=1;i<=1000000;i++) print i}']],
    })

    measure("20k diagnostics", {
        [[awk 'BEGIN {for(i=1;i<=20000;i++) print "foo.c:1:1: warning: example"}']],
    })

    measure("wide lines", {
        [[awk 'BEGIN {for(j=1;j<=2048;j++) s=s "x"; for(i=1;i<=10000;i++) print s}']],
    })

    measure("progress updates", {
        [[awk 'BEGIN {for(i=1;i<=50000;i++) printf "\r%d",i; print ""}']],
    })

    measure("two concurrent jobs", { short, short }, "hidden")
end, debug.traceback)

vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")

assert(ok, err)

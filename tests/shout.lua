local api, fn = vim.api, vim.fn
vim.opt.runtimepath:prepend(fn.getcwd())
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
dofile("plugin/shout.lua")
local shout = require("shout")

local function equal(actual, expected)
    if not vim.deep_equal(actual, expected) then
        error("expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual), 2)
    end
end

local function rejected(command, reason)
    vim.v.errmsg = ""
    local ok, err = pcall(vim.cmd, command)
    local message = ok and vim.v.errmsg or tostring(err)
    assert(message:find(reason, 1, true), message)
end

local function finished(buf)
    local run
    assert(vim.wait(5000, function()
        run = shout.get_run(buf)
        return run and run.status == "finished"
    end, 5), "timeout waiting for buffer " .. buf)
    return run
end

local function body(buf)
    return api.nvim_buf_get_lines(buf, 4, -3, true)
end

local function test(name, check)
    local dir = fn.tempname()
    assert(fn.mkdir(dir) == 1)
    vim.cmd.tabnew()
    vim.cmd.tcd(fn.fnameescape(dir))
    local ok, err = xpcall(check, debug.traceback)

    for _, buf in ipairs(shout.list_bufs()) do
        api.nvim_buf_delete(buf, { force = true })
    end
    vim.cmd("tabclose!")
    shout.setup()
    fn.delete(dir, "rf")
    assert(ok, name .. "\n" .. tostring(err))
    print("PASS " .. name)
end

test("split escape sequences and UTF-8 survive progress updates", function()
    local stream = require("shout.stream")
    local s = stream.new(24)
    stream.feed(s, { ("x"):rep(40) .. "\r\27[" })
    stream.feed(s, { "32m\207" })
    equal(stream.preview(s), "")
    local lines = stream.feed(s, { "\128\27[0m", "123456π" .. ("z"):rep(20), "" })
    equal(lines, { "π", "123456 [line truncated]" })
end)

test("repeat keeps the original cwd and the current layout", function()
    local source = api.nvim_get_current_win()
    fn.writefile({ "first" }, "data")
    vim.cmd("Sh cat data | tr a-z A-Z")
    local buf = assert(shout.get_default_buf())
    finished(buf)
    equal(api.nvim_get_current_win(), source)
    equal(body(buf), { "FIRST" })

    fn.writefile({ "second" }, "data")
    fn.mkdir("other")
    vim.cmd.lcd("other")
    vim.cmd("Sh")
    finished(buf)
    equal(body(buf), { "SECOND" })
    fn.writefile({ "third" }, "../data")
    vim.cmd(buf .. "Sh")
    finished(buf)
    equal(body(buf), { "THIRD" })
    equal(#fn.win_findbuf(buf), 1)
    equal(api.nvim_get_current_win(), source)
    vim.cmd("vertical " .. buf .. "Sho")
    equal(api.nvim_get_current_buf(), buf)
    equal(#fn.win_findbuf(buf), 2)
end)

test("default, addressed and independent runs select their own output", function()
    vim.cmd("Sh! printf independent")
    local other = shout.list_bufs()[1]
    finished(other)
    equal(shout.get_default_buf(), nil)
    local lua_buf = assert(shout.run("printf lua", { hidden = true }))
    finished(lua_buf)
    equal(shout.get_default_buf(), nil)

    vim.cmd("Sh printf default")
    local buf = assert(shout.get_default_buf())
    finished(buf)

    vim.cmd(other .. "Sho")
    vim.cmd("Sh printf updated")
    finished(buf)
    equal(body(buf), { "updated" })
    equal(body(other), { "independent" })
    equal(body(lua_buf), { "lua" })

    vim.cmd(".Sh printf addressed")
    finished(other)
    equal(body(other), { "addressed" })
    equal(body(buf), { "updated" })
    equal(shout.get_default_buf(), buf)
    vim.cmd("Sho")
    equal(api.nvim_get_current_buf(), buf)
    equal(#shout.list_bufs(), 3)
end)

test("closing output preserves the default until its buffer is released", function()
    vim.cmd("Sh printf first")
    local buf = assert(shout.get_default_buf())
    finished(buf)
    local other = assert(shout.run("true", { hidden = true }))
    finished(other)

    api.nvim_win_close(fn.win_findbuf(buf)[1], false)
    vim.cmd("Sh printf second")
    finished(buf)
    equal(body(buf), { "second" })
    equal(fn.win_findbuf(buf), {})

    vim.cmd(buf .. "bdelete")
    equal(shout.get_default_buf(), nil)
    equal(shout.list_bufs(), { other })
    api.nvim_buf_delete(buf, { force = true })
    rejected("Sh", "no default buffer")
    vim.cmd("Sh true")
    local replacement = assert(shout.get_default_buf())
    assert(replacement ~= buf and replacement ~= other)
    finished(replacement)
end)

test("independent execution requires a command and no address", function()
    vim.cmd("Sh true")
    local buf = assert(shout.get_default_buf())
    finished(buf)
    rejected("Sh!", "command required")
    rejected(buf .. "Sh! true", "unexpected buffer address")
    equal(shout.list_bufs(), { buf })
end)

test("shell completion works for default and independent runs", function()
    fn.writefile({}, "shout-completion-target")
    local matches = fn.getcompletion("Sh cat shout-completion-t", "cmdline")
    assert(vim.tbl_contains(matches, "shout-completion-target"))
    equal(fn.getcompletion("Sh! cat shout-completion-t", "cmdline"), matches)
end)

test("finish observers can read the last location and immediately rerun", function()
    fn.writefile({ "text" }, "src")
    local seen, locs, next_buf
    api.nvim_create_autocmd("User", {
        pattern = "ShoutFinish",
        once = true,
        callback = function(ev)
            seen = ev.data
            locs = shout.get_locations(seen.bufnr)
            next_buf = shout.run("printf replaced", { buf = seen.bufnr })
        end,
    })
    local buf = assert(shout.run("printf 'src:1:' >&2; exit 7", { hidden = true }))
    local run = finished(buf)
    equal(seen.exit_code, 7)
    equal(locs[1].lnum, 1)
    equal(next_buf, buf)
    assert(run.id ~= seen.id and run.exit_code == 0)
    equal(body(buf), { "replaced" })
    assert(not shout.jump(buf, locs[1]))
    equal(fn.win_findbuf(buf), {})
end)

test("a failed launch leaves a reusable transcript", function()
    shout.setup({ shell = { "/nonexistent/shout-shell" } })
    local buf, err, failed = shout.run("printf ok")
    assert(not buf and err and failed)
    equal(shout.get_run(failed).error, err)
    shout.setup()
    assert(shout.run(nil, { buf = failed }))
    finished(failed)
    equal(body(failed), { "ok" })
end)

test("stopping the default job leaves independent jobs running", function()
    vim.cmd("Sh exec sleep 15")
    local a = assert(shout.get_default_buf())
    vim.cmd("Sh! exec sleep 15")
    local b = shout.list_bufs()[2]
    rejected("Sh true", "job running")
    vim.cmd("Shh")
    assert(finished(a).stopped)
    equal(shout.get_run(b).status, "running")
    assert(shout.stop(b))
    assert(finished(b).stopped)
end)

test("editing live output releases ownership and preserves the edit", function()
    vim.cmd([[Sh printf "%s" "$$"; exec sleep 15]])
    local buf = assert(shout.get_default_buf())
    local pid
    assert(vim.wait(5000, function()
        pid = tonumber(api.nvim_buf_get_lines(buf, -2, -1, true)[1])
        return pid ~= nil
    end, 5))
    local released
    api.nvim_create_autocmd("User", {
        pattern = "ShoutRelease",
        callback = function(ev)
            if ev.data.bufnr == buf then
                released = ev.data.id
                return true
            end
        end,
    })
    local id = shout.get_run(buf).id
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, true, { "mine" })
    assert(vim.wait(5000, function() return released == id end, 5))
    assert(vim.wait(5000, function()
        local _, _, reason = vim.uv.kill(pid, 0)
        return reason == "ESRCH"
    end, 10), "released job still alive")
    assert(not shout.get_run(buf))
    equal(shout.get_default_buf(), nil)
    equal(api.nvim_buf_get_lines(buf, 0, -1, true), { "mine" })
    api.nvim_buf_delete(buf, { force = true })
end)

test("byte trimming keeps directory context and skips clipped locations", function()
    fn.mkdir("lib")
    fn.writefile({ "a", "b" }, "lib/src")
    local buf = assert(shout.run([[
        echo "make: Entering directory 'lib'"
        printf 'src:1: long long long long long long\nsrc:2:'
    ]], {
        max_bytes = 40, max_line_bytes = 32,
    }))
    assert(finished(buf).truncated)
    equal(body(buf), {
        "[earlier output truncated]", "src:1: long lon [line truncated]", "src:2:",
    })
    local locs = shout.get_locations(buf)
    equal(#locs, 1)
    equal(locs[1].filename, fn.getcwd() .. "/lib/src")
    equal(locs[1].lnum, 2)
end)

test("trimming invalidates only discarded references and preserves readers", function()
    fn.writefile({ "one", "two", "three" }, "src")
    local buf = assert(shout.run([[
        printf 'src:1:\nsrc:2:\n'
        while [ ! -f continue ]; do sleep 0.05; done
        printf 'src:3:\n'
    ]], { max_lines = 2 }))
    local old
    assert(vim.wait(5000, function()
        old = shout.get_locations(buf)
        return old and #old == 2
    end, 5), "missing initial locations")

    local reader = fn.win_findbuf(buf)[1]
    api.nvim_win_set_cursor(reader, { old[2].output_lnum, 0 })
    vim.cmd("vertical " .. buf .. "Sho")
    local follower = api.nvim_get_current_win()
    vim.cmd("normal! G")
    fn.writefile({}, "continue")
    finished(buf)

    equal(api.nvim_win_get_cursor(follower)[1], api.nvim_buf_line_count(buf))
    local row = api.nvim_win_get_cursor(reader)[1]
    equal(api.nvim_buf_get_lines(buf, row - 1, row, true), { "src:2:" })
    assert(not shout.jump(buf, old[1]))
    assert(shout.jump(buf, old[2]))
    equal(api.nvim_win_get_cursor(0)[1], 2)
end)

test("built-in formats identify source locations", function()
    local cwd = fn.getcwd()
    local cases = {
        { "main.c:12:", "main.c", 12 },
        { "main.c:12:5: error: example", "main.c", 12, 5 },
        { "main.c(12): error: example", "main.c", 12 },
        { "main.c(12, 5): error: example", "main.c", 12, 5 },
        { "In file included from main.c:12:5,", "main.c", 12, 5 },
        { "    from main.c:12:", "main.c", 12 },
        { "main.go:12", "main.go", 12 },
        { "main.go:12:5", "main.go", 12, 5 },
        { "\t" .. cwd .. "/main.go:12 +0x38", "main.go", 12 },
        { "0x0004 00004 (main.go:12) RET", "main.go", 12 },
        { '  File "main.py", line 12, in main', "main.py", 12 },
        { '  | File "main.py", line 12', "main.py", 12 },
        { "main.py:12:5 - error: example", "main.py", 12, 5 },
        { "  --> main.rs:12:5", "main.rs", 12, 5 },
        { "  ::: main.rs:12:5", "main.rs", 12, 5 },
        { "  at main.rs:12:5", "main.rs", 12, 5 },
        { "thread 'main' panicked at main.rs:12:5:", "main.rs", 12, 5 },
        { "thread 'main' (123) panicked at main.rs:12:5:", "main.rs", 12, 5 },
        { "make: *** [Makefile:12: test] Error 1", "Makefile", 12 },
        { "gmake[1]: *** [Makefile:12: test] Error 1", "Makefile", 12 },
        { "#0 0x123 in f(int, int) " .. cwd .. "/source file.cpp:12:5",
          "source file.cpp", 12, 5 },
        { "#0 main main.c:12 (exe+0x123)", "main.c", 12 },
        { "CMake Error at CMakeLists.txt:12 (project):", "CMakeLists.txt", 12 },
        { "  CMakeLists.txt:12 (include)", "CMakeLists.txt", 12 },
        { "build.sh: line 12: command not found", "build.sh", 12 },
    }
    local lines = {}
    for _, case in ipairs(cases) do
        lines[#lines + 1] = case[1]
        fn.writefile({ "source" }, case[2])
    end
    fn.writefile({}, "main.rs:13")
    vim.list_extend(lines, {
        "--> main.rs:13:5", "main.c:0:5:", "missing.c:12:5:",
        "make: *** No rule to make target all",
    })
    fn.writefile(lines, "output")
    local buf = assert(shout.run("cat output", { hidden = true }))
    finished(buf)
    local locs = shout.get_locations(buf)
    equal(#locs, #cases)
    for i, case in ipairs(cases) do
        local loc = locs[i]
        equal({ loc.filename, loc.lnum, loc.col },
            { cwd .. "/" .. case[2], case[3], case[4] or 1 })
    end
end)

test("ambiguous paths are skipped and jumps preserve unsaved edits", function()
    fn.writefile({ "a", "πb" }, "src")
    fn.writefile({ "other" }, "src:1")
    local hidden = vim.o.hidden
    vim.o.hidden = false
    api.nvim_buf_set_lines(0, 0, -1, true, { "unsaved" })
    local source = api.nvim_get_current_buf()
    vim.cmd([[Sh printf 'src:1:2: ambiguous\nsrc:2:3:%400snext\nsrc:2:1:' ' ']])
    local buf = assert(shout.get_default_buf())
    finished(buf)
    local locs = shout.get_locations(buf)
    equal(#locs, 2)
    vim.cmd("Shn")
    equal(api.nvim_win_get_cursor(0), { 2, 2 })
    vim.cmd("Shn")
    equal(api.nvim_win_get_cursor(0), { 2, 0 })
    vim.cmd("Shp")
    equal(api.nvim_win_get_cursor(0), { 2, 2 })
    equal(api.nvim_win_get_cursor(fn.win_findbuf(buf)[1])[1], locs[1].output_lnum)
    equal(api.nvim_buf_get_lines(source, 0, -1, true), { "unsaved" })
    vim.o.hidden = hidden
end)

test("custom locations participate in ambiguity and survive repeats", function()
    fn.writefile({ "a", "b" }, "src")
    local function parse(text)
        return { { filename = "src", lnum = 2, start_col = 0, end_col = #text } }
    end
    local buf = assert(shout.run([[printf 'src:1:\ncustom']], {
        recognizers = { parse },
    }))
    finished(buf)
    local locs = shout.get_locations(buf)
    equal(#locs, 1)
    equal(locs[1].lnum, 2)
    assert(shout.run(nil, { buf = buf }))
    finished(buf)
    assert(not shout.jump(buf, locs[1]))
    assert(shout.jump(buf, shout.get_locations(buf)[1]))
    equal(api.nvim_win_get_cursor(0)[1], 2)
end)

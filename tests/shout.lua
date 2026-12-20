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

test("addressed repeat keeps the original cwd and the current layout", function()
    local source = api.nvim_get_current_win()
    fn.writefile({ "first" }, "data")
    vim.cmd("Sh cat data | tr a-z A-Z")
    local buf = shout.list_bufs()[1]
    finished(buf)
    equal(api.nvim_get_current_win(), source)
    equal(body(buf), { "FIRST" })

    fn.writefile({ "second" }, "data")
    fn.mkdir("other")
    vim.cmd.lcd("other")
    vim.cmd(buf .. "Sh")
    finished(buf)
    equal(body(buf), { "SECOND" })
    equal(#fn.win_findbuf(buf), 1)
    equal(api.nvim_get_current_win(), source)
    vim.cmd("vertical " .. buf .. "Sho")
    equal(api.nvim_get_current_buf(), buf)
    equal(#fn.win_findbuf(buf), 2)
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

test("stopping one job leaves the other running", function()
    local a = assert(shout.run("exec sleep 15", { hidden = true }))
    local b = assert(shout.run("exec sleep 15", { hidden = true }))
    assert(not shout.run("true", { buf = a }))
    vim.cmd(a .. "Shh")
    assert(finished(a).stopped)
    equal(shout.get_run(b).status, "running")
    assert(shout.stop(b))
    assert(finished(b).stopped)
end)

test("editing live output releases ownership and preserves the edit", function()
    local buf = assert(shout.run([[printf "%s" "$$"; exec sleep 15]]))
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

test("ambiguous paths are skipped and jumps preserve unsaved edits", function()
    fn.writefile({ "a", "πb" }, "src")
    fn.writefile({ "other" }, "src:1")
    local hidden = vim.o.hidden
    vim.o.hidden = false
    api.nvim_buf_set_lines(0, 0, -1, true, { "unsaved" })
    local source = api.nvim_get_current_buf()
    local buf = assert(shout.run([[printf 'src:1:2: ambiguous\nsrc:2:3:%400snext' ' ']]))
    finished(buf)
    local locs = shout.get_locations(buf)
    equal(#locs, 1)
    vim.cmd(buf .. "Shn")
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

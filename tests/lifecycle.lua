local api, fn, uv = vim.api, vim.fn, vim.uv
local root = fn.getcwd()

vim.opt.runtimepath:prepend(root)
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"

dofile("plugin/shout.lua")

local helpers = dofile("tests/helpers.lua")
local text = helpers.text
local wait_for = helpers.wait_for

local resistant =
    [[sh -c 'trap "" TERM; printf "child %s\n" "$$"; while :; do sleep 1; done' & wait]]

local function command(buf, name)
    vim.cmd(tostring(buf) .. name)
end

local function start()
    vim.cmd("vert Sh " .. resistant)

    local buf = api.nvim_get_current_buf()
    wait_for(buf, "\nchild %d+\n")

    return buf, assert(tonumber(text(buf):match("\nchild (%d+)\n")))
end

local function dead(pid)
    if not uv.kill(pid, 0) then
        return true
    end

    local stat = fn.system({ "ps", "-o", "stat=", "-p", tostring(pid) })
    return vim.v.shell_error ~= 0 or stat:match("^%s*Z") ~= nil
end

if vim.env.SHOUT_TEST_SHUTDOWN then
    local buf, pid = start()
    local _, other = start()

    fn.writefile(
        { tostring(pid), tostring(other) },
        vim.env.SHOUT_TEST_SHUTDOWN
    )

    command(buf, "bw")
    vim.cmd("qa!")
    return
end

local children = {}
local pidfile = fn.tempname()

local function track()
    local buf, pid = start()
    children[#children + 1] = pid
    return buf, pid
end

local function test()
    local a, child = track()
    local b, other = track()

    command(a, "Shh")
    helpers.wait_footer(a, "Stopped:")
    assert(text(a):find("\nchild " .. child .. "\n", 1, true))

    assert(vim.wait(5000, function()
        return dead(child)
    end, 50), "TERM-resistant child survived cancellation: " .. child)
    assert(not dead(other), "cancellation affected an unrelated job")

    command(a, "Sh printf recovered")
    helpers.wait_footer(a, "Finished:")
    assert(text(a):find("recovered", 1, true))

    api.nvim_win_close(fn.win_findbuf(b)[1], false)
    assert(#fn.win_findbuf(b) == 0)

    command(b, "bw")
    assert(vim.wait(5000, function()
        return dead(other)
    end, 50), "TERM-resistant child survived buffer disposal: " .. other)

    command(a, "bw")

    print("PASS descendant cleanup, job isolation, rerun, hidden buffer disposal")

    local result = vim.system({
        vim.v.progpath,
        "--headless",
        "-u", "NONE",
        "-i", "NONE",
        "-l", root .. "/tests/lifecycle.lua",
    }, {
        cwd = root,
        env = { SHOUT_TEST_SHUTDOWN = pidfile },
        text = true,
    }):wait(10000)

    local pids = fn.filereadable(pidfile) == 1 and fn.readfile(pidfile) or {}

    for _, value in ipairs(pids) do
        children[#children + 1] = assert(tonumber(value))
    end

    assert(
        result.code == 0 and #pids == 2,
        (result.stderr or "") .. (result.stdout or "")
    )

    for _, value in ipairs(pids) do
        local pid = tonumber(value)
        assert(vim.wait(5000, function()
            return dead(pid)
        end, 50), "TERM-resistant child survived editor shutdown: " .. pid)
    end

    print("PASS shutdown cleanup, pending buffer disposal")

    local reject = helpers.reject
    local repurposed

    api.nvim_create_autocmd("FileType", {
        pattern = "shout",
        once = true,
        callback = function(event)
            repurposed = event.buf
            vim.bo[event.buf].modifiable = true
            api.nvim_buf_set_lines(event.buf, 0, -1, false, { "user text" })
            vim.keymap.set("n", "<CR>", "<Nop>", {
                buffer = event.buf,
                desc = "user mapping",
            })
        end,
    })

    reject("Sh printf unwanted", "buffer released")
    reject(repurposed .. "Sho", "not a Shout buffer")

    local cleaned = false
    vim.schedule(function()
        cleaned = true
    end)
    assert(vim.wait(1000, function()
        return cleaned
    end))

    assert(text(repurposed) == "user text")

    local maps = api.nvim_buf_get_keymap(repurposed, "n")
    assert(vim.tbl_contains(vim.tbl_map(function(map)
        return map.desc or ""
    end, maps), "user mapping"))

    command(repurposed, "bw!")

    print("PASS FileType invalidation, content and mapping preservation")

    local created
    api.nvim_create_autocmd("BufNew", {
        once = true,
        callback = function(event)
            created = event.buf
            vim.bo[created].modifiable = true
            api.nvim_buf_set_lines(created, 0, -1, false, { "user content" })
        end,
    })

    reject("Sh true", "buffer released")
    assert(created and text(created) == "user content")
    reject(created .. "Sho", "not a Shout buffer")
    command(created, "bw!")

    print("PASS BufNew invalidation, content preservation")

    local buf, pid = track()
    reject(buf .. "Sh true", "job running")

    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, { "user content" })

    reject(buf .. "Sho", "not a Shout buffer")
    assert(vim.wait(5000, function()
        return dead(pid)
    end, 50))
    assert(text(buf) == "user content")

    command(buf, "bw!")

    print("PASS external edits, job cancellation, content preservation")
end

local ok, err = xpcall(test, debug.traceback)

for _, pid in ipairs(children) do
    if not dead(pid) then
        uv.kill(pid, "sigkill")
    end
end

fn.delete(pidfile)

assert(ok, err)
print("lifecycle tests passed")

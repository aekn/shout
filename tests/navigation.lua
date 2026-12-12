local api, fn = vim.api, vim.fn

vim.opt.runtimepath:prepend(fn.getcwd())
vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"
vim.o.splitbelow, vim.o.splitright = true, true

dofile("plugin/shout.lua")

local helpers = dofile("tests/helpers.lua")

local reject = helpers.reject
local ns = api.nvim_create_namespace("shout.locations")
local root, dir = fn.getcwd(), fn.tempname()

fn.mkdir(dir .. "/sub", "p")
dir = assert(vim.uv.fs_realpath(dir))

fn.writefile({ "first", "second", "third" }, dir .. "/foo.c")
fn.writefile({ "sub first", "sub second" }, dir .. "/sub/foo.c")

local function cmd(buf, name)
    vim.cmd(tostring(buf) .. name)
end

local function marks(buf)
    return api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
end

local wait_for = helpers.wait_for

local function at(path, row, col)
    assert(api.nvim_buf_get_name(0) == path, api.nvim_buf_get_name(0))
    assert(
        vim.deep_equal(api.nvim_win_get_cursor(0), { row, col }),
        vim.inspect(api.nvim_win_get_cursor(0))
    )
end

local function test()
    vim.cmd.cd(fn.fnameescape(dir))
    vim.cmd.edit(fn.fnameescape(dir .. "/foo.c"))

    local source = api.nvim_get_current_win()

    vim.cmd([[tab Sh printf '%s\n' 'foo.c:1:2: error:' 'foo.c(2,3): warning:' '  --> foo.c:3:1']])

    local buf = api.nvim_get_current_buf()

    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 3)

    local output = api.nvim_get_current_win()

    api.nvim_win_set_cursor(output, { 1, 0 })
    vim.cmd(".Shn")

    assert(api.nvim_get_current_win() == source)
    at(dir .. "/foo.c", 1, 1)

    cmd(buf, "Shn")
    at(dir .. "/foo.c", 2, 2)

    cmd(buf, "Shn")
    at(dir .. "/foo.c", 3, 0)

    reject(buf .. "Shn", "no next location")
    at(dir .. "/foo.c", 3, 0)

    cmd(buf, "Shp")
    at(dir .. "/foo.c", 2, 2)

    cmd(buf, "Sho")
    api.nvim_win_set_cursor(0, { 7, 0 })
    api.nvim_feedkeys(
        api.nvim_replace_termcodes("<CR>", true, false, true),
        "xt",
        false
    )

    at(dir .. "/foo.c", 3, 0)

    print("PASS extmark navigation, explicit current address and cross-tab source return")

    fn.writefile({ "first", "second" }, dir .. "/sub/unique.c")

    local entering = "make[1]: Entering directory '" .. dir .. "/sub'"

    cmd(buf, "Sh printf '%s\\n' " .. fn.shellescape(entering)
        .. [[ 'unique.c:1:2:'; awk 'BEGIN {for(i=1;i<=12005;i++) print i}'; printf '%s\n' 'unique.c:2:3:']])

    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 1)

    cmd(buf, "Shn")
    at(dir .. "/sub/unique.c", 2, 2)

    print("PASS trimming removes old locations and retains directory context")

    cmd(buf, [[Sh printf 'partial'; sleep 1; printf '\rcomplete\n']])

    wait_for(buf, "\npartial$")
    assert(#marks(buf) == 0)

    helpers.wait_footer(buf, "Finished:")
    wait_for(buf, "\ncomplete\n")

    print("PASS live partial output and carriage-return replacement")

    vim.cmd.edit(fn.fnameescape(dir .. "/foo.c"))

    local fixed = api.nvim_get_current_win()
    vim.wo[fixed].winfixbuf = true

    cmd(buf, [[Sh printf '%s\n' 'foo.c:2:2:' 'sub/foo.c:1:1:']])
    helpers.wait_footer(buf, "Finished:")

    cmd(buf, "Sho")
    api.nvim_win_set_cursor(0, { 1, 0 })

    cmd(buf, "Shn")
    assert(api.nvim_get_current_win() == fixed)
    at(dir .. "/foo.c", 2, 1)

    cmd(buf, "Shn")
    at(dir .. "/sub/foo.c", 1, 0)

    assert(api.nvim_get_current_win() ~= fixed and vim.wo[fixed].winfixbuf)
    assert(
        api.nvim_buf_get_name(api.nvim_win_get_buf(fixed)) == dir .. "/foo.c"
    )

    vim.wo[fixed].winfixbuf = false

    print("PASS fixed source window reuse and protection")

    fn.writefile({ "first", "second" }, dir .. "/safe.c")

    local literal = dir .. "/space % # $name.c"

    fn.writefile({ "first", "aéz", "third" }, literal)

    cmd(buf, "Sh printf '%s\\n' " .. fn.shellescape("safe.c:1:1:") .. " "
        .. fn.shellescape(literal .. ":2:3:"))

    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 2)

    cmd(buf, "Shn")
    at(dir .. "/safe.c", 1, 0)

    local origin = api.nvim_get_current_win()
    local source_buf = api.nvim_get_current_buf()

    vim.o.hidden = true
    vim.bo[source_buf].bufhidden = "wipe"

    api.nvim_buf_set_lines(source_buf, 0, 1, false, { "unsaved" })
    fn.delete(literal)

    reject(buf .. "Shn", "file not found")
    assert(api.nvim_get_current_win() == origin)
    at(dir .. "/safe.c", 1, 0)

    fn.writefile({ "first", "aéz", "third" }, literal)

    cmd(buf, "Shn")
    at(literal, 2, 1)

    assert(api.nvim_get_current_win() ~= origin)
    assert(
        api.nvim_win_get_buf(origin) == source_buf
            and vim.bo[source_buf].modified
    )
    assert(api.nvim_buf_get_lines(source_buf, 0, 1, false)[1] == "unsaved")

    vim.bo[source_buf].modified = false
    vim.bo[source_buf].bufhidden = ""

    print("PASS literal paths, failed jump retry, UTF-8 columns and unsaved edits")

    fn.writefile({ "one", "two" }, dir .. "/name:123:part.c")

    cmd(buf, [[Sh printf '%s\n' 'name:123:part.c:2:1: error:' 'foo.c:1: error: [line truncated]']])
    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 2)

    fn.writefile({ "other" }, dir .. "/name")

    cmd(buf, [[Sh printf '%s\n' 'name:123:part.c:2:1: error:']])
    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 0, "ambiguous path was recognized")

    cmd(buf, "Sh printf '%s\\n' " .. fn.shellescape(entering)
        .. " 'foo.c:1: error:'")

    helpers.wait_footer(buf, "Finished:")
    assert(#marks(buf) == 0, "ambiguous directory was recognized")

    print("PASS literal truncation marker and conservative path resolution")

    cmd(buf, "bw")

    fn.writefile({ "first", "second", "third" }, dir .. "/jump.c")
    fn.writefile({ "alternate" }, dir .. "/alternate.c")
    vim.cmd("tabnew")
    vim.cmd.edit(fn.fnameescape(dir .. "/alternate.c"))
    vim.cmd.edit(fn.fnameescape(dir .. "/jump.c"))
    local jump_win = api.nvim_get_current_win()
    local jump_buf = api.nvim_get_current_buf()

    vim.cmd([[Sh printf '%s\n' 'jump.c:2:2:' 'jump.c:3:1:' 'sub/foo.c:1:1:']])
    local log

    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if win ~= jump_win then
            log = api.nvim_win_get_buf(win)
        end
    end

    assert(log)
    helpers.wait_footer(log, "Finished:")
    assert(api.nvim_get_current_win() == jump_win)
    api.nvim_win_set_cursor(jump_win, { 1, 0 })
    vim.cmd("clearjumps")
    cmd(log, "Shn")
    at(dir .. "/jump.c", 2, 1)

    local function keys(key)
        api.nvim_feedkeys(api.nvim_replace_termcodes(key, true, false, true),
            "nx", false)
    end

    keys("<C-O>")
    at(dir .. "/jump.c", 1, 0)
    keys("<C-I>")
    at(dir .. "/jump.c", 2, 1)

    vim.cmd("clearjumps")
    local jumps = fn.getjumplist()
    vim.cmd("keepjumps " .. log .. "Shn")
    at(dir .. "/jump.c", 3, 0)
    assert(vim.deep_equal(fn.getjumplist(), jumps))

    vim.o.hidden = false
    api.nvim_buf_set_lines(jump_buf, 0, 1, false, { "unsaved first" })
    assert(#fn.win_findbuf(jump_buf) == 1)
    local alternate = fn.bufnr("#")
    assert(api.nvim_buf_get_name(alternate) == dir .. "/alternate.c")
    vim.cmd("keepalt hide " .. log .. "Shn")
    assert(api.nvim_get_current_win() == jump_win)
    at(dir .. "/sub/foo.c", 1, 0)
    assert(fn.bufnr("#") == alternate)
    assert(not vim.o.hidden and vim.bo[jump_buf].modified)
    assert(api.nvim_buf_get_lines(jump_buf, 0, 1, false)[1] == "unsaved first")
    vim.bo[jump_buf].modified = false
    cmd(log, "bw")

    print("PASS native jump history, keepjumps, keepalt and hide")
end

local ok, err = xpcall(test, debug.traceback)

vim.cmd.cd(fn.fnameescape(root))
fn.delete(dir, "rf")

assert(ok, err)
print("native navigation tests passed")

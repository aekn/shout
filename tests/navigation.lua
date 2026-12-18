local api, fn = vim.api, vim.fn
local h = dofile("tests/helpers.lua")

local function at(path, row, col)
    h.equal(api.nvim_buf_get_name(0), path)
    h.equal(api.nvim_win_get_cursor(0), { row, col })
end

h.run(function(dir)
    local file = dir .. "/foo.c"
    fn.writefile({ "first", "second", "third", "fourth", "fifth" }, file)
    vim.cmd.edit(fn.fnameescape(file))

    local source = api.nvim_get_current_win()

    vim.cmd(
        [[tab Sh printf '%s\n' 'foo.c:1:' 'foo.c:2:2: error:' ]]
        .. [['foo.c(3,3): warning:' '  --> foo.c:4:1' 'File "foo.c", line 5']]
    )

    local buf = api.nvim_get_current_buf()
    h.wait_footer(buf)

    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd(".Shn")
    assert(api.nvim_get_current_win() == source)
    at(file, 1, 0)

    for _, pos in ipairs({ { 2, 1 }, { 3, 2 }, { 4, 0 }, { 5, 0 } }) do
        vim.cmd(buf .. "Shn")
        at(file, pos[1], pos[2])
    end

    h.reject(buf .. "Shn", "no next location")
    vim.cmd(buf .. "Shp")
    at(file, 4, 0)

    local selection = api.nvim_buf_get_extmarks(
        buf, api.nvim_create_namespace("shout.selected"),
        0, -1, { details = true }
    )
    assert(#selection == 1 and selection[1][2] == 7)
    assert(selection[1][4].line_hl_group == "ShoutSelected")

    vim.cmd(buf .. "Sho")
    api.nvim_win_set_cursor(0, { 7, 0 })
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "xt", false)
    at(file, 3, 2)

    print("PASS location formats, navigation, selection, local mapping")

    local literal = dir .. "/space % # $name.c"
    fn.writefile({ "first", "aéz" }, literal)

    vim.cmd(buf .. "Sh printf '%s\\n' 'foo.c:1:' " .. fn.shellescape(literal .. ":2:3:"))
    h.wait_footer(buf)
    vim.cmd(buf .. "Shn")
    at(file, 1, 0)

    vim.o.hidden = false
    api.nvim_buf_set_lines(0, 0, 1, false, { "unsaved" })
    local edited = api.nvim_get_current_buf()

    fn.delete(literal)
    h.reject(buf .. "Shn", "file not found")
    at(file, 1, 0)

    fn.writefile({ "first", "aéz" }, literal)
    vim.cmd(buf .. "Shn")
    at(literal, 2, 1)

    assert(api.nvim_get_current_win() ~= source)
    assert(api.nvim_win_get_buf(source) == edited and vim.bo[edited].modified)
    assert(h.lines(edited)[1] == "unsaved")
    vim.bo[edited].modified = false

    print("PASS literal paths, jump retry, UTF-8 columns, unsaved edits")

    vim.wo.winfixbuf = true
    local fixed = api.nvim_get_current_win()

    vim.cmd(
        buf .. "Sh printf '%s\\n' "
        .. fn.shellescape(literal .. ":1:") .. " 'foo.c:2:'"
    )
    h.wait_footer(buf)

    vim.cmd(buf .. "Shn")
    assert(api.nvim_get_current_win() == fixed)

    vim.cmd(buf .. "Shn")
    at(file, 2, 0)
    assert(api.nvim_win_get_buf(fixed) ~= api.nvim_get_current_buf())
    vim.wo[fixed].winfixbuf = false

    vim.cmd(buf .. "Sh printf '%s\\n' 'foo.c:3:1:' 'foo.c:4:1:'")
    h.wait_footer(buf)
    vim.cmd("clearjumps")

    vim.cmd(buf .. "Shn")
    at(file, 3, 0)

    api.nvim_feedkeys(api.nvim_replace_termcodes("<C-O>", true, false, true), "nx", false)
    at(file, 2, 0)

    api.nvim_feedkeys(api.nvim_replace_termcodes("<C-I>", true, false, true), "nx", false)
    at(file, 3, 0)

    local jumps = fn.getjumplist()
    vim.cmd("keepjumps " .. buf .. "Shn")
    at(file, 4, 0)
    h.equal(fn.getjumplist(), jumps)

    print("PASS winfixbuf, jumplist, keepjumps")

    fn.writefile({ "one", "two" }, dir .. "/name:123:part.c")
    vim.cmd(buf .. "Sh printf '%s\\n' 'name:123:part.c:2:1:'")
    h.wait_footer(buf)
    vim.cmd(buf .. "Shn")
    at(dir .. "/name:123:part.c", 2, 0)

    fn.writefile({ "other" }, dir .. "/name")
    vim.cmd(buf .. "Sh")
    h.wait_footer(buf)
    h.reject(buf .. "Shn", "no next location")

    print("PASS colon-delimited filenames, ambiguity rejection")

    fn.mkdir(dir .. "/real/inner", "p")
    fn.writefile({ "target" }, dir .. "/real/target.c")
    assert(vim.uv.fs_symlink(dir .. "/real/inner", dir .. "/link"))

    vim.cmd(buf .. "Sh printf '%s\\n' 'link/../target.c:1:'")
    h.wait_footer(buf)
    vim.cmd(buf .. "Shn")
    at(dir .. "/real/target.c", 1, 0)

    print("PASS symlink parent traversal")

    vim.cmd(
        buf .. [[Sh printf '%s\n' 'future.c:1:' ready; ]]
        .. [[while [ ! -f gate ]; do sleep 0.05; done; ]]
        .. [[printf '%s\n' 'future.c:2:']]
    )
    h.wait_for(buf, "\nready\n")
    h.reject(buf .. "Shn", "no next location")

    fn.writefile({ "one", "two" }, dir .. "/future.c")
    fn.writefile({}, dir .. "/gate")
    h.wait_footer(buf)

    vim.cmd(buf .. "Shn")
    at(dir .. "/future.c", 2, 0)
    h.reject(buf .. "Shn", "no next location")

    print("PASS file discovery across output batches")
end)

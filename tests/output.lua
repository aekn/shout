local api, fn = vim.api, vim.fn
local h = dofile("tests/helpers.lua")

h.run(function(dir)
    fn.mkdir(dir .. "/sub")
    fn.writefile({ "first", "second" }, dir .. "/sub/foo.c")

    local buf = h.start([[printf '\nbody\n\n'; printf stderr >&2; printf '\n']])
    h.wait_footer(buf)

    local lines = h.lines(buf)
    assert(lines[1]:match("^Command:"))
    assert(lines[2] == "Directory: " .. dir)
    assert(lines[3]:match("^Started:"))
    h.equal({ unpack(lines, 4, #lines - 1) }, { "", "", "body", "", "stderr", "" })
    assert(lines[#lines]:match("exit 0%)$"))

    print("PASS transcript layout, stdout/stderr merging")

    local first = api.nvim_get_current_win()
    vim.cmd("vertical " .. buf .. "Sho")
    local second = api.nvim_get_current_win()

    vim.cmd(
        buf .. [[Sh printf 'partial'; ]]
        .. [[while [ ! -f gate ]; do sleep 0.05; done; ]]
        .. [[printf '\rcomplete\n']]
    )
    h.wait_for(buf, "\npartial$")

    h.equal(api.nvim_win_get_cursor(first)[1], api.nvim_buf_line_count(buf))
    h.equal(api.nvim_win_get_cursor(second)[1], api.nvim_buf_line_count(buf))

    api.nvim_win_set_cursor(first, { 1, 0 })
    fn.writefile({}, dir .. "/gate")
    h.wait_footer(buf)

    assert(h.text(buf):find("\ncomplete\n", 1, true))
    assert(not h.text(buf):find("\npartial", 1, true))
    h.equal(api.nvim_win_get_cursor(first)[1], 1)
    h.equal(api.nvim_win_get_cursor(second)[1], api.nvim_buf_line_count(buf))

    print("PASS live preview, carriage returns, per-window follow")

    local entering = "make[1]: Entering directory '" .. dir .. "/sub'"

    vim.cmd(
        buf .. "Sh printf '%s\\n' " .. fn.shellescape(entering)
        .. [[ 'foo.c:1: error: discarded'; ]]
        .. [[awk 'BEGIN {for(i=1;i<=12005;i++) print i}'; ]]
        .. [[printf '%s\n' 'foo.c:2: warning: retained']]
    )
    h.wait_footer(buf)

    lines = h.lines(buf)
    assert(#lines == 12007 and lines[5] == "[earlier output truncated]")
    assert(lines[6] == "7" and lines[#lines - 2] == "foo.c:2: warning: retained")

    local ns = api.nvim_create_namespace("shout.diagnostics")
    local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    assert(#marks == 1 and marks[1][4].hl_group == "ShoutWarning")

    api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd(buf .. "Shn")
    h.equal(api.nvim_buf_get_name(0), dir .. "/sub/foo.c")
    h.equal(api.nvim_win_get_cursor(0), { 2, 0 })

    h.reject(buf .. "Shn", "no next location")
    h.reject(buf .. "Shp", "no previous location")

    print("PASS line limit, directory context, diagnostic retention")

    vim.cmd(
        buf .. [[Sh awk 'BEGIN {s=""; for(i=0;i<8191;i++) s=s "x"; ]]
        .. [[for(i=0;i<1100;i++) print s}']]
    )
    h.wait_footer(buf)

    lines = h.lines(buf)
    assert(#lines == 1031 and lines[5] == "[earlier output truncated]")
    assert(
        api.nvim_buf_get_offset(buf, #lines - 2)
        - api.nvim_buf_get_offset(buf, 5) == 8 * 1024 * 1024
    )
    assert(#api.nvim_buf_get_extmarks(buf, ns, 0, -1) == 0)
    h.reject(buf .. "Shn", "no next location")

    print("PASS byte limit, location reset")

    vim.cmd(
        buf .. [[Sh awk 'BEGIN {printf "sub/foo.c:1: "; ]]
        .. [[for(i=0;i<9000;i++) printf "x"; print ""; ]]
        .. [[print "sub/foo.c:2: [line truncated]"}']]
    )
    h.wait_footer(buf)

    lines = h.lines(buf)
    assert(#lines[5] == 8192 and lines[5]:match(" %[line truncated%]$"))

    vim.cmd(buf .. "Shn")
    h.equal(api.nvim_win_get_cursor(0), { 2, 0 })
    h.reject(buf .. "Shn", "no next location")

    print("PASS line truncation, literal markers, location filtering")

    vim.cmd("colorscheme default")
    api.nvim_set_hl(0, "ShoutSelected", { link = "CursorLine" })
    api.nvim_exec_autocmds("ColorScheme", { modeline = false })

    assert(api.nvim_get_hl(0, { name = "ShoutSelected", link = true }).link == "CursorLine")
    assert(api.nvim_get_hl(0, { name = "ShoutWarning", link = true }).link == "DiagnosticWarn")

    print("PASS colorscheme defaults, custom highlight links")
end)

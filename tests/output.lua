do
    local api, fn = vim.api, vim.fn

    vim.opt.runtimepath:prepend(fn.getcwd())
    vim.o.shell, vim.o.shellcmdflag = "/bin/sh", "-c"

    dofile("plugin/shout.lua")

    local shout = require("shout")
    local helpers = dofile("tests/helpers.lua")
    local reject = helpers.reject

    local meta = api.nvim_create_namespace("shout.metadata")
    local diagnostics = api.nvim_create_namespace("shout.diagnostics")
    local locations = api.nvim_create_namespace("shout.locations")
    local selected = api.nvim_create_namespace("shout.selected")

    local root, dir = fn.getcwd(), fn.tempname()

    fn.mkdir(dir, "p")
    dir = assert(vim.uv.fs_realpath(dir))

    fn.writefile({ "first", "second" }, dir .. "/foo.c")

    local function lines(buf)
        return api.nvim_buf_get_lines(buf, 0, -1, false)
    end


    local function spans(buf, ns)
        local result = {}
        local text = lines(buf)

        for _, mark in ipairs(api.nvim_buf_get_extmarks(
            buf, ns, 0, -1, { details = true }
        )) do
            local row, col, detail = mark[2], mark[3], mark[4]

            assert(detail.end_row == row)

            result[#result + 1] = {
                row + 1,
                detail.hl_group,
                text[row + 1]:sub(col + 1, detail.end_col),
            }
        end

        return result
    end

    local function equal(actual, expected)
        assert(vim.deep_equal(actual, expected), vim.inspect(actual))
    end

    local stamp = "%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"

    local function footer(buf, label, code)
        local text = lines(buf)

        assert(
            text[#text]:match(
                "^" .. label .. "%s+" .. stamp
                    .. " %(%d+%.%d%ds, exit " .. code .. "%)$"
            ),
            text[#text]
        )

        assert(text[#text]:sub(1, 11) == ("%-11s"):format(label))

        equal(spans(buf, meta), {
            { 1, "ShoutMeta", "Command:" },
            { 1, "ShoutCommand", text[1]:sub(12) },
            { 2, "ShoutMeta", "Directory:" },
            { 3, "ShoutMeta", "Started:" },
            { #text, "ShoutMeta", label },
            {
                #text,
                code == 0 and "ShoutSuccess" or "ShoutFailure",
                "exit " .. code,
            },
        })
    end

    local function test()
        vim.cmd.cd(fn.fnameescape(dir))

        local links = {
            ShoutMeta = "Comment",
            ShoutCommand = "Normal",
            ShoutLocation = "Underlined",
            ShoutSelected = "Visual",
            ShoutSuccess = "DiagnosticOk",
            ShoutFailure = "DiagnosticError",
            ShoutWarning = "DiagnosticWarn",
        }

        for name, link in pairs(links) do
            assert(
                api.nvim_get_hl(0, { name = name, link = true }).link == link,
                name
            )
        end

        vim.cmd("colorscheme default")

        for name, link in pairs(links) do
            assert(
                api.nvim_get_hl(0, { name = name, link = true }).link == link,
                name
            )
        end

        api.nvim_set_hl(0, "ShoutMeta", { fg = 0x123456 })
        api.nvim_set_hl(0, "ShoutSelected", { link = "CursorLine" })
        api.nvim_exec_autocmds("ColorScheme", { modeline = false })

        assert(api.nvim_get_hl(0, { name = "ShoutMeta" }).fg == 0x123456)
        assert(
            api.nvim_get_hl(0, { name = "ShoutSelected", link = true }).link
                == "CursorLine"
        )
        assert(
            api.nvim_get_hl(0, { name = "ShoutWarning", link = true }).link
                == "DiagnosticWarn"
        )

        vim.cmd("vert Sh true")

        local buf = api.nvim_get_current_buf()

        local function run(command)
            vim.cmd(tostring(buf) .. "Sh " .. command)
        end

        helpers.wait_footer(buf, "Finished:")

        local text = lines(buf)

        assert(
            #text == 6
                and text[1] == "Command:   true"
                and text[2] == "Directory: " .. dir
        )
        assert(text[3]:match("^Started:   " .. stamp .. "$"))
        assert(text[4] == "" and text[5] == "")

        footer(buf, "Finished:", 0)

        run("false")
        helpers.wait_footer(buf, "Failed:")

        assert(#lines(buf) == 6 and lines(buf)[4] == "" and lines(buf)[5] == "")
        footer(buf, "Failed:", 1)

        run([[printf body]])
        helpers.wait_footer(buf, "Finished:")

        text = lines(buf)
        equal({ unpack(text, 4, #text - 1) }, { "", "body", "" })
        footer(buf, "Finished:", 0)

        run([[printf '\nbody\n\n']])
        helpers.wait_footer(buf, "Finished:")

        text = lines(buf)
        equal({ unpack(text, 4, #text - 1) }, { "", "", "body", "", "" })
        footer(buf, "Finished:", 0)

        run([[printf 'ready\n'; sleep 30]])

        assert(vim.wait(5000, function()
            return lines(buf)[5] == "ready"
        end, 10))

        assert(#spans(buf, meta) == 4)

        vim.cmd(tostring(buf) .. "Shh")
        helpers.wait_footer(buf, "Stopped:")

        text = lines(buf)
        local code = assert(tonumber(text[#text]:match("exit (%d+)%)$")))

        footer(buf, "Stopped:", code)

        shout.setup({ shell = { dir .. "/missing-shell", "-c" } })

        reject(buf .. "Sh true", "missing-shell: not executable")
        helpers.wait_footer(buf, "Failed:")

        text = lines(buf)

        assert(
            #text == 6
                and text[4] == ""
                and text[5] == ""
                and text[6]:find("missing-shell", 1, true)
        )

        local marks = spans(buf, meta)

        assert(#marks == 5)
        equal(marks[5], { 6, "ShoutMeta", "Failed:" })

        shout.setup()

        print("PASS metadata, result formatting, blank lines and highlight defaults")

        run([[printf '%s\n' 'foo.c:1:2: error: invalid' 'foo.c(2,3): warning: unused' 'foo.c:2: fatal error: missing' '0 errors, 0 warnings' 'foo.c:1: note: ordinary' 'missing.c:2: error: absent']])
        helpers.wait_footer(buf, "Finished:")

        equal(spans(buf, diagnostics), {
            { 5, "ShoutFailure", "error:" },
            { 6, "ShoutWarning", "warning:" },
            { 7, "ShoutFailure", "fatal error:" },
        })
        assert(#spans(buf, locations) == 4)

        api.nvim_win_set_cursor(0, { 1, 0 })
        vim.cmd(tostring(buf) .. "Shn")

        local selection = api.nvim_buf_get_extmarks(
            buf, selected, 0, -1, { details = true }
        )

        assert(#selection == 1 and selection[1][2] == 4)
        assert(selection[1][4].line_hl_group == "ShoutSelected")

        vim.cmd(tostring(buf) .. "Sho")

        run([[printf '%s\n' 'foo.c:1: error: old'; awk 'BEGIN {for(i=1;i<=12005;i++) print i}'; printf '%s\n' 'foo.c:2: warning: retained']])
        helpers.wait_footer(buf, "Finished:")

        text = lines(buf)

        assert(text[4] == "" and text[5] == "[earlier output truncated]")
        equal(spans(buf, diagnostics), {
            { #text - 2, "ShoutWarning", "warning:" },
        })
        assert(#spans(buf, locations) == 1)
        assert(#api.nvim_buf_get_extmarks(buf, selected, 0, -1, {}) == 0)

        footer(buf, "Finished:", 0)

        local foreign = api.nvim_create_namespace("presentation.test")

        api.nvim_buf_set_extmark(buf, foreign, 0, 0, {})
        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, 0, -1, false, { "user text" })

        assert(vim.wait(1000, function()
            for _, ns in ipairs({ meta, diagnostics, locations, selected }) do
                if #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0 then
                    return false
                end
            end

            return true
        end))

        assert(#api.nvim_buf_get_extmarks(buf, foreign, 0, -1, {}) == 1)
        equal(lines(buf), { "user text" })

        vim.cmd(tostring(buf) .. "bw!")

        print("PASS diagnostic spans, retention and decoration cleanup")
    end

    local ok, err = xpcall(test, debug.traceback)

    vim.cmd.cd(fn.fnameescape(root))
    fn.delete(dir, "rf")

    assert(ok, err)
    print("native presentation tests passed")
end

do
    local api, fn = vim.api, vim.fn

    vim.opt.runtimepath:prepend(fn.getcwd())

    local buffer = require("shout.buffer")
    local location = require("shout.location")

    local ns = api.nvim_create_namespace("shout.locations")
    local diagnostics = api.nvim_create_namespace("shout.diagnostics")

    local dir = fn.tempname()

    fn.mkdir(dir .. "/sub", "p")
    dir = assert(vim.uv.fs_realpath(dir))

    fn.writefile({ "first", "second" }, dir .. "/sub/foo.c")

    local limit_lines, limit_bytes = 12000, 8 * 1024 * 1024

    local function test()
        local buf = api.nvim_create_buf(true, true)
        local run = {
            command = "retention test",
            cwd = dir,
            locations = location.new(dir),
        }
        local entry = { run = run }

        buffer.initialize(buf, entry)
        buffer.begin(buf, entry, run)

        local win = api.nvim_open_win(buf, true, { vertical = false })

        api.nvim_win_set_cursor(win, { api.nvim_buf_line_count(buf), 0 })

        local violation

        assert(api.nvim_buf_attach(buf, false, {
            on_lines = function()
                local tail = api.nvim_buf_line_count(buf) - 1
                local start = run.truncated and 5 or 4
                local bytes = api.nvim_buf_get_offset(buf, tail)
                    - api.nvim_buf_get_offset(buf, start)

                if tail - start > limit_lines or bytes > limit_bytes then
                    violation = ("transient retention overflow: %d lines, %d bytes")
                        :format(tail - start, bytes)
                end
            end,
        }))

        local function append(lines, tail)
            buffer.append(buf, entry, lines, tail or "")
            assert(not violation, violation)
        end

        local function marks(namespace)
            return api.nvim_buf_get_extmarks(buf, namespace or ns, 0, -1, {})
        end

        local function body()
            return api.nvim_buf_get_lines(buf, run.truncated and 5 or 4, -2, true)
        end

        local lines = {
            "make[1]: Entering directory '" .. dir .. "/sub'",
            "foo.c:1: error: discarded",
        }

        for i = 1, 12005 do
            lines[#lines + 1] = tostring(i)
        end

        lines[#lines + 1] = "foo.c:2: warning: retained"

        append(lines, "partial")

        local kept = body()

        assert(
            #kept == limit_lines
                and kept[1] == "7"
                and kept[#kept] == lines[#lines]
        )
        assert(
            api.nvim_buf_get_lines(buf, 3, 5, true)[1] == ""
                and api.nvim_buf_get_lines(buf, 4, 5, true)[1]
                    == "[earlier output truncated]"
        )
        assert(#marks() == 1 and #marks(diagnostics) == 1)

        local id = marks()[1][1]

        assert(run.locations.marks[id].path == dir .. "/sub/foo.c")
        assert(api.nvim_buf_get_lines(buf, -2, -1, true)[1] == "partial")
        assert(api.nvim_win_get_cursor(win)[1] == api.nvim_buf_line_count(buf))

        api.nvim_win_set_cursor(win, { 100, 0 })

        append({ "partial", "next" })

        assert(body()[1] == "9" and #body() == limit_lines)
        assert(marks()[1][1] == id and marks()[1][2] == limit_lines + 2)
        assert(api.nvim_win_get_cursor(win)[1] == 98)

        local wide = string.rep("x", 8191)
        lines = {}

        for i = 1, 1100 do
            lines[i] = wide
        end

        append(lines, "live")

        assert(#body() == 1024 and #marks() == 0 and #marks(diagnostics) == 0)
        assert(not next(run.locations.marks))

        local tail = api.nvim_buf_line_count(buf) - 1

        assert(
            api.nvim_buf_get_offset(buf, tail)
                - api.nvim_buf_get_offset(buf, 5) == limit_bytes
        )

        append({ "live" })

        assert(#body() == 1024 and body()[1024] == "live")
        assert(
            api.nvim_buf_get_lines(buf, 3, 5, true)[1] == ""
                and api.nvim_buf_get_lines(buf, 4, 5, true)[1]
                    == "[earlier output truncated]"
        )

        vim.cmd(tostring(buf) .. "bw!")
    end

    local ok, err = xpcall(test, debug.traceback)

    fn.delete(dir, "rf")

    assert(ok, err)
    print("PASS pre-insertion line and byte limits, directory context, extmarks and reading positions")
end

local api, fn = vim.api, vim.fn

vim.opt.runtimepath:prepend(fn.getcwd())
vim.o.shell = "/bin/sh"
vim.o.shellcmdflag = "-c"
vim.o.splitbelow = true
vim.o.splitright = true
vim.o.switchbuf = "useopen,usetab"

dofile("plugin/shout.lua")

local shout = require("shout")
local helpers = dofile("tests/helpers.lua")

local text = helpers.text

local wait_for = helpers.wait_for

local function finished(buf)
    helpers.wait_footer(buf, "Finished:")
end

local function command(buf, name)
    vim.cmd(tostring(buf) .. name)
end

local reject = helpers.reject

local source = api.nvim_get_current_win()
local root = fn.getcwd()
local dir = fn.tempname()

assert(fn.mkdir(dir, "p") == 1)
dir = assert(vim.uv.fs_realpath(dir))

local function cd(path)
    vim.cmd("cd " .. fn.fnameescape(path))
end

local function test()
    cd(dir)

    local result = api.nvim_exec2([[try
        Sh
    catch
        echo v:exception
    endtry]], { output = true }).output

    assert(result:find("shout: buffer address required", 1, true), result)
    assert(not result:find("stack traceback", 1, true), result)
    vim.cmd("silent! Sh")
    reject("vertical Shh", "unexpected placement")
    assert(vim.tbl_contains(fn.getcompletion("Sh pri", "cmdline"), "printf"))

    vim.cmd([[Sh printf '%s\n' '%' '#' 'a|b'; printf tail]])
    assert(api.nvim_get_current_win() == source)

    local wins = api.nvim_tabpage_list_wins(0)
    assert(#wins == 2)

    local out = wins[1] == source and wins[2] or wins[1]
    local a = api.nvim_win_get_buf(out)

    finished(a)
    assert(text(a):find("\n%\n#\na|b\ntail\n", 1, true), text(a))
    assert(vim.bo[a].buflisted and not vim.bo[a].modifiable)
    assert(vim.bo[a].bufhidden == "hide" and vim.bo[a].buftype == "nofile")
    assert(api.nvim_buf_get_name(a):match("%[Shout " .. a .. "%]$"))

    command(a, "Sh pwd")
    finished(a)
    assert(text(a):find("\n" .. dir .. "\n", 1, true))

    api.nvim_win_close(out, false)
    assert(api.nvim_buf_is_loaded(a) and #fn.win_findbuf(a) == 0)

    cd(root)
    command(a, "Sh")
    finished(a)

    assert(text(a):find("\n" .. dir .. "\n", 1, true))
    assert(#fn.win_findbuf(a) == 0 and api.nvim_get_current_win() == source)

    command(a, "Sho")
    assert(api.nvim_get_current_buf() == a)

    vim.cmd("file retained-output")
    reject("Sh", "shout: buffer address required")

    vim.cmd("Sh printf inside-new")

    local inside_new

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if buf ~= a
            and api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].filetype == "shout"
        then
            inside_new = buf
        end
    end

    assert(inside_new)
    finished(inside_new)
    command(inside_new, "bw")
    assert(api.nvim_get_current_buf() == a)

    print("PASS literal shell text, reuse, hidden rerun, cwd and rename")

    vim.cmd("tab Sh printf second")

    local b = api.nvim_get_current_buf()
    assert(a ~= b)
    finished(b)

    local other_tab = api.nvim_get_current_tabpage()

    api.nvim_set_current_win(source)

    local old = text(a)

    for _, name in ipairs({ "Sh", "Sho", "Shh", "Shn", "Shp" }) do
        reject(name, "shout: buffer address required")
    end

    vim.cmd("Sh printf independent-unaddressed")

    local extra

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if buf ~= a
            and buf ~= b
            and api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].filetype == "shout"
        then
            extra = buf
        end
    end

    assert(extra)
    finished(extra)

    assert(
        text(a) == old
            and text(extra):find("independent-unaddressed", 1, true)
    )

    command(extra, "bw")

    local total = #api.nvim_list_wins()

    command(b, "Sh printf updated")
    finished(b)

    assert(text(b):find("updated", 1, true))
    assert(
        #api.nvim_list_wins() == total
            and api.nvim_get_current_win() == source
    )

    command(b, "Sho")

    assert(
        api.nvim_get_current_tabpage() == other_tab
            and api.nvim_get_current_buf() == b
    )

    vim.cmd("vert " .. b .. "Sho")
    assert(#fn.win_findbuf(b) == 2)

    vim.cmd(".Sh printf current")
    finished(b)
    assert(text(b):find("current", 1, true))

    print("PASS explicit addresses, allocation, cross-tab execution and views")

    shout.setup({ max_buffers = 2 })

    local count = #api.nvim_list_bufs()

    reject("vert Sh printf excess", "shout: buffer limit reached (2)")
    assert(#api.nvim_list_bufs() == count)

    vim.bo[b].buflisted = false

    command(b, "Sh printf unlisted")
    finished(b)
    assert(text(b):find("unlisted", 1, true))

    api.nvim_set_current_win(source)
    reject("Sho", "shout: buffer address required")

    command(b, "bw")
    assert(not api.nvim_buf_is_valid(b))

    command(a, "Sh printf sole")
    finished(a)
    assert(text(a):find("sole", 1, true))

    print("PASS capacity, unlisting, native wiping and addressed reuse")

    command(a, "Sh printf 'ready\\n'; sleep 30")
    wait_for(a, "\nready\n$")

    reject(a .. "Sh printf unwanted", "shout: buffer " .. a .. ": job running")

    vim.cmd("vert Sh printf independent")

    local independent = api.nvim_get_current_buf()

    assert(independent ~= a)
    finished(independent)

    command(a, "Shh")
    helpers.wait_footer(a, "Stopped:")
    assert(text(independent):find("independent", 1, true))

    api.nvim_set_current_win(source)
    command(independent, "bw")

    command(a, "Sh printf recovered")
    finished(a)
    assert(text(a):find("recovered", 1, true))

    print("PASS independent execution, cancellation and reuse")

    shout.setup({ shell = { dir .. "/missing-shell", "-c" } })

    reject(a .. "Sh printf never", dir .. "/missing-shell: not executable")
    helpers.wait_footer(a, "Failed:")
    assert(not text(a):find("Vim:E475", 1, true))

    shout.setup()

    command(a, "Sh printf after-failure")
    finished(a)
    assert(text(a):find("after-failure", 1, true))

    print("PASS failed launch and recovery")

    command(a, "bun")
    assert(api.nvim_buf_is_valid(a) and not api.nvim_buf_is_loaded(a))
    reject(a .. "Sho", "not a Shout buffer")
    command(a, "bw")

    local nested = false

    api.nvim_create_autocmd("FileType", {
        pattern = "shout",
        once = true,
        callback = function(event)
            nested = true
            reject(event.buf .. "Sh printf unexpected", "run preparing")
        end,
    })

    vim.cmd("Sh printf retained")
    assert(nested)

    local c

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "shout" then
            c = buf
        end
    end

    assert(c)
    finished(c)
    assert(not text(c):find("unexpected", 1, true))

    command(c, "bd")
    assert(api.nvim_buf_is_valid(c) and not api.nvim_buf_is_loaded(c))
    reject(c .. "Sho", "not a Shout buffer")
    command(c, "bw")

    print("PASS native unload and delete release ownership")

    vim.cmd([[Sh awk 'BEGIN { for(i=1;i<=13000;i++) print i }']])

    local d

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "shout" then
            d = buf
        end
    end

    assert(d)
    finished(d)

    assert(api.nvim_buf_line_count(d) <= 12007)
    assert(text(d):find("[earlier output truncated]", 1, true))
    assert(text(d):find("\n13000\n", 1, true))

    vim.bo[d].modifiable = true
    api.nvim_buf_set_lines(d, 0, -1, false, { "user text" })

    reject(d .. "Sho", "not a Shout buffer")
    assert(text(d) == "user text")

    assert(vim.wait(1000, function()
        for _, map in ipairs(api.nvim_buf_get_keymap(d, "n")) do
            if map.desc == "Follow source location" then
                return false
            end
        end

        return true
    end))

    print("PASS bounded retention and external modification")
end

local ok, err = xpcall(test, debug.traceback)

cd(root)
fn.delete(dir, "rf")

assert(ok, err)
print("native core tests passed")

local api = vim.api

local M = {}

local ns = api.nvim_create_namespace("shout.locations")
local selected = api.nvim_create_namespace("shout.selected")
local diagnostics = api.nvim_create_namespace("shout.diagnostics")

function M.new(cwd)
    return { marks = {}, dirs = { { path = cwd, depth = -1 } } }
end

local function candidates(text)
    local result = {}
    local first = text:find("%S")

    if not first then
        return result
    end

    local function add(path, line, col, start, after)
        line, col = tonumber(line), tonumber(col) or 1

        if path ~= ""
            and line > 0 and line <= 2147483647
            and col > 0 and col <= 2147483647
        then
            result[#result + 1] = {
                path = path,
                line = line,
                col = col,
                first = start - 1,
                last = after - 1,
            }
        end
    end

    local start, path, line, col, after = text:match(
        "^%-%->%s+()(.+):(%d+):(%d+)()%s*$", first
    )

    if start then
        add(path, line, col, start, after)
        return result
    end

    path, line, after = text:match('^File "(.-)", line (%d+)()', first)

    if path then
        add(path, line, nil, first, after)
        return result
    end

    local pos = first
    local count = 0

    while pos <= #text do
        local colon, _, row, next_col = text:find(":(%d+):()", pos)
        local paren, _, r, c, ending = text:find("%((%d+),(%d+)%)()%s*:", pos)

        if not colon and not paren then
            break
        end

        count = count + 1

        if count > 32 then
            return {}
        end

        if paren and (not colon or paren < colon) then
            add(text:sub(first, paren - 1), r, c, first, ending)
            pos = paren + 1
        else
            local column, last = text:match("^(%d+):()", next_col)
            add(text:sub(first, colon - 1), row, column, first, last or next_col)
            pos = colon + 1
        end
    end

    return result
end

local function rooted(cwd, path)
    if path:sub(1, 1) ~= "/" then
        if not cwd then
            return
        end

        path = cwd .. "/" .. path
    end

    return path
end

local function normalize(path)
    if (path .. "/"):find("/../", 1, true) then
        return vim.uv.fs_realpath(path)
    end

    if not path:find("//", 1, true)
        and not path:find("/./", 1, true)
        and path:sub(-2) ~= "/."
        and path:sub(-1) ~= "/"
    then
        return path
    end

    return vim.fs.normalize(path, { plain = true })
end

local function resolve_file(cwd, path, cache)
    local raw = rooted(cwd, path)

    if not raw then
        return
    end

    local cached = cache[raw]

    if cached ~= nil then
        return cached or nil
    end

    local resolved = normalize(raw)
    local stat = resolved and vim.uv.fs_stat(resolved)
    local file = stat and stat.type == "file" and resolved or nil

    if cache.count < 1024 then
        cache[raw] = file or false
        cache.count = cache.count + 1
    end

    return file
end

function M.recognize(state, text, cache)
    if not text:find(":", 1, true) and not text:find('File "', 1, true) then
        return
    end

    local found
    local dirs = state.dirs
    cache = cache or { count = 0 }

    for _, item in ipairs(candidates(text)) do
        local path = resolve_file(dirs and dirs[#dirs].path, item.path, cache)

        if path then
            if dirs and item.path:sub(1, 1) ~= "/" then
                for i = 1, #dirs - 1 do
                    local other = resolve_file(dirs[i].path, item.path, cache)

                    if other and other ~= path then
                        return
                    end
                end
            end

            if found and (found.path ~= path
                or found.line ~= item.line
                or found.col ~= item.col)
            then
                return
            end

            item.path = path
            found = item
        end
    end

    return found
end

function M.finish(state)
    state.dirs = nil
end

local function directory(state, text)
    if not text:find(" directory ", 1, true) then
        return false
    end

    local tool, depth, action, path = text:match(
        "^%s*(g?make)%[(%d+)%]: (%a+) directory ['`](.*)'%s*$"
    )

    if not tool then
        tool, action, path = text:match(
            "^%s*(g?make): (%a+) directory ['`](.*)'%s*$"
        )
        depth = 0
    end

    if not tool or (action ~= "Entering" and action ~= "Leaving") then
        return false
    end

    local dirs = state.dirs

    if not dirs then
        return true
    end

    depth = tonumber(depth)
    local current = dirs[#dirs]
    path = rooted(current.path, path)
    path = path and normalize(path)

    if action == "Entering"
        and path
        and depth > current.depth
        and #dirs < 64
    then
        dirs[#dirs + 1] = { path = path, depth = depth }
    elseif action == "Leaving"
        and #dirs > 1
        and path == current.path
        and depth == current.depth
    then
        dirs[#dirs] = nil
    else
        state.dirs = nil
    end

    return true
end

function M.clear(buf)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    api.nvim_buf_clear_namespace(buf, selected, 0, -1)
    api.nvim_buf_clear_namespace(buf, diagnostics, 0, -1)
end

function M.trim(buf, state, first, last)
    if not next(state.marks) then
        return
    end

    for _, mark in ipairs(api.nvim_buf_get_extmarks(
        buf, ns, { first, 0 }, { last - 1, -1 }
    )) do
        state.marks[mark[1]] = nil

        if state.selected == mark[1] then
            state.selected = nil
            api.nvim_buf_del_extmark(buf, selected, 1)
        end
    end

    api.nvim_buf_clear_namespace(buf, ns, first, last)
    api.nvim_buf_clear_namespace(buf, diagnostics, first, last)
end

function M.append(buf, state, lines, row, skip, truncated_lines)
    local cache = { count = 0 }

    for i, text in ipairs(lines) do
        local truncated = truncated_lines and truncated_lines[i]

        if truncated and text:match("^%s*g?make") then
            state.dirs = nil
        elseif not truncated and not directory(state, text) and i > skip then
            local item = M.recognize(state, text, cache)

            if item then
                local line = row + i - skip - 1
                local id = api.nvim_buf_set_extmark(buf, ns, line, item.first, {
                    end_col = item.last,
                    hl_group = "ShoutLocation",
                    undo_restore = false,
                })

                local first, label, last = text:match(
                    "^%s*:?%s*()([%a ]+):()", item.last + 1
                )

                if label == "error"
                    or label == "fatal error"
                    or label == "warning"
                then
                    api.nvim_buf_set_extmark(buf, diagnostics, line, first - 1, {
                        end_col = last - 1,
                        undo_restore = false,
                        hl_group = label == "warning"
                            and "ShoutWarning" or "ShoutFailure",
                    })
                end

                item.first, item.last = nil, nil
                state.marks[id] = item
            end
        end
    end
end

function M.find(buf, state, direction, current)
    local row

    if current then
        row = api.nvim_win_get_cursor(0)[1] - 1
    elseif state.selected then
        row = api.nvim_buf_get_extmark_by_id(buf, ns, state.selected)[1]
    end

    local first, last

    if direction == 0 then
        first, last = { row, 0 }, { row, -1 }
    elseif direction > 0 then
        if row and row >= api.nvim_buf_line_count(buf) - 1 then
            return
        end

        first, last = row and { row + 1, 0 } or 0, -1
    else
        if row == 0 then
            return
        end

        first, last = row and { row - 1, -1 } or -1, 0
    end

    local mark = api.nvim_buf_get_extmarks(buf, ns, first, last, { limit = 1 })[1]
    local id = mark and mark[1]

    return id, id and state.marks[id]
end

function M.select(buf, state, id)
    if not state.marks[id] then
        return
    end

    local pos = api.nvim_buf_get_extmark_by_id(buf, ns, id)

    if #pos == 0 then
        return
    end

    api.nvim_buf_set_extmark(buf, selected, pos[1], 0, {
        id = 1,
        line_hl_group = "ShoutSelected",
    })

    state.selected = id
    return pos
end

return M

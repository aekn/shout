local M = {}

local max_candidates = 32
local max_coordinate = 2147483647
local max_cached_paths = 1024
local max_dirs = 64

function M.new(cwd)
    return { dirs = { { path = cwd, depth = -1 } } }
end

local function valid_integer(value, min, max)
    return type(value) == "number"
        and value >= min
        and value <= max
        and value % 1 == 0
end

local function candidate(filename, lnum, col, start_col, end_col)
    if col == nil then
        col = 1
    end

    if type(filename) ~= "string"
        or filename == ""
        or filename:find("%z")
        or not valid_integer(lnum, 1, max_coordinate)
        or not valid_integer(col, 1, max_coordinate)
    then
        return
    end

    return {
        filename = filename,
        lnum = lnum,
        col = col,
        start_col = start_col,
        end_col = end_col,
    }
end

local function add_builtin(cands, filename, line, column, first, after)
    local cand = candidate(
        filename, tonumber(line), tonumber(column), first - 1, after - 1
    )

    if cand then
        cands[#cands + 1] = cand
    end
end

local function builtin_candidates(text)
    local first = text:find("%S")

    if not first then
        return
    end

    local cands = {}
    local start = text:match("^%-%->%s+()", first)

    if start then
        local path, line, col, after = text:match("^(.+):(%d+):(%d+)()%s*$", start)

        if path then
            add_builtin(cands, path, line, col, start, after)
            return cands
        end
    end

    local path, line, after = text:match('^File "(.-)", line (%d+)()', first)

    if path then
        add_builtin(cands, path, line, nil, first, after)
        return cands
    end

    local colon, _, lnum, next_col = text:find(":(%d+):()", first)
    local paren, _, paren_line, paren_col, ending = text:find("%((%d+),(%d+)%)()%s*:", first)
    local count = 0

    while colon or paren do
        count = count + 1

        if count > max_candidates then
            return false
        end

        if paren and (not colon or paren < colon) then
            add_builtin(
                cands, text:sub(first, paren - 1), paren_line, paren_col, first, ending
            )

            paren, _, paren_line, paren_col, ending = text:find(
                "%((%d+),(%d+)%)()%s*:", paren + 1
            )
        else
            local column, last = text:match("^(%d+):()", next_col)

            add_builtin(
                cands, text:sub(first, colon - 1), lnum, column, first, last or next_col
            )

            colon, _, lnum, next_col = text:find(":(%d+):()", colon + 1)
        end
    end

    return cands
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
    if path:find("/../", 1, true) or path:sub(-3) == "/.." then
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

    local stat = vim.uv.fs_stat(raw)
    local file = stat and stat.type == "file" and normalize(raw) or nil

    if cache.count < max_cached_paths then
        cache[raw] = file or false
        cache.count = cache.count + 1
    end

    return file
end

local function append_candidates(cands, fn, text)
    local values = fn(text)

    if values == nil then
        return true
    end

    assert(type(values) == "table" and getmetatable(values) == nil,
        "expected candidate list")

    if #values > max_candidates - #cands then
        return false
    end

    assert(vim.islist(values), "expected candidate list")

    for i, value in ipairs(values) do
        assert(type(value) == "table", "expected candidate table")

        local cand = candidate(
            rawget(value, "filename"),
            rawget(value, "lnum"),
            rawget(value, "col"),
            rawget(value, "start_col"),
            rawget(value, "end_col")
        )

        assert(cand
            and valid_integer(cand.start_col, 0, #text)
            and valid_integer(cand.end_col, cand.start_col + 1, #text),
            "invalid candidate " .. i)
        cands[#cands + 1] = cand
    end

    return true
end

local function collect_custom(state, text, cands, recognizers, owned)
    for i, fn in ipairs(recognizers) do
        if not (state.disabled and state.disabled[fn]) then
            local ok, accepted = pcall(append_candidates, cands, fn, text)

            if not owned() then
                return nil
            end

            if not ok then
                state.disabled = state.disabled or {}
                state.disabled[fn] = true

                local reason = type(accepted) == "string" and accepted or "callback failed"

                vim.schedule(function()
                    local message = (
                        "shout: recognizer %d disabled for this run: %s"
                    ):format(i, reason)

                    vim.notify(message, vim.log.levels.ERROR)
                end)

                return false
            end

            if not accepted then
                return false
            end
        end
    end

    return true
end

local function recognize_line(state, text, cache, builtin, custom, owned)
    local cands

    if builtin and (text:find(":", 1, true) or text:find('File "', 1, true)) then
        cands = builtin_candidates(text)

        if cands == false then
            return
        end
    end

    if custom then
        cands = cands or {}

        local accepted = collect_custom(state, text, cands, custom, owned)

        if accepted == nil then
            return nil, true
        end

        if not accepted then
            return
        end
    end

    if not cands then
        return
    end

    local found
    local dirs = state.dirs

    for _, cand in ipairs(cands) do
        local path = resolve_file(dirs and dirs[#dirs].path, cand.filename, cache)

        if path then
            if dirs and cand.filename:sub(1, 1) ~= "/" then
                for i = 1, #dirs - 1 do
                    local other = resolve_file(dirs[i].path, cand.filename, cache)

                    if other and other ~= path then
                        return
                    end
                end
            end

            if found and (
                found.filename ~= path
                or found.lnum ~= cand.lnum
                or found.col ~= cand.col
            ) then
                return
            end

            cand.filename = path
            found = cand
        end
    end

    return found
end

local function track_directory(state, text)
    if not text:find(" directory ", 1, true) then
        return false
    end

    local tool, depth, action, path = text:match("^%s*(g?make)%[(%d+)%]: (%a+) directory ['`](.*)'%s*$")

    if not tool then
        tool, action, path = text:match("^%s*(g?make): (%a+) directory ['`](.*)'%s*$")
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
        and #dirs < max_dirs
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

local labels = {
    ["warning:"] = "ShoutWarning",
    ["error:"] = "ShoutFailure",
    ["fatal error:"] = "ShoutFailure",
}

local function highlight_label(text, loc)
    local first = text:match("^%s*:?%s*()", loc.end_col + 1)
    local label = text:match("^([%a ]+:)", first)
    local group = labels[label]

    if group then
        loc.label_hl = group
        loc.label_start, loc.label_end = first - 1, first - 1 + #label
    end
end

function M.batch(state, settings, lines, skip, truncated_lines, row, owned)
    local builtin = settings.builtin_recognizers
    local custom = #settings.recognizers > 0 and settings.recognizers or nil

    local cache = { count = 0 }
    local locs

    for i, text in ipairs(lines) do
        local truncated = truncated_lines and truncated_lines[i]

        if truncated and text:match("^%s*g?make") then
            state.dirs = nil
        elseif not truncated and not track_directory(state, text) and i > skip then
            local loc, abandoned = recognize_line(state, text, cache, builtin, custom, owned)

            if abandoned then
                return
            end

            if loc then
                locs = locs or {}
                loc.row = row + i - skip - 1

                highlight_label(text, loc)
                locs[#locs + 1] = loc
            end
        end
    end

    return locs
end

return M

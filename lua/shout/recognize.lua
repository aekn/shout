local M = {}

local max_candidates = 32
local max_coordinate = 2147483647
local max_cached_paths = 1024
local max_dirs = 64

local colon_byte = (":"):byte()
local cmake_end = "^%s+%([^()]+%)%s*:?%s*$"

local make_prefixes = {
    { "^g?make%[%d+%]: %*%*%* %[()", "^:%s+.-%]" },
    { "^g?make: %*%*%* %[()",        "^:%s+.-%]" },
}

local prefixes = {
    ["-"] = { { "^%-%->%s+()",                "^%s*$" } },
    [":"] = { { "^:::%s+()",                  "^%s*$" } },
    a     = { { "^at%s+()",                   "^%s*$" } },
    I     = { { "^In file included from%s+()", "^[:,]?%s*$" } },
    f     = { { "^from%s+()",                  "^[:,]?%s*$" } },
    t     = {
        { "^thread '.-' %(%d+%) panicked at%s+()", "^:" },
        { "^thread '.-' panicked at%s+()",         "^:" },
    },
    m     = make_prefixes,
    g     = make_prefixes,
    ["#"] = {
        { "^#%d+%s+0x%x+%s+in%s+()", "^%s*$",                 true },
        { "^#%d+%s+()",              "^%s+%(.+%+0x%x+%)%s*$", true },
    },
    ["0"] = { { "^0x%x+%s+%d+%s+%(()", "^%)%s" } },
    C     = {
        { "^CMake Error at%s+()",           cmake_end },
        { "^CMake Warning at%s+()",         cmake_end },
        { "^CMake Warning %(dev%) at%s+()", cmake_end },
    },
}

local tracebacks = {
    F     = '^()File "(.-)", line (%d+)()',
    ["|"] = '^[|%s]+()File "(.-)", line (%d+)()',
}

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
    cands.count = cands.count + 1
    if cands.count > max_candidates then
        return false
    end

    local cand = candidate(
        filename, tonumber(line), tonumber(column), first - 1, after - 1
    )
    if cand then
        cands[#cands + 1] = cand
    end

    return true
end

local function colon_end(text, after, suffix, indented)
    if suffix then
        return text:match(suffix, after) and after or nil
    end

    if text:byte(after) == colon_byte then
        return after + 1
    end

    if after > #text
        or text:match("^%s*$", after)
        or text:match("^%s+%-%s+", after)
        or text:match("^%s+%+0x%x+%s*$", after)
        or (indented and text:match(cmake_end, after))
    then
        return after
    end
end

local function colon_candidates(cands, text, first, suffix, frame)
    local pos = first
    local count = 0

    while true do
        local colon, _, line, after = text:find(":(%d+)()", pos)
        if not colon then
            return true
        end

        count = count + 1
        if count > max_candidates then
            return false
        end

        local column, last = text:match("^:(%d+)()", after)
        local ending = last and colon_end(text, last, suffix, first > 1)

        if not ending then
            column = nil
            ending = colon_end(text, after, suffix, first > 1)
        end

        if ending then
            local start = first

            while start < colon do
                if not add_builtin(
                    cands, text:sub(start, colon - 1),
                    line, column, start, ending
                ) then
                    return false
                end

                if not frame then
                    break
                end

                start = text:match("%s+()", start)
                if not start then
                    break
                end
            end
        end

        pos = after
    end
end

local function paren_candidates(cands, text, first)
    local pos = first
    local count = 0

    while true do
        local paren, _, line, after = text:find("%((%d+)()", pos)
        if not paren then
            return true
        end

        count = count + 1
        if count > max_candidates then
            return false
        end

        local col, ending = text:match("^,%s*(%d+)%)()%s*:", after)
        ending = ending or text:match("^%)()%s*:", after)

        if ending and not add_builtin(
            cands, text:sub(first, paren - 1), line, col, first, ending
        ) then
            return false
        end

        pos = after
    end
end

local function builtin_candidates(text)
    local first = text:find("%S")
    if not first then
        return
    end

    local cands = { count = 0 }
    local key = text:sub(first, first)
    local rules = prefixes[key]

    if rules then
        for _, rule in ipairs(rules) do
            local start = text:match(rule[1], first)

            if start and not colon_candidates(
                cands, text, start, rule[2], rule[3]
            ) then
                return false
            end
        end
    end

    local traceback = tracebacks[key]
    if traceback then
        local start, path, line, after = text:match(traceback, first)

        if path
            and (after > #text or text:match("^[,%s]", after))
            and not add_builtin(cands, path, line, nil, start, after)
        then
            return false
        end
    end

    local pos = text:find(": line ", first, true)
    while pos do
        local named, _, line, after = text:find(": line (%d+)():", pos)
        if not named then
            break
        end

        if not add_builtin(
            cands, text:sub(first, named - 1), line, nil, first, after
        ) then
            return false
        end

        pos = after
    end

    if not colon_candidates(cands, text, first)
        or (text:find("(", first, true)
            and not paren_candidates(cands, text, first))
    then
        return false
    end

    cands.count = nil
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

    assert(
        type(values) == "table" and getmetatable(values) == nil,
        "expected candidate list"
    )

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

        assert(
            cand
                and valid_integer(cand.start_col, 0, #text)
                and valid_integer(cand.end_col, cand.start_col + 1, #text),
            "invalid candidate " .. i
        )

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

                local reason =
                    type(accepted) == "string" and accepted or "callback failed"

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
        local path = resolve_file(
            dirs and dirs[#dirs].path, cand.filename, cache
        )

        if path then
            if dirs and cand.filename:sub(1, 1) ~= "/" then
                for i = 1, #dirs - 1 do
                    local other = resolve_file(
                        dirs[i].path, cand.filename, cache
                    )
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
    local first = text:match("^%s*[:%-]?%s*()", loc.end_col + 1)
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
            local loc, abandoned = recognize_line(
                state, text, cache, builtin, custom, owned
            )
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

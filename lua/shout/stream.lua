local M = {}

local marker = " [line truncated]"
local control = "[%z\1-\8\10-\31\127]"
local overwrite = "^[^%z\1-\8\10-\12\14-\31\127]*\r()[^%z\1-\8\10-\31\127]"

M.min_limit = #marker

function M.new(limit)
    return { text = "", limit = limit }
end

local function complete_prefix(text)
    local i = #text

    if i == 0 or text:byte(i) < 128 then
        return text
    end

    while i > 0 and text:byte(i) >= 128 and text:byte(i) < 192 do
        i = i - 1
    end

    local b = text:byte(i)
    local width = b and (
        b >= 240 and b <= 244 and 4
        or b >= 224 and b <= 239 and 3
        or b >= 194 and b <= 223 and 2
        or 1
    )

    if width and #text - i + 1 < width then
        return text:sub(1, i - 1)
    end

    return text
end

local function push(s, text, first, last)
    if s.truncated then
        return
    end

    if #s.text + last - first + 1 <= s.limit then
        s.text = s.text .. text:sub(first, last)
        return
    end

    local keep = s.limit - #marker
    local prefix = s.text:sub(1, keep)
    local room = keep - #prefix

    s.text = complete_prefix(prefix .. text:sub(first, first + room - 1)) .. marker
    s.truncated = true
end

local function consume(s, text)
    if s.truncated and not s.cr and not s.escape
        and not text:find("\r", 1, true) and not text:find("\27", 1, true)
    then
        return
    end

    local i, crs = 1, 0

    while i <= #text do
        local byte = text:byte(i)

        if s.escape == "esc" then
            if byte == 91 then
                s.escape = "csi"
            elseif byte == 93
                or byte == 80
                or byte == 88
                or byte == 94
                or byte == 95
            then
                s.escape = "string"
            elseif byte < 32 or byte >= 48 then
                s.escape = nil
            end
        elseif s.escape == "csi" then
            if byte >= 64 and byte <= 126 then
                s.escape = nil
            end
        elseif s.escape == "string" then
            if byte == 7 then
                s.escape = nil
            elseif byte == 27 then
                s.escape = "st"
            end
        elseif s.escape == "st" then
            if byte == 92 then
                s.escape = nil
            else
                s.escape = "string"
            end
        elseif byte == 27 then
            s.escape = "esc"
        elseif byte == 13 then
            s.cr = true
            crs = crs + 1

            if crs == 2 then
                local first = text:match(overwrite, i) or text:find("[^\r]", i + 1)
                i = (first or #text + 1) - 1
            end
        elseif byte == 9 or (byte >= 32 and byte ~= 127) then
            if s.cr then
                s.text, s.truncated, s.cr = "", nil, nil
            end

            local next_control = text:find(control, i)
            local last = next_control and next_control - 1 or #text

            push(s, text, i, last)
            i = last
        end

        i = i + 1
    end
end

function M.preview(s)
    return complete_prefix(s.text)
end

local function finish(s)
    local text, truncated = M.preview(s), s.truncated

    s.text, s.truncated, s.cr, s.escape = "", nil, nil, nil

    return text, truncated
end

function M.flush(s)
    if s.text ~= "" then
        return finish(s)
    end
end

function M.feed(s, data)
    local lines, truncated = {}, nil

    for i, text in ipairs(data) do
        if i < #data
            and s.text == ""
            and not s.escape
            and not s.cr
            and #text <= s.limit
            and (not text:find("%c") or not text:find(control))
        then
            lines[#lines + 1] = complete_prefix(text)
        else
            consume(s, text)

            if i < #data then
                local line, cut = finish(s)
                lines[#lines + 1] = line

                if cut then
                    truncated = truncated or {}
                    truncated[#lines] = true
                end
            end
        end
    end

    return lines, truncated
end

return M

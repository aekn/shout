local M = {}

local Stream = {}
Stream.__index = Stream

local truncation_marker = "[line truncated] "

local function append(self, text)
    self.tail = self.tail .. text
    if #self.tail <= self.max_line then
        return
    end

    if self.max_line <= #truncation_marker + 8 then
        self.tail = self.tail:sub(-self.max_line)
        return
    end

    local start = #self.tail - (self.max_line - #truncation_marker) + 1

    while start <= #self.tail do
        local byte = self.tail:byte(start)
        if byte < 0x80 or byte >= 0xc0 then
            break
        end
        start = start + 1
    end

    self.tail = truncation_marker .. self.tail:sub(start)
end

function Stream:feed(data)
    local lines = {}
    local pos = 1
    local n = #data

    while pos <= n do
        if self.carriage_return then
            self.carriage_return = false

            if data:sub(pos, pos) == "\n" then
                lines[#lines + 1] = self.tail
                self.tail = ""
                pos = pos + 1
            else
                self.tail = ""
            end
        elseif self.escape then
            local c = data:sub(pos, pos)

            if self.escape == "esc" then
                if c == "[" then
                    self.escape = "csi"
                elseif c == "]" or c == "P" or c == "_" or c == "^" then
                    self.escape = "string"
                else
                    self.escape = nil
                end
            elseif self.escape == "csi" then
                local byte = c:byte()
                if byte >= 0x40 and byte <= 0x7e then
                    self.escape = nil
                end
            elseif self.escape == "string" then
                if c == "\7" then
                    self.escape = nil
                elseif c == "\27" then
                    self.escape = "string_esc"
                end
            else
                if c == "\\" then
                    self.escape = nil
                else
                    self.escape = "string"
                end
            end

            pos = pos + 1
        else
            local i = data:find("%c", pos)
            if not i then
                append(self, data:sub(pos))
                break
            end

            if i > pos then
                append(self, data:sub(pos, i - 1))
            end

            local c = data:sub(i, i)
            if c == "\27" then
                self.escape = "esc"
            elseif c == "\n" then
                lines[#lines + 1] = self.tail
                self.tail = ""
            elseif c == "\r" then
                self.carriage_return = true
            elseif c == "\t" then
                append(self, c)
            end

            pos = i + 1
        end
    end

    return lines, self.tail
end

function M.new(max_line)
    return setmetatable({
        tail = "",
        escape = nil,
        carriage_return = false,
        max_line = max_line or 8192,
    }, Stream)
end

return M

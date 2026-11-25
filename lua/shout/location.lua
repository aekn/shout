local M = {}

local Index = {}
Index.__index = Index

local formats = {
    '^%s*()File "(.-)", line (%d+)',
    '^%s*%-%->%s+()(.+):(%d+):(%d+)()%s*$',
    '^%s*()(.-)%((%d+),(%d+)%)()%s*:',
    '^%s*()(.-):(%d+):(%d+):',
    '^%s*()(.-):(%d+):',
}

local function absolute(cwd, path)
    if path:sub(1, 1) == "/" then
        return vim.fs.normalize(path, { plain = true })
    end

    return vim.fs.normalize(cwd .. "/" .. path, { plain = true })
end

local function resolve(cwd, filename)
    if not filename or filename == "" or filename:find("[%z\r\n]") then
        return nil
    end

    local path = absolute(cwd, filename)
    local stat = vim.uv.fs_stat(path)
    if not stat or stat.type ~= "file" then
        return nil
    end

    return path
end

function M.parse(text, cwd)
    for _, pattern in ipairs(formats) do
        local _, stop, start, filename, row, column, after = text:find(pattern)
        if start then
            local line = tonumber(row)
            local col = tonumber(column)
            if not line or line < 1 or (col and col < 1) then
                return nil
            end

            local path = resolve(cwd, filename)
            if not path then
                return nil
            end

            local item = {
                path = path,
                line = line,
                column = col or 1,
                link_start = start - 1,
                link_end = after and after - 1 or stop,
            }

            local spaces, label = text:sub(stop + 1):match("^(%s*)([%a ]+):")
            if label == "error" or label == "fatal error" or label == "warning" then
                item.severity = label == "warning" and "warning" or "error"
                item.severity_start = stop + #spaces
                item.severity_end = item.severity_start + #label + 1
            end

            return item
        end
    end
end

function Index:clear()
    self.items = {}
    self.selected = nil
    self.dirs = { self.cwd }
end

function Index:feed(text, id)
    local entering = text:match("^%s*[%w_-]*make[^:]*: Entering directory ['`](.-)['`]")
    if entering then
        self.dirs[#self.dirs + 1] = absolute(self.dirs[#self.dirs], entering)
        return
    end

    local leaving = text:match("^%s*[%w_-]*make[^:]*: Leaving directory ['`](.-)['`]")
    if leaving then
        local current = self.dirs[#self.dirs]
        if #self.dirs > 1 and absolute(self.dirs[#self.dirs - 1], leaving) == current then
            table.remove(self.dirs)
        else
            self.dirs = { self.cwd }
        end
        return
    end

    local item = M.parse(text, self.dirs[#self.dirs])
    if item then
        item.id = id
        self.items[#self.items + 1] = item
    end

    return item
end

function Index:trim(first_retained)
    if not self.items[1] or self.items[1].id >= first_retained then
        return
    end

    local removed = 0
    for _, item in ipairs(self.items) do
        if item.id >= first_retained then
            break
        end
        removed = removed + 1
    end

    local kept = {}
    for i = removed + 1, #self.items do
        kept[#kept + 1] = self.items[i]
    end
    self.items = kept

    if self.selected then
        local index = self.selected - removed
        self.selected = index >= 1 and index or nil
    end
end

function Index:step(direction)
    local index = self.selected
    if not index then
        index = direction > 0 and 0 or #self.items + 1
    end

    index = index + direction
    return index, self.items[index]
end

function Index:at(id)
    for index, item in ipairs(self.items) do
        if item.id == id then
            return index, item
        end
    end
end

function Index:select(index)
    self.selected = index
end

function M.new(cwd)
    local index = setmetatable({ cwd = cwd }, Index)
    index:clear()
    return index
end

return M

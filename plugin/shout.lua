if vim.g.loaded_shout then
    return
end

vim.g.loaded_shout = true

local function complete(lead, line, pos)
    local shell = line:sub(1, pos):match("%f[%a]Sh!?%s+(.*)$")

    if not shell or lead:find("[\"'\\|;&<>]") then
        return {}
    end

    local matches = vim.fn.getcompletion(shell, "shellcmdline", 1)

    for i, match in ipairs(matches) do
        matches[i] = vim.fn.escape(match, " \t\\\"'$`!&;|<>*?[](){}#")
    end

    return matches
end

local descriptions = {
    Sh = "Run shell command",
    Sho = "Open Shout buffer",
    Shh = "Stop job",
    Shn = "Next source location",
    Shp = "Previous source location",
}

for name, desc in pairs(descriptions) do
    vim.api.nvim_create_user_command(name, function(args)
        require("shout").command(name, args)
    end, {
        addr = "buffers",
        range = true,
        bang = name == "Sh",
        nargs = name == "Sh" and "*" or nil,
        complete = name == "Sh" and complete or nil,
        bar = name ~= "Sh",
        desc = desc,
    })
end

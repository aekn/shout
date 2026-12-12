local count = 0

for _, dir in ipairs({ "lua", "plugin", "tests" }) do
    for _, file in ipairs(vim.fn.glob(dir .. "/**/*.lua", false, true)) do
        assert(loadfile(file))
        count = count + 1
    end
end

print("syntax checks: " .. count .. " files passed")

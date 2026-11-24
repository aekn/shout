local files = {
    "plugin/shout.lua",
    "lua/shout/init.lua",
    "lua/shout/dial.lua",
    "lua/shout/location.lua",
    "lua/shout/output.lua",
    "lua/shout/process.lua",
    "lua/shout/stream.lua",
    "tests/check_syntax.lua",
    "tests/test_pure.lua",
    "tests/test_nvim.lua",
    "tests/test_output.lua",
    "tests/test_session.lua",
    "tests/test_process.lua",
}

for _, filename in ipairs(files) do
    assert(loadfile(filename))
end

print("syntax checks: " .. #files .. " files passed")

package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

local dial = require("shout.dial")
local stream = require("shout.stream")

local checked = 0

local function expect(actual, expected)
    checked = checked + 1
    assert(actual == expected,
        string.format("expected %q, got %q", tostring(expected), tostring(actual)))
end

dial.set("1", "make test")
dial.set("cc", "clang -std=c23 -Wall -Wextra -pedantic")
dial.set("zip", [[zip -r -X "foo-$(date +%m%d-%H%M).zip" foo -x '*/.DS_Store']])

expect(dial.expand("@1"), "make test")
expect(dial.expand("@cc main.c"), "clang -std=c23 -Wall -Wextra -pedantic main.c")
expect(dial.expand("echo @cc"), "echo @cc")
expect(dial.expand("@missing"), nil)
expect(dial.complete("@cc")[1], "clang -std=c23 -Wall -Wextra -pedantic")
expect(dial.complete("@c")[1], "@cc")
expect(dial.complete("@zip")[1], dial.expand("@zip"))
expect(#dial.complete("@missing"), 0)

local decoder = stream.new()
local lines, tail = decoder:feed("hello\r")
expect(#lines, 0)
expect(tail, "hello")

lines, tail = decoder:feed("\nworld\npartial")
expect(lines[1], "hello")
expect(lines[2], "world")
expect(tail, "partial")

decoder = stream.new()
lines, tail = decoder:feed("first\rsecond\n")
expect(lines[1], "second")
expect(tail, "")

decoder = stream.new()
lines, tail = decoder:feed("\27[31mred\27[")
expect(tail, "red")

lines, tail = decoder:feed("0m text\n")
expect(lines[1], "red text")

decoder = stream.new()
lines, tail = decoder:feed("\27]0;secret\27\\visible\n")
expect(lines[1], "visible")

decoder = stream.new(5)
lines, tail = decoder:feed("abcdefghij")
expect(tail, "fghij")

decoder = stream.new(40)
lines, tail = decoder:feed(string.rep("x", 100))
expect(#tail <= 40, true)
expect(tail:sub(1, 17), "[line truncated] ")

local sample = "before\27[31m red\27[0m\nprogress\rreplaced\nend"
local reference = stream.new()
local full, final = reference:feed(sample)
for cut = 1, #sample - 1 do
    local fragmented = stream.new()
    local a = fragmented:feed(sample:sub(1, cut))
    local b, tail = fragmented:feed(sample:sub(cut + 1))
    for _, line in ipairs(b) do
        a[#a + 1] = line
    end
    expect(table.concat(a, "\n"), table.concat(full, "\n"))
    expect(tail, final)
end

local previous_vim = vim
vim = {
    trim = function(text)
        return text:match("^%s*(.-)%s*$")
    end,
    fs = {
        normalize = function(path)
            return path
        end,
    },
    uv = {
        fs_stat = function(path)
            if path == "/project/src/main.c"
                or path == "/project/main.py"
                or path == "/project/main.rs"
                or path == "/project/build/src/a.c"
                or path == "/project/src/a.c"
                or path == "/project/src/é.c"
                or path == "/project/sub dir/source file.c"
            then
                return { type = "file" }
            end
        end,
    },
}

local location = dofile("lua/shout/location.lua")

local item = location.parse("src/main.c:18:12: error: test", "/project")
expect(item.path, "/project/src/main.c")
expect(item.line, 18)
expect(item.column, 12)
expect(item.link_start, 0)
expect(item.link_end, #"src/main.c:18:12:")
expect(item.severity, "error")
expect(item.severity_start, #"src/main.c:18:12: ")
expect(item.severity_end, #"src/main.c:18:12: error:")

item = location.parse('  File "main.py", line 7, in main', "/project")
expect(item.line, 7)
expect(item.link_start, 2)
expect(item.link_end, #('  File "main.py", line 7'))
expect(item.severity, nil)

item = location.parse("  --> main.rs:8:2", "/project")
expect(item.column, 2)
expect(item.link_start, 6)
expect(item.link_end, #"  --> main.rs:8:2")

local diagnostics = {
    { "  src/a.c:3:9: warning: mentions error: later", "src/a.c:3:9:", "warning:" },
    { "src/é.c:12:4: fatal error: test", "src/é.c:12:4:", "fatal error:" },
    { "sub dir/source file.c(5,8): error: test", "sub dir/source file.c(5,8)", "error:" },
    { "main.py:6: warning: test", "main.py:6:", "warning:" },
}

for _, diagnostic in ipairs(diagnostics) do
    local text, link, severity = unpack(diagnostic)
    item = assert(location.parse(text, "/project"))
    expect(text:sub(item.link_start + 1, item.link_end), link)
    expect(text:sub(item.severity_start + 1, item.severity_end), severity)
end

item = location.parse("src/main.c:18:12: note: ignored", "/project")
expect(item.severity, nil)
expect(location.parse("src/main.c:0:1: error: invalid line", "/project"), nil)
expect(location.parse("src/main.c:1:0: error: invalid column", "/project"), nil)
expect(location.parse("missing.c:1: error: missing", "/project"), nil)

local index = location.new("/project")
index:feed("src/main.c:2:3: error: first", 1)
index:feed("src/main.c:4:1: warning: second", 2)
index:feed("src/main.c:5:1: error: third", 3)

local pos, first = index:step(1)
expect(pos, 1)
expect(first.id, 1)

index:select(pos)
pos, item = index:step(1)
expect(item.id, 2)

index:select(pos)
index:trim(2)
expect(#index.items, 2)
expect(index.items[1].id, 2)
expect(index.selected, 1)

pos, item = index:at(3)
expect(pos, 2)
expect(item.id, 3)

index:trim(4)
expect(#index.items, 0)
expect(index.selected, nil)

index = location.new("/project")
index:feed("make[1]: Entering directory '/project/build'", 4)

item = index:feed("src/a.c:9:1: error: failed", 5)
expect(item.path, "/project/build/src/a.c")

index:feed("make[1]: Leaving directory '/project/build'", 6)

item = index:feed("src/main.c:10:1: error: failed", 7)
expect(item.path, "/project/src/main.c")

vim = previous_vim

print(string.format("pure tests: %d assertions passed", checked))

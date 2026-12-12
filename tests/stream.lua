package.path = "./lua/?.lua;" .. package.path

local stream = require("shout.stream")

local s = stream.new()

assert(#stream.feed(s, { "abc" }) == 0)

local lines = stream.feed(s, { "def", "second", "third" })

assert(#lines == 2 and lines[1] == "abcdef" and lines[2] == "second")
assert(#stream.feed(s, { "" }) == 0)
assert(stream.flush(s) == "third")

lines = stream.feed(s, { "", "a\r", "a\nb", "" })

assert(#lines == 3 and lines[1] == "" and lines[2] == "a" and lines[3] == "ab")
assert(stream.flush(s) == nil)
assert(stream.flush(s) == nil)

local long = string.rep("x", 10000)

assert(#stream.feed(s, { long }) == 0)
assert(#s.text == 8192 and s.truncated)

local truncated

lines, truncated = stream.feed(s, { "extra", "normal", "" })

assert(truncated[1] and not truncated[2])
assert(#lines[1] == 8192 and lines[1]:match(" %[line truncated%]$"))
assert(lines[2] == "normal" and not s.truncated)

local text = "one\n\ntwo\r\nlast"

for i = 1, #text - 1 do
    local decoder = stream.new()
    local got = {}

    for _, part in ipairs({ text:sub(1, i), text:sub(i + 1) }) do
        local data = {}

        for item in (part .. "\n"):gmatch("(.-)\n") do
            data[#data + 1] = item
        end

        for _, line in ipairs(stream.feed(decoder, data)) do
            got[#got + 1] = line
        end
    end

    got[#got + 1] = stream.flush(decoder)

    assert(table.concat(got, "|") == "one||two|last")
end

print("stream tests passed")

local sample = "\27[31mred\27[0m\n\27]8;;https://example.invalid\27\\link\27]8;;\7\n"
    .. "10%\r100%\r\n\27Pignored\27\\ok\n\t\207\128\nend"
local expected = "red|link|100%|ok|\t\207\128|end"

for i = 1, #sample - 1 do
    local decoder, got = stream.new(), {}

    for _, part in ipairs({ sample:sub(1, i), sample:sub(i + 1) }) do
        local data = {}

        for item in (part .. "\n"):gmatch("(.-)\n") do
            data[#data + 1] = item
        end

        for _, line in ipairs(stream.feed(decoder, data)) do
            got[#got + 1] = line
        end
    end

    got[#got + 1] = stream.flush(decoder)

    assert(
        table.concat(got, "|") == expected,
        "split " .. i .. ": " .. table.concat(got, "|")
    )
end

local decoder = stream.new()

stream.feed(decoder, { "abc\207" })
assert(stream.preview(decoder) == "abc")

stream.feed(decoder, { "\128" })
assert(stream.preview(decoder) == "abc\207\128")

stream.feed(decoder, { "\rnew" })
assert(stream.preview(decoder) == "new")

print("control sequence and live preview tests passed")

local literal, cut = stream.feed(stream.new(), { "literal [line truncated]", "" })

assert(literal[1] == "literal [line truncated]" and not cut)

local partial = stream.new()

stream.feed(partial, { long })

local flushed, was_cut = stream.flush(partial)

assert(#flushed == 8192 and was_cut and stream.flush(partial) == nil)

local recovery = stream.feed(stream.new(), { "\27]unterminated", "ordinary", "" })

assert(recovery[1] == "" and recovery[2] == "ordinary")

print("truncation metadata and recovery tests passed")

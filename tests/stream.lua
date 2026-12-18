package.path = "./lua/?.lua;" .. package.path
local stream = require("shout.stream")

local sample = "one\n\n\27[31mred\27[0m\n"
    .. "\27]8;;https://example.invalid\27\\link\27]8;;\7\n"
    .. "10%\r100%\r\n\27Pignored\27\\ok\n\t\207\128\nend"
local expected = "one||red|link|100%|ok|\t\207\128|end"

for split = 1, #sample - 1 do
    local s, got = stream.new(), {}

    for _, chunk in ipairs({ sample:sub(1, split), sample:sub(split + 1) }) do
        local data = {}

        for line in (chunk .. "\n"):gmatch("(.-)\n") do
            data[#data + 1] = line
        end

        for _, line in ipairs(stream.feed(s, data)) do
            got[#got + 1] = line
        end
    end

    got[#got + 1] = stream.flush(s)
    assert(table.concat(got, "|") == expected, "split at byte " .. split)
    assert(stream.flush(s) == nil)
end

print("PASS chunk boundaries, control sequences, flush")

local s = stream.new()

stream.feed(s, { "abc\207" })
assert(stream.preview(s) == "abc")

stream.feed(s, { "\128" })
assert(stream.preview(s) == "abc\207\128")

stream.feed(s, { "\rnew" })
assert(stream.preview(s) == "new")

print("PASS live preview, UTF-8 boundaries, carriage returns")

s = stream.new()
local long = string.rep("x", 10000)

stream.feed(s, { long })
local lines, cut = stream.feed(s, { long, "literal [line truncated]", "" })

assert(#lines[1] == 8192 and lines[1]:match(" %[line truncated%]$"))
assert(cut[1] and not cut[2] and lines[2] == "literal [line truncated]")

stream.feed(s, { long })
stream.feed(s, { "\rrecovered" })

local line, truncated = stream.flush(s)
assert(line == "recovered" and not truncated)

stream.feed(s, { long })
line, truncated = stream.flush(s)
assert(#line == 8192 and truncated)

print("PASS line limit, literal markers, truncation recovery")

local recovery = stream.feed(stream.new(), { "\27]unterminated", "ordinary", "" })
assert(recovery[1] == "" and recovery[2] == "ordinary")

print("PASS unterminated control sequence recovery")

-- Version 1 archive blocks. Never execute text from a database. Length-prefixed
-- strings allow arbitrary titles, including delimiters and line breaks.
local ffi = require("ffi")
ffi.cdef[[
unsigned long compressBound(unsigned long);
int compress2(unsigned char *, unsigned long *, const unsigned char *, unsigned long, int);
int uncompress(unsigned char *, unsigned long *, const unsigned char *, unsigned long);
]]
-- KOReader resolves bundled libraries with loadlib, including on Android.
local z = ffi.loadlib and ffi.loadlib("z", 1) or ffi.load("z")

local Codec = {}
local MAX = 128 * 1024
local function transform(input, capacity, compress)
    local buffer = ffi.new("unsigned char[?]", capacity)
    local size = ffi.new("unsigned long[1]", capacity)
    local status
    if compress then status = z.compress2(buffer, size, input, #input, 1)
    else status = z.uncompress(buffer, size, input, #input) end
    assert(status == 0, "Cannot process battery history block")
    return ffi.string(buffer, tonumber(size[0]))
end

-- Bindings differ in how they read binary strings. Use hex only in transit.
local hex, byte = {}, {}
for i = 0, 255 do
    local char, pair = string.char(i), string.format("%02X", i)
    hex[char], byte[pair] = pair, char
end

--- How many of these rows surely fit in a block: all, unless their titles are long.
function Codec.fits(rows, columns)
    local size = 2
    for i, row in ipairs(rows) do
        for _, key in ipairs(columns) do
            size = size + (type(row[key]) == "string" and #row[key] + 8 or 26) -- at most: a number has 24 characters
        end
        if size > MAX then return math.max(1, i - 1) end
    end
    return #rows
end

function Codec.pack(rows, columns)
    local parts = { "1;" }
    for _, row in ipairs(rows) do
        for _, key in ipairs(columns) do
            local v = row[key]
            if v == nil then parts[#parts + 1] = "-"
            elseif type(v) == "string" then parts[#parts + 1] = #v .. ":" .. v
            else parts[#parts + 1] = "#" .. string.format("%.17g", v) .. ";" end
        end
    end
    local raw = table.concat(parts)
    assert(#raw <= MAX, "History block too large")
    local packed = transform(raw, tonumber(z.compressBound(#raw)), true)
    assert(transform(packed, #raw, false) == raw, "History verification failed")
    return (packed:gsub(".", hex))
end

function Codec.unpack(encoded, columns)
    assert(#encoded <= 2 * (MAX + 1024) and #encoded % 2 == 0)
    local data = encoded:gsub("..", byte)
    local raw = transform(data, MAX, false)
    assert(raw:sub(1, 2) == "1;", "Unknown battery archive format")
    local rows, pos = {}, 3
    while pos <= #raw do
        local row = {}
        for _, key in ipairs(columns) do
            local tag = raw:sub(pos, pos)
            if tag == "-" then pos = pos + 1
            elseif tag == "#" then
                local stop = assert(raw:find(";", pos, true))
                row[key] = assert(tonumber(raw:sub(pos + 1, stop - 1)))
                pos = stop + 1
            else
                local stop = assert(raw:find(":", pos, true))
                local n = assert(tonumber(raw:sub(pos, stop - 1)))
                assert(n >= 0 and stop + n <= #raw)
                row[key], pos = raw:sub(stop + 1, stop + n), stop + n + 1
            end
        end
        rows[#rows + 1] = row
    end
    return rows
end

return Codec

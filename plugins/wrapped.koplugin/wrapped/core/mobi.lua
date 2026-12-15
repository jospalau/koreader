--[[--
Finds the cover image inside a MOBI / AZW / AZW3 file. Pure Lua (file I/O only).

Why: KOReader's cover cache often has no cover for MOBI files (on the owner's
Kindle most .mobi rows say cover_fetched=Y but has_cover=NULL), and when it has
one it is a 78x117 thumbnail. The book file itself carries the original image.

Format (PalmDB + MOBI header + EXTH metadata):
  PalmDB header: 78 bytes; type+creator "BOOKMOBI" at 60; record count (u16) at 76;
                 then 8 bytes per record, the first 4 being the record's file offset.
  Record 0:      PalmDOC header (compression u16 at 0, text record count u16 at 8),
                 then the MOBI header: "MOBI" at 16, header length (u32) at 20,
                 version at 36, first image record index at 108, EXTH flags at 128
                 (0x40 = an EXTH block follows), extra-data flags (u16) at 242.
  EXTH:          "EXTH", length, record count, then records {type u32, length u32, data};
                 type 201 = cover offset, 202 = thumbnail offset (relative to the first image record).

Where the cover is, in the order we try (checked against the owner's books):
  1. EXTH 201 (cover) or 202 (thumbnail): set by Calibre when the book has cover metadata.
  2. The <guide><reference type="cover" filepos=N>: the first image at or after N.
  3. The first <img recindex="..."> (MOBI 6) or kindle:embed:XXXX (KF8) in the text.
     Calibre puts the cover page first, so this is the cover when 1. and 2. are missing.
     Books without a cover often start with a logo or an ornament, so this guess is
     only accepted if the image looks like a cover (see plausible()).
Only the headers, a few text records and the chosen image record are read, never the whole book.
--]]

local bit = require("bit")
local band, bor, bxor, lshift, rshift = bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift
local char, concat, floor, min = string.char, table.concat, math.floor, math.min

local mobi = {}

local function u16(s, i) local a, b = s:byte(i, i + 1); return a * 256 + b end
local function u32(s, i) local a, b, c, d = s:byte(i, i + 3); return ((a * 256 + b) * 256 + c) * 256 + d end

local NONE = 0xFFFFFFFF
local MAX_RECORD = 20 * 1024 * 1024
local TEXT_RECORDS_SCANNED = 4      -- 16 KB of text is plenty to reach the first image
local GUIDE_RECORDS_MAX = 64        -- don't decompress more than 256 KB to follow a guide link

--- Image kind from magic bytes: "jpeg", "png", "gif" or nil.
function mobi.image_kind(bytes)
    if not bytes or #bytes < 4 then return nil end
    if bytes:sub(1, 3) == "\255\216\255" then return "jpeg" end
    if bytes:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
    if bytes:sub(1, 4) == "GIF8" then return "gif" end
    return nil
end

--- Pixel size of a JPEG / PNG / GIF held in a string: w, h (or nil).
function mobi.image_size(bytes)
    local kind = mobi.image_kind(bytes)
    if kind == "png" and #bytes >= 24 then
        return u32(bytes, 17), u32(bytes, 21)
    elseif kind == "gif" and #bytes >= 10 then
        local function le16(i) return bytes:byte(i) + bytes:byte(i + 1) * 256 end
        return le16(7), le16(9)
    elseif kind == "jpeg" then
        local i = 3
        while i + 9 <= #bytes do
            if bytes:byte(i) ~= 0xFF then return nil end
            local marker = bytes:byte(i + 1)
            if marker == 0xFF then
                i = i + 1  -- fill byte
            elseif marker == 0xD8 or (marker >= 0xD0 and marker <= 0xD7) or marker == 0x01 then
                i = i + 2
            else
                local len = u16(bytes, i + 2)
                -- SOF0..SOF15 except DHT (C4), JPG (C8), DAC (CC) carry the frame size
                if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
                    return u16(bytes, i + 7), u16(bytes, i + 5)
                end
                i = i + 2 + len
            end
        end
    end
    return nil
end

--- Does a guessed image look like a book cover? Rejects logos (landscape, tiny),
--- ornaments and blank spacer images (tiny files). EXTH covers are never filtered.
function mobi.plausible(bytes)
    if not bytes or #bytes < 4096 then return false end
    local w, h = mobi.image_size(bytes)
    if not w or w == 0 then return false end
    return h >= 300 and h >= w * 1.1 and h <= w * 2.2
end

--- PalmDOC (LZ77-style) decompression of one text record. Returns a string.
function mobi.palmdoc(src)
    local out, n = {}, 0
    local i, len = 1, #src
    while i <= len do
        local c = src:byte(i); i = i + 1
        if c >= 1 and c <= 8 then              -- copy the next c bytes literally
            for k = 0, c - 1 do n = n + 1; out[n] = src:byte(i + k) or 0 end
            i = i + c
        elseif c <= 0x7F then                  -- literal byte (0x00, 0x09..0x7F)
            n = n + 1; out[n] = c
        elseif c >= 0xC0 then                  -- space + (c xor 0x80)
            n = n + 1; out[n] = 32
            n = n + 1; out[n] = bxor(c, 0x80)
        else                                   -- 0x80..0xBF: back reference
            local pair = bor(lshift(c, 8), src:byte(i) or 0); i = i + 1
            local dist = rshift(band(pair, 0x3FFF), 3)
            local count = band(pair, 7) + 3
            if dist < 1 or dist > n then break end  -- corrupt data: stop, keep what we have
            for _ = 1, count do n = n + 1; out[n] = out[n - dist] end
        end
    end
    local parts = {}
    for s = 1, n, 4096 do parts[#parts + 1] = char(unpack(out, s, min(s + 4095, n))) end
    return concat(parts)
end

--- Strips the trailing entries that MOBI appends to text records (extra-data flags).
function mobi.strip_trailing(data, flags)
    local function entry_size(d)  -- backward varint over the last 4 bytes (calibre's algorithm)
        local num = 0
        for k = math.max(1, #d - 3), #d do
            local v = d:byte(k)
            if band(v, 0x80) ~= 0 then num = 0 end
            num = bor(lshift(num, 7), band(v, 0x7F))
        end
        return num
    end
    local f = rshift(flags, 1)
    while f > 0 do
        if band(f, 1) == 1 then
            local size = entry_size(data)
            if size <= 0 or size > #data then return data end
            data = data:sub(1, #data - size)
        end
        f = rshift(f, 1)
    end
    if band(flags, 1) == 1 and #data > 0 then
        data = data:sub(1, #data - (band(data:byte(#data), 3) + 1))
    end
    return data
end

local BASE32 = "0123456789ABCDEFGHIJKLMNOPQRSTUV"
local function base32(s)
    local v = 0
    for k = 1, #s do
        local d = BASE32:find(s:sub(k, k):upper(), 1, true)
        if not d then return nil end
        v = v * 32 + (d - 1)
    end
    return v
end

--- 1-based image numbers referenced in a piece of book text, in reading order.
function mobi.image_refs(text, from)
    local refs = {}
    from = from or 1
    -- (Lua 5.1 / LuaJIT gmatch has no start argument, so filter by position)
    for pos, num in text:gmatch('()recindex="?(%d+)') do
        if pos >= from then refs[#refs + 1] = { pos, tonumber(num) } end
    end
    for pos, code in text:gmatch("()kindle:embed:(%w+)") do
        if pos >= from then refs[#refs + 1] = { pos, base32(code) } end
    end
    table.sort(refs, function(a, b) return a[1] < b[1] end)
    local list = {}
    for _, r in ipairs(refs) do if r[2] and r[2] > 0 then list[#list + 1] = r[2] end end
    return list
end

--- Parses the headers. Returns a book table or nil, reason.
local function open_book(f)
    local size = f:seek("end")
    f:seek("set", 0)
    local hdr = f:read(78)
    if not hdr or #hdr < 78 then return nil, "too short" end
    if hdr:sub(61, 68) ~= "BOOKMOBI" then return nil, "not a MOBI file" end
    local n = u16(hdr, 77)
    local list = f:read(n * 8)
    if not list or #list < n * 8 then return nil, "truncated record list" end
    local offsets = {}
    for i = 1, n do offsets[i] = u32(list, (i - 1) * 8 + 1) end
    offsets[n + 1] = size

    f:seek("set", offsets[1])
    local r0 = f:read(min(offsets[2] - offsets[1], 65536))
    if not r0 or #r0 < 132 or r0:sub(17, 20) ~= "MOBI" then return nil, "no MOBI header" end
    local header_len = u32(r0, 21)
    local book = {
        f = f, n = n, offsets = offsets,
        compression = u16(r0, 1),
        text_records = u16(r0, 9),
        first_image = u32(r0, 109),
        extra_flags = (header_len + 16 >= 0xF4 and #r0 >= 0xF4) and u16(r0, 0xF3) or 0,
    }
    if floor(u32(r0, 129) / 0x40) % 2 == 1 then
        local p = 16 + header_len + 1
        if r0:sub(p, p + 3) == "EXTH" then
            local count = u32(r0, p + 8)
            p = p + 12
            for _ = 1, count do
                if p + 8 > #r0 then break end
                local typ, len = u32(r0, p), u32(r0, p + 4)
                if typ == 201 and len >= 12 then book.cover_off = u32(r0, p + 8) end
                if typ == 202 and len >= 12 then book.thumb_off = u32(r0, p + 8) end
                -- 100 = creator (one record per author), 503 = full title (text, UTF-8)
                if typ == 100 and len > 8 then
                    book.authors = book.authors or {}
                    book.authors[#book.authors + 1] = r0:sub(p + 8, p + len - 1)
                end
                if typ == 503 and len > 8 then book.title = r0:sub(p + 8, p + len - 1) end
                if len < 8 then break end
                p = p + len
            end
        end
    end
    return book
end

local function record(book, index)  -- 0-based record index -> bytes
    if index < 0 or index >= book.n then return nil end
    local from, to = book.offsets[index + 1], book.offsets[index + 2]
    if to <= from or to - from > MAX_RECORD then return nil end
    book.f:seek("set", from)
    return book.f:read(to - from)
end

local function text(book, count)  -- first `count` text records, decompressed
    if book.compression ~= 1 and book.compression ~= 2 then return nil end  -- HUFF/CDIC: skip
    local parts = {}
    for i = 1, min(count, book.text_records) do
        local raw = record(book, i)
        if not raw then break end
        raw = mobi.strip_trailing(raw, book.extra_flags)
        parts[#parts + 1] = book.compression == 2 and mobi.palmdoc(raw) or raw
    end
    return concat(parts)
end

local function image(book, number)  -- 1-based image number -> bytes, kind
    if book.first_image == NONE then return nil end
    local bytes = record(book, book.first_image + number - 1)
    local kind = mobi.image_kind(bytes)
    if kind then return bytes, kind end
end

--- Reads the cover from an open file handle.
--- Returns bytes, kind, how ("exth_cover" | "exth_thumb" | "guide_cover" | "first_text_image"),
--- or nil, reason.
function mobi.cover_from_handle(f)
    local book, err = open_book(f)
    if not book then return nil, err end
    if book.first_image == NONE then return nil, "no images" end

    for _, t in ipairs({ { book.cover_off, "exth_cover" }, { book.thumb_off, "exth_thumb" } }) do
        if t[1] and t[1] ~= NONE then
            local bytes, kind = image(book, t[1] + 1)
            if bytes then return bytes, kind, t[2] end
        end
    end

    local head = text(book, TEXT_RECORDS_SCANNED)
    if not head then return nil, "unsupported compression" end

    local filepos = head:match('<reference[^>]-type="cover"[^>]-filepos="?(%d+)')
    if filepos then
        filepos = tonumber(filepos)
        local needed = floor(filepos / 4096) + 2
        local body = needed <= TEXT_RECORDS_SCANNED and head or text(book, min(needed, GUIDE_RECORDS_MAX))
        local refs = mobi.image_refs(body, filepos + 1)
        if refs[1] then
            local bytes, kind = image(book, refs[1])
            if bytes then return bytes, kind, "guide_cover" end
        end
    end

    local refs = mobi.image_refs(head)
    if refs[1] then
        local bytes, kind = image(book, refs[1])
        if bytes and mobi.plausible(bytes) then return bytes, kind, "first_text_image" end
        return nil, "first image is not cover-like"
    end
    return nil, "no cover image"
end

--- Cover of the file at `path`: bytes, kind, how; or nil, reason.
function mobi.cover(path)
    local f = io.open(path, "rb")
    if not f then return nil, "cannot open" end
    local ok, bytes, kind, how = pcall(mobi.cover_from_handle, f)
    f:close()
    if not ok then return nil, tostring(bytes) end
    return bytes, kind, how
end

--- Title and authors from the EXTH header, or nil. authors is newline-separated,
--- like KOReader's own multi-author strings.
--- For books whose sidecar has no metadata (never opened since KOReader reset it).
function mobi.metadata_from_handle(f)
    local book = open_book(f)
    if not book then return nil end
    return { title = book.title, authors = book.authors and table.concat(book.authors, "\n") or nil }
end

function mobi.metadata(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local ok, meta = pcall(mobi.metadata_from_handle, f)
    f:close()
    return ok and meta or nil
end

--- Extensions this parser understands.
mobi.EXTENSIONS = { mobi = true, azw = true, azw3 = true, prc = true }

return mobi

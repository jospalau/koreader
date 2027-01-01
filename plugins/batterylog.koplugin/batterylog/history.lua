-- The live log can have gaps. Archive blocks preserve original IDs so a
-- temporary combined view can recover the intervals on either side.
local Store = require("batterylog/store")
local History = {}
local BLOCK = 128
-- the column with the time a row was taken
local STAMP = { samples = "ts", procs = "end_ts" }

-- Writes rows as a new block, or in place of block id.
local function save(c, kind, rows, id)
    local stamp, lo, hi = STAMP[kind], math.huge, -math.huge
    for _, r in ipairs(rows) do
        lo, hi = math.min(lo, r[stamp]), math.max(hi, r[stamp])
    end
    c:exec(string.format("INSERT OR REPLACE INTO archive (id, kind, lo, hi, n, payload) VALUES (%s,'%s',%d,%d,%d,X'%s')",
        id or "NULL", kind, lo, hi, #rows, require("batterylog/codec").pack(rows, Store.columns[kind])))
end

-- Read one block at a time, including when rewriting compressed titles.
local function blocks(c, kind, condition, fn)
    local cursor = 0
    while true do
        local block = Store.rows(c, string.format([[SELECT id, hex(payload) AS data
            FROM archive WHERE kind='%s' AND id > %d AND %s ORDER BY id LIMIT 1]],
            kind, cursor, condition))[1]
        if not block then break end
        cursor = block.id
        fn(block.id, require("batterylog/codec").unpack(block.data, Store.columns[kind]))
    end
end

-- The normal store never consults compressed rows. For an explicit request,
-- build a private SQLite snapshot once. Closing it removes the temporary file.
function History.withArchive(store)
    store:flush()
    local snapshot = Store.new("", false, nil, store.delayed_gauge)
    local db = snapshot:open()
    local ok, err = pcall(function()
        db:exec("PRAGMA cache_size=-512")
        db:exec("PRAGMA temp_store=FILE")
        -- SQLite copies the live rows itself, after the older ones from the archive
        db:exec("ATTACH '" .. store.path:gsub("'", "''") .. "' AS live")
        db:exec("BEGIN")
        store:run(function(c)
            for _, kind in ipairs({ "samples", "procs" }) do
                local columns = Store.columns[kind]
                blocks(c, kind, "1", function(_, archived)
                    Store.insert(db, kind, columns, archived)
                end)
                local names = table.concat(columns, ", ")
                db:exec(string.format("INSERT INTO main.%s (%s) SELECT %s FROM live.%s ORDER BY rowid",
                    kind, names, names, kind))
            end
        end, true)
        db:exec("INSERT INTO main.plugin_days SELECT * FROM live.plugin_days")
        Store.rebuild(db)
        db:exec("COMMIT")
        db:exec("DETACH live")
    end)
    if not ok then db:close() error(err, 0) end
    snapshot.archived = true
    -- The file is gone once its connection closes, so every query uses this one.
    function snapshot:run(fn, reading)
        assert(db, "History snapshot closed")
        local success, result = pcall(fn, db)
        if not success then
            if not reading then pcall(db.exec, db, "ROLLBACK") end
            error(result, 0)
        end
    end
    function snapshot:close()
        if db then db:close() db = nil end
    end
    return snapshot
end

function History.hasArchive(store)
    return store:query("SELECT 1 FROM archive LIMIT 1")[1] ~= nil
end

function History.removeTitles(c)
    blocks(c, "samples", "1", function(id, rows)
        local changed
        for _, row in ipairs(rows) do
            if row.book then row.book, changed = nil, true end
        end
        if changed then save(c, "samples", rows, id) end
    end)
end

local function range(column, from, to) return string.format("%s >= %d AND %s < %d", column, from, column, to) end

-- Select samples by wall time, processes by the time the reading was taken.
-- Never remove intervening IDs when the device clock has jumped.
local function move(c, kind, from, to, compress)
    local predicate = range(STAMP[kind], from, to)
    if not compress then
        c:exec("DELETE FROM " .. kind .. " WHERE " .. predicate)
        return tonumber((c:rowexec("SELECT changes()")))
    end
    -- The time index finds where to look; the rows are then read in rowid order.
    local first, last = c:rowexec("SELECT min(rowid), max(rowid) FROM " .. kind .. " WHERE " .. predicate)
    if not first then return 0 end
    local Codec = require("batterylog/codec")
    local count, cursor = 0, tonumber(first) - 1
    while true do
        local rows = Store.rows(c, string.format([[SELECT rowid AS rid,* FROM %s NOT INDEXED
            WHERE rowid > %d AND rowid <= %d AND %s ORDER BY rowid LIMIT %d]],
            kind, cursor, tonumber(last), predicate, BLOCK))
        if #rows == 0 then break end
        for i = #rows, Codec.fits(rows, Store.columns[kind]) + 1, -1 do rows[i] = nil end
        save(c, kind, rows)
        cursor = rows[#rows].rid
        c:exec(string.format("DELETE FROM %s NOT INDEXED WHERE rowid BETWEEN %d AND %d AND %s",
            kind, rows[1].rid, cursor, predicate))
        count = count + #rows
    end
    return count
end

-- How many compressed rows are in a range; with remove, they are deleted too.
-- Only blocks that lie partly outside it have to be unpacked.
local function archivedIn(c, kind, from, to, remove)
    local inside = string.format("lo >= %d AND hi < %d", from, to)
    local count = tonumber((c:rowexec("SELECT coalesce(sum(n), 0) FROM archive WHERE kind='" .. kind .. "' AND " .. inside)))
    if remove then c:exec("DELETE FROM archive WHERE kind='" .. kind .. "' AND " .. inside) end
    local partly = string.format("hi >= %d AND lo < %d AND NOT (%s)", from, to, inside)
    blocks(c, kind, partly, function(id, rows)
        local keep = {}
        for _, row in ipairs(rows) do
            local ts = row[STAMP[kind]]
            if ts < from or ts >= to then keep[#keep + 1] = row end
        end
        count = count + #rows - #keep
        if remove and #keep < #rows then save(c, kind, keep, id) end
    end)
    return count
end

--- How many records maintain would compress or delete.
function History.count(store, action, from, to)
    store:flush()
    local count = 0
    store:run(function(c)
        for kind, stamp in pairs(STAMP) do
            count = count + tonumber((c:rowexec("SELECT count(*) FROM " .. kind .. " WHERE " .. range(stamp, from, to))))
            if action == "delete" then count = count + archivedIn(c, kind, from, to) end
        end
    end, true)
    return count
end

--- { count, from, to, archived (how many), archived_from, archived_to, bytes
--  (the file's size) }; no times if there are none
function History.summary(store)
    store:flush()
    local sum
    store:run(function(c)
        sum = Store.rows(c, [[SELECT
            (SELECT count(*) FROM samples) + (SELECT count(*) FROM procs) AS count,
            (SELECT min(ts) FROM samples) AS first_ts, (SELECT max(ts) FROM samples) AS last_ts,
            (SELECT min(end_ts) FROM procs) AS first_proc, (SELECT max(end_ts) FROM procs) AS last_proc,
            coalesce(sum(n), 0) AS archived, min(lo) AS archived_from, max(hi) AS archived_to,
            (SELECT page_count * page_size FROM pragma_page_count, pragma_page_size) AS bytes
            FROM archive]])[1]
    end, true)
    if sum.first_ts or sum.first_proc then
        sum.from = math.min(sum.first_ts or math.huge, sum.first_proc or math.huge)
        sum.to = math.max(sum.last_ts or 0, sum.last_proc or 0)
    end
    return sum
end

--- Which part of the time from..to is compressed, for a bar: { { share, archived } }.
-- It looks at 60 moments, so the work stays the same however much there is.
function History.spans(store, from, to)
    local steps, parts = 60, {}
    local step = (to + 1 - from) / steps
    store:run(function(c)
        for i = 1, steps do
            local a, b = math.floor(from + (i - 1) * step), math.floor(from + i * step)
            local archived
            if c:rowexec("SELECT 1 FROM samples WHERE " .. range("ts", a, b) .. " LIMIT 1") then archived = false
            else
                local hi = c:rowexec("SELECT hi FROM archive WHERE kind='samples' AND lo < " .. b .. " ORDER BY lo DESC LIMIT 1")
                if hi and tonumber(hi) >= a then archived = true end
            end
            local last = parts[#parts]
            if last and (archived == nil or last[2] == archived) then last[1] = last[1] + 1 / steps
            else parts[#parts + 1] = { 1 / steps, archived or false } end
        end
    end, true)
    return parts
end

-- Both endpoints are local midnights. The end is exclusive. Move and
-- invalidate together so that a failed operation leaves no stale statistics.
function History.maintain(store, action, from, to)
    assert(action == "compress" or action == "delete")
    assert(type(from) == "number" and type(to) == "number" and from < to)
    store:flush()
    local count = 0
    store:write(function(c)
        c:exec("PRAGMA cache_size=-512")
        local samples = move(c, "samples", from, to, action == "compress")
        count = samples + move(c, "procs", from, to, action == "compress")
        if action == "delete" then
            count = count + archivedIn(c, "samples", from, to, true) + archivedIn(c, "procs", from, to, true)
            -- small, so never compressed and not among the records counted
            c:exec("DELETE FROM plugin_days WHERE " .. range("day", Store.day(from), Store.day(to)))
        end
        if samples > 0 then Store.rebuild(c) end
    end)
    return count
end

return History

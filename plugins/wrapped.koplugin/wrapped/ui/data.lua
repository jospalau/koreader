--[[--
KOReader side of the data pipeline: opens statistics.sqlite3 read-only, reads
book statuses from sidecars, and caches the result.
All metric logic lives in wrapped/core/ (pure, unit tested).
--]]

local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")

local db = require("wrapped/core/db")
local json = require("wrapped/core/json")
local library = require("wrapped/ui/library")
local stats = require("wrapped/core/stats")

local data = {}

data.CACHE_VERSION = 3   -- bump when the result shape or its rules change

local function stats_path() return DataStorage:getSettingsDir() .. "/statistics.sqlite3" end
local function cache_dir() return DataStorage:getDataDir() .. "/wrapped" end
local function cache_path(year) return cache_dir() .. "/wrapped-" .. year .. ".json" end

--- core/db.lua's query(sql, ...) on top of an ljsqlite3 connection.
--- ljsqlite3 returns integers as int64 cdata; convert them to Lua numbers.
function data.query_fn(conn)
    return function(sql, ...)
        local stmt = conn:prepare(sql)
        if select("#", ...) > 0 then stmt:bind(...) end
        local rows = {}
        local row = stmt:step()
        while row do
            local copy = {}
            for i, v in pairs(row) do   -- pairs: NULL columns leave holes
                copy[i] = type(v) == "cdata" and tonumber(v) or v
            end
            rows[#rows + 1] = copy
            row = stmt:step()
        end
        stmt:close()
        return rows
    end
end

function data.has_stats()
    return lfs.attributes(stats_path(), "mode") == "file"
end

local function with_db(fn)
    local conn = SQ3.open(stats_path(), "ro")   -- read-only: we never write the user's data
    local ok, result = pcall(fn, data.query_fn(conn))
    conn:close()
    if not ok then error(result, 0) end
    return result
end

--- Years with reading data, newest first.
function data.years()
    if not data.has_stats() then return {} end
    return with_db(function(q) return db.years(q) end)
end

--- md5 -> { status, modified, title, authors } for every book on the device that has
--- a sidecar, not only the ones in reading history: history is cleared by users and
--- only lists books opened since, but "Read" folders are full of finished books (D19).
--- The statistics DB has no file paths; the sidecar's partial_md5 bridges the gap
--- (docs/how-it-works.md section 1.3). Sidecars are only read, never written.
--- Also returns a signature of the sidecars, for the cache.
function data.statuses()
    local ok, list, signature = pcall(library.sidecars)
    if not ok then
        logger.warn("Wrapped: library scan failed", list)
        list, signature = {}, "scan-failed"
    end
    return stats.merge_statuses(library.status_records(list)), signature
end

-- Anything that changes the result changes one of these: stats are written to the
-- -wal file first on WAL devices; status changes touch the book's sidecar.
local function source_signature(sidecar_signature)
    local parts = {}
    for _, p in ipairs({ stats_path(), stats_path() .. "-wal", DataStorage:getDataDir() .. "/history.lua" }) do
        parts[#parts + 1] = tostring(lfs.attributes(p, "modification") or 0)
    end
    parts[#parts + 1] = sidecar_signature
    return table.concat(parts, ":")
end

local function read_cache(year, signature)
    local f = io.open(cache_path(year), "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    local ok, t = pcall(rapidjson.decode, text)
    if ok and type(t) == "table" and t.cache_version == data.CACHE_VERSION and t.source_signature == signature then
        return t
    end
    return nil
end

local function write_cache(year, result)
    if lfs.attributes(cache_dir(), "mode") ~= "directory" then lfs.mkdir(cache_dir()) end
    local tmp = cache_path(year) .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then
        logger.warn("Wrapped: cannot write cache", tmp)
        return
    end
    f:write(json.encode(result))
    f:close()
    os.rename(tmp, cache_path(year))
end

--- The Wrapped result for `year`, from cache when the sources are unchanged.
function data.get(year, branding)
    local statuses, sidecar_signature = data.statuses()
    local signature = source_signature(sidecar_signature)
    local cached = read_cache(year, signature)
    if cached then
        logger.info("Wrapped: using cached result for", year)
        cached.branding = branding
        return cached
    end
    local t0 = os.clock()
    local raw = with_db(function(q) return db.collect(q, year) end)
    local result = stats.build(raw, { statuses = statuses, branding = branding })
    result.cache_version = data.CACHE_VERSION
    result.source_signature = signature
    logger.info("Wrapped: computed", year, "in", string.format("%.2f s", os.clock() - t0))
    write_cache(year, result)
    return result
end

--- Deletes cached results (menu: "Recompute").
function data.clear_cache()
    if lfs.attributes(cache_dir(), "mode") ~= "directory" then return end
    for name in lfs.dir(cache_dir()) do
        if name:match("^wrapped%-%d+%.json$") then os.remove(cache_dir() .. "/" .. name) end
    end
end

return data

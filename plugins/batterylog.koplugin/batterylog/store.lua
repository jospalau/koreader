-- Battery log's SQLite database. Rows wait in memory and are written together,
-- and the file is closed in between (so USB storage mode can take the drive).

local SQ3 = require("lua-ljsqlite3/init")

local Store = {}
Store.__index = Store

local SAMPLE_COLUMNS = {
    "ts", "up", "reason", "mode", "batt", "charging", "charge_now", "charge_full",
    "current_now", "voltage_now", "temp", "context", "top", "doc_type", "book",
    "fl_on", "fl", "fl_max", "fl_pct", "warmth", "night", "rotation", "wifi", "bt",
    "ssh", "page_turns", "inputs", "standby_s", "suspend_s", "cpu_s", "rx_bytes",
    "tx_bytes", "load1", "mem_kb", "governor",
}
local TEXT_COLUMNS = { reason = true, mode = true, context = true, top = true,
                       doc_type = true, book = true, governor = true }
local PROC_COLUMNS = { "start_ts", "end_ts", "mode", "name", "cpu_s" }
-- charge cycles that are over, so that Analysis.cycles needn't go through everything
local CYCLE_COLUMNS = { "first", "last", "start_ts", "end_ts", "secs", "level_from", "level_to", "awake", "drop_sum", "plugged", "complete" }

-- The version of the tables, kept in the file (PRAGMA user_version). Files from
-- before 0.6 say 0. To change a table: raise this, and bring older files up to
-- date in Store:prepare. The view needs no version: it is compared as text.
local VERSION = 6 -- stretches end before a reading that plugging in upset

-- What SQLite may keep next to the database.
local SIDE_FILES = { "-wal", "-shm", "-journal" }

-- A sample is the state from its time until the next one. This view pairs them
-- up: the state columns come from the first, the counters and the battery drop
-- from what happened until the second.
-- mode: awake, sleep, closed (KOReader was not running), off (recording was
-- switched off) or unknown (KOReader stopped without saying so: a crash, a
-- flat battery, USB storage mode). 0.1 wrote "exit" and then closed its
-- windows, hence the look back for an exit just before.
-- charging: also when the level rose by itself. A rise of 1% back to a level
-- seen just before is the gauge wavering, and counts as negative drain. The
-- "charging" sample is the moment of plugging in: until then nothing charged.
local CHARGING = [[CASE WHEN a.charging = 1 OR (b.charging = 1 AND b.reason <> 'charging') THEN 1
         WHEN b.batt <= a.batt OR a.batt IS NULL OR b.batt IS NULL THEN 0
         WHEN b.batt = a.batt + 1 AND b.reason NOT IN ('start', 'charging')
              AND EXISTS (SELECT 1 FROM samples c WHERE c.id BETWEEN a.id - 4 AND a.id - 1
                          AND c.batt = b.batt) THEN 0
         ELSE 1 END]]

-- Group only the new intervals. If the first group continues the previous
-- stretch, carry forward its start and any bad reading. The endpoints can
-- come back into agreement, so test their drop again on every extension.
-- A gauge that stands still while the level falls may be stuck.
-- Plugging in can upset the gauge at once. That reading must not cost the whole
-- discharge before it its gauge: the stretch then ends one interval earlier.
local function extendStretches(conn, previous, stop)
    conn:exec(string.format([[
        WITH steps AS (
            SELECT a.id, a.id - ROW_NUMBER() OVER (ORDER BY a.id) AS run,
                   CASE WHEN a.charge_now > 0 AND b.charge_now > 0
                         AND a.charge_full > 0 AND a.charge_full = b.charge_full
                        THEN 1 ELSE 0 END AS valid
            FROM samples a JOIN samples b ON b.id = a.id + 1
            WHERE a.id >= %d AND a.id < %d AND (]] .. CHARGING .. [[) = 0
              AND NOT (b.reason = 'charging' AND COALESCE(b.charge_full <> a.charge_full OR b.charge_now > a.charge_now, 0))
        ), runs AS (
            SELECT MIN(id) AS first, MAX(id) AS last, MIN(valid) AS valid
            FROM steps GROUP BY run
        ), joined AS (
            SELECT COALESCE(s.first, r.first) AS first, r.last,
                   r.valid AND COALESCE(s.valid, 1) AS valid
            FROM runs r LEFT JOIN stretches s ON s.last = r.first - 1
        )
        INSERT OR REPLACE INTO stretches (first, last, valid, used_gauge)
        SELECT j.first, j.last, j.valid,
               CASE WHEN j.valid AND (a.charge_now <> b.charge_now OR a.batt = b.batt) AND
                    abs((a.charge_now - b.charge_now) * 100.0 / a.charge_full - (a.batt - b.batt))
                        <= max(2, (a.batt - b.batt) * 0.1)
                    THEN 1 ELSE 0 END
        FROM joined j JOIN samples a ON a.id = j.first JOIN samples b ON b.id = j.last + 1
    ]], previous, stop or 1e15))
end

-- A hidden or removed sample breaks the interval chain. Recompute the
-- derived rows in small windows, skipping gaps between retained IDs.
function Store.rebuild(conn)
    conn:exec("DELETE FROM cycles")
    conn:exec("DELETE FROM stretches")
    local start = 0
    while true do
        local first = conn:rowexec("SELECT min(id) FROM samples WHERE id >= " .. start)
        if not first then break end
        start = tonumber(first) + 512
        extendStretches(conn, tonumber(first), start)
    end
end

-- Seek to the nearest stretch start, even if it predates the selected period.
-- Skip the lookup on devices without a gauge. Charging intervals have no stretch.
local USE_GAUGE = [[CASE WHEN a.charge_now > 0 THEN COALESCE((
    SELECT used_gauge AND a.id <= last FROM stretches
    WHERE first <= a.id ORDER BY first DESC LIMIT 1
), 0) ELSE 0 END]]

Store.WAKE_WITHIN = 5 -- seconds after resume in which a reading can stand in for the one at resume

-- On MediaTek Kobos the driver can still report the pre-sleep charge at
-- resume. Both adjacent intervals must use the same boundary, even when a
-- query selects just one of them. Look up the same three consecutive samples
-- from either side. The gauge reports uAh in 1000 uAh steps. A single step
-- can occur during normal use. Require at least a minute suspended, at most
-- one step before resume and a larger change afterwards (in either direction).
local WAKE_JOIN = [[
LEFT JOIN samples settled ON settled.id = CASE
    WHEN b.reason = 'resume' THEN b.id + 1
    WHEN a.reason = 'resume' THEN b.id END
AND settled.reason IN ('screen','wifi','frontlight','tick')
AND settled.mode = 'awake' AND settled.charging = 0
AND EXISTS (
    SELECT 1 FROM samples r JOIN samples p ON p.id = r.id - 1
    WHERE r.id = settled.id - 1 AND r.reason = 'resume' AND r.mode = 'awake'
      AND p.mode = 'sleep' AND p.up < r.up AND settled.up - r.up BETWEEN 0 AND ]] .. Store.WAKE_WITHIN .. [[
      AND r.suspend_s >= 60
      AND p.charging = 0 AND r.charging = 0 AND p.batt = r.batt AND r.batt >= settled.batt
      AND abs(p.charge_now - r.charge_now) <= 1000
      AND abs(r.charge_now - settled.charge_now) >= 2000
      AND p.charge_full > 0 AND p.charge_full = r.charge_full AND r.charge_full = settled.charge_full
      AND p.charge_now > 0 AND r.charge_now > 0 AND settled.charge_now > 0
      AND (]] .. USE_GAUGE .. [[)
)]]

local function intervalView(delayed_gauge)
    local start, finish = "a.batt", "b.batt"
    local charge_start, charge_end = "a.charge_now", "b.charge_now"
    if delayed_gauge then
        -- The short awake interval keeps its time and counters, with zero
        -- drop. The preceding sleep ends at the settled reading.
        start = "CASE WHEN settled.id = b.id THEN b.batt ELSE a.batt END"
        finish = "COALESCE(settled.batt, b.batt)"
        charge_start = "CASE WHEN settled.id = b.id THEN b.charge_now ELSE a.charge_now END"
        charge_end = "COALESCE(settled.charge_now, b.charge_now)"
    end
    return [[
CREATE VIEW intervals AS
SELECT
    a.id AS id,
    a.ts AS start_ts,
    b.ts AS end_ts,
    CASE WHEN b.reason <> 'start' AND b.up >= a.up THEN b.up - a.up ELSE b.ts - a.ts END AS secs,
    CASE WHEN b.reason <> 'start' OR a.mode IN ('closed', 'off') THEN a.mode
         WHEN EXISTS (SELECT 1 FROM samples c WHERE c.id BETWEEN a.id - 3 AND a.id - 1
                      AND c.reason = 'exit' AND abs(a.ts - c.ts) <= 10) THEN 'closed'
         ELSE 'unknown' END AS mode,
    ]] .. CHARGING .. [[ AS charging,
    ]] .. start .. [[ AS batt_start,
    ]] .. finish .. [[ AS batt_end,
    CASE WHEN ]] .. USE_GAUGE .. [[
         THEN (]] .. charge_start .. [[ - ]] .. charge_end .. [[) * 100.0 / a.charge_full
         ELSE ]] .. start .. [[ - ]] .. finish .. [[ END AS drop_pct,
    a.context, a.top, a.doc_type, a.book,
    a.fl_on, a.fl, a.fl_max, a.fl_pct, a.warmth, a.night, a.rotation,
    a.wifi, a.bt, a.ssh, a.temp, a.current_now, a.voltage_now,
    a.load1, a.mem_kb, a.governor,
    b.page_turns, b.inputs, b.standby_s, b.suspend_s, b.cpu_s, b.rx_bytes, b.tx_bytes,
    ]] .. USE_GAUGE .. [[ AS used_gauge, a.charge_full
FROM samples a JOIN samples b ON b.id = a.id + 1]] .. (delayed_gauge and "\n" .. WAKE_JOIN or "")
end

--- on_damaged(), if given, is called when a damaged file was set aside.
function Store.new(path, use_wal, on_damaged, delayed_gauge)
    return setmetatable({ path = path, use_wal = use_wal, on_damaged = on_damaged,
                          delayed_gauge = delayed_gauge, samples = {}, procs = {}, plugin_days = {} }, Store)
end

-- A damaged file can't be written again, so recording would stop for good. If
-- err says that it is one, this renames it, for a new one to take its place.
function Store:setAside(err)
    err = tostring(err)
    if not (err:find("not a database", 1, true) or err:find("disk image is malformed", 1, true)
            or err:find("malformed database schema", 1, true)) then return false end
    if not os.rename(self.path, self:damagedPath()) then return false end
    for _, tail in ipairs(SIDE_FILES) do
        os.remove(self:damagedPath() .. tail) -- of one set aside before
        os.rename(self.path .. tail, self:damagedPath() .. tail)
    end
    self.ready = nil
    if self.on_damaged then self.on_damaged() end
    return true
end

function Store:damagedPath() return self.path .. ".damaged" end

function Store:hasDamaged()
    local f = io.open(self:damagedPath(), "r")
    if f then f:close() end
    return f ~= nil
end

function Store:open(again)
    local conn = SQ3.open(self.path)
    local ok, err = pcall(self.prepare, self, conn)
    if ok then return conn end
    conn:close()
    if not again and self:setAside(err) then return self:open(true) end
    error(err, 0)
end

function Store:prepare(conn)
    conn:set_busy_timeout(1000)
    if not self.ready then
        conn:exec(self.use_wal and "PRAGMA journal_mode=WAL" or "PRAGMA journal_mode=TRUNCATE")
        conn:exec("BEGIN")
        local columns = {}
        for _, name in ipairs(SAMPLE_COLUMNS) do
            columns[#columns + 1] = name .. (TEXT_COLUMNS[name] and " TEXT" or " NUMERIC")
        end
        conn:exec("CREATE TABLE IF NOT EXISTS samples (id INTEGER PRIMARY KEY AUTOINCREMENT, "
            .. table.concat(columns, ", ") .. ")")
        conn:exec("CREATE TABLE IF NOT EXISTS procs (start_ts NUMERIC, end_ts NUMERIC, "
            .. "mode TEXT, name TEXT, cpu_s NUMERIC)")
        local version = tonumber(conn:rowexec("PRAGMA user_version")) or 0
        if version < 4 then
            -- None of these changed the recorded rows, only what is worked out from them.
            conn:exec("DROP TABLE IF EXISTS cycles")
            conn:exec("DROP TABLE IF EXISTS stretches")
            conn:exec("CREATE TABLE cycles (" .. table.concat(CYCLE_COLUMNS, " NUMERIC, ") .. " NUMERIC)")
            conn:exec("CREATE TABLE stretches (first INTEGER PRIMARY KEY, last INTEGER UNIQUE, valid INTEGER, used_gauge INTEGER)")
            conn:exec("CREATE TABLE archive (id INTEGER PRIMARY KEY, kind TEXT, lo INTEGER, hi INTEGER, n INTEGER, payload BLOB NOT NULL)")
            -- holds all but the payload, so that counting never reads the blocks
            conn:exec("CREATE INDEX archive_span ON archive (kind, lo, hi, n)")
        end
        if version < 5 then
            -- plugin '' holds the time measured. day is the local date, as 20261230.
            conn:exec("CREATE TABLE plugin_days (day INTEGER, context TEXT, plugin TEXT, secs NUMERIC DEFAULT 0, "
                .. "events INTEGER DEFAULT 0, callbacks INTEGER DEFAULT 0, cpu_us INTEGER DEFAULT 0, "
                .. "PRIMARY KEY (day, context, plugin)) WITHOUT ROWID")
        end
        if version < 6 then Store.rebuild(conn) end
        if version < VERSION then conn:exec("PRAGMA user_version = " .. VERSION) end
        conn:exec("CREATE INDEX IF NOT EXISTS samples_ts ON samples (ts)")
        conn:exec("CREATE INDEX IF NOT EXISTS procs_end ON procs (end_ts)")
        -- only written when it changed, not at every start
        local intervals = intervalView(self.delayed_gauge)
        if conn:rowexec("SELECT sql FROM sqlite_master WHERE type = 'view' AND name = 'intervals'") ~= intervals then
            conn:exec("DROP VIEW IF EXISTS intervals")
            conn:exec(intervals)
            conn:exec("DELETE FROM cycles") -- worked out from the old one
        end
        conn:exec("COMMIT")
        self.ready = true
    end
end

-- conflict: what to do with a row whose key exists, as SQL
local function insert(conn, table_name, columns, rows, conflict)
    if #rows == 0 then return end
    local marks = {}
    for i = 1, #columns do marks[i] = "?" end
    local stmt = conn:prepare(string.format("INSERT INTO %s (%s) VALUES (%s) %s",
        table_name, table.concat(columns, ", "), table.concat(marks, ", "), conflict or ""))
    for _, row in ipairs(rows) do
        stmt:clearbind():reset()
        for i, name in ipairs(columns) do
            if row[name] ~= nil then stmt:bind1(i, row[name]) end
        end
        stmt:step()
    end
    stmt:close()
end

-- Calls fn(conn), and again on a new file if this one is damaged. A page that is
-- reading may have had rows by then, unless it isn't a database at all.
function Store:run(fn, reading, again)
    local conn = self:open()
    local ok, err = pcall(fn, conn)
    if not (ok or reading) then pcall(conn.exec, conn, "ROLLBACK") end
    conn:close()
    if ok then return end
    self.ready = nil -- the file may have been deleted or replaced: look again next time
    if not again and (not reading or tostring(err):find("not a database", 1, true)) and self:setAside(err) then
        return self:run(fn, reading, true)
    end
    error(err, 0)
end

-- fn(conn) in one transaction.
function Store:write(fn)
    self:run(function(conn)
        conn:exec("BEGIN")
        fn(conn)
        conn:exec("COMMIT")
    end)
end

Store.columns = { samples = { "id", unpack(SAMPLE_COLUMNS) }, procs = PROC_COLUMNS }
Store.insert = insert

function Store.day(ts) return tonumber(os.date("%Y%m%d", ts)) end

--- Adds to the totals of ts's day. They wait in memory with the samples.
-- plugin "" holds the seconds measured; cpu is in seconds
function Store:addPlugin(ts, context, plugin, secs, events, callbacks, cpu)
    local day = Store.day(ts)
    local key = day .. context .. plugin
    local r = self.plugin_days[key]
    if not r then
        r = { day = day, context = context, plugin = plugin, secs = 0, events = 0, callbacks = 0, cpu = 0 }
        self.plugin_days[key] = r
    end
    r.secs, r.events, r.callbacks, r.cpu = r.secs + secs, r.events + events, r.callbacks + callbacks, r.cpu + cpu
end

local function insertPlugins(conn, plugin_days)
    local rows = {}
    for _, r in pairs(plugin_days) do
        r.cpu_us = math.floor(r.cpu * 1e6 + 0.5)
        rows[#rows + 1] = r
    end
    insert(conn, "plugin_days", { "day", "context", "plugin", "secs", "events", "callbacks", "cpu_us" }, rows,
        "ON CONFLICT (day, context, plugin) DO UPDATE SET secs = secs + excluded.secs, events = events + excluded.events, "
        .. "callbacks = callbacks + excluded.callbacks, cpu_us = cpu_us + excluded.cpu_us")
end

function Store:flush()
    if #self.samples + #self.procs == 0 and not next(self.plugin_days) then return end
    self:write(function(conn)
        if #self.samples > 0 then
            local previous = tonumber(conn:rowexec("SELECT COALESCE(MAX(id), 0) FROM samples"))
            insert(conn, "samples", SAMPLE_COLUMNS, self.samples)
            extendStretches(conn, previous)
        end
        insert(conn, "procs", PROC_COLUMNS, self.procs)
        insertPlugins(conn, self.plugin_days)
    end)
    self.samples, self.procs, self.plugin_days = {}, {}, {}
end

function Store:keepCycles(rows)
    self:write(function(conn) insert(conn, "cycles", CYCLE_COLUMNS, rows) end)
end

function Store.stream(conn, sql, fn)
    local stmt = conn:prepare(sql)
    local header = {}
    local ok, err = pcall(function()
        local values = stmt:step({}, header)
        while values do
            for i = 1, #header do
                if type(values[i]) == "cdata" then values[i] = tonumber(values[i]) end
            end
            fn(values, header)
            values = stmt:step({})
        end
    end)
    stmt:close()
    if not ok then error(err, 0) end
end

--- Calls fn(values, header) for every row of a query, one at a time. values is
-- a list with holes for NULL; numbers are Lua numbers.
function Store:each(sql, fn)
    pcall(self.flush, self) -- if it can't be written now, still show what's there
    self:run(function(conn)
        Store.stream(conn, sql, fn)
    end, true)
end

--- Rows of a query on an open connection, as a list of { column = value }.
function Store.rows(conn, sql)
    local rows = {}
    Store.stream(conn, sql, function(values, names)
        local row = {}
        for i, name in ipairs(names) do row[name] = values[i] end
        rows[#rows + 1] = row
    end)
    return rows
end

--- The same on the store's own file.
function Store:query(sql)
    pcall(self.flush, self) -- as in each
    local rows
    self:run(function(conn) rows = Store.rows(conn, sql) end, true)
    return rows
end

--- For a snapshot (batterylog/history.lua) to replace: this store keeps nothing open.
function Store:close() end

function Store:clear()
    self:write(function(conn)
        for _, name in ipairs({ "samples", "procs", "cycles", "stretches", "archive", "plugin_days" }) do conn:exec("DELETE FROM " .. name) end
    end)
    self.samples, self.procs, self.plugin_days = {}, {}, {}
    os.remove(self:damagedPath())
    for _, tail in ipairs(SIDE_FILES) do os.remove(self:damagedPath() .. tail) end
end

function Store:removeTitles()
    self:write(function(conn)
        require("batterylog/history").removeTitles(conn)
        conn:exec("UPDATE samples SET book = NULL WHERE book IS NOT NULL")
    end)
    for _, row in ipairs(self.samples) do row.book = nil end
end

return Store

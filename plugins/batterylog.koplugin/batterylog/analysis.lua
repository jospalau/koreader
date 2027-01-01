-- Grouping the recorded intervals. Drain is always (total drop) / (total time)
-- of a group, so long intervals weigh more than short ones. Intervals that
-- involve charging are left out, and so is time that wasn't recorded (modes
-- "off" and "unknown") unless it is asked for.

local Store = require("batterylog/store")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Analysis = {}

local HOUR, DAY = 3600, 86400

local function band(column, limits)
    local parts = { "CASE WHEN " .. column .. " IS NULL THEN '?'" }
    for __, l in ipairs(limits) do
        if l[1] then
            parts[#parts + 1] = string.format("WHEN %s <= %s THEN '%s'", column, l[1], l[2])
        else
            parts[#parts + 1] = string.format("ELSE '%s' END", l[2])
        end
    end
    return table.concat(parts, " ")
end

-- The light bands: up to which level, and the name.
local LIGHT = { { 0, "off" }, { 10, "1-10%" }, { 25, "11-25%" }, { 50, "26-50%" },
                { 75, "51-75%" }, { false, "76-100%" } }

-- The modes in which the battery's use is known, in the order they are shown.
Analysis.MODES = { "awake", "sleep", "closed" }

--- The filters for reading; a new table, so that more can be added.
function Analysis.reading() return { mode = "awake", context = "reader" } end

local function onOff(column)
    return string.format("CASE %s WHEN 1 THEN 'on' WHEN 0 THEN 'off' ELSE '?' END", column)
end

local MODE_NAMES = { awake = _("Awake"), sleep = _("Asleep"), closed = _("Outside KOReader"),
                     off = _("Recording off"), unknown = _("Not known") }

-- expr gives the group's name; names that start with a digit sort by the number.
-- names says how to show one; prefix goes before those it doesn't list.
-- split: the group changes with the clock, so intervals are cut at each hour.
Analysis.DIMENSIONS = {
    { key = "mode", label = _("Power state"), expr = "mode", names = MODE_NAMES },
    { key = "brightness", label = _("Light"), prefix = _("Light"), names = { off = _("Light off") },
      expr = band("fl_pct", LIGHT) },
    { key = "warmth", label = _("Warmth"), prefix = _("Warmth"), expr = band("warmth", {
        { 0, "0%" }, { 33, "1-33%" }, { 66, "34-66%" }, { false, "67-100%" } }) },
    { key = "wifi", label = _("Wi-Fi"), prefix = _("Wi-Fi"),
      names = { off = _("Wi-Fi off"), on = _("Wi-Fi on, not connected"), connected = _("Wi-Fi connected") },
      expr = "CASE wifi WHEN 0 THEN 'off' WHEN 1 THEN 'on' WHEN 2 THEN 'connected' ELSE '?' END" },
    { key = "traffic", label = _("Wi-Fi traffic"), prefix = _("Traffic"), names = { ["0"] = _("No traffic") },
      expr = band("((rx_bytes + tx_bytes) / 1048576.0 * 3600 / secs)", {
        { 0, "0" }, { 1, "0-1 MB/h" }, { 10, "1-10 MB/h" }, { 100, "10-100 MB/h" }, { false, "101+ MB/h" } }) },
    { key = "bluetooth", label = _("Bluetooth"), prefix = _("Bluetooth"), expr = onOff("bt") },
    { key = "context", label = _("Screen in use"), expr = "COALESCE(context, '?')",
      names = { reader = _("Reading"), home = _("Home screen"), library = _("Library"), other = _("Other screen") } },
    { key = "doc_type", label = _("Book format"), expr = "COALESCE(doc_type, 'no book')",
      names = { ["no book"] = _("No book") } },
    { key = "book", label = _("Book"), expr = "COALESCE(book, '?')", names = { ["?"] = _("Title not recorded") } },
    { key = "pace", label = _("Page turns per hour"), prefix = _("Pages an hour:"),
      expr = band("(page_turns * 3600.0 / secs)", {
        { 0, "0" }, { 30, "1-30" }, { 60, "31-60" }, { 120, "61-120" }, { false, "121+" } }) },
    { key = "cpu", label = _("Processor busy"), prefix = _("Processor"),
      expr = band("(cpu_s * 100.0 / secs)", {
        { 2, "0-2%" }, { 5, "2-5%" }, { 15, "5-15%" }, { 40, "15-40%" }, { false, "40%+" } }) },
    { key = "governor", label = _("Processor governor"), expr = "COALESCE(governor, '?')" },
    { key = "night", label = _("Night mode"), prefix = _("Night mode"), expr = onOff("night") },
    { key = "rotation", label = _("Rotation"), expr = "COALESCE(CAST(rotation AS TEXT), '?')",
      names = { ["0"] = _("Upright"), ["1"] = _("Turned right"), ["2"] = _("Upside down"), ["3"] = _("Turned left") } },
    { key = "ssh", label = _("SSH server"), prefix = _("SSH"), expr = onOff("ssh") },
    { key = "temp", label = _("Battery temperature"), expr = band("temp", {
        { 15, "15 C or less" }, { 25, "16-25 C" }, { 32, "26-32 C" }, { false, "over 32 C" } }) },
    { key = "day", label = _("Day"), split = true, expr = "date(s, 'unixepoch', 'localtime')" },
    { key = "weekday", label = _("Day of the week"), split = true,
      expr = "strftime('%w', s, 'unixepoch', 'localtime')",
      names = { ["0"] = _("Sunday"), ["1"] = _("Monday"), ["2"] = _("Tuesday"), ["3"] = _("Wednesday"),
                ["4"] = _("Thursday"), ["5"] = _("Friday"), ["6"] = _("Saturday") } },
    { key = "hour", label = _("Hour of day"), split = true, prefix = _("Hour"),
      expr = "strftime('%H', s, 'unixepoch', 'localtime')" },
}

local by_key = {}
for __, d in ipairs(Analysis.DIMENSIONS) do by_key[d.key] = d end

function Analysis.dimension(key) return by_key[key] end

--- "1-10%" with a proper dash
function Analysis.dash(name) return (name:gsub("(%d)-(%d)", "%1–%2")) end

--- How to show a group's name.
function Analysis.valueName(key, name)
    local d = by_key[key]
    if not (d.names and d.names[name]) and key ~= "book" and key ~= "day" then
        name = Analysis.dash(name)
    end
    if d.names and d.names[name] then return d.names[name] end
    local y, m, dd = name:match("^(%d+)-(%d+)-(%d+)$")
    if key == "day" and y then
        return (os.date("%a %d %b", os.time{ year = y, month = m, day = dd, hour = 12 }):gsub(" 0", " "))
    end
    if name == "?" then return T(_("%1 not known"), d.label) end
    if d.prefix then return d.prefix .. " " .. (name == "on" and _("on") or name == "off" and _("off") or name) end
    return name
end

local function quote(s) return "'" .. tostring(s):gsub("'", "''") .. "'" end

-- Only intervals that a rate can be worked out from. A reader may lie in a drawer
-- for months; what is longer than this comes from a clock that was wrong.
-- With both levels there is always a drop_pct; asking for that itself would have
-- SQLite work it out twice.
local LONGEST = 366 * DAY
local USABLE = string.format("secs > 0 AND (secs < %d OR (secs < %d AND mode IN ('sleep', 'closed'))) "
    .. "AND batt_start IS NOT NULL AND batt_end IS NOT NULL", 14 * DAY, LONGEST)

-- The lowest or highest id with ts in a range, by the index. Ids and times run
-- together except where the clock was moved, so a week next to the edge is
-- enough; if nothing was recorded in it, everything beyond the edge is.
local function edgeId(fn, near, all)
    local sql = "(SELECT " .. fn .. "(id) FROM samples INDEXED BY samples_ts WHERE %s)"
    return "COALESCE(" .. sql:format(near) .. ", " .. sql:format(all) .. ")"
end

-- The condition for intervals that touch the time from since to till. The index
-- can't be used through the view, so this finds the ids to look at: without
-- them, every question would go through years of records.
local function between(since, till)
    since, till = math.floor(since or 0), math.floor(till or 1e11)
    local sql = string.format("end_ts > %d AND start_ts < %d", since, till)
    if since > 0 then
        sql = sql .. " AND id >= -1 + " .. edgeId("MIN", string.format("ts > %d AND ts <= %d", since, since + 7 * DAY), "ts > " .. since)
    end
    if till < os.time() then
        sql = sql .. " AND id <= " .. edgeId("MAX", string.format("ts < %d AND ts >= %d", till, till - 7 * DAY), "ts < " .. till)
    end
    return sql
end

-- The intervals as rows of a query, cut to since..until and, if asked, at every
-- hour: s and e are the piece's ends, frac its share of the interval.
local function pieces(opts, split)
    local since, till = math.floor(opts.since or 0), math.floor(opts.till or 1e11)
    local sql = string.format([[
        clip AS (SELECT *, MAX(start_ts, %d) AS s0, MIN(MAX(start_ts, end_ts), %d) AS e0 FROM intervals
                 WHERE %s AND %s)]], since, till, between(since, till), USABLE)
    if split then
        -- in local time, for zones that aren't a whole number of hours off
        local now = opts.since and opts.since > 0 and since or os.time()
        local offset = os.time(os.date("*t", now)) - os.time(os.date("!*t", now))
        local next_hour = string.format("(CAST((e + %d) / 3600 AS INTEGER) + 1) * 3600 - %d", offset, offset)
        sql = sql .. string.format([[,
        cut(pid, s, e) AS (
            SELECT id, s0, s0 FROM clip
            UNION ALL
            SELECT pid, e, MIN(e0, %s) FROM cut JOIN clip ON id = pid WHERE e < e0),
        piece AS (SELECT clip.*, s, e FROM cut JOIN clip ON id = pid WHERE e > s)]], next_hour)
    else
        sql = sql .. ", piece AS (SELECT *, s0 AS s, e0 AS e FROM clip)"
    end
    return "WITH RECURSIVE " .. sql .. [[, part AS (
        SELECT *, CASE WHEN end_ts > start_ts THEN (e - s) * 1.0 / (end_ts - start_ts) ELSE 1.0 END AS frac
        FROM piece)]]
end

local function where(opts)
    local conds = { "charging = 0" }
    local filters = opts.filters or {}
    if not (opts.all or filters.mode) then conds[2] = "mode NOT IN ('off', 'unknown')" end
    for key, value in pairs(filters) do
        conds[#conds + 1] = string.format("(%s) = %s", by_key[key].expr, quote(value))
    end
    return table.concat(conds, " AND ")
end

local MODE_ORDER = { awake = 1, sleep = 2, closed = 3, unknown = 5 } -- "off" comes first

local function sortKey(name)
    if name == "off" or name == "no book" then return -1, name end
    return MODE_ORDER[name] or tonumber(name:match("^over (%d+)") or name:match("^%d+")) or math.huge, name
end

------------------------------------------------------------ how sure is it?

-- The level is read in whole percents, so each end of an unbroken stretch is off
-- by up to half a percent, evenly spread. In between the errors cancel, so only
-- the number of stretches counts: the total is within about
-- 2 * sqrt(stretches * (1/12 + 1/12)) percent (two standard deviations). A
-- stretch of a minute can hardly cross a percent, so short ones count for less.
function Analysis.error(runs) return 0.82 * math.sqrt(runs) end

-- The fuel gauge counts in steps of under 0.1% and can lag a little. Taken as
-- steps of 0.2%, a fifth of a whole percent, a stretch weighs 0.2 squared. Over
-- a sleep it can drift as the battery cools: steps of 0.4%.
local GAUGE_RUN, GAUGE_SLEEP = 0.04, 0.16
local function runWeight(gauge, asleep) return not gauge and 1 or asleep and GAUGE_SLEEP or GAUGE_RUN end

-- How far a total may be off for comparing it with another. A gauge that reads
-- finer doesn't make two weeks more alike, so this goes by how much the sessions
-- differ (two standard errors, more for a few of them). Too few, or one that
-- outweighs the rest, can't show that, nor can whole percents: then it is nil.
local SESSION_GAP = 1800 -- pieces of one session are alike, however often it was interrupted
local function margin(g)
    local n, rate = #g.sessions, g.drop / g.secs
    if not g.gauge or n < 5 then return nil end
    local squares, secs_squared = 0, 0
    for __, s in ipairs(g.sessions) do
        squares = squares + (s.drop - rate * s.secs) ^ 2
        secs_squared = secs_squared + s.secs * s.secs
    end
    if g.secs * g.secs / secs_squared < 4 then return nil end
    return math.max(Analysis.error(g.noise), (2 + 4.6 / (n - 1)) * math.sqrt(squares * n / (n - 1)))
end

local function sure(g, err) return g.secs >= HOUR and (err <= 0.3 or err <= g.rate / 4) end

-- err: how far off the rate may be, in %/h. solid: good enough to act on, that
-- is an hour or more, and either within a quarter or a small number anyway.
-- g.noise is the runs' weight if a gauge read some of them. margin (in %, else
-- the same as for err) is for comparing: diff_err and comparable go by it.
function Analysis.judge(g)
    g.rate = g.drop * HOUR / g.secs
    g.err = Analysis.error(g.noise or g.runs) * HOUR / g.secs
    g.margin = g.margin or Analysis.error(g.runs)
    g.diff_err = g.margin * HOUR / g.secs
    g.solid, g.comparable = sure(g, g.err), sure(g, g.diff_err)
    return g
end

--- opts: by (list of dimension keys, or empty for one total), filters
--  { key = group name }, since and till (unix time), all (also unrecorded time).
--  Returns { { names, secs, drop, runs and what Analysis.judge adds } }.
function Analysis.group(store, opts)
    local split, exprs, names = false, {}, {}
    for i, key in ipairs(opts.by) do
        split = split or by_key[key].split
        exprs[i] = string.format("%s AS g%d", by_key[key].expr, i)
        names[i] = "g" .. i
    end
    for key in pairs(opts.filters or {}) do split = split or by_key[key].split end
    if #opts.by == 0 then exprs[1], names[1] = "'' AS g1", "g1" end
    names = table.concat(names, ", ")
    -- Added up here and not by SQLite, whose window functions take several times
    -- as long. A run is an unbroken stretch in one group.
    local groups, list = {}, {}
    local function endRun(g)
        local weight = runWeight(g.run_gauge, g.asleep)
        if g.run >= 600 then g.runs, g.noise = g.runs + 1, g.noise + weight
        else
            g.short_runs, g.short_secs = g.short_runs + 1, g.short_secs + g.run
            g.short_noise = g.short_noise + weight
        end
        g.gauge = g.gauge and g.run_gauge
        g.run, g.run_gauge = 0, true
    end
    store:each(pieces(opts, split) .. string.format(" SELECT id, secs * frac, drop_pct * frac, used_gauge, s, e, mode = 'sleep', %s FROM part WHERE %s ORDER BY id%s",
            table.concat(exprs, ", "), where(opts), split and ", s" or ""), function(v)
        local id, secs, key = v[1], v[2], v[9] and v[8] .. "\n" .. v[9] or v[8]
        local g = groups[key]
        if not g then
            g = { names = { v[8], v[9] }, secs = 0, drop = 0, run = 0, run_gauge = true, runs = 0, noise = 0,
                  short_runs = 0, short_noise = 0, short_secs = 0, sessions = {}, gauge = true, last = id }
            groups[key], list[#list + 1] = g, g
        end
        if id - g.last > 1 then endRun(g) end
        if not g.last_end or math.abs(v[5] - g.last_end) > SESSION_GAP then
            g.sessions[#g.sessions + 1] = { secs = 0, drop = 0 }
        end
        local session = g.sessions[#g.sessions]
        session.secs, session.drop, g.last_end = session.secs + secs, session.drop + v[3], v[6]
        g.last, g.run, g.secs, g.drop = id, g.run + secs, g.secs + secs, g.drop + v[3]
        g.run_gauge, g.asleep = g.run_gauge and v[4] == 1, v[7] == 1
    end)
    local result = {}
    for __, g in ipairs(list) do
        endRun(g)
        if g.secs >= 60 then -- a few seconds of something say nothing
            local most = 6 * math.max(g.drop, 1) * g.short_secs / g.secs
            g.runs, g.noise = g.runs + math.min(g.short_runs, most), g.noise + math.min(g.short_noise, most)
            result[#result + 1] = Analysis.judge{ names = g.names, secs = g.secs, drop = g.drop, runs = g.runs,
                noise = g.noise, margin = margin(g) }
        end
    end
    table.sort(result, function(a, b)
        for i = 1, #opts.by do
            local x, xs = sortKey(a.names[i])
            local y, ys = sortKey(b.names[i])
            if x ~= y then return x < y end
            if xs ~= ys then return xs < ys end
        end
        return false
    end)
    return result
end

--- One group for everything that matches, or nil.
function Analysis.total(store, opts)
    opts.by = {}
    return Analysis.group(store, opts)[1]
end

-- Count each wall-clock second once, even if the clock moved back. Times
-- before recording began and after the latest sample are also unobserved.
function Analysis.coverage(store, since, till)
    local seen, gauge, percent, cursor = 0, 0, 0, since
    store:each(pieces({ since = since, till = till }) .. [[
        SELECT s, e, charging, used_gauge FROM part
        WHERE mode NOT IN ('unknown', 'off') AND e > s ORDER BY s]], function(v)
        local duration = math.max(0, v[2] - math.max(cursor, v[1]))
        seen, cursor = seen + duration, math.max(cursor, v[2])
        if v[3] == 0 then
            if v[4] == 1 then gauge = gauge + duration else percent = percent + duration end
        end
    end)
    local missing = till - since - seen
    local before = math.min(missing, math.max(0, (Analysis.firstTime(store) or till) - since))
    return { known = seen, before = before, gaps = missing - before, gauge = gauge, percent = percent }
end

--- Totals per mode: { awake = { secs, drop, rate }, sleep = ..., closed = ... }
function Analysis.totals(store, since, till)
    local totals = {}
    for __, g in ipairs(Analysis.group(store, { by = { "mode" }, since = since, till = till })) do
        totals[g.names[1]] = g
    end
    return totals
end

--- The percent used in all, from the totals; nil if there are none.
function Analysis.used(totals)
    local used
    for __, mode in ipairs(Analysis.MODES) do
        if totals[mode] then used = (used or 0) + math.max(0, totals[mode].drop) end
    end
    return used
end

--- When recording began, or nil.
function Analysis.firstTime(store)
    local r = store:query("SELECT ts FROM samples ORDER BY id LIMIT 1")[1]
    return r and r.ts
end

------------------------------------------------------------ stretches of time

--- Every interval between from and to, for the level chart and the day page.
--  With step (seconds), neighbours in the same state are joined up to that
--  length: over a year there are far more than a chart has room for.
function Analysis.timeline(store, from, to, step)
    local list, last = {}, nil
    store:each(string.format([[
        SELECT id, start_ts, end_ts, secs, mode, charging, batt_start, batt_end, drop_pct, fl_pct, wifi, %s
        FROM intervals WHERE %s AND end_ts >= start_ts
        AND batt_start IS NOT NULL AND batt_end IS NOT NULL ORDER BY id]],
        step and "0" or "used_gauge", between(from, to)), function(v) -- the source is one more lookup a row
        local state = v[6] == 1 and "charging" or v[5]
        if step and last and last.state == state and v[1] == last.last_id + 1 and v[3] - last.start_ts <= step then
            last.last_id, last.end_ts, last.batt_end = v[1], v[3], v[8]
            last.secs, last.drop_pct = last.secs + v[4], last.drop_pct + v[9]
        else
            last = { id = v[1], last_id = v[1], state = state, start_ts = v[2], end_ts = v[3], secs = v[4],
                     batt_start = v[7], batt_end = v[8], drop_pct = v[9], fl_pct = v[10], wifi = v[11],
                     gauge = v[12] == 1 }
            list[#list + 1] = last
        end
    end)
    return list
end

--- Seconds between from and to in which recording was switched off, also if it still is.
function Analysis.offTime(store, from, to)
    local secs = store:query(string.format([[
        SELECT SUM(MIN(end_ts, %d) - MAX(start_ts, %d)) AS secs FROM intervals
        WHERE mode = 'off' AND %s]], to, from, between(from, to)))[1]
    secs = secs and secs.secs or 0
    local last = store:query("SELECT ts, mode FROM samples ORDER BY id DESC LIMIT 1")[1]
    if last and last.mode == "off" then
        secs = secs + math.max(0, math.min(to, os.time()) - math.max(from, last.ts))
    end
    return secs
end

--- Joins neighbours that key() says are alike.
function Analysis.stretches(timeline, key)
    local list, last, last_key, last_id = {}, nil, nil, nil
    for __, r in ipairs(timeline) do
        local k = key and key(r) or r.state
        if last and k == last_key and r.id == last_id + 1 then
            last.end_ts, last.batt_end = r.end_ts, r.batt_end
            last.secs, last.drop = last.secs + r.secs, last.drop + r.drop_pct
            if not r.gauge then last.noise = 1 end
        else
            last = { state = r.state, start_ts = r.start_ts, end_ts = r.end_ts, secs = r.secs, drop = r.drop_pct,
                     batt_start = r.batt_start, batt_end = r.batt_end, fl_pct = r.fl_pct, wifi = r.wifi, runs = 1,
                     noise = runWeight(r.gauge, r.state == "sleep") }
            list[#list + 1] = last
        end
        last_key, last_id = k, r.last_id
    end
    for __, s in ipairs(list) do
        if s.secs > 0 then Analysis.judge(s) end
    end
    return list
end

local LONG_SLEEP = 3 * HOUR
local KEPT_AWAKE = 15 * 60 -- and a fifth of the sleep; going to sleep and waking take up to 4 minutes an hour
local WOKEN_FOR = 180 -- a glance at the clock doesn't make two nights of one

--- Sleeps of an hour or more, oldest first: { start_ts, end_ts, secs, drop,
--  rate, usual (what one this long usually costs), unusual }. A sleep is
--  unusual if it lost over 2.5 times as much as this device's sleeps usually do
--  and at least 3% more; it takes 5 long ones to know what is usual.
--  suspended: seconds of it the processor was really stopped, nil if not known.
--  kept_awake: the seconds it wasn't, if that is far more than it should be.
--  kept_longer: that is also at least twice the share usual for this device.
function Analysis.sleeps(store, since)
    local list, last, measured = {}, nil, false
    -- What a glance cost, by the same reading as the sleeps around it. The end of
    -- the last one comes from its drop: the view may have moved it (WAKE_JOIN).
    local function glance(before, r)
        if before.full and r.used_gauge == 1 and before.full == r.charge_full then
            return math.max(0, before.charge_end - r.charge) * 100 / r.charge_full
        end
        return before.batt_end - r.batt_start
    end
    for __, r in ipairs(store:query(string.format([[
            SELECT id, start_ts, end_ts, secs, drop_pct, batt_start, batt_end, used_gauge, charge_full, suspend_s,
                   (SELECT charge_now FROM samples WHERE id = intervals.id) AS charge FROM intervals
            WHERE mode = 'sleep' AND charging = 0 AND %s AND %s ORDER BY id]],
            USABLE, between(since)))) do
        local gap = last and r.start_ts - last.end_ts
        if last and (r.id == last.id + 1 or (gap >= 0 and gap <= WOKEN_FOR and r.batt_start <= last.batt_end)) then
            last.drop = last.drop + r.drop_pct + glance(last, r)
            last.asleep = last.asleep + r.secs
            last.suspended = last.suspended and r.suspend_s and last.suspended + r.suspend_s
            last.secs = last.secs + r.secs + math.max(gap, 0)
            last.id, last.end_ts, last.batt_end = r.id, r.end_ts, r.batt_end
        else
            last = { id = r.id, start_ts = r.start_ts, end_ts = r.end_ts, secs = r.secs, drop = r.drop_pct,
                     batt_start = r.batt_start, batt_end = r.batt_end, runs = 1,
                     asleep = r.secs, suspended = r.suspend_s }
            list[#list + 1] = last
        end
        last.full = r.used_gauge == 1 and r.charge_full or nil
        last.noise = math.max(last.noise or 0, runWeight(last.full, true))
        last.charge_end = last.full and r.charge - r.drop_pct * r.charge_full / 100
    end
    local sleeps, rates, shares = {}, {}, {}
    for __, s in ipairs(list) do
        -- where KOReader can't measure it, it always says 0
        measured = measured or (s.suspended or 0) > 0
        if not measured then s.suspended = nil end
        if s.secs >= HOUR then
            sleeps[#sleeps + 1] = Analysis.judge(s)
            s.long = s.secs >= LONG_SLEEP
            if s.long then rates[#rates + 1] = s.rate end
            if s.suspended then
                local kept = s.asleep - s.suspended
                shares[#shares + 1] = kept / s.asleep
                if kept >= KEPT_AWAKE and kept >= s.asleep / 5 then s.kept_awake = kept end
            end
        end
    end
    -- a device that is always up for a while loses no more by it in a bad night
    if #shares >= 5 then
        table.sort(shares)
        local median = shares[math.ceil(#shares / 2)]
        for __, s in ipairs(sleeps) do
            s.kept_longer = s.kept_awake and s.kept_awake / s.asleep >= 2 * median or nil
        end
    end
    if #rates >= 5 then
        table.sort(rates)
        local median = math.max(0, rates[math.ceil(#rates / 2)])
        for __, s in ipairs(sleeps) do
            s.usual = median * s.secs / HOUR
            s.unusual = s.drop > 2.5 * s.usual and s.drop - s.usual >= 3
        end
    end
    return sleeps
end

--- Newest first, or with most those that lost the most percent first.
function Analysis.sortSleeps(sleeps, most)
    table.sort(sleeps, function(a, b)
        if most and a.drop ~= b.drop then return a.drop > b.drop end
        return a.start_ts > b.start_ts
    end)
end

--- Every time it was charging between from and to, oldest first: { start_ts,
--  level_from, level_to, last (interval id), plugged, unplugged }. The last two
--  are when the cable went in and out. They are nil if nobody saw it:
--  KOReader was closed, or the device slept through it.
function Analysis.charges(store, from, to)
    local list, c = {}, nil
    store:each(string.format([[
        SELECT id, start_ts, end_ts, batt_start, batt_end, (SELECT reason FROM samples WHERE id = i.id),
               (SELECT reason FROM samples WHERE id = i.id + 1)
        FROM intervals i WHERE charging = 1 AND %s ORDER BY id]], between(from, to)), function(v)
        local id, began, ended, began_by, ended_by = v[1], v[2], v[3], v[6], v[7]
        if not c or id ~= c.last + 1 then
            c = { start_ts = began, level_from = v[4], plugged = began_by == "charging" and began or nil }
            list[#list + 1] = c
        end
        c.last, c.level_to = id, v[5]
        -- the kernel may go on saying "charging" for a moment after the event
        if ended_by == "unplugged" then c.unplugged = ended
        elseif ended_by == "charging" then c.unplugged = nil end
    end)
    return list
end

--- From unplugging to plugging in again, newest first: { start_ts, end_ts,
--  level_from, level_to, awake (seconds), full_days (days from 100% to 0),
--  current (not plugged in since), first (interval id) }. Those that used less
--  than 5% are left out; with newest, the newest is there all the same.
function Analysis.cycles(store, newest)
    -- A missing ID splits a cycle just as plugging in does. Cached cycles
    -- belong to this store only and are invalidated whenever records move.
    local list = store:query("SELECT * FROM cycles ORDER BY first")
    local last, kept = list[#list], #list
    for __, r in ipairs(store:query(string.format([[
            SELECT *, (valid AND EXISTS (SELECT 1 FROM samples u JOIN samples f ON f.id = first
                                         WHERE u.id IN (first - 1, first) AND u.reason = 'unplugged' AND f.up - u.up BETWEEN 0 AND 10)
                            AND (SELECT reason = 'charging' FROM samples WHERE id = last + 1)) AS complete,
                   (SELECT ts FROM samples WHERE id = first) AS start_ts,
                   (SELECT ts FROM samples WHERE id = last + 1) AS end_ts,
                   (SELECT batt FROM samples WHERE id = first) AS level_from,
                   (SELECT batt FROM samples WHERE id = last + 1) AS level_to,
                   (SELECT MAX(charging) FROM samples WHERE id IN (last + 1, last + 2)) AS plugged
            FROM (SELECT MIN(id) AS first, MAX(id) AS last,
                         SUM(CASE WHEN timed THEN secs ELSE 0 END) AS secs,
                         SUM(CASE WHEN mode = 'awake' AND timed THEN secs ELSE 0 END) AS awake,
                         MIN(CASE WHEN mode IN ('awake', 'sleep') AND timed AND drop_pct IS NOT NULL
                                  THEN 1 ELSE 0 END) AS valid,
                         SUM(drop_pct) AS drop_sum
                  FROM (SELECT *, secs BETWEEN 0 AND %d AS timed, SUM(charging) OVER (ORDER BY id) + id - ROW_NUMBER() OVER (ORDER BY id) AS cycle
                        FROM intervals WHERE id > %d)
                  WHERE charging = 0 GROUP BY cycle) ORDER BY first]], LONGEST, last and last.last or 0))) do
        r.drop_sum = r.drop_sum or 0
        local rise = last and (r.level_from or 0) - (last.level_to or 0)
        if last and last.plugged ~= 1 and rise <= 1 and r.first - last.last == 2 then
            -- the level only wavered: nothing was plugged in
            last.complete = 0 -- a gap in the observed discharge
            last.drop_sum = last.drop_sum + r.drop_sum - rise
            last.awake = last.awake + r.awake
            local between_them = r.start_ts - last.end_ts
            last.secs = last.secs + r.secs + (between_them > 0 and between_them <= LONGEST and between_them or 0)
            last.end_ts, last.last, last.level_to, last.plugged = r.end_ts, r.last, r.level_to, r.plugged
        else
            last = r
            list[#list + 1] = r
        end
    end
    -- The final cycle may still grow.
    local over = {}
    for i = kept + 1, #list - 1 do over[#over + 1] = list[i] end
    if #over > 0 then pcall(store.keepCycles, store, over) end
    local result = {}
    for i = #list, 1, -1 do
        local c = list[i]
        -- the clock was put right on the way (a flat battery can set it to 1970):
        -- the time that was measured still holds, and so does the later end
        if math.abs(c.end_ts - c.start_ts - c.secs) > HOUR then c.start_ts = math.floor(c.end_ts - c.secs) end
        local drop, days = c.drop_sum, (c.end_ts - c.start_ts) / DAY
        c.complete = c.complete == 1
        c.current = i == #list and c.plugged ~= 1
        c.full_days = drop >= 20 and days * 100 / drop or nil
        if drop >= 5 or (newest and i == #list) then result[#result + 1] = c end
    end
    return result
end

------------------------------------------------------------ what costs what

local LIGHT_BANDS = {} -- name to place in LIGHT
for i, l in ipairs(LIGHT) do LIGHT_BANDS[l[2]] = i end
local ENOUGH = 2 * HOUR -- on both sides, counting only what can be compared

-- strata: list of { high, low }, each { secs, drop, var (margin squared) }: the two sides with
-- everything else alike. The extra cost is the average difference within them.
local function matched(strata)
    local weight, sum, var = 0, 0, 0
    local r = { high = 0, low = 0, extra = 0, err = math.huge }
    for __, pair in ipairs(strata) do
        local a, b = pair[1], pair[2]
        if a.secs >= 900 and b.secs >= 900 then
            local w = a.secs * b.secs / (a.secs + b.secs)
            weight, sum = weight + w, sum + w * (a.drop / a.secs - b.drop / b.secs)
            var = var + w * w * (a.var / (a.secs * a.secs) + b.var / (b.secs * b.secs))
            r.high, r.low = r.high + a.secs, r.low + b.secs
        end
    end
    if weight > 0 then r.extra, r.err = sum / weight * HOUR, math.sqrt(var) / weight * HOUR end
    r.enough = r.high >= ENOUGH and r.low >= ENOUGH and r.err <= 1
    r.matters = r.enough and r.extra > r.err and r.extra >= 0.3
    return r
end

--- What light and Wi-Fi add per hour of reading, like for like: light compared
--  at the same Wi-Fi state, Wi-Fi at the same light. Each { extra, err, enough,
--  matters, high, low (seconds) }; light also has above (compared with less).
function Analysis.extra(store, since)
    local cells = {}
    for band_no = 1, #LIGHT do
        cells[band_no] = {}
        for wifi = 0, 1 do cells[band_no][wifi] = { secs = 0, drop = 0, var = 0 } end
    end
    local function add(to, from)
        to.secs, to.drop, to.var = to.secs + from.secs, to.drop + from.drop, to.var + from.var
    end
    for __, g in ipairs(Analysis.group(store, { by = { "brightness", "wifi" }, since = since,
            filters = Analysis.reading() })) do
        local b = LIGHT_BANDS[g.names[1]]
        if b and g.names[2] ~= "?" then
            g.var = g.margin * g.margin
            add(cells[b][g.names[2] == "off" and 0 or 1], g)
        end
    end
    local strata = {}
    for b = 1, #LIGHT do strata[#strata + 1] = { cells[b][1], cells[b][0] } end
    local wifi, light = matched(strata), nil
    -- split the light where the recorded reading says most
    for i = 1, #LIGHT - 1 do -- the bands above the i-th against the rest
        strata = {}
        for w = 0, 1 do
            local high, low = { secs = 0, drop = 0, var = 0 }, { secs = 0, drop = 0, var = 0 }
            for b = 1, #LIGHT do add(b > i and high or low, cells[b][w]) end
            strata[#strata + 1] = { high, low }
        end
        local r = matched(strata)
        r.above = LIGHT[i][1]
        if not light or (r.enough and not light.enough)
           or (r.enough == light.enough and math.min(r.high, r.low) > math.min(light.high, light.low)) then
            light = r
        end
    end
    return { light = light, wifi = wifi }
end

------------------------------------------------------------ processes

--- CPU seconds per hour of each process, awake and asleep, busiest first.
function Analysis.processes(store, since, till)
    local range = string.format("end_ts > %d AND start_ts < %d", math.floor(since), math.floor(till or 1e11))
    if till and till < os.time() then -- they follow each other: none after the first that ends later
        range = range .. string.format(" AND end_ts <= COALESCE((SELECT MIN(end_ts) FROM procs WHERE end_ts >= %d), %d)",
            math.floor(till), math.floor(till))
    end
    -- only the share of a record that lies inside the period
    local share = string.format("CASE WHEN end_ts > start_ts THEN (MIN(end_ts, %d) - MAX(start_ts, %d)) * 1.0"
        .. " / (end_ts - start_ts) ELSE 1.0 END", math.floor(till or 1e11), math.floor(since))
    local rows = store:query(string.format([[
        SELECT mode, name, SUM(cpu_s * %s) AS cpu_s FROM procs
        WHERE %s GROUP BY mode, name ORDER BY cpu_s DESC]], share, range))
    local spans = store:query(string.format([[
        SELECT mode, SUM(secs) AS secs FROM
            (SELECT mode, (end_ts - start_ts) * %s AS secs FROM procs WHERE %s GROUP BY mode, start_ts, end_ts)
        GROUP BY mode]], share, range))
    local secs = {}
    for __, s in ipairs(spans) do secs[s.mode] = s.secs end
    local result = { awake = {}, sleep = {} }
    for __, r in ipairs(rows) do
        if result[r.mode] and secs[r.mode] and secs[r.mode] > 0 then
            table.insert(result[r.mode], {
                name = r.name, cpu_s = r.cpu_s, per_hour = r.cpu_s * HOUR / secs[r.mode],
            })
        end
    end
    return result, secs
end

-- What runs for Wi-Fi: the supplicant and DHCP clients (Kobo, and Kindle too),
-- Amazon's wifid, and the drivers' own threads.
local function isWifi(name)
    return name:match("^wpa_") or name:match("^wifi") or name:match("dhcp") or name:match("^dhclient")
        or name:match("^dhd") or name:match("^RTW_") or name:match("^ksdioirqd")
end

--- What ran during a sleep, next to the other sleeps around it: a list of
--  { name, per_hour, usual }, furthest above its usual first, or nil if there's
--  too little to compare with; and "wifi" if Wi-Fi made most of the difference,
--  or else "awake" if the device was kept from suspending more than usual.
function Analysis.sleepProcesses(store, s)
    local awake = s.kept_longer and "awake" or nil
    local now, now_secs = Analysis.processes(store, s.start_ts, s.end_ts)
    local all, all_secs = Analysis.processes(store, s.start_ts - 60 * DAY, s.end_ts + 60 * DAY)
    local own, others = now_secs.sleep or 0, all_secs.sleep or 0
    others = others - own
    if own == 0 or others < s.secs * 2 then return nil, awake end
    local mine, usual = {}, {}
    for __, p in ipairs(now.sleep) do mine[p.name] = p.cpu_s end
    for __, p in ipairs(all.sleep) do
        usual[p.name] = math.max(0, p.cpu_s - (mine[p.name] or 0)) * HOUR / others
    end
    local extra, wifi, wifi_usual = 0, 0, 0
    for __, p in ipairs(now.sleep) do
        p.usual = usual[p.name] or 0
        extra = extra + math.max(0, p.per_hour - p.usual)
        if isWifi(p.name) then wifi, wifi_usual = wifi + p.per_hour, wifi_usual + p.usual end
    end
    table.sort(now.sleep, function(a, b) return a.per_hour - a.usual > b.per_hour - b.usual end)
    local more = wifi - wifi_usual
    return now.sleep, more >= 5 and wifi >= 3 * wifi_usual and more >= extra / 2 and "wifi" or awake
end

------------------------------------------------------------ CSV export

local function csvValue(v)
    if v == nil then return "" end
    if type(v) == "number" then
        if v == math.floor(v) then return string.format("%.0f", v) end
        return (string.format("%.4f", v):gsub("0+$", ""))
    end
    v = tostring(v)
    if v:find('[",\r\n]') then v = '"' .. v:gsub('"', '""') .. '"' end
    return v
end

-- The most battery, in %, that a second of processor time is likely to use, per
-- device model. The upper end of an hour's test with a known load:
-- docs/plugin-measurement-proposal.md
local PER_CPU_SECOND = { Kobo_monza = 0.0017 } -- Libra Colour

function Analysis.cpuDrain(model) return PER_CPU_SECOND[model] end

--- What plugins did from a midnight on: { reading, other }, each { secs
-- (measured), cpu (seconds), { plugin, events, callbacks, cpu } }, busiest first
function Analysis.plugins(store, since)
    local result = { reading = { secs = 0, cpu = 0 }, other = { secs = 0, cpu = 0 } }
    for __, r in ipairs(store:query(string.format([[
        SELECT context, plugin, SUM(secs) AS secs, SUM(events) AS events, SUM(callbacks) AS callbacks, SUM(cpu_us) AS cpu_us
        FROM plugin_days WHERE day >= %d GROUP BY context, plugin ORDER BY cpu_us DESC, plugin]], Store.day(since)))) do
        local group = result[r.context]
        if r.plugin == "" then group.secs = r.secs
        else
            r.cpu = r.cpu_us / 1e6
            group.cpu = group.cpu + r.cpu
            group[#group + 1] = r
        end
    end
    return result
end

--- How long you read, measured or not, also while charging
function Analysis.readingTime(store, since)
    return store:query(string.format([[SELECT COALESCE(SUM(secs), 0) AS secs FROM intervals
        WHERE mode = 'awake' AND context = 'reader' AND secs < %d AND start_ts >= %d AND %s]],
        14 * DAY, since, between(since)))[1].secs
end

--- One plugin's CPU while reading, in the spans that begin at these midnights:
-- { from, secs (measured), cpu (seconds) }
function Analysis.pluginTrend(store, plugin, starts)
    local spans, at = {}, 1
    for i, from in ipairs(starts) do spans[i] = { from = from, day = Store.day(from), secs = 0, cpu = 0 } end
    for __, r in ipairs(store:query(string.format([[SELECT day, secs, cpu_us FROM plugin_days
        WHERE day >= %d AND context = 'reading' AND plugin IN ('', %s) ORDER BY day]], spans[1].day, quote(plugin)))) do
        while spans[at + 1] and r.day >= spans[at + 1].day do at = at + 1 end
        local span = spans[at]
        span.secs, span.cpu = span.secs + r.secs, span.cpu + r.cpu_us / 1e6
    end
    return spans
end

--- Writes intervals.csv, samples.csv, processes.csv and plugins.csv into dir, a row at a
-- time: a year of samples is too much to hold in memory on a reader.
function Analysis.export(store, dir, device_name, with_titles)
    store:flush()
    local counts = {}
    for __, t in ipairs({
        { "intervals", "intervals", "id" },
        { "samples", "samples", "id" },
        { "processes", "procs", "end_ts, cpu_s DESC" },
        { "plugins", "plugin_days", "day, context, plugin" },
    }) do
        local columns = {}
        for i, c in ipairs(store:query("PRAGMA table_info(" .. t[2] .. ")")) do columns[i] = c.name end
        local f = assert(io.open(dir .. "/" .. t[1] .. ".csv", "w"))
        f:write("device,", table.concat(columns, ","), "\n")
        local count = 0
        local ok, err = pcall(store.each, store, "SELECT * FROM " .. t[2] .. " ORDER BY " .. t[3], function(values)
            local out = { csvValue(device_name) }
            for i, column in ipairs(columns) do
                out[i + 1] = column == "book" and not with_titles and "" or csvValue(values[i])
            end
            assert(f:write(table.concat(out, ","), "\n"))
            count = count + 1
        end)
        f:close()
        if not ok then error(err, 0) end
        counts[t[1]] = count
    end
    return counts
end

return Analysis

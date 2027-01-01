-- Battery controller readings. Only full capacity is tracked over time.
local Page = require("batterylog/page")
local Block, say = Page.Block, Page.say
local Collector = require("batterylog/collector")
local open = require("batterylog/dashboard").open
local Text = require("batterylog/text")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Health = {}

-- Local calendar boundaries, including the current partial month. SQLite finds
-- the medians, so only six numbers have to come back to Lua. The gauge rarely
-- changes its estimate: counting equal readings first leaves few to rank.
function Health.months(store, now)
    local points, passed = {}, {}
    for i = 1, 6 do
        local ts = Text.monthStart(now, i - 6)
        points[i] = { ts = ts, label = os.date("%b", ts) }
        passed[i] = string.format("(start_ts >= %d)", ts)
    end
    local rows = store:query(string.format([[
        WITH readings AS (
            SELECT %s AS month, charge_full, COUNT(*) AS n
            FROM intervals WHERE start_ts BETWEEN %d AND %d AND charge_full > 0
            GROUP BY month, charge_full
        ), ranked AS (
            SELECT month, charge_full, n, SUM(n) OVER (PARTITION BY month ORDER BY charge_full) AS upto,
                   SUM(n) OVER (PARTITION BY month) AS total FROM readings
        )
        SELECT month, AVG(charge_full) AS full FROM ranked
        WHERE upto >= (total + 1) / 2 AND upto - n < (total + 2) / 2 GROUP BY month
    ]], table.concat(passed, " + "), points[1].ts, now))
    for _, row in ipairs(rows) do points[row.month].mah = Collector.mAh(row.full) end
    return points
end

local function mah(n)
    return n and Text.count(n) .. " mAh" or "–"
end

local function capacity(n)
    return mah(n and n / 1000)
end

local function volts(n) return n and string.format("%.2f V", n / 1e6) end
local function milliamps(n) return n and string.format("%.0f mA", n / 1000) end

local function row(label, value)
    return Block.row{ text = label, value = value or "–" }
end

-- The chip forgets its count and what it learned of the capacity if it loses
-- power, and then starts again from the design capacity. A new battery looks the same.
local function likeNew(info)
    return info.retained and info.retained >= 95 and info.cycles and info.cycles < 20
end

local function figures(info)
    return Block.cells{
        { caption = _("Battery chip's estimate"), short = { caption = _("Chip's estimate") }, figure = info.retained and Text.count(info.retained) or "–",
          unit = info.retained and "%", detail = info.retained
              and T(_("%1 of %2"), Text.count(info.charge_full / 1000), capacity(info.charge_full_design))
              or _("Estimate unavailable") },
        { caption = _("Cycles counted by the chip"), short = { caption = _("Chip's cycles") }, figure = info.cycles and Text.count(info.cycles) or "–",
          detail = info.cycles and _("Since it was last reset") or _("Unavailable") },
    }
end

local function explain(info)
    return open(function()
        return { title = _("Battery chip's estimate"), blocks = {
            figures(info),
            Block.band(_("Reported by the chip")),
            row(_("Full capacity"), capacity(info.charge_full)),
            row(_("Design capacity"), capacity(info.charge_full_design)),
            Block.text(_("The estimate is the full capacity the chip has worked out, divided by the design capacity. Both readings are needed. It can exceed 100%.")),
            Block.text(_("The chart shows the median full capacity recorded each month. Temperature and gauge recalibration can change the estimate.")),
            Block.text(_("The chip can lose its cycle count and what it learned about the capacity, for example if the battery runs flat. An old battery then looks new.")),
            Block.text(_("Battery log counts charging sessions separately.")),
        } }
    end)
end

local function report(dir)
    local info = Collector.batteryInfo()
    local function save()
        local path = dir .. "/batterylog-device.txt"
        require("libs/libkoreader-lfs").mkdir(dir)
        local lines = { info.dir }
        for __, key in ipairs(info.fields) do
            lines[#lines + 1] = key .. " = " .. (info.raw[key] or "Missing")
        end
        local file, err = io.open(path, "w")
        if file then
            local _, write_err = file:write(table.concat(lines, "\n"), "\n")
            local _, close_err = file:close()
            err = write_err or close_err
        end
        say(err and T(_("Could not save:\n%1"), err) or T(_("Saved report in:\n%1"), path))
    end
    return open(function()
        local blocks = { Block.band(_("Battery interface")), Block.text(info.dir or _("No battery interface found.")) }
        if info.dir then
            blocks[#blocks + 1] = Block.band(_("Raw readings"))
            for __, key in ipairs(info.fields) do
                blocks[#blocks + 1] = row(key, info.raw[key] or _("Missing"))
            end
            blocks[#blocks + 1] = Block.text(_("Only the path and readings above are saved. Replaces batterylog-device.txt in the export folder."), { face = "small" })
            blocks[#blocks + 1] = Block.row{ text = _("Save report"), tap = save }
        end
        return { title = _("Device report"), blocks = blocks }
    end)
end

local function reportLink(dir)
    return Block.row{ text = _("Device report"), sub = _("Check which readings are available"),
        tap = function() report(dir) end }
end

local function battery(info)
    local status = info.status or (info.charging == 1 and _("Charging"))
    local level = info.batt and Text.percent(info.batt)
    if level and status then level = level .. " · " .. status end
    return row(_("Battery"), level or status),
        row(_("Temperature"), info.temp and string.format("%.1f °C", info.temp))
end

local function standby()
    local device = require("device")
    if not device:canStandby() then return _("Unsupported") end
    local disabled = G_reader_settings:readSetting("plugins_disabled")
    local timeout = G_reader_settings:readSetting("auto_standby_timeout_seconds", -1)
    if (disabled and disabled.autosuspend) or timeout <= 0 then return _("Disabled") end
    return _("Enabled")
end

local function live(dir)
    return open(function()
        local info = Collector.batteryInfo()
        local level, temp = battery(info)
        local v, a = info.voltage_now, info.current_now
        return { title = _("Live measurements"), blocks = {
            Block.band(_("Right now"), Text.time(info.ts)), level, temp,
            row(_("Remaining charge"), info.charge_now and info.charge_now >= 0 and mah(info.charge_now / 1000)),
            row(_("Autostandby"), standby()),
            Block.band(_("Electrical readings")),
            row(_("Voltage"), volts(v)),
            row(_("Current"), milliamps(a)),
            row(_("Power"), v and a and string.format("%.2f W", math.abs(v * a) / 1e12)),
            Block.band(_("Fuel gauge")),
            row(_("Full capacity"), capacity(info.charge_full)),
            row(_("Design capacity"), capacity(info.charge_full_design)),
            row(_("Reported health"), info.health),
            Block.row{ text = _("Refresh readings"), tap = function(page) page:rebuild(true) end },
            reportLink(dir),
        } }
    end)
end

function Health.show(store, dir)
    local info = Collector.batteryInfo()
    local points = Health.months(store, info.ts)
    local design = info.charge_full_design and info.charge_full_design / 1000
    local selected
    local high = 0
    for i, p in ipairs(points) do
        if p.mah then
            selected = i
            p.rate = design and 100 * p.mah / design or p.mah
            high = math.max(high, p.rate)
        end
    end
    -- The axis starts at zero so a small fluctuation never fills the chart. It
    -- extends for readings above design.
    local axis = design and { step = math.ceil(high / 125) * 25, format = "%.0f%%" }
        or { step = math.ceil(high / 400) * 100, format = "%.0f" }
    return open(function()
        local level, temp = battery(info)
        local scale = design and _("% of design") or _("mAh")
        local blocks = { figures(info) }
        if likeNew(info) then
            blocks[#blocks + 1] = Block.text(_("The chip says this battery is like new. If your device is a few years old, the chip may have lost its history."))
        end
        blocks[#blocks + 1] = Block.band(_("Monthly full capacity"), scale)
        if selected then
            blocks[#blocks + 1] = Block.trend(points, { step = axis.step, ticks = 4, format = axis.format,
                selected = selected, on_tap = function(i, page)
                    selected = i
                    page:rebuild(true)
                end })
            local p = points[selected]
            blocks[#blocks + 1] = Block.band(Text.month(p.ts), p.mah and _("Monthly median"))
            local note
            if not p.mah then
                note = _("No full capacity recorded this month.")
            elseif design then
                note = T(_("%1 · %2 of design capacity"), mah(p.mah), Text.percent(p.rate))
            else
                note = T(_("%1 · Gauge estimates can fluctuate."), mah(p.mah))
            end
            blocks[#blocks + 1] = Block.text(note, { face = "small" })
        else
            blocks[#blocks + 1] = Block.text(_("No full capacity recorded in the last six months. Some devices only report the battery percentage."))
        end
        blocks[#blocks + 1] = Block.row{ text = _("How is capacity estimated?"), tap = function() explain(info) end }
        blocks[#blocks + 1] = Block.band(_("Right now"), Text.time(info.ts))
        blocks[#blocks + 1] = level
        blocks[#blocks + 1] = temp
        local electrical = info.voltage_now and info.current_now
            and volts(info.voltage_now) .. " · " .. milliamps(info.current_now)
        blocks[#blocks + 1] = Block.row{ text = _("Live measurements"), sub = electrical, tap = function() live(dir) end }
        blocks[#blocks + 1] = reportLink(dir)
        return { title = _("Battery health"), blocks = blocks }
    end)
end

return Health

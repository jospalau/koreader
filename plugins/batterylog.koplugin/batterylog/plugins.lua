-- Which plugins use the processor, from the totals per day.
local Analysis = require("batterylog/analysis")
local Dashboard = require("batterylog/dashboard")
local Block = require("batterylog/page").Block
local Text = require("batterylog/text")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Plugins = {}

local MINUTE, HOUR = 60, 3600
local MOST = 5 -- in the list; the others share a row
local ENOUGH = 10 * MINUTE -- measured, before figures are shown without a warning
-- How the chart of a period is divided: this many bars of so many days, or of a month
local CHARTS = { [7] = { 7, 1, _("By day") }, [30] = { 6, 5, _("Every 5 days") }, [365] = { 12, nil, _("By month") } }

--- "0.4 ms", "31 ms", "1.3 s", "2.5 min"
local function cpu(secs)
    if secs >= 100 then return T(_("%1 min"), Text.number(secs / MINUTE)) end
    if secs >= 0.9995 then return T(_("%1 s"), Text.number(secs)) end
    if secs > 0 and secs < 0.00005 then return _("<0.1 ms") end
    return T(_("%1 ms"), Text.number(secs * 1000))
end

-- A cell with an upper limit: the factor is too rough for a figure. nil if there is none.
local function battery(model, secs, unit)
    local factor = Analysis.cpuDrain(model)
    if not (factor and secs) then return end
    for __, limit in ipairs({ 0.01, 0.1, 1, 10, 100 }) do
        if secs * factor < limit then
            return { caption = _("Battery"), figure = "<" .. limit, unit = unit, detail = _("rough estimate") }
        end
    end
end

local function cell(caption, secs, hourly, detail)
    local figure, unit = Text.split(secs and cpu(secs) or "–")
    return { caption = caption, figure = figure, unit = unit and hourly and T(_("%1 an hour"), unit) or unit, detail = detail }
end

local function patchFile(name)
    return name:match("^patches/(.+%.lua)$")
end

-- the name in KOReader's list of plugins, or of the folder if it's gone
local function title(name)
    local file = patchFile(name)
    if file then
        local label = file:gsub("%.lua$", ""):gsub("^%d+%-", ""):gsub("[-_]", " ")
        return (label:gsub("^%l", string.upper))
    end
    local loaded = require("pluginloader").loaded_plugins
    local fullname = loaded and loaded[name] and loaded[name].fullname
    return type(fullname) == "string" and fullname or name
end

-- The first midnight of a period: today counts as one of its days.
local function since(days) return Text.dayStart(os.time(), 1 - days) end

-- The midnights at which the bars of a period begin
local function starts(count, length)
    local list, now = {}, os.time()
    for i = 1, count do
        list[i] = length and Text.dayStart(now, 1 - (count - i + 1) * length) or Text.monthStart(now, i - count)
    end
    return list
end

-- Below a bar: a month, the date it begins, or the day
local function label(from, length, last)
    if not length then return os.date("%b", from) end
    if length > 1 then return Text.shortDate(from) end
    return last and _("Today") or os.date("%a", from)
end

local function periods(prefs)
    return Dashboard.periodButtons(prefs.plugin_days or 7, function(days, page)
        prefs.plugin_days = days
        page:rebuild()
    end, 1, _("Period"))
end

function Plugins.one(dashboard, name)
    local store, prefs = dashboard.store, dashboard.prefs
    return Dashboard.open(function()
        local days = prefs.plugin_days or 7
        local all = Analysis.plugins(store, since(days))
        local function find(group)
            for __, r in ipairs(group) do
                if r.plugin == name then return r end
            end
            return { cpu = 0, events = 0, callbacks = 0 }
        end
        local reading, other = find(all.reading), find(all.other)
        local hours = all.reading.secs / HOUR
        local rate = hours > 0 and reading.cpu / hours or nil
        local chart, most = CHARTS[days], 0
        local count, length = chart[1], chart[2]
        local spans = Analysis.pluginTrend(store, name, starts(count, length))
        for __, s in ipairs(spans) do
            s.rate = s.secs >= MINUTE and s.cpu * HOUR / s.secs or nil
            most = math.max(most, s.rate or 0)
        end
        local bars, missing, short = {}, false, false
        for i, s in ipairs(spans) do
            local last = i == count
            missing, short = missing or not s.rate, short or s.rate and s.secs < ENOUGH
            bars[i] = { label = label(s.from, length, last), current = length == 1 and last, empty = not s.rate,
                        -- twelve figures don't fit side by side
                        value = s.rate and (length or s.rate == most) and cpu(s.rate) or nil,
                        parts = s.rate and { { most > 0 and s.rate / most or 0, s.secs >= ENOUGH and "charted" or "rough" } } }
        end
        local cells = { cell(_("While reading"), rate, true, all.reading.cpu > 0
            and T(_("%1 of measured CPU"), Text.percent(100 * reading.cpu / all.reading.cpu)) or nil) }
        cells[2] = battery(dashboard.device_name, rate, _("% an hour"))
        cells[#cells + 1] = cell(_("Everything else"), all.other.secs > 0 and other.cpu or nil, false, _("in all"))
        local blocks = {
            Block.cells(cells),
            periods(prefs),
            Block.band(_("CPU per hour of reading"), chart[3]),
            Block.columns(bars, 230),
        }
        local notes = {}
        if short then notes[1] = _("Outlined: under 10 minutes measured.") end
        if missing then notes[#notes + 1] = _("Dashed: not measured.") end
        if #notes > 0 then blocks[#blocks + 1] = Block.text(table.concat(notes, " "), { face = "small" }) end
        blocks[#blocks + 1] = Block.band(_("Calls while reading"), T(_("%1 measured"), Text.hours(all.reading.secs)))
        local file = patchFile(name)
        if not file then blocks[#blocks + 1] = Block.row{ text = _("Events"), value = Text.count(reading.events) } end
        blocks[#blocks + 1] = Block.row{ text = file and _("Scheduled callbacks") or _("Callbacks"), value = Text.count(reading.callbacks) }
        return { title = file or title(name), subtitle = Dashboard.periodLabel(days), blocks = blocks }
    end)
end

-- The plugins of a group from first to last, each with a bar
local function ranked(dashboard, group, hours, first, last)
    local bars = {}
    for i = first, last do
        local r = group[i]
        bars[#bars + 1] = Block.bar{ label = title(r.plugin), note = cpu(r.cpu / hours),
            tag = patchFile(r.plugin) and _("Patch"),
            parts = { { r.cpu / math.max(group[1].cpu, 1e-9), "charted" } },
            tap = function() Plugins.one(dashboard, r.plugin) end }
    end
    return bars
end

function Plugins.show(dashboard)
    local store, prefs = dashboard.store, dashboard.prefs
    return Dashboard.open(function()
        local on, status = prefs.plugins == true, dashboard.status()
        local days, elsewhere = prefs.plugin_days or 7, prefs.plugin_scope == "other"
        local all = Analysis.plugins(store, since(days))
        local blocks = {}
        local function add(b) blocks[#blocks + 1] = b end
        local function switch()
            add(Block.band(_("Recording")))
            add(Block.row{ text = _("Measure plugins and patches"), switch = on, tap = function(page)
                dashboard.setPlugins(not on)
                page:rebuild()
            end, sub = on and not status.enabled and _("Waiting: recording is off")
                or on and status.plugins_unsupported and _("Not possible in this version of KOReader")
                or _("For patches, only scheduled callbacks count.") })
        end
        if not on and all.reading.secs + all.other.secs == 0 then
            switch()
            add(Block.statement({ { _("See how much CPU time plugins and patches use"), "row" },
                { _("Turn this on and read as usual. You can leave it on.") } }, true))
            return { title = _("Plugins and patches"), blocks = blocks }
        end

        local group = elsewhere and all.other or all.reading
        local hours = elsewhere and 1 or group.secs / HOUR -- a total, or for each hour
        local total = group.secs > 0 and group.cpu / hours or nil
        local time, unit = Text.split(Text.hours(group.secs))
        local cells = { cell(_("Combined"), total, not elsewhere, _("processor time")) }
        cells[2] = battery(dashboard.device_name, total, elsewhere and "%" or _("% an hour"))
        local detail = _("not reading")
        if not elsewhere then
            local read = Analysis.readingTime(store, since(days)) -- less than measured once records are compressed
            detail = read > group.secs * 1.02 and T(_("of %1 read"), Text.hours(read)) or _("of reading")
        end
        cells[#cells + 1] = { caption = _("Measured"), figure = time, unit = unit, detail = detail }
        add(Block.cells(cells))
        local function scope(text, value)
            local selected = elsewhere == (value == "other")
            return { text = text, selected = selected, tap = not selected and function(page)
                prefs.plugin_scope = value
                page:rebuild()
            end }
        end
        add(Block.segments({ scope(_("While reading"), "reading"), scope(_("Everything else"), "other") }, _("During"), true))
        add(periods(prefs))
        add(Block.band(_("Activity"), elsewhere and _("CPU in all") or _("CPU per hour of reading")))
        if group.secs > 0 and group.secs < ENOUGH then
            add(Block.text(_("Too little to go by yet. The order may change."), { face = "small", rule = true }))
        end
        if #group == 0 or hours == 0 then add(Block.text(_("Nothing measured yet."))) else
            local last = #group > MOST + 1 and MOST or #group -- a row for one would save nothing
            for __, b in ipairs(ranked(dashboard, group, hours, 1, last)) do add(b) end
            if last < #group then
                local rest = 0
                for i = last + 1, #group do rest = rest + group[i].cpu end
                add(Block.row{ text = T(_("%1 more"), #group - last), value = cpu(rest / hours), tap = function()
                    Dashboard.open(function()
                        return { title = _("More activity"), subtitle = Dashboard.periodLabel(days),
                                 blocks = ranked(dashboard, group, hours, last + 1, #group) }
                    end)
                end })
            end
        end
        switch()
        return { title = _("Plugins and patches"), subtitle = Dashboard.periodLabel(days), blocks = blocks }
    end)
end

return Plugins

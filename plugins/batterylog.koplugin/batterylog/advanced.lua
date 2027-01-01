-- The Advanced pages: free grouping of everything recorded, comparisons,
-- charge cycles, processes and the export. Numbers are given with their error.

local Analysis = require("batterylog/analysis")
local Diagnostics = require("batterylog/diagnostics")
local Dashboard = require("batterylog/dashboard")
local InfoMessage = require("ui/widget/infomessage")
local Pages = require("batterylog/page")
local Text = require("batterylog/text")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template
local Block, open, choose = Pages.Block, Dashboard.open, Dashboard.choose

local Advanced = {}

local STYLED = {}
for __, mode in ipairs(Analysis.MODES) do STYLED[mode] = true end

-- A group's rate with its error.
local function rateCell(caption, g)
    if not g then return { caption = caption, figure = "–", detail = _("nothing recorded") } end
    return { caption = caption, figure = string.format("%.2f", g.rate), unit = "%/h",
             detail = T(_("± %1, over %2"), string.format("%.2f", g.err), Text.duration(g.secs)) }
end

------------------------------------------------------------ explore

local function dimensionOptions(none)
    local options = {}
    if none then options[1] = { value = false, label = none } end
    for __, d in ipairs(Analysis.DIMENSIONS) do options[#options + 1] = { value = d.key, label = d.label } end
    return options
end

-- setup = { by1, by2, days, filters = { key = group name }, sort = "name", "rate"
-- or "total", show = "rate" or "total", all (also unrecorded time) }. Without
-- one it opens the one used last; a given one isn't remembered.
function Advanced:explore(setup)
    local s = setup or self.prefs.explore
    local drills = {} -- what was grouped and held before each tapped bar
    if not s or not Analysis.dimension(s.by1) then
        s = { by1 = "mode", days = 30, filters = {} }
        self.prefs.explore = s
    end
    return open(function(page)
        local groups = Analysis.group(self.store,
            { by = { s.by1, s.by2 }, filters = s.filters, since = Dashboard.since(s.days), all = s.all })
        local total_secs, total_drop, most, rough = 0, 0, 0, false
        local by_total = s.show == "total"
        for __, g in ipairs(groups) do
            total_secs, total_drop = total_secs + g.secs, total_drop + math.max(0, g.drop)
            most = math.max(most, by_total and g.drop or g.rate)
            rough = rough or not g.solid
        end
        if s.sort == "rate" or s.sort == "total" then
            local value = s.sort == "rate" and "rate" or "drop"
            -- with two variables, sort inside each heading
            local place = {}
            for i, g in ipairs(groups) do
                if s.by2 and not place[g.names[1]] then place[g.names[1]] = i end
            end
            table.sort(groups, function(a, b)
                local x, y = place[a.names[1]], place[b.names[1]]
                if x ~= y then return x < y end
                return a[value] > b[value]
            end)
        end
        local function rebuild() page:rebuild() end
        local function undo()
            local before = table.remove(drills)
            s.by1, s.by2, s.filters = before.by1, before.by2, before.filters
            rebuild()
        end
        undo = #drills > 0 and undo or nil
        local function set(key, value)
            return function()
                s[key] = value
                rebuild()
            end
        end
        local function option(text, key, value, current)
            return { text = text, selected = value == current, tap = value ~= current and set(key, value) }
        end
        local sort, held, group = s.sort or "name", 0, Analysis.dimension(s.by1).label
        if s.by2 then group = group .. ", " .. Analysis.dimension(s.by2).label end
        for __ in pairs(s.filters) do held = held + 1 end
        local period, show = Dashboard.periodLabel(s.days, true), by_total and "total" or "rate"
        local blocks = {
            Block.segments({ { list = true, text = T(_("Group: %1"), group), short = group,
                               tap = function() self:chooseGroups(s, rebuild) end },
                           { list = true, text = held > 0 and T(_("Hold: %1 set"), held) or _("Hold: nothing"), short = _("Hold"),
                               tap = function() self:chooseHeld(s, rebuild) end },
                           { list = true, text = T(_("Period: %1"), period), short = period, tap = function()
                               Dashboard.choosePeriod(_("Period"), s.days, function(v) set("days", v)() end)
                           end } }, nil, true),
            Block.segments({ option(_("Name"), "sort", "name", sort), option(_("Rate"), "sort", "rate", sort),
                             option(_("Total"), "sort", "total", sort) }, _("Sort"), true),
            Block.segments({ option(_("Rate"), "show", "rate", show), option(_("Total used"), "show", "total", show) }, _("Show")),
            Block.text((next(s.filters) and T(_("Only: %1."), Text.held(s.filters)) .. " " or "")
                .. (#groups > 0 and T(_("%1 used over %2."), Text.percent(total_drop), Text.duration(total_secs))
                    or _("Nothing recorded for this choice.")), { face = "small", rule = true }),
        }
        local heading
        for __, g in ipairs(groups) do
            if s.by2 and g.names[1] ~= heading then
                heading = g.names[1]
                blocks[#blocks + 1] = Block.band(Analysis.valueName(s.by1, heading))
            end
            local mode = s.filters.mode or (s.by1 == "mode" and g.names[1]) or (s.by2 == "mode" and g.names[2]) or "awake"
            local key, name = s.by2 or s.by1, g.names[s.by2 and 2 or 1]
            local value = by_total and g.drop or g.rate
            blocks[#blocks + 1] = Block.bar{
                label = Analysis.valueName(key, name),
                note = by_total and T(_("%1, %2 of all, over %3"), Text.number(g.drop) .. "%",
                        Text.percent(total_drop > 0 and g.drop * 100 / total_drop or 0), Text.duration(g.secs))
                    or Text.exact(g),
                parts = most > 0 and { { math.max(0, value) / most,
                    not g.solid and "rough" or STYLED[mode] and mode or "awake" } } or nil,
                tap = function() self:holdBar(s, g, drills, rebuild) end,
            }
        end
        if rough then
            blocks[#blocks + 1] = Block.legend{ { style = "rough", label = _("Outline: too little data to trust") } }
        end
        local title = Analysis.dimension(s.by1).label
        if s.by2 then title = title .. " × " .. Analysis.dimension(s.by2).label end
        return { title = title, blocks = blocks, back = undo, undo = undo,
                 menu = function() self:exploreMenu(s, rebuild) end }
    end)
end

-- A tapped bar's value is held, and what's left is grouped by something else.
function Advanced:holdBar(s, g, drills, done)
    local function remember()
        local filters = {}
        for k, v in pairs(s.filters) do filters[k] = v end
        drills[#drills + 1] = { by1 = s.by1, by2 = s.by2, filters = filters }
    end
    if s.by2 then
        remember()
        s.filters[s.by1], s.by1, s.by2 = g.names[1], s.by2, nil
        done()
        return
    end
    local options = {}
    for __, o in ipairs(dimensionOptions()) do
        if o.value ~= s.by1 and not s.filters[o.value] then options[#options + 1] = o end
    end
    choose(T(_("Only %1, grouped by"), Analysis.valueName(s.by1, g.names[1])), options, nil, function(v)
        remember()
        s.filters[s.by1], s.by1 = g.names[1], v
        done()
    end)
end

function Advanced:chooseGroups(s, done)
    choose(_("Group by"), dimensionOptions(), s.by1, function(first)
        choose(_("Then by"), dimensionOptions(_("Nothing else")), s.by2 or false, function(second)
            s.by1, s.by2 = first, second and second ~= first and second or nil
            done()
        end)
    end)
end

function Advanced:chooseHeld(s, done)
    local options = {}
    for __, d in ipairs(Analysis.DIMENSIONS) do
        local value = s.filters[d.key]
        options[#options + 1] = { value = d.key,
            label = (value and "✓ " or "") .. d.label .. (value and ": " .. Analysis.valueName(d.key, value) or "") }
    end
    if next(s.filters) then table.insert(options, 1, { value = false, label = _("Hold nothing") }) end
    choose(_("Hold constant"), options, nil, function(key)
        if key then return self:chooseValue(s, key, done) end
        s.filters = {}
        done()
    end)
end

function Advanced:chooseValue(s, key, done)
    -- offer the values that occur with everything else as it is
    local others = {}
    for k, v in pairs(s.filters) do
        if k ~= key then others[k] = v end
    end
    local options = { { value = false, label = _("Any") } }
    for __, g in ipairs(Analysis.group(self.store,
            { by = { key }, filters = others, since = Dashboard.since(s.days), all = s.all })) do
        options[#options + 1] = { value = g.names[1],
            label = T(_("%1, over %2"), Analysis.valueName(key, g.names[1]), Text.duration(g.secs)) }
    end
    choose(Analysis.dimension(key).label, options, s.filters[key] or false, function(v)
        s.filters[key] = v or nil
        done()
    end)
end

function Advanced:exploreMenu(s, done)
    local function start(by1, by2, filters)
        return function()
            s.by1, s.by2, s.days, s.filters, s.sort, s.show, s.all = by1, by2, 30, filters, nil, nil, nil
            done()
        end
    end
    Dashboard.list(nil, {
        { text = (s.all and "✓ " or "") .. _("Include time that wasn't recorded"), tap = function()
            s.all = not s.all or nil
            done()
        end },
        { text = _("Screen in use"), tap = start("context", nil, { mode = "awake" }) },
        { text = _("Start over"), tap = start("mode", nil, {}) },
    })
end

------------------------------------------------------------ comparing periods

function Advanced:compare(store)
    store = store or self.store
    local days = 7
    local sleeps -- the same for either choice
    return open(function()
        local now = os.time()
        local middle = now - days * 86400
        local function side(since, till)
            local t = Analysis.totals(store, since, till)
            t.reading = Analysis.total(store, { since = since, till = till,
                filters = Analysis.reading() })
            return t
        end
        local new, old = side(middle, now), side(middle - days * 86400, middle)
        local cells = {}
        for i, d in ipairs({ 7, 30 }) do
            cells[i] = { text = T(_("%1 days"), d), selected = d == days, tap = d ~= days and function(page)
                days = d
                page:rebuild()
            end }
        end
        local blocks = {
            Block.segments(cells),
            Block.row{ text = T(_("Previous  %1 – %2"), Text.shortDate(middle - days * 86400), Text.shortDate(middle)),
                       right = T(_("Recent  %1 – %2"), Text.shortDate(middle), Text.shortDate(now)) },
        }
        -- one bad night can be the whole difference, in either period
        local function unusualSleeps(since, till, one, several)
            local n, worst = 0, nil
            for __, s in ipairs(sleeps) do
                if s.unusual and s.end_ts > since and s.end_ts <= till then
                    n = n + 1
                    if not worst or s.drop > worst.drop then worst = s end
                end
            end
            if not worst then return end
            local sub = T(_("%1 · lost %2, usually %3"), Text.day(worst.start_ts), Text.lost(worst.drop) .. "%", Text.usual(worst.usual))
            blocks[#blocks + 1] = Block.row{ mark = true, text = n == 1 and one or T(several, n),
                sub = n == 1 and sub or T(_("The worst: %1"), sub),
                tap = function() Dashboard:sleepPage(worst) end }
        end
        for __, m in ipairs({ { "reading", _("Reading") }, { "sleep", _("Asleep") }, { "awake", _("Awake, all use") },
                              { "closed", _("Outside KOReader") } }) do
            local a, b = old[m[1]], new[m[1]]
            if a or b then
                local verdict, change = nil, { caption = _("Change"), figure = "–" }
                if a and b then
                    local diff, err = b.rate - a.rate, math.sqrt(a.diff_err * a.diff_err + b.diff_err * b.diff_err)
                    verdict = not (a.comparable and b.comparable) and _("Too little data to say")
                        or math.abs(diff) <= err and _("No clear change")
                        or diff > 0 and _("Uses more than before") or _("Uses less than before")
                    change.figure = string.format("%+.2f", diff):gsub("^%-", "−")
                    change.unit = "%/h"
                    change.detail = string.format("± %.2f", err)
                else
                    verdict = _("Nothing to compare it with")
                end
                blocks[#blocks + 1] = Block.band(m[2], verdict)
                blocks[#blocks + 1] = Block.cells({
                    rateCell(_("Previous"), a), rateCell(_("Recent"), b), change,
                }, { size = "compact" })
                if m[1] == "sleep" then
                    sleeps = sleeps or Analysis.sleeps(store, Dashboard.since(60))
                    unusualSleeps(middle, now, _("Includes one unusual sleep"), _("Includes %1 unusual sleeps"))
                    unusualSleeps(middle - days * 86400, middle, _("One unusual sleep in the period before"),
                        _("%1 unusual sleeps in the period before"))
                end
            end
        end
        if #blocks == 2 then blocks[3] = Block.text(_("Nothing recorded yet.")) end
        return { title = _("Compare periods"), blocks = blocks,
                 subtitle = T(_("Last %1 days and the %1 before"), days) }
    end)
end

------------------------------------------------------------ charge cycles

function Advanced:cycles()
    local list = Analysis.cycles(self.store)
    return open(function()
        local blocks = {}
        if #list == 0 then blocks[1] = Block.text(_("No stretch between two charges that used 5% or more yet.")) end
        for i, c in ipairs(list) do
            local duration = T(_("%1 · Awake %2"), Text.duration(c.secs), Text.duration(c.awake))
            if c.full_days then
                duration = duration .. " · " .. T(_("Full estimate %1"), Text.duration(c.full_days * 86400))
            end
            blocks[#blocks + 1] = Block.row{
                text = Text.dates(c.start_ts, c.end_ts, Text.shortDate)
                    .. "   " .. (c.level_from or "?") .. "% → " .. (c.level_to or "?") .. "%",
                right = c.current and _("Current") or c.complete and _("Complete") or _("Incomplete"),
                sub = duration,
                tap = function() Dashboard:levelPage("charge", list, i) end,
            }
        end
        return { title = _("Charge cycles"), subtitle = _("Select a cycle for its chart"), blocks = blocks }
    end)
end

------------------------------------------------------------ processes

function Advanced:processes()
    local mode, days = "awake", 7
    local lists, secs = Analysis.processes(self.store, Dashboard.since(days))
    return open(function()
        local function pick(value)
            return function(page)
                mode = value
                page:rebuild()
            end
        end
        local blocks = {
            Block.segments{ { text = _("Awake"), selected = mode == "awake", tap = mode ~= "awake" and pick("awake") },
                           { text = _("Asleep"), selected = mode == "sleep", tap = mode ~= "sleep" and pick("sleep") } },
            Dashboard.periodButtons(days, function(v, page)
                days = v
                lists, secs = Analysis.processes(self.store, Dashboard.since(days))
                page:rebuild()
            end),
        }
        if self.prefs.processes == false then
            blocks[#blocks + 1] = Block.band(_("Recording off"))
            blocks[#blocks + 1] = Block.statement{
                { _("Process recording is off"), "row" },
                { _("Enable it to collect process names and CPU time while Battery log is recording.") },
            }
            blocks[#blocks + 1] = Block.row{ text = _("Enable process recording"), tap = function(page)
                Dashboard.setProcesses(true)
                page:rebuild()
            end }
        elseif not secs[mode] then
            blocks[#blocks + 1] = Block.text(_("Nothing recorded for this yet."))
        end
        if secs[mode] then
            blocks[#blocks + 1] = Block.text(T(_("Over %1. CPU time shows activity. Battery use per process is unknown."),
                Text.duration(secs[mode])), { face = "small" })
            blocks[#blocks + 1] = Block.band(_("Process"), _("CPU seconds / hour"))
        end
        for __, p in ipairs(lists[mode]) do
            local name = Text.processName(p.name)
            blocks[#blocks + 1] = Block.row{ text = name or p.name, sub = name and p.name,
                figure = string.format("%.1f", p.per_hour), unit = _("s") }
        end
        return { title = _("Background processes"), subtitle = Dashboard.periodLabel(days), blocks = blocks }
    end)
end

------------------------------------------------------------ export

function Advanced:export()
    local dir, include = self.export_dir, false
    local function save(page)
        lfs.mkdir(dir)
        local ok, result = pcall(Analysis.export, self.store, dir, self.device_name, include)
        if ok then page:onClose() end
        UIManager:show(InfoMessage:new{
            text = ok and T(_("Saved intervals.csv (%1 rows), samples.csv (%2), processes.csv (%3) and plugins.csv (%4) in:\n%5"),
                            result.intervals, result.samples, result.processes, result.plugins, dir)
                or T(_("Could not save:\n%1"), Text.error(result)),
        })
    end
    return open(function()
        return { title = _("Save CSV files"), blocks = {
            Block.band(_("Export options")),
            Block.row{ text = _("Include recorded book titles"), sub = _("Leave off to keep titles private."),
                right = include and _("On") or _("Off"), tap = function(page)
                    include = not include
                    page:rebuild()
                end },
            Block.band(self.store.archived and _("Files including compressed records") or _("Files to save")),
            Block.row{ text = "intervals.csv", sub = _("Activity and battery drain") },
            Block.row{ text = "samples.csv", sub = _("Device readings") },
            Block.row{ text = "processes.csv", sub = _("Process names and processor time") },
            Block.row{ text = "plugins.csv", sub = _("Plugin and patch names, daily CPU time") },
            Block.text(T(_("Includes device information and activity times. Existing CSV files with these names in %1 will be replaced."), dir)),
            Block.segments{
                { text = _("Cancel"), tap = function(page) page:onClose() end },
                { text = include and _("Save with titles") or _("Save without titles"), selected = true, tap = save },
            },
        } }
    end)
end

------------------------------------------------------------ list

-- What its pages work with; also for a page opened from another tab.
function Advanced:with(dashboard)
    self.store, self.prefs = dashboard.store, dashboard.prefs
    self.export_dir, self.device_name = dashboard.export_dir, dashboard.device_name
    return self
end

-- Grouped by what you want to know. A page may be reachable from elsewhere too:
-- it's here if this is where one would look for it.
function Advanced:show(dashboard)
    self:with(dashboard)
    return Dashboard:tab("advanced", function()
        local blocks = {
            Block.band(_("Battery over time")),
            Block.row{ text = _("Battery health"), tap = function()
                require("batterylog/health").show(self.store, self.export_dir)
            end },
            Block.row{ text = _("Charge cycles"), tap = function() self:cycles() end },
            Block.row{ text = _("Reading drain over time"), tap = function() Diagnostics.trend(self.store) end },
            Block.row{ text = _("Compare periods"), tap = function() self:compare() end },
            Block.band(_("What uses battery")),
            Block.row{ text = _("Explore"), tap = function() self:explore() end },
            Block.row{ text = _("Plugins and patches"), tap = function() require("batterylog/plugins").show(dashboard) end },
            Block.row{ text = _("Background processes"), tap = function() self:processes() end },
            Block.band(_("Records and settings")),
            Block.row{ text = _("Measurements"), tap = function()
                local reading, reading_days = dashboard:readingLeft()
                Diagnostics.measurements(self.store, { now = os.time(), reading = reading, reading_days = reading_days },
                    self.prefs.rate_days or 30)
            end },
            Block.row{ text = _("Records"), tap = function() require("batterylog/data").records(dashboard) end },
            Block.row{ text = _("Save CSV files"), tap = function() self:export() end },
            Block.row{ text = _("Settings"), tap = function() require("batterylog/data").settings(dashboard) end },
        }
        return { title = _("Advanced"), blocks = blocks }
    end)
end

return Advanced

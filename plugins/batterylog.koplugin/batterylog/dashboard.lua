-- What Battery log shows: a first page with the answers, and a page behind each
-- of them. The precise tools are in batterylog/advanced.lua.

local Analysis = require("batterylog/analysis")
local ButtonDialog = require("ui/widget/buttondialog")
local Draw = require("batterylog/draw")
local InfoMessage = require("ui/widget/infomessage")
local Screen = require("device").screen
local Pages = require("batterylog/page")
local Text = require("batterylog/text")
local UIManager = require("ui/uimanager")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template
local Block, Page = Pages.Block, Pages.Page

local HOUR, DAY = 3600, 86400

local Dashboard = {}

-- A year is the longest: no page may get slower as the years of records add up.
local YEAR = 365

Dashboard.PERIODS = {
    { days = 1, label = _("Last 24 hours"), short = _("Day") },
    { days = 7, label = _("Last 7 days"), short = _("7 days") },
    { days = 30, label = _("Last 30 days"), short = _("30 days"), narrow = _("30 d") },
    { days = YEAR, label = _("Last 365 days"), short = _("Year") },
}

function Dashboard.since(days) return os.time() - days * DAY end

function Dashboard.periodLabel(days, short)
    for __, p in ipairs(Dashboard.PERIODS) do
        if p.days == days then return short and p.short or p.label end
    end
end

-- the level chart's own period: from the last charge until now
local CHARGE = { days = "charge", short = _("Charge") }

--- Choice of period; skip leaves one out, label names the choice, extra goes first.
function Dashboard.periodButtons(current, on_choose, skip, label, extra)
    local cells, periods = {}, { extra }
    for __, p in ipairs(Dashboard.PERIODS) do periods[#periods + 1] = p end
    for __, p in ipairs(periods) do
        if p.days ~= skip then
            cells[#cells + 1] = { text = p.short, short = p.narrow, selected = p.days == current,
                                  tap = p.days ~= current and function(page) on_choose(p.days, page) end }
        end
    end
    return Block.segments(cells, label)
end

--- A list to choose from: KOReader's own, in the look of the pages, with the
-- fonts, square corners and black for what is selected. rows: { { text, selected, tap } }
function Dashboard.list(title, rows)
    local dialog, current
    local font, buttons = Draw.face.normal, {}
    for i, row in ipairs(rows) do
        local button = {
            text = row.text, id = row.selected and "current" or nil, align = "left",
            font_face = font.orig_font, font_size = font.orig_size, font_bold = Draw.bold.normal ~= false,
            callback = function()
                UIManager:close(dialog)
                Pages.guard(row.tap)
            end,
        }
        if row.selected then current = button end
        buttons[i] = { button }
    end
    local function build()
        return ButtonDialog:new{ title = title, info_face = Draw.face.title, info_padding = Draw.px(5),
                                 buttons = buttons, rows_per_page = 8, width_factor = 0.7 }
    end
    dialog = build()
    -- No option for these two, so they reach inside the dialog. Should a newer
    -- KOReader differ there, the list still opens: with a tick, and its own corners.
    if current and not pcall(function() dialog:getButtonById("current"):onFocus() end) then
        current.text = "✓ " .. current.text
        dialog = build()
    end
    pcall(function() dialog.movable[1].radius = 0 end)
    UIManager:show(dialog)
end

function Dashboard.choose(title, options, current, on_choose)
    local rows = {}
    for i, option in ipairs(options) do
        rows[i] = { text = option.label, selected = option.value == current,
                    tap = function() on_choose(option.value) end }
    end
    Dashboard.list(title, rows)
end

--- The same choice as periodButtons, from a list.
function Dashboard.choosePeriod(title, current, on_choose)
    local options = {}
    for i, p in ipairs(Dashboard.PERIODS) do options[i] = { value = p.days, label = p.label } end
    Dashboard.choose(title, options, current, on_choose)
end

function Dashboard.open(build)
    local page = Page:new{ build = build }
    UIManager:show(page)
    return page
end
local open = Dashboard.open

-- The pages along the bottom. They share one window, so changing between them
-- is one step; anything opened from them goes on top, with a way back.
local TABS = {
    { key = "overview", icon = "gauge", text = _("Overview") },
    { key = "level", icon = "battery", text = _("Level") },
    { key = "days", icon = "calendar", text = _("Days") },
    { key = "sleeps", icon = "moon", text = _("Asleep") },
    { key = "causes", icon = "lightbulb", text = _("Causes") },
    { key = "advanced", icon = "wrench", text = _("Advanced") },
}

function Dashboard:goTo(key)
    if key == "overview" then self:overviewPage()
    elseif key == "level" then self:levelPage()
    elseif key == "days" then self:daysPage()
    elseif key == "sleeps" then self:sleepsPage()
    elseif key == "causes" then self:costPage(self.prefs.cause or "brightness")
    else require("batterylog/advanced"):show(self) end
end

--- Drops what was worked out once for this visit: the records have changed.
function Dashboard:forget() self.extra, self.year_rates = nil, nil end

function Dashboard:tab(key, build)
    local function with_tabs(page, compact)
        local def = build(page, compact)
        if self.store.archived then def.title = T(_("%1 · Archive"), def.title) end
        def.tabs = {}
        for i, tab in ipairs(TABS) do
            def.tabs[i] = { icon = tab.icon, text = tab.text, selected = tab.key == key,
                            tap = function() self:goTo(tab.key) end }
        end
        if key ~= "overview" then def.undo = def.undo or function() self:goTo("overview") end end
        return def
    end
    if self.main then
        self.main:replace(with_tabs)
    else
        self.main = open(with_tabs)
        -- these hold on to the page, and to the book it was opened from
        self.main.on_close = function()
            self.store:close()
            self:forget()
            for key in pairs(self.callbacks) do self[key] = nil end
            self.main = nil
        end
    end
    return self.main
end

-- "USED", "IN USE", "ASLEEP", "OUTSIDE KOREADER": what a stretch of time went on
local function spentCells(totals)
    local cells = {}
    for __, mode in ipairs(Analysis.MODES) do
        local g = totals[mode]
        if g then
            local figure, unit = Text.split(Text.duration(g.secs))
            cells[#cells + 1] = { caption = Text.state(mode), figure = figure, unit = unit,
                                  short = { caption = mode == "closed" and _("Outside") or nil,
                                            unit = unit and unit:match("^day") and _("d") or nil },
                                  detail = Text.used(g) }
        end
    end
    if #cells == 0 then return end
    table.insert(cells, 1, { caption = _("Used"), figure = string.format("%.0f", Analysis.used(totals)), unit = "%" })
    return cells
end

-- on a wide screen the chart goes beside the rest
local function isWide() return Screen:getWidth() > Screen:getHeight() end

local function add(blocks, ...)
    for __, b in ipairs({ ... }) do blocks[#blocks + 1] = b end
end

------------------------------------------------------------ battery level

-- legend entries for the states that occur; without the strip only charging is marked
local function stateLegend(timeline, strip, overview)
    local seen, items, blank = {}, {}, 0
    for __, r in ipairs(timeline) do
        seen[r.state] = true
        if r.state == "off" or r.state == "unknown" then blank = blank + r.end_ts - r.start_ts end
    end
    for __, state in ipairs({ "awake", "sleep", "charging", "closed" }) do
        if seen[state] and (strip or state == "charging") then items[#items + 1] = { style = state, label = overview and state == "closed" and _("Outside") or Text.state(state) } end
    end
    -- only if there is enough of it to see
    local span = #timeline > 0 and timeline[#timeline].end_ts - timeline[1].start_ts or 0
    if blank > span / 100 then items[#items + 1] = { label = _("Blank: not known") } end
    return Block.legend(items, overview)
end

-- The moment the marker is at, in words, and how fast it went then if that can
-- be said. now: it's the latest reading.
local function describe(timeline, ts, now)
    local when = now and _("Now") or Text.day(ts) .. " " .. Text.time(ts)
    local level
    for __, r in ipairs(timeline) do
        if ts >= r.start_ts and ts <= r.end_ts then
            local share = r.end_ts > r.start_ts and (ts - r.start_ts) / (r.end_ts - r.start_ts) or 0
            level = r.batt_start + (r.batt_end - r.batt_start) * share
        end
    end
    if not level then return T(_("%1: nothing recorded"), when) end
    local stretches = Analysis.stretches(timeline)
    for i = #stretches, 1, -1 do -- where two meet, the later one
        local s = stretches[i]
        if now and s.state == "unknown" then break end
        if ts >= s.start_ts and ts <= s.end_ts then
            local span = now and T(_("since %1"), Text.time(s.start_ts))
                or Text.time(s.start_ts) .. " – " .. Text.time(s.end_ts)
            return T(_("%1: %2"), when, Text.percent(level)) .. ", " .. Text.inline(s.state) .. " " .. span
                .. ", " .. Text.used(s), s.solid and s.state ~= "charging" and Text.perHour(s.rate) or nil
        end
    end
    return T(_("%1: %2"), when, Text.percent(level))
end

-- What is said about a charge, below its chart. recording: it goes on now.
local function chargeNews(cycle, charge, recording)
    local lasted = Text.duration(math.max(0, cycle.end_ts - cycle.start_ts))
    local text = T(not cycle.current and _("Lasted %1.") or not recording and _("Recorded for %1.") or charge and _("%1 since you unplugged it.")
        or _("%1 since recording began."), lasted)
    if cycle.full_days then
        text = text .. " " .. T(_("At this pace, a full charge lasts %1."), Text.duration(cycle.full_days * DAY))
    end
    return text
end

-- when the cable went in and out, for the chart; in words if it shows one charge
local function chargeMarks(charges, from, to, words)
    local marks = {}
    local function mark(ts, level, above, long, short)
        if not ts or not level or ts < from or ts > to then return end
        marks[#marks + 1] = { ts = ts, level = level, above = above, beside = words,
            text = T(words and long or short, Text.time(ts), Text.percent(level), Text.shortDate(ts)) }
    end
    for __, c in ipairs(charges) do
        mark(c.plugged, c.level_from, false, _("Plugged in %1, %2"), "%1")
        mark(c.unplugged, c.level_to, true, _("Unplugged %1"), "%3 %1")
    end
    return marks
end

-- Count each observed charging stretch once. The oldest bucket can be partial.
local function chargeCounts(store, from, to)
    local span = 30 * DAY
    local n = math.ceil((to - from) / span)
    local counts, items, most = {}, {}, 1
    for _, c in ipairs(Analysis.charges(store, from, to)) do
        if c.start_ts >= from and c.start_ts < to then
            local i = n + 1 - math.ceil((to - c.start_ts) / span)
            counts[i] = (counts[i] or 0) + 1
            most = math.max(most, counts[i])
        end
    end
    for i = 1, n do
        local finish = to - (n - i) * span
        local count = counts[i] or 0
        items[i] = { label = Text.shortDate(finish), value = tostring(count),
                     parts = { { count / most, "awake" } } }
    end
    return items
end

-- A cycle opened from Advanced stays above the list, with its own navigation.
function Dashboard:levelPage(initial_days, cycle_list, index)
    local prefs = self.prefs
    local days, back = initial_days or prefs.level_days or 1, (index or 1) - 1
    local timeline, totals, from, to, selected, marks
    local counts
    local cycles, cycle, charge = cycle_list -- with CHARGE: all of them, the one shown, and the charging before it
    local first = Analysis.firstTime(self.store)
    local function loadCharge()
        cycles = cycles or Analysis.cycles(self.store, true)
        cycle, charge = cycles[back + 1], nil
        if not cycle then -- never been off the charger
            to = os.time()
            from = to - DAY
            totals, marks = {}, {}
            return
        end
        local began, longest = cycle.start_ts, YEAR * DAY
        local finish = cycle.current and os.time() or cycle.end_ts
        local charges = Analysis.charges(self.store, began - DAY, math.min(math.max(finish, began + 60), began + longest))
        for __, c in ipairs(charges) do
            if c.last == cycle.first - 1 then charge = c end
        end
        -- not the days it may have spent in a dock before
        from = charge and math.max(charge.start_ts, began - DAY) or began
        to = math.min(math.max(finish, from + 60), from + longest)
        totals = Analysis.totals(self.store, began, math.min(cycle.end_ts, to))
        marks = chargeMarks(charges, from, to, true)
    end
    local function load()
        selected, counts = nil, nil
        if days == CHARGE.days then loadCharge()
        else
            to = os.time() - back * days * DAY
            from = to - days * DAY
            -- no empty months before the first record
            if days == YEAR and back == 0 and first then from = math.max(from, math.min(first, to - DAY)) end
            totals = Analysis.totals(self.store, from, to)
            if days == YEAR and first and first < to then counts = chargeCounts(self.store, from, to) end
            -- over a year they would only be in each other's way
            marks = days < YEAR and chargeMarks(Analysis.charges(self.store, from, to), from, to) or {}
        end
        timeline = Analysis.timeline(self.store, from, to, to - from > 7 * DAY and (to - from) / 1000 or nil)
    end
    load()
    local function build()
        local function move(by)
            return function(page)
                back = back + by
                load()
                page:rebuild()
            end
        end
        local by_charge = days == CHARGE.days
        local more
        if by_charge then more = cycles[back + 2] else more = first and from > first end
        local older = more and move(1) or nil
        local newer = back > 0 and move(-1) or nil
        local strip = to - from <= 2 * DAY
        -- the marker is there from the start, at the latest reading, to show there is one
        local last = timeline[#timeline]
        local latest = last and math.max(from, math.min(to, last.end_ts))
        local said, rate
        local live = back == 0 and (not by_charge or cycle and cycle.current)
        local status = self.status()
        local recording = status.enabled and not status.stopped -- else the latest reading may be days old
        if last then said, rate = describe(timeline, selected or latest, not selected and live and recording) end
        local hint = selected and rate or " "
        local title
        if by_charge then
            title = not cycle and _("Since the last charge")
                or live and T(_("Since %1"), Text.date(cycle.start_ts))
                or Text.dates(cycle.start_ts, cycle.end_ts)
            if cycle and last then hint = chargeNews(cycle, charge, recording) end
        elseif not selected and first and first > from + (to - from) / 50 then
            hint = T(_("Recording began %1."), Text.date(first))
        end
        local blocks = {}
        if not cycle_list then
            add(blocks, self.periodButtons(days, function(value, page)
                days, back, prefs.level_days = value, 0, value
                load()
                page:rebuild()
            end, nil, nil, CHARGE))
        end
        add(blocks, Block.pager{ prev = older, next = newer,
                text = title or back == 0 and self.periodLabel(days)
                    or days == YEAR and Text.month(from) .. " – " .. Text.month(to)
                    or Text.dates(from, to) })
        local chart = Block.level{ timeline = timeline, from = from, to = to, strip = strip, min = counts and 160 or nil,
            selected = selected or latest,
            now = live and recording, marks = marks,
            on_tap = last and function(ts, page)
                selected = ts < latest and ts or nil
                page:rebuild(true)
            end }
        local wide = isWide()
        if not wide then add(blocks, chart) end
        add(blocks, stateLegend(timeline, strip),
            Block.statement{ { said or _("Nothing was recorded in this time."), "normal" }, { hint } })
        if counts then
            add(blocks, Block.band(_("Charges per 30 days"), _("Period ending")), Block.columns(counts, 110))
        end
        local cells = spentCells(totals)
        if cells then add(blocks, Block.cells(cells, { size = "compact", last = true })) end
        return { title = _("Battery level"), blocks = blocks, side = wide and { chart } or nil, back = older, forward = newer }
    end
    if cycle_list then return open(build) end
    return self:tab("level", build)
end

------------------------------------------------------------ days

function Dashboard:dayPage(day)
    local first = Analysis.firstTime(self.store)
    local selected, next_day, timeline, totals, off, procs
    local function load(to)
        day, selected, next_day = to, nil, Text.dayStart(to, 1)
        timeline = Analysis.timeline(self.store, day, next_day)
        totals = Analysis.totals(self.store, day, next_day)
        off = Analysis.offTime(self.store, day, next_day)
        procs = Analysis.processes(self.store, day, next_day)
    end
    load(day)
    return open(function()
        local function go(to)
            return function(page)
                load(to)
                page:rebuild()
            end
        end
        local older = first and first < day and go(Text.dayStart(day, -1)) or nil
        local newer = next_day <= os.time() and go(next_day) or nil
        local cells = spentCells(totals)
        local blocks = { Block.pager{ prev = older, next = newer, text = Text.date(day) } }
        if cells then add(blocks, Block.cells(cells, { size = "compact" })) end
        if off >= 60 then
            add(blocks, Block.text(T(_("Recording was off for %1."), Text.duration(off)), { face = "small", rule = true }))
        elseif not cells then
            add(blocks, Block.text(_("Nothing was recorded on this day.")))
        end
        local stretches = {} -- those with a row below: a minute or more of this day
        for __, s in ipairs(Analysis.stretches(timeline, function(r)
            if r.state ~= "awake" then return r.state end
            return "awake" .. (r.fl_pct or "?") .. ((r.wifi or 0) > 0 and "w" or "")
        end)) do
            if math.min(s.end_ts, next_day) - math.max(s.start_ts, day) >= 60 then stretches[#stretches + 1] = s end
        end
        local function selectTime(ts, page)
            for _, s in ipairs(stretches) do
                if ts >= s.start_ts and ts < math.min(next_day, s.end_ts) then
                    selected = math.floor(ts)
                    page:rebuild()
                    return
                end
            end
        end
        if #timeline > 0 then
            add(blocks, Block.level{ timeline = timeline, from = day, to = next_day, min = 200, strip = true,
                                     now = next_day > os.time(), selected = selected, on_tap = selectTime },
                stateLegend(timeline, true),
                Block.band(_("In detail"), selected and T(_("Selected · %1"), Text.time(selected)) or _("Select a time above")))
        end
        for __, s in ipairs(stretches) do
            -- a stretch that crosses midnight is given whole
            local sub, before, after = {}, s.start_ts < day, s.end_ts > next_day
            if before then sub[1] = T(_("from %1"), os.date("%a", s.start_ts)) end
            if after then sub[#sub + 1] = T(_("until %1"), os.date("%a", s.end_ts)) end
            local whole = before or after
            sub[#sub + 1] = whole and T(_("%1 in all"), Text.duration(s.secs)) or Text.duration(s.secs)
            if s.state == "awake" then sub[#sub + 1] = Text.setting(s) end
            if s.solid and s.state ~= "charging" then sub[#sub + 1] = Text.perHour(s.rate) end
            local row = Block.row{ text = Text.state(s.state) .. "   " .. Text.time(s.start_ts) .. " – " .. Text.time(s.end_ts),
                                   right = whole and s.state ~= "charging" and T(_("%1 in all"), Text.used(s))
                                       or Text.used(s),
                                   sub = table.concat(sub, " · ") }
            row.selected = selected and selected >= s.start_ts and selected < s.end_ts
            add(blocks, row)
        end
        for __, mode in ipairs({ "awake", "sleep" }) do
            local names = {}
            for i = 1, math.min(3, #procs[mode]) do
                names[i] = procs[mode][i].name .. " " .. Text.number(procs[mode][i].cpu_s) .. " s"
            end
            if #names > 0 then
                add(blocks, Block.text(T(_("Most processor time, %1: %2"), Text.inline(mode),
                    table.concat(names, ", ")), { face = "small", rule = true }))
            end
        end
        return { title = Text.day(day), blocks = blocks, back = older, forward = newer }
    end)
end

-- Seven days as standing bars, and the weeks before them to go back to.
local WEEKS, VISIBLE_WEEKS = 8, 4

function Dashboard:daysPage()
    local days, first = {}, Analysis.firstTime(self.store)
    local today = Text.dayStart(os.time())
    local first_day = first and math.min(today, Text.dayStart(first))
    local loaded, loaded_from = 0, nil -- weeks
    -- a block of weeks at a time: cutting everything at each hour is slow
    local function load(weeks)
        local from = Text.dayStart(today, 1 - 7 * weeks)
        local changed = {}
        for __, g in ipairs(Analysis.group(self.store, { by = { "day", "mode" }, since = from, till = loaded_from })) do
            local d = days[g.names[1]] or {}
            days[g.names[1]], changed[d] = d, true
            d[g.names[2]] = g
        end
        for d in pairs(changed) do d.drop = Analysis.used(d) or 0 end
        loaded, loaded_from = weeks, from
    end
    load(WEEKS)
    local function week(back)
        local w = { n = 0, most = 0, modes = {} } -- n: days with something recorded
        local whole, drop, awake = 0, 0, 0
        for i = 1, 7 do
            local ts = Text.dayStart(today, i - 7 - 7 * back)
            local d = days[os.date("%Y-%m-%d", ts)]
            if not first_day or ts >= first_day then w[#w + 1] = { ts = ts, day = d } end
            if d then
                w.n, w.most = w.n + 1, math.max(w.most, d.drop)
                -- today and the day recording began are not whole days, and would pull "a day" down
                if ts ~= today and ts ~= first_day then
                    whole, drop = whole + 1, drop + d.drop
                    awake = awake + (d.awake and d.awake.secs or 0)
                end
                for __, mode in ipairs(Analysis.MODES) do w.modes[mode] = w.modes[mode] or d[mode] and true end
            end
        end
        w.from, w.to = w[1] and w[1].ts, w[#w] and w[#w].ts
        if whole > 0 then w.used, w.awake = drop / whole, awake / whole end -- a day
        return w
    end
    local back = 0
    return self:tab("days", function(page)
        local function go(to)
            return function()
                back = to
                if back >= loaded then load(back + WEEKS) end
                page:rebuild()
            end
        end
        local now = week(back)
        local older = first and first < now.from and go(back + 1) or nil
        local newer = back > 0 and go(back - 1) or nil
        local items, legend = {}, {}
        for i, d in ipairs(now) do
            local parts = {}
            for __, mode in ipairs(Analysis.MODES) do
                local g = d.day and d.day[mode]
                if g and now.most > 0 then parts[#parts + 1] = { math.max(0, g.drop) / now.most, mode } end
            end
            items[i] = { label = d.ts == today and _("Today*") or os.date("%a", d.ts),
                         short = os.date("%a", d.ts) .. (d.ts == today and "*" or ""),
                         narrow = d.ts == today and "*" or nil, parts = parts, empty = not d.day,
                         value = d.day and Text.percent(d.day.drop),
                         sub = d.day and Text.duration(d.day.awake and d.day.awake.secs or 0) or nil,
                         sub_style = "awake", opens = d.day and true or nil,
                         tap = d.day and function() self:dayPage(d.ts) end or nil }
        end
        for __, mode in ipairs(Analysis.MODES) do
            if now.modes[mode] then legend[#legend + 1] = { style = mode, label = Text.state(mode) } end
        end
        if back == 0 then legend[#legend + 1] = { label = _("* Today so far") } end
        local range = back == 0 and #now == 7 and _("Last 7 days")
            or #now == 1 and Text.date(now.to) or Text.dates(now.from, now.to, Text.shortDate)
        local text = (older or newer) and T(_("%1 · Swipe for weeks"), range) or range
        local blocks = { Block.pager{ prev = older, next = newer, text = text, short = range } }
        local wide, chart = isWide(), nil
        if now.n == 0 then
            add(blocks, Block.text(first and first < self.since(2) and _("Nothing was recorded in this week.") or _("Nothing yet. Come back tomorrow.")))
        else
            local used, figure, unit = "–", "–", nil
            local basis = _("no full day yet")
            if now.used then
                used, basis = Text.number(now.used), _("full days only")
                figure, unit = Text.split(Text.duration(now.awake))
            end
            local heaviest = now[1]
            for __, d in ipairs(now) do
                if d.day and d.day.drop >= (heaviest.day and heaviest.day.drop or -1) then heaviest = d end
            end
            chart = { Block.columns(items, 200), Block.legend(legend) }
            if not wide then add(blocks, chart[1], chart[2]) end
            add(blocks, Block.cells({
                { caption = _("Used a day"), short = { caption = _("Per day") }, figure = used, unit = now.used and "%" or nil, detail = basis },
                { caption = _("In use a day"), short = { caption = _("In use") }, figure = figure, unit = unit },
                { caption = _("Most used"), figure = Text.percent(heaviest.day.drop):gsub("%%", ""), unit = "%",
                  detail = Text.day(heaviest.ts) },
            }, { size = "compact" }))
        end
        -- Show the group of four containing the selected week, even deep in history.
        local weeks, most = {}, 0
        local newest = back - back % VISIBLE_WEEKS
        for offset = newest + VISIBLE_WEEKS - 1, newest, -1 do
            local w = week(offset)
            if w.from then
                w.offset = offset
                weeks[#weeks + 1] = w
                most = math.max(most, w.used or 0)
            end
        end
        if older or newer then
            items = {}
            for i, w in ipairs(weeks) do
                local to = w.offset
                local opens = w.n > 0 and to ~= back
                items[i] = { label = Text.shortDate(w.from), short = os.date("%d", w.from),
                             empty = not w.used, current = to == back, opens = opens,
                             value = w.used and Text.percent(w.used) or nil,
                             parts = most > 0 and w.used and { { w.used / most, to == back and "awake" or "other" } } or nil,
                             tap = opens and go(to) or nil }
            end
            add(blocks, Block.band(_("Used a day, by week"), #weeks > 1 and _("Select a week") or nil), Block.columns(items, 130))
        end
        return { title = _("Day by day"), swipe_period = true, blocks = blocks, side = wide and chart or nil, back = older, forward = newer }
    end)
end

------------------------------------------------------------ sleeps

-- n: percent, or nil if it isn't known
local function usualCell(caption, n, detail)
    if not n then return { caption = caption, figure = "–", detail = _("too early to say") } end
    return { caption = caption, before = n < 1 and "<" or "≈", figure = string.format("%.0f", math.max(1, n)),
             unit = "%", detail = detail }
end

local function sleepVerdict(s)
    if s.unusual then return _("more than usual") end
    if s.usual then return _("normal") end
end

-- true for a sleep newer than the last unusual one that was opened
function Dashboard:unseen(s) return s and s.end_ts > (self.prefs.seen_sleep or 0) end

function Dashboard:sleepPage(s)
    -- a little of what came before and after, to see where the sleep is
    local from, to = s.start_ts - HOUR, math.min(os.time(), s.end_ts + HOUR)
    local timeline = Analysis.timeline(self.store, from, to)
    local procs, cause = Analysis.sleepProcesses(self.store, s)
    local details = s.unusual
    if s.unusual and self:unseen(s) then
        -- the first page needn't bring it up again
        self.prefs.seen_sleep = s.end_ts
        if self.main then self.main:changed() end
    end
    return open(function()
        local figure, unit = Text.split(Text.duration(s.secs))
        local blocks = { Block.cells({
            { caption = _("Lost"), figure = Text.lost(s.drop), unit = "%", mark = s.unusual,
              detail = sleepVerdict(s) },
            usualCell(_("Usual"), s.usual, _("in that time")),
            { caption = _("Asleep for"), figure = figure, unit = unit },
        }) }
        if s.unusual then
            add(blocks, Block.band(cause and _("Likely cause") or _("Cause unknown")),
                Block.text(cause == "wifi"
                    and _("Wi-Fi was busy while it slept. Turn it off before you put it down.")
                    or cause == "awake" and _("Something kept it from suspending. If it repeats, restart the device.")
                    or _("Once is no worry. If it repeats, restart the device."), { rule = true }))
        end
        add(blocks, Block.level{ timeline = timeline, from = from, to = to, strip = true }, stateLegend(timeline, true))
        if s.suspended then
            add(blocks, Block.row{ text = _("Suspended"), sub = s.kept_awake
                and T(_("The processor kept running for %1"), Text.duration(s.kept_awake)) or nil,
                mark = s.kept_awake and true or nil,
                value = T(_("%1 of the time"), Text.percent(math.min(100, 100 * s.suspended / s.asleep))) })
        end
        if procs and not details then
            add(blocks, Block.row{ text = _("Technical details"), tap = function(page)
                details = true
                page:rebuild()
            end })
        elseif procs then
            add(blocks, Block.band(_("Process"), _("CPU time per hour")))
            for i = 1, math.min(6, #procs) do
                local p = procs[i]
                local name = Text.processName(p.name)
                add(blocks, Block.row{ text = name or p.name, sub = name and p.name,
                    value = T(_("%1 s, usually %2 s"), Text.number(p.per_hour), Text.number(p.usual)) })
            end
            add(blocks, Block.text(_("CPU time shows which processes were busy. It cannot tell how much battery each used."),
                { face = "small" }))
        end
        return { title = Text.span(s.start_ts, s.end_ts), blocks = blocks }
    end)
end

function Dashboard:sleepsPage()
    local sleeps = Analysis.sleeps(self.store, self.since(YEAR))
    local last, unusual = sleeps[#sleeps], 0
    for __, s in ipairs(sleeps) do unusual = unusual + (s.unusual and 1 or 0) end
    local usual = Analysis.total(self.store, { filters = { mode = "sleep" }, since = self.since(60) })
    local only_unusual = false
    return self:tab("sleeps", function()
        local worst = not only_unusual and self.prefs.sleeps_worst
        Analysis.sortSleeps(sleeps, worst)
        local function sort(value)
            return function(page)
                only_unusual = value == "unusual"
                if not only_unusual then self.prefs.sleeps_worst = value end
                page:rebuild()
            end
        end
        local blocks = {}
        if last then
            local night = usual and usual.solid and usual.rate * 8
            local verdict = sleepVerdict(last)
            add(blocks, Block.cells{
                { caption = _("Last time"), figure = Text.lost(last.drop), unit = "%", mark = last.unusual,
                  detail = T(_("lost in %1"), Text.duration(last.secs)) .. (verdict and ", " .. verdict or ""),
                  tap = function() self:sleepPage(last) end },
                usualCell(_("In 8 hours"), night, _("lost on average")),
                { caption = _("More than usual"), short = { caption = _("Unusual") }, figure = tostring(unusual),
                  unit = #sleeps == 1 and _("of 1 time") or T(_("of %1 times"), #sleeps), tap = sort("unusual") },
            })
        end
        add(blocks, Block.segments{
            { text = _("Newest first"), selected = not only_unusual and not worst, tap = sort(false) },
            { text = _("Most lost"), selected = worst, tap = sort(true) },
            { text = _("Unusual"), selected = only_unusual, tap = sort("unusual") } })
        if not last then
            add(blocks, Block.text(_("Nothing yet: it has not slept for an hour or more.")))
        elseif only_unusual and unusual == 0 then
            add(blocks, Block.text(last.usual and _("No unusual sleeps in this period.")
                or _("At least five long sleeps are needed to establish your usual drain.")))
        else
            add(blocks, Block.band(only_unusual and _("Unusual sleeps") or _("Each time"), _("lost")))
        end
        for _, s in ipairs(sleeps) do
            if not only_unusual or s.unusual then
                add(blocks, Block.row{ mark = s.unusual, figure = Text.lost(s.drop), unit = "%", sub = "",
                    tap = function() self:sleepPage(s) end,
                    fill = function(r)
                        r.text = Text.span(s.start_ts, s.end_ts)
                        r.sub = Text.duration(s.secs) .. " · " .. Text.perHour(s.rate)
                            .. (s.kept_awake and " · " .. T(_("not suspended for %1"), Text.duration(s.kept_awake)) or "")
                    end })
            end
        end
        return { title = _("While asleep"), subtitle = self.periodLabel(YEAR), blocks = blocks }
    end)
end

------------------------------------------------------------ light and Wi-Fi

-- What light or Wi-Fi adds to an hour of reading, like for like: the answer, and
-- what it rests on or what to do about it. The bars are plain averages, so they
-- can differ from it.
local function answer(by, extra)
    local wifi = by == "wifi"
    local e = extra and extra[wifi and "wifi" or "light"]
    if not (e and e.enough) then
        return _("Too early to say"), wifi and _("It takes a few hours of reading with Wi-Fi on, and a few with it off.")
            or _("It takes a few hours of reading in bright light, and a few with it low or off.")
    end
    local what = wifi and _("Wi-Fi") or e.above == 0 and _("Having the light on") or T(_("Light above %1"), e.above .. "%")
    local basis = wifi and _("Compared at the same light.") or _("Compared with Wi-Fi the same.")
    if not e.matters then return T(_("%1 makes no clear difference"), what), basis end
    local tip = wifi and _("Turn it off when you don't need it.")
        or e.above == 0 and _("Turn the light off where you can.") or _("Dim the light where you can.")
    return T(_("%1 adds %2 an hour"), what, Text.about(e.extra)), basis .. " " .. tip
end

-- by: "brightness" or "wifi"; held: { key = value } when one of the other's bars was tapped
function Dashboard:costPage(by, held, scope)
    scope = scope or self.prefs
    local other = by == "wifi" and "brightness" or "wifi"
    if not held then
        scope.cause = by
        self.extra = self.extra or Analysis.extra(self.store, self.since(60)) -- once a visit
    end
    local function build()
        local filters = scope.all_use and { mode = "awake" } or Analysis.reading()
        for key, value in pairs(held or {}) do filters[key] = value end
        local days = self.prefs.cost_days or 30
        local groups, most = Analysis.group(self.store, { by = { by }, filters = filters, since = self.since(days) }), 0
        for __, g in ipairs(groups) do
            if g.solid then most = math.max(most, g.rate) end
        end
        local function set(key, value)
            return function(page)
                self.prefs[key] = value
                scope[key] = value
                if held then self.main:changed() end -- it goes by the same choices
                page:rebuild()
            end
        end
        local all_use = scope.all_use
        local blocks = {}
        if not held then
            add(blocks, Block.segments({
                { text = _("Light"), selected = by ~= "wifi", tap = by == "wifi" and function() self:costPage("brightness", nil, scope) end },
                { text = _("Wi-Fi"), selected = by == "wifi", tap = by ~= "wifi" and function() self:costPage("wifi", nil, scope) end },
            }))
            if self.extra[by == "wifi" and "wifi" or "light"] or #groups > 0 then
                local said, why = answer(by, self.extra)
                add(blocks, Block.band(by == "wifi" and _("What Wi-Fi adds") or _("What light adds"), _("while reading, last 60 days"), { short = _("last 60 days") }),
                    Block.statement{ { said, "row" }, { why } })
            end
        end
        local period = self.periodLabel(days):lower()
        local chart = { Block.band(_("Used per hour"), held and Text.with(other, held[other])
            or T(_("%1, %2"), all_use and _("all use") or _("while reading"), period), { short = not held and period or nil }) }
        local items, unsure = {}, false
        for i, g in ipairs(groups) do
            local name = g.names[1]
            unsure = unsure or not g.solid
            items[i] = {
                label = by == "wifi" and Text.cost(by, name) or Analysis.dash(name),
                short = by ~= "wifi" and (Analysis.dash(name):gsub("%%", "")) or nil,
                value = g.solid and Text.number(math.max(0, g.rate)) .. "%" or nil, empty = not g.solid,
                sub = Text.hours(g.secs),
                parts = g.solid and most > 0 and { { math.max(0, g.rate) / most, "awake" } } or nil,
                opens = not held or nil,
                tap = not held and function() self:costPage(other, { [by] = name }, scope) end or nil,
            }
        end
        local wide = isWide() and #groups > 0
        if not wide then add(blocks, chart[1]) end
        local function controls()
            add(blocks,
                Block.segments({ { text = _("While reading"), selected = not all_use, tap = all_use and set("all_use", false) },
                                 { text = _("Everything"), selected = all_use, tap = not all_use and set("all_use", true) } },
                               _("During"), true),
                self.periodButtons(days, function(value, page) set("cost_days", value)(page) end, 1, _("Period")))
        end
        if not held then controls() end
        if #groups == 0 then
            local first = Analysis.firstTime(self.store)
            add(blocks, Block.text((held or first and first < self.since(2)) and _("Nothing in this time.")
                or _("Nothing yet. Come back tomorrow.")))
        else
            local hint = _("Hours: how long it was measured.")
            if unsure then hint = hint .. " " .. _("A dashed line: too early to tell.") end
            chart[2] = Block.columns(items, 230)
            if not wide then add(blocks, chart[2]) end
            add(blocks, Block.text(hint, { face = "small" }))
        end
        if held then controls() end
        if not held and #groups > 0 then
            add(blocks, Block.row{ text = _("Light and Wi-Fi together"), tap = function()
                require("batterylog/advanced"):with(self):explore{ by1 = "brightness", by2 = "wifi", days = days, filters = filters }
            end })
        end
        return { title = held and (by == "wifi" and _("With and without Wi-Fi") or _("By light"))
                     or _("What uses battery"), blocks = blocks, side = wide and chart or nil }
    end
    return held and open(build) or not held and self:tab("causes", build)
end

------------------------------------------------------------ first page

-- This page looks the same every time: every part is always there, in its place
-- and at its size, and a figure that isn't known is a dash with the reason below.
-- Only the line under the battery has something else to say from time to time.
-- What is below a figure must fit on one line, or the rest would move.

-- What an hour of something uses, once there are ten minutes of it.
-- measured: what it was measured over, "from %1 of reading"
local function rateCell(caption, g, measured, tap)
    if not g or g.secs < 600 then
        return { caption = caption, tap = tap, figure = "–", detail = _("not measured yet") }
    end
    local low = g.rate < 0.05
    return { caption = caption, tap = tap, before = low and "<" or not g.solid and "≈" or nil,
             figure = low and "0.1" or string.format(g.rate < 9.95 and "%.1f" or "%.0f", g.rate),
             unit = _("% an hour"), short = { unit = "%/h", detail = T(_("over %1"), Text.hours(g.secs)) },
             detail = T(g.solid and measured or _("rough, from %1"), Text.hours(g.secs)) }
end

-- For Reading left: the last 14 days if they say enough, else 60.
function Dashboard:readingLeft()
    local reading = Analysis.total(self.store, { filters = Analysis.reading(), since = self.since(14) })
    if reading and reading.solid then return reading, 14 end
    return Analysis.total(self.store, { filters = Analysis.reading(), since = self.since(60) }), 60
end

-- Everything the first page says, worked out once per visit.
function Dashboard:answers()
    local store, now = self.store, self.now()
    local a = { level = now.batt, charging = now.charging == 1, first = Analysis.firstTime(store) }
    a.reading, a.reading_days = self:readingLeft()
    local usual = Analysis.total(store, { since = self.since(30) })
    a.usual = usual and usual.secs >= 2 * DAY and usual.drop >= 5 and usual.solid and usual or nil
    for __, s in ipairs(Analysis.sleeps(store, self.since(60))) do
        a.latest_sleep = s
        if s.long then a.sleep = s end
        if s.unusual and s.end_ts >= self.since(7) then a.bad_sleep = s end -- the newest
    end
    if self:unseen(a.bad_sleep) then a.cause = select(2, Analysis.sleepProcesses(store, a.bad_sleep)) end
    a.now = os.time()
    a.day = Analysis.timeline(store, a.now - DAY, a.now)
    a.day_used = Analysis.used(Analysis.totals(store, a.now - DAY, a.now))
    return a
end

-- The one line that changes: the most important thing to know now.
function Dashboard:newsRow(a, status, known)
    local function restart()
        self.setRecording(true)
        self:goTo("overview")
    end
    local function row(text, sub, tap, mark, button)
        return Block.row{ text = text, sub = sub, tap = tap, mark = mark, button = button }
    end
    if not status.enabled then
        return row(_("Recording is off"), _("What you use now is not recorded"), restart, true, _("Turn on"))
    end
    if status.error then
        local function explain()
            UIManager:show(InfoMessage:new{ text = T(status.stopped and _("Recording has stopped after an error:\n%1")
                or _("The last records could not be saved yet. They are kept and tried again.\n%1"), Text.error(status.error)) })
        end
        if status.stopped then
            return row(_("Recording has stopped"), Text.error(status.error), restart, true, _("Start again"))
        end
        return row(_("Can't save records right now"), _("They are kept and tried again"), explain, true)
    end
    local bad, last = a.bad_sleep, a.sleep
    -- until it has been looked at
    if self:unseen(bad) then
        return row(T(_("Lost %1 %2, usually %3"), Text.lost(bad.drop) .. "%", Text.when(bad.start_ts), Text.usual(bad.usual)),
            a.cause == "wifi" and _("Wi-Fi was busy, the likely cause")
                or a.cause == "awake" and _("It didn't suspend properly, the likely cause") or _("Cause unknown"),
            function() self:sleepPage(bad) end, true)
    end
    if not known then
        if a.first and a.first < self.since(7) then
            return row(_("Not enough reading lately"), _("The figures come back after an hour or two"))
        end
        return row(_("Getting started"), a.first and T(_("Recording since %1 %2. Read as usual."), Text.dayInline(a.first), Text.time(a.first))
            or _("Recording starts now. Read as usual."))
    end
    return row(last and last.unusual and _("Nothing new") or _("Nothing unusual"), last and T(_("Last time asleep: %1 lost in %2"), Text.lost(last.drop) .. "%", Text.duration(last.secs))
        or _("No long sleep recorded yet"), last and function() self:sleepPage(last) end)
end

function Dashboard:overviewPage()
    local a = self:answers()
    -- what is used per hour, over the period chosen; Reading left keeps its own
    local period, rates
    local function load()
        period = self.prefs.rate_days or 30
        rates = period == YEAR and self.year_rates
        if rates then return end
        local since = self.since(period)
        rates = { reading = Analysis.total(self.store, { filters = Analysis.reading(), since = since }),
                  asleep = Analysis.total(self.store, { filters = { mode = "sleep" }, since = since }) }
        -- slow to add up, and a few minutes more don't change it: once a visit
        if period == YEAR then self.year_rates = rates end
    end
    load()
    local function choosePeriod(page)
        self.choosePeriod(_("Used per hour"), period, function(value)
            self.prefs.rate_days = value
            load()
            page:rebuild()
        end)
    end
    return self:tab("overview", function(_page, compact)
        local size = compact == 2 and "compact" or compact == 1 and "figure" or "huge"
        local reading = a.reading and a.reading.solid and a.reading.rate > 0 and a.reading or nil
        local left = { caption = _("Reading left"), figure = "–", detail = _("needs more reading") }
        if reading and a.level then
            left.note, left.short = T(_("%1-day avg"), a.reading_days), { note = T(_("%1d"), a.reading_days), caption = _("Time left") }
            local hours = a.level / reading.rate
            left.before, left.figure = hours < 1 and "<" or "≈", Text.roughly(hours)
            left.unit, left.detail = hours < 1.5 and _("hour") or _("hours"), _("days not known yet")
            if a.usual then
                local days = a.level / a.usual.rate / 24
                left.short.detail = days < 1.5 and _("or about a day") or T(_("or about %1 days"), Text.roughly(days))
                left.detail = days < 1.5 and _("about a day at your usual pace")
                    or T(_("about %1 days at your usual pace"), Text.roughly(days))
            end
        end
        local blocks = {
            Block.cells({
                { caption = _("Battery"), note = a.charging and _("Charging") or nil, figure = tostring(a.level or "?"),
                  unit = "%", level = a.level },
                left,
            }, { size = size }),
            self:newsRow(a, self.status(), reading),
            Block.band(_("Used per hour"), self.periodLabel(period), { tap = choosePeriod, list = true }),
            Block.cells({
                rateCell(_("Reading"), rates.reading, _("from %1 of reading"), function()
                    self:costPage(self.prefs.cause or "brightness", nil, { all_use = false })
                end),
                rateCell(_("Asleep"), rates.asleep, _("from %1 asleep"), function() self:goTo("sleeps") end),
            }, { size = size }),
        }
        local function level()
            self:levelPage(1)
        end
        local chart = {
            Block.band(_("Last 24 hours"), T(_("used %1"), a.day_used and Text.percent(a.day_used) or "–"), { tap = level }),
            Block.level{ timeline = a.day, from = a.now - DAY, to = a.now, min = compact == 2 and 80 or 150, now = true, strip = true, tap = level },
            stateLegend(a.day, true, true),
        }
        local side = isWide() and chart or nil
        if not side then add(blocks, unpack(chart)) end
        return { title = _("Battery log"), blocks = blocks, side = side, fit = true,
                 menu = function() require("batterylog/diagnostics").menu(self, a, period, rates.reading) end }
    end)
end

-- opts: store, prefs (a table that is kept), export_dir, device_name, now() ->
--  the current reading, status() -> { enabled, error, stopped, plugins_unsupported }, setRecording(on),
--  setProcesses(on), setPlugins(on), stopRecording(done) (asks first), setting(key) -> its value
--  or default, removeTitles(), openLog(archived) (starts again, with or without compressed records)
function Dashboard:show(opts)
    if self.store and self.store ~= opts.store then
        self.store:close()
        self:forget()
    end
    self.callbacks = {}
    for key, value in pairs(opts) do
        self[key] = value
        if type(value) == "function" then self.callbacks[key] = true end
    end
    -- 0 was "All time" before 0.4
    local prefs = self.prefs
    Draw.setLarge(prefs.large_text)
    if prefs.level_days == 0 then prefs.level_days = YEAR end
    if prefs.cost_days == 0 then prefs.cost_days = YEAR end
    if prefs.explore and prefs.explore.days == 0 then prefs.explore.days = YEAR end
    return self:overviewPage()
end

return Dashboard

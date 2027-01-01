-- The Settings and Records pages, and choosing which records to compress or
-- delete. What also has to work without the pages is in main.lua's menu.

local Dashboard = require("batterylog/dashboard")
local Draw = require("batterylog/draw")
local History = require("batterylog/history")
local Pages = require("batterylog/page")
local Screen = require("device").screen
local Text = require("batterylog/text")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template
local Block, ask, say = Pages.Block, Pages.ask, Pages.say

local Data = {}

local function records(n) return n == 1 and _("1 record") or T(_("%1 records"), Text.count(n)) end

-- to is the midnight after the last day; from 0 is "however long ago"
local function days(from, to)
    if from == 0 then return T(_("Before %1"), Text.fullDate(to)) end
    local first, last = Text.fullDate(from), Text.fullDate(to - 1)
    if first == last then return first end
    if os.date("%Y", from) == os.date("%Y", to - 1) then first = Text.shortDate(from) end
    return first .. " – " .. last
end

------------------------------------------------------------ choosing dates

-- A calendar of days, from the day of first to that of last. Its month opens a
-- list of months, with the years to page through. on_pick(from, to, more, page)
-- is called at each choice; more: another day would make it a longer range.
local function newCalendar(first, last, on_pick)
    local month = Text.monthStart(last)
    local year -- the January of the year whose months are listed, or nil
    local from, to
    local anchor -- the first day chosen, until there is a last one: also in another month
    local Calendar = {}

    function Calendar.set(new_from, new_to)
        from, to, anchor = new_from, new_to, nil
        month, year = math.max(Text.monthStart(first), Text.monthStart(math.min(to - 1, last))), nil
    end

    local function pick(day, page)
        local start = anchor or day
        anchor = not anchor and day or nil
        from, to = math.min(start, day), Text.dayStart(math.max(start, day), 1)
        on_pick(from, to, anchor ~= nil, page)
    end

    local function dayRows()
        local lead = (tonumber(os.date("%w", month)) + 6) % 7 -- days before the 1st, from Monday
        local ends = from and { [Text.dayStart(from)] = true, [Text.dayStart(to - 1)] = true } or {}
        local rows, head = {}, {}
        for i = 0, 41 do -- always six weeks, so that nothing moves from month to month
            local day = Text.dayStart(month, i - lead)
            local cell = {}
            if Text.monthStart(day) == month then
                cell = { text = tostring(os.date("*t", day).day), chosen = ends[day],
                         shaded = from and day >= from and day < to,
                         tap = day >= first and day <= last and function(page) pick(day, page) end or nil }
            end
            local week = math.floor(i / 7) + 1
            rows[week] = rows[week] or {}
            rows[week][i % 7 + 1] = cell
            if i < 7 then head[i + 1] = os.date("%a", day) end
        end
        return rows, head
    end

    local function monthRows()
        local rows = {}
        for i = 0, 11 do
            local start = Text.monthStart(year, i)
            local row = math.floor(i / 3) + 1
            rows[row] = rows[row] or {}
            rows[row][i % 3 + 1] = { text = os.date("%B", start), chosen = start == month,
                tap = Text.monthStart(start, 1) > first and start <= last and function(page)
                    month, year = start, nil
                    page:rebuild(true)
                end or nil }
        end
        return rows
    end

    --- Its blocks, and what goes a month back and forward (a year, in the list of months).
    function Calendar.blocks()
        local shown, by = year or month, year and 12 or 1
        local function step(months)
            return function(page)
                local start = Text.monthStart(shown, months)
                if year then year = start else month = start end
                page:rebuild(true)
            end
        end
        local prev = shown > first and step(-by) or nil
        local next_one = Text.monthStart(shown, by) <= last and step(by) or nil
        local pager = Block.pager{ prev = prev, next = next_one, open = year ~= nil,
            text = os.date(year and "%Y" or "%B %Y", shown), list = function(page)
                year = not year and Text.monthStart(month, 1 - os.date("*t", month).month) or nil
                page:rebuild(true)
            end }
        local grid
        if year then grid = Block.grid(monthRows()) else grid = Block.grid(dayRows()) end
        return { pager, grid }, prev, next_one
    end
    return Calendar
end

-- action: "compress" or "delete". done() is called when it has been carried out.
local function chooseRecords(store, action, done)
    local compress = action == "compress"
    local sum = History.summary(store)
    local today = Text.dayStart(os.time())
    local first = compress and sum.from or math.min(sum.from or math.huge, sum.archived_from or math.huge)
    -- a clock that was wrong for a while may have left records after today
    local last = math.max(today, sum.to or 0, not compress and sum.archived_to or 0)
    local from, to, more, older
    local count = 0

    local function set(new_from, new_to, extendable, days_old, page)
        count = History.count(store, action, new_from, new_to)
        from, to, more, older = new_from, new_to, extendable, days_old
        page:rebuild(true)
    end
    local calendar = newCalendar(Text.dayStart(first), Text.dayStart(last), function(new_from, new_to, extendable, page)
        set(new_from, new_to, extendable, nil, page)
    end)

    local function carryOut(page)
        ask(days(from, to) .. "\n" .. records(count) .. "\n\n" .. (compress
                and _("Compress these records? They will be hidden from charts, statistics and CSV exports unless you choose Open with compressed records.")
                or _("Permanently delete these records, including compressed ones? This cannot be undone. Existing CSV files stay unchanged."))
                .. "\n\n" .. _("This may take a while for a large log."),
            compress and _("Compress") or _("Delete records"), function()
                local n = History.maintain(store, action, from, to)
                page:onClose()
                done()
                say(T(compress and _("Compressed %1.") or _("Deleted %1."), records(n)))
            end)
    end

    return Dashboard.open(function()
        local ages = {}
        for i, n in ipairs({ 30, 90, 180, 365 }) do
            ages[i] = { text = n == 365 and _("1 year") or T(_("%1 days"), n), selected = older == n, tap = function(page)
                local before = Text.dayStart(today, -n)
                calendar.set(0, before)
                set(0, before, false, n, page)
            end }
        end
        local dates, back, forward = calendar.blocks()
        local blocks = { Block.segments(ages, _("Older than")) }
        local wide = Screen:getWidth() > Screen:getHeight()
        for __, b in ipairs(wide and {} or dates) do blocks[#blocks + 1] = b end
        blocks[#blocks + 1] = Block.statement{
            { from and days(from, to) or _("No dates selected"), "row" },
            { not from and _("Select the first day, then the last.")
                or more and T(_("%1. Select another day for a longer range."), records(count)) or records(count) },
        }
        blocks[#blocks + 1] = Block.segments{
            { text = _("Cancel"), tap = function(page) page:onClose() end },
            { text = compress and _("Compress") or _("Delete"), selected = count > 0, tap = count > 0 and carryOut or nil },
        }
        return { title = compress and _("Compress records") or _("Delete records"), blocks = blocks,
                 side = wide and dates or nil, swipe_period = true, back = back, forward = forward }
    end)
end

------------------------------------------------------------ settings

function Data.settings(dashboard)
    local prefs, setting = dashboard.prefs, dashboard.setting
    return Dashboard.open(function()
        local function switch(text, sub, on, change)
            return Block.row{ text = text, sub = sub, switch = on, tap = function(page)
                change(not on, function() page:rebuild(true) end)
            end }
        end
        local intervals = {}
        for i, secs in ipairs({ 60, 120, 300, 600 }) do
            intervals[i] = { text = T(_("%1 min"), secs / 60), selected = setting("interval") == secs, tap = function(page)
                prefs.interval = secs
                page:rebuild(true)
            end }
        end
        return { title = _("Settings"), blocks = {
            switch(_("Large text"), nil, setting("large_text"), function(on, done)
                Draw.setLarge(on)
                prefs.large_text = on
                done()
            end),
            Block.band(_("Recording")),
            switch(_("Keep recording"), _("Turn it off and you keep what is already recorded."), dashboard.status().enabled,
                function(on, done)
                    if not on then return dashboard.stopRecording(done) end
                    dashboard.setRecording(true)
                    done()
                end),
            Block.segments(intervals, _("Check every"), nil, true),
            switch(_("Background processes"), _("Helps explain bad nights. Uses extra CPU time."), setting("processes"),
                function(on, done)
                    dashboard.setProcesses(on)
                    done()
                end),
            Block.band(_("Privacy")),
            switch(_("Book titles"), _("Compare books in Explore. Off keeps past titles."), setting("record_titles"),
                function(on, done)
                    prefs.record_titles = on
                    done()
                end),
            Block.row{ text = _("Remove recorded book titles"), tap = function()
                ask(_("Remove all book titles from the log, also from compressed records? This cannot be undone. Damaged copies and exported files stay unchanged."),
                    _("Remove titles"), function()
                        dashboard.removeTitles()
                        say(_("Book titles removed from the log."))
                    end)
            end },
        } }
    end)
end

------------------------------------------------------------ records

-- The page for the temporary copy that Open with compressed records shows.
local function archivedBlocks(reopen)
    return {
        Block.text(_("You are looking at a temporary copy that includes compressed records. To manage them, return to the ordinary view."), { rule = true }),
        Block.row{ text = _("Return to the ordinary view"), tap = reopen(false) },
    }
end

function Data.records(dashboard)
    local store, openLog = dashboard.store, dashboard.openLog
    local function reopen(archived)
        return function(page)
            page:onClose()
            openLog(archived)
        end
    end
    local function manage(action)
        return function(page)
            chooseRecords(store, action, function()
                dashboard:forget()
                page:rebuild(true)
            end)
        end
    end
    return Dashboard.open(function()
        if store.archived then return { title = _("Records"), blocks = archivedBlocks(reopen) } end
        local sum = History.summary(store)
        local size, unit = Text.split(Text.size(sum.bytes))
        local cells = { { caption = _("Records"), figure = Text.count(sum.count),
                          detail = sum.from and T(_("since %1"), Text.fullDate(sum.from)) or nil } }
        if sum.archived > 0 then
            cells[2] = { caption = _("Compressed"), figure = Text.count(sum.archived), detail = T(_("up to %1"), Text.fullDate(sum.archived_to)) }
        end
        cells[#cells + 1] = { caption = _("On disk"), figure = size, unit = unit }
        local blocks = { Block.cells(cells, { size = "compact", last = true }) }
        local function add(b) blocks[#blocks + 1] = b end
        if sum.archived > 0 then
            local from, to = math.min(sum.from or math.huge, sum.archived_from), math.max(sum.to or 0, sum.archived_to)
            local parts = {}
            for i, part in ipairs(History.spans(store, from, to)) do parts[i] = { part[1], part[2] and "compressed" or "charted" } end
            add(Block.band(_("In the log")))
            add(Block.bar{ label = Text.fullDate(from), note = Text.fullDate(to), parts = parts })
            add(Block.legend{ { style = "compressed", label = _("Compressed: kept, not in charts") }, { style = "charted", label = _("In charts and exports") } })
        end
        if sum.count + sum.archived > 0 then add(Block.band(_("Manage"))) end
        if sum.count > 0 then
            add(Block.row{ text = _("Compress records"), sub = _("Keeps them, but out of charts and exports"), tap = manage("compress") })
        end
        if sum.count + sum.archived > 0 then
            add(Block.row{ text = _("Delete records"), sub = _("Gone for good"), tap = manage("delete") })
        end
        if sum.archived > 0 then
            add(Block.row{ text = _("Open with compressed records"), sub = _("A temporary copy with everything in it"), tap = reopen(true) })
        end
        return { title = _("Records"), blocks = blocks }
    end)
end

return Data

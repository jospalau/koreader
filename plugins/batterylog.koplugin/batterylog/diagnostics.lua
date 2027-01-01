-- Shortcuts from Overview. Only load the longer histories on request.
local Analysis = require("batterylog/analysis")
local Block = require("batterylog/page").Block
local Dashboard = require("batterylog/dashboard")
local Text = require("batterylog/text")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Diagnostics = {}
local DAY = 86400

-- reading: the drain over those days, if the page before has it already
function Diagnostics.measurements(store, a, days, reading)
    local since = a.now - days * DAY
    local coverage = Analysis.coverage(store, since, a.now)
    local blocks = {}
    local function add(block) blocks[#blocks + 1] = block end
    local function rate(g)
        return g and Text.exact(g) or _("No reading recorded")
    end
    local waiting = coverage.known == 0 and not a.reading
    if waiting then
        add(Block.band(_("Reading left")))
        add(Block.statement{
            { _("Waiting for the first readings"), "row" },
            { _("The estimate uses up to 60 days of reading history.") },
        })
    else
        local count = 0
        for _, s in ipairs(Analysis.sleeps(store, since)) do
            if s.start_ts >= since and s.end_ts <= a.now then count = count + 1 end
        end
        reading = reading or Analysis.total(store, { filters = Analysis.reading(), since = since, till = a.now })
        add(Block.band(_("Reading left"), T(_("Last %1 days"), a.reading_days)))
        add(Block.row{ text = a.reading and a.reading.solid and a.reading.rate > 0 and _("Based on reading drain")
                            or _("Too early to estimate"), sub = rate(a.reading) })
        add(Block.band(_("Observations"), Dashboard.periodLabel(days)))
        add(Block.row{ text = _("Reading drain"), sub = rate(reading) })
        add(Block.row{ text = _("Sleeps of at least an hour"), right = tostring(count) })
    end
    add(Block.band(_("Recording coverage"), Dashboard.periodLabel(days)))
    add(Block.row{ text = _("Recorded"), right = Text.duration(coverage.known) })
    if coverage.gaps > 0 then
        add(Block.row{ text = _("Gaps after recording began"), right = Text.duration(coverage.gaps) })
    end
    if coverage.before > 0 then
        add(Block.row{ text = _("Before recording began"), right = Text.duration(coverage.before) })
    end
    local total = coverage.gauge + coverage.percent
    if total > 0 then
        local share = coverage.gauge / total
        local pct = math.floor(100 * share + 0.5)
        add(Block.band(_("Drain source"), _("Time off charge")))
        add(Block.bar{ label = _("Fuel gauge"), note = _("Battery percentage"),
            parts = { { share, "awake" }, { 1 - share, "sleep" } } })
        add(Block.legend{
            { style = "awake", label = T(_("%1 fuel gauge"), Text.percent(pct)) },
            { style = "sleep", label = T(_("%1 percentage"), Text.percent(100 - pct)) },
        })
    else
        add(Block.band(_("Drain source")))
        add(Block.text(_("The first measured drop will show whether the device reports a fuel gauge or battery percentage.")))
    end
    if not waiting then add(Block.text(_("± shows the estimated error in the hourly rate."), { face = "small" })) end
    return Dashboard.open(function() return { title = _("Measurements"), blocks = blocks } end)
end

local PERIOD = 30 * DAY

local function trendPoints(store, now)
    local points, latest = {}, nil
    for i = 1, 6 do
        local finish = now - (6 - i) * PERIOD
        latest = Analysis.total(store, { since = finish - PERIOD, till = finish, filters = Analysis.reading() })
        local rate = latest and latest.solid and latest.rate
        points[i] = { finish = finish, rate = rate, value = rate and string.format("%.2f", rate) }
    end
    return { points = points, latest = latest }
end

local function trendBlocks(trend, now, older, newer)
    local points, latest = trend.points, trend.latest
    local blocks = {
        Block.band(_("Battery used per reading hour"), _("Period ending")),
        Block.trend(points),
        Block.band(newer and _("Final 30 days shown") or _("Latest 30 days"), Text.shortDate(now - PERIOD) .. " – " .. Text.shortDate(now)),
    }
    if older or newer then
        table.insert(blocks, 1, Block.pager{ prev = older, next = newer,
            text = Text.month(now - 6 * PERIOD) .. " – " .. Text.month(now) })
    end
    if latest and latest.solid then
        blocks[#blocks + 1] = Block.cells{
            { caption = _("Reading drain"), figure = string.format("%.2f", latest.rate), unit = _("%/h"),
              detail = string.format("± %.2f %%/h", latest.err) },
            { caption = _("Observed"), figure = Text.hours(latest.secs), detail = _("Reading time") },
        }
    elseif newer then
        blocks[#blocks + 1] = Block.text(_("Too little reading to compare"))
    else
        blocks[#blocks + 1] = Block.text(_("Read as usual. Your rate will appear here once there is enough reading to measure it reliably."))
    end
    blocks[#blocks + 1] = Block.text(_("Each point covers up to 30 days. Light, Wi-Fi and reading habits can change the rate."), { face = "small" })
    return blocks
end

function Diagnostics.trend(store)
    local now, first = os.time(), Analysis.firstTime(store)
    local past = now - 6 * PERIOD
    local finish, trends = now, {}
    local function move(page)
        finish = finish == now and past or now
        page:rebuild()
    end
    return Dashboard.open(function()
        trends[finish] = trends[finish] or trendPoints(store, finish)
        local older = finish == now and first and first < past and move or nil
        local newer = finish == past and move or nil
        return { title = _("Reading drain"), subtitle = _("30-day periods"), back = older, forward = newer,
                 blocks = trendBlocks(trends[finish], finish, older, newer) }
    end)
end

function Diagnostics.menu(dashboard, a, days, reading)
    dashboard.list(_("Battery diagnostics"), {
        { text = _("Last sleep"), tap = function()
            if a.latest_sleep then dashboard:sleepPage(a.latest_sleep) else dashboard:sleepsPage() end
        end },
        { text = _("Reading left and measurements"), tap = function() Diagnostics.measurements(dashboard.store, a, days, reading) end },
        { text = _("Frontlight while reading"), tap = function() dashboard:costPage("brightness", nil, { all_use = false }) end },
        { text = _("Wi-Fi while reading"), tap = function() dashboard:costPage("wifi", nil, { all_use = false }) end },
        { text = _("Reading drain over time"), tap = function() Diagnostics.trend(dashboard.store) end },
        { text = _("Last 7 days vs previous 7"), tap = function()
            require("batterylog/advanced"):compare(dashboard.store)
        end },
    })
end

return Diagnostics

-- How numbers, times and names are put into words.

local Analysis = require("batterylog/analysis")
local datetime = require("datetime")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Text = {}

local process_names = {
    ["reader.lua"] = _("KOReader"),
    wpa_supplicant = _("Wi-Fi service"),
    kworker = _("Kernel worker"),
    powerd = _("Power management"),
    syslogd = _("System logging"),
}

function Text.processName(name) return process_names[name] end

-- one decimal below 10, none above, and no ".0"
local function number(n)
    local s = string.format(math.abs(n) < 9.95 and "%.1f" or "%.0f", n)
    s = s:gsub("%.0$", "")
    return s == "-0" and "0" or s
end
Text.number = number

--- "18,240"
function Text.count(n)
    local s = string.format("%.0f", n)
    return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

function Text.percent(n) return string.format("%.0f%%", math.max(0, n)) end

--- What a sleep lost, for a figure: "3", or "<1"
function Text.lost(n) return n < 0.5 and "<1" or string.format("%.0f", n) end

--- For forecasts: no more digits than they deserve.
function Text.roughly(n)
    if n >= 20 then return string.format("%.0f", math.floor(n / 5 + 0.5) * 5) end
    return string.format("%.0f", math.max(1, n))
end

--- What went wrong, without where in the code: that's in crash.log.
function Text.error(err)
    return (tostring(err):match("^[^\n]*"):gsub("%S+%.lua:%d+: ", ""))
end

--- For the first page: "4%", "less than 1%"
function Text.about(n)
    return n < 0.95 and _("less than 1%") or T(_("about %1"), string.format("%.0f%%", n))
end

--- What a sleep usually costs, for "usually 1%"
function Text.usual(n) return n < 0.95 and _("less than 1%") or Text.percent(n) end

--- Time that was added up, never in days: "2 days" would sound like the last two.
function Text.hours(secs)
    if secs >= 3600 then return T(_("%1 h"), number(secs / 3600)) end
    return T(_("%1 min"), math.floor(secs / 60 + 0.5))
end

function Text.duration(secs)
    if secs >= 48 * 3600 then return T(_("%1 days"), number(secs / 86400)) end
    return Text.hours(secs)
end

--- "3.1 h" as "3.1", "h"
function Text.split(text)
    local figure, unit = text:match("^(%S+)%s+(.+)$")
    return figure or text, unit
end

--- "4.2% an hour"
function Text.perHour(rate)
    if rate < 0.05 then return _("almost nothing") end
    return T(_("%1 an hour"), number(rate) .. "%")
end

--- "4.21 ± 0.3 %/h, over 18 h", for the Advanced pages
function Text.exact(g)
    if g.secs < 3600 and g.err > 2 then return T(_("too little data, over %1"), Text.duration(g.secs)) end
    local err = g.err < 0.005 and "< 0.01" or string.format(g.err >= 9.95 and "%.0f" or g.err >= 0.1 and "%.1f" or "%.2f", g.err)
    return T(_("%1, over %2"), string.format("%.2f ± %s %%/h", g.rate, err), Text.duration(g.secs))
end

function Text.time(ts)
    return datetime.secondsToHour(ts, G_reader_settings:isTrue("twelve_hour_clock"))
end

function Text.date(ts) return (os.date("%a %d %b", ts):gsub(" 0", " ")) end

--- "3 Dec"
function Text.shortDate(ts) return (os.date("%d %b", ts):gsub("^0", "")) end

--- "3 Dec 2026"
function Text.fullDate(ts) return Text.shortDate(ts) .. os.date(" %Y", ts) end

--- "Mon 3 Aug – Tue 4 Aug", with the year if that could be taken for a recent
-- date. first: how to write the days, else as in Text.date
function Text.dates(from, to, first)
    local write = first or Text.date
    return write(from) .. " – " .. (os.time() - to > 300 * 86400 and Text.fullDate or write)(to)
end

function Text.month(ts) return os.date("%b %Y", ts) end

local function dayStart(ts, add)
    local d = os.date("*t", ts)
    return os.time{ year = d.year, month = d.month, day = d.day + (add or 0), hour = 0 }
end
Text.dayStart = dayStart

--- The first midnight of a month; add: this many months later
function Text.monthStart(ts, add)
    local d = os.date("*t", ts)
    return os.time{ year = d.year, month = d.month + (add or 0), day = 1, hour = 0 }
end

--- "45 KB", "3.2 MB"
function Text.size(bytes)
    if bytes < 1024 * 1024 then return T(_("%1 KB"), math.ceil(bytes / 1024)) end
    return T(_("%1 MB"), number(bytes / 1024 / 1024))
end

--- Today, Yesterday, or the date.
function Text.day(ts)
    local day, now = dayStart(ts), os.time()
    if day == dayStart(now) then return _("Today") end
    if day == dayStart(now, -1) then return _("Yesterday") end
    return Text.date(ts)
end

--- The same within a sentence: "yesterday", but "Sun 27 Dec"
function Text.dayInline(ts)
    local day = Text.day(ts)
    return day:find("%d") and day or day:lower()
end

--- When a sleep in the past week was: "last night", "on Tuesday night", "today"
function Text.when(ts)
    local hour = tonumber(os.date("%H", ts))
    local night = hour >= 20 or hour < 4
    if night then ts = ts - 4 * 3600 end -- after midnight it's still that night
    local day, now = dayStart(ts), os.time()
    if day == dayStart(now) then return _("today") end
    if day == dayStart(now, -1) then return night and _("last night") or _("yesterday") end
    return T(night and _("on %1 night") or _("on %1"), os.date("%A", ts))
end

--- "Sat 26 Dec, 23:10 – 07:40"
function Text.span(from, to) return Text.day(from) .. ", " .. Text.time(from) .. " – " .. Text.time(to) end

--- "Light 40%, Wi-Fi off"
function Text.setting(r)
    local light = not r.fl_pct and "" or r.fl_pct == 0 and _("Light off") or T(_("Light %1"), r.fl_pct .. "%")
    local wifi = not r.wifi and "" or r.wifi == 0 and _("Wi-Fi off") or _("Wi-Fi on")
    return light .. ((light ~= "" and wifi ~= "") and ", " or "") .. wifi
end

-- outside Advanced, which has its own names for these
local STATES = { awake = _("In use"), sleep = _("Asleep"), charging = _("Charging"), closed = _("Outside KOReader"),
                 off = _("Recording was off"), unknown = _("Not known") }
function Text.state(state) return STATES[state] or state end
--- The same within a sentence: "asleep", "outside KOReader"
function Text.inline(state) return (Text.state(state):gsub("^%u", string.lower)) end

--- What a stretch used, and how fast if that can be said.
function Text.used(s)
    if s.state == "charging" then return T(_("%1 to %2"), s.batt_start .. "%", s.batt_end .. "%") end
    if s.drop < 0.5 then return _("used less than 1%") end
    return T(_("used %1"), Text.percent(s.drop))
end

--- A light or Wi-Fi group, outside Advanced.
function Text.cost(by, name)
    if by == "wifi" and name == "connected" then return _("Wi-Fi on") end
    return Analysis.valueName(by, name)
end

--- "With the light at 1–10%"
function Text.with(by, name)
    if name == "?" then return Analysis.valueName(by, name) end
    if by == "wifi" then return T(_("With %1"), Text.cost(by, name)) end
    if name == "off" then return _("With the light off") end
    return T(_("With the light at %1"), (name:gsub("-", "–")))
end

--- Names of the held values: "Awake, Wi-Fi off"
function Text.held(filters)
    local list = {}
    for __, d in ipairs(Analysis.DIMENSIONS) do
        if filters[d.key] then list[#list + 1] = Analysis.valueName(d.key, filters[d.key]) end
    end
    return table.concat(list, ", ")
end

return Text

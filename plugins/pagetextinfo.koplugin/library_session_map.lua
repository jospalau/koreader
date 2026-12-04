--[[
Library session map
The reading sessions of all the books (table wpm_stat_data of statistics.sqlite3), for the file manager.
It is the library-wide companion of session_book_map.lua (which is about the book open in the reader).

Seven views. Swipe left / right: next / previous view. The menu icon at the top left also goes to the
next one: books -> calendar -> sessions -> months -> speed -> hours -> fonts.

Books
- One entry per book, the most recently read first: title, how far you got (furthest reference page),
  author, last read, sessions, time and wpm. Tap on a book: its session map (session_book_map.lua,
  closing it comes back here) when it has sessions with reference pages, else a details card.
  Long press on a book: its details card (progress, sessions, time, pages, speed per session...).

Calendar
- Six month calendars (the last six months), each day shaded by the time read that day (under 15 min,
  under 30 min, under 1 h, 1 h or more), with the time read in each month: rounded day squares, days
  still to come as an outline, today with a dark ring.
- Tiles: days read and time read in the six months, current and longest streak, best day. Swipe up: the six months before (after the oldest,
  back to the most recent).
- Long press on the calendar: the reading heatmap (top_reading_sessions) in a window over the calendar: one grid per
  year (4 at a time, newest first), weeks as columns, a month name over the column where it starts. A tap on a month
  (a square or its name) closes it and leaves the calendar on the screen of six months that has that month, with
  everything working as before. Two fingers left / right (or a swipe left / right): older / newer years. A tap outside
  the window, a swipe up or down or Back closes it.
- Tap on a day with reading (in the six months or in the month window): the day as in the Today view of the
  reading-stats window (top_reading_sessions): total of the day and books, when it started and stopped, longest reading, best
  hour, a chart by hour split by book and the books of the day, in a window over the calendar. Two fingers left / right
  (or a swipe left / right): previous / next day. A tap on the window switches between this look and the same
  day by hour (one row per hour with reading). A tap outside the window, a swipe up or down or Back closes it.
- Tap on a month (its title or any square that is not a day read): that month in a window over the calendar, the
  "Reading Days" month view of the reading-stats window (rounded day squares with their number, weekday letters, legend,
  total and days read). Two fingers left / right (or a swipe left / right): previous / next month. A tap on a day
  read opens its sessions (above). A tap outside the window or a swipe down closes it.

Sessions
- Every session of every book, the most recent first: date, book, pages, duration, wpm bar and wpm.
  A thin line between days. Swipe up: next screen (after the last, the first).

Months
- One bar per month: time read (height) and wpm (tone, dark = faster), with the hours below.
  Swipe up: earlier months.

Speed
- One bar per week: the wpm of that week (weeks with less than 10 minutes are left out), with the
  average as a dashed line. Swipe up: earlier weeks.

Hours
- One bar per hour of the day: time read at that hour in all the books, tone = wpm.

Fonts
- One row per font, the fastest first: wpm bar, time, pages, sessions, books and legibility.

In every view: swipe up or two fingers left = next page of the view, two fingers right = previous page. One finger
left / right at the very bottom of the screen does the same as two fingers, when the view has more than one page.
Swipe down, any multiswipe or the close button: close. Taps never change the view.

Under each chart (months, speed, hours, fonts): the main finding in bold, a few points of analysis (against
the last month or weeks, the trend over time, the parts of the day, how far a figure can be trusted...) and, in
grey, how to read the chart.

Usage: copy this file to the pagetextinfo plugin folder and add to main.lua, next to the other modules:
    require("library_session_map")(PageTextInfo)
Then the file manager calls self.pagetextinfo:onShowLibrarySessionMap() (two fingers down).
]]

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local SQ3 = require("lua-ljsqlite3/init")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local Screen = Device.screen

-- ===== Helpers =====

local function shortDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%dh%02d", h, m)
    end
    return string.format("%d min", m)
end

local function longDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%d h %02d min", h, m)
    end
    return string.format("%d min", m)
end

-- A one finger swipe that starts in this bottom part of the screen turns the screens, like two fingers do
local BOTTOM_SWIPE_RATIO = 1 / 12

-- +1 (next screen, swipe left) or -1 (previous, swipe right) for a horizontal swipe that starts at the bottom, nil
-- for any other
local function bottomSwipeDir(ges)
    local limit = math.floor(Device.screen:getHeight() * (1 - BOTTOM_SWIPE_RATIO))
    if not (ges and ges.pos and ges.pos.y >= limit) then return nil end
    local d = ges.direction or ""
    -- a slightly slanted swipe ("northwest", "southeast"...) counts as left / right
    if d:find("west") then return 1 end
    if d:find("east") then return -1 end
end

local function paintText(bb, str, face, x, y, max_width)
    local w = TextWidget:new{ text = str, face = face, padding = 0, max_width = max_width }
    w:paintTo(bb, x, y)
    local width = w:getWidth()
    w:free()
    return width
end

local function textWidth(str, face)
    local w = TextWidget:new{ text = str, face = face, padding = 0 }
    local width = w:getWidth()
    w:free()
    return width
end

-- wpm of a group of sessions: words / reading time when saved, else the average wpm weighted by duration
local function newAcc()
    return { secs = 0, words = 0, read_secs = 0, wpm_dur = 0, dur = 0, pages = 0, sessions = 0 }
end

local function accAdd(acc, s, fraction)
    fraction = fraction or 1
    acc.secs = acc.secs + s.duration * fraction
    if s.words and s.read_secs and s.read_secs > 0 then
        acc.words = acc.words + s.words * fraction
        acc.read_secs = acc.read_secs + s.read_secs * fraction
    end
    if s.wpm > 0 then
        acc.wpm_dur = acc.wpm_dur + s.wpm * s.duration * fraction
        acc.dur = acc.dur + s.duration * fraction
    end
end

local function accWpm(acc)
    if acc.read_secs > 0 and acc.words > 0 then
        return math.floor(acc.words / (acc.read_secs / 60))
    elseif acc.dur > 0 then
        return math.floor(acc.wpm_dur / acc.dur)
    end
    return 0
end

-- ===== Notes: the text under the charts =====
-- A list of { kind, text }: "head" (bold, the main finding), "line" (a point, with a small square before it)
-- or "muted" (how to read the chart, in grey). Long lines wrap. buildNotes() measures them (so the chart can
-- leave room), paintNotes() draws them under a thin rule and frees them.

local NOTE_GAP = Size.padding.small

local function buildNotes(notes, width)
    local faces = {
        head = Font:getFace("smallinfofont", 15),
        line = Font:getFace("smallinfofont", 13),
        muted = Font:getFace("smallinfofont", 12),
    }
    local bullet = Screen:scaleBySize(5)
    local indent = bullet + Size.padding.default
    local items, h = {}, Size.padding.default + Size.line.thin + Size.padding.default
    for _, n in ipairs(notes) do
        local kind = n[1]
        local ind = kind == "line" and indent or 0
        local tb = TextBoxWidget:new{
            text = n[2],
            face = faces[kind],
            bold = kind == "head",
            fgcolor = kind == "muted" and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
            width = width - ind,
        }
        local th = tb:getSize().h
        table.insert(items, { tb = tb, kind = kind, indent = ind, h = th,
                              line_h = TextWidget.getTextHeight("0", faces[kind]) })
        h = h + th + NOTE_GAP
        if kind == "head" then h = h + Size.padding.small end
    end
    return { items = items, h = h, bullet = bullet }
end

local function paintNotes(bb, block, x, y, width)
    bb:paintRect(x, y + Size.padding.default, width, Size.line.thin, Blitbuffer.COLOR_LIGHT_GRAY)
    local ty = y + Size.padding.default + Size.line.thin + Size.padding.default
    for _, it in ipairs(block.items) do
        if it.kind == "line" then
            local b = block.bullet
            bb:paintRect(x + 1, ty + math.floor((it.line_h - b) / 2), b, b, Blitbuffer.COLOR_DARK_GRAY)
        end
        it.tb:paintTo(bb, x + it.indent, ty)
        it.tb:free()
        ty = ty + it.h + NOTE_GAP
        if it.kind == "head" then ty = ty + Size.padding.small end
    end
end

-- ===== Figures for the notes =====

-- Speed of a session and its weight: words / reading time when saved, else the wpm saved and the duration
local function sessionSpeed(s)
    if s.words and s.read_secs and s.read_secs > 0 and s.words > 0 then
        return s.words * 60 / s.read_secs, s.read_secs
    end
    if s.wpm and s.wpm > 0 and s.duration and s.duration > 0 then
        return s.wpm, s.duration
    end
end

-- Weighted quantile (q in 0..1) of a list of { v, w }
local function weightedQuantile(list, q)
    if #list == 0 then return nil end
    local sorted = {}
    for i, e in ipairs(list) do sorted[i] = e end
    table.sort(sorted, function(a, b) return a[1] < b[1] end)
    local total = 0
    for _, e in ipairs(sorted) do total = total + e[2] end
    local acc = 0
    for _, e in ipairs(sorted) do
        acc = acc + e[2]
        if acc >= q * total then return e[1] end
    end
    return sorted[#sorted][1]
end

-- Weighted line y = a + b x over a list of { x, y, w }: returns b and its standard error (nil with < 4 points)
local function weightedSlope(list)
    local n = #list
    if n < 4 then return nil end
    local sw, sx, sy = 0, 0, 0
    for _, e in ipairs(list) do sw = sw + e[3]; sx = sx + e[1] * e[3]; sy = sy + e[2] * e[3] end
    local mx, my = sx / sw, sy / sw
    local sxx, sxy = 0, 0
    for _, e in ipairs(list) do
        local w = e[3] * n / sw
        sxx = sxx + w * (e[1] - mx) ^ 2
        sxy = sxy + w * (e[1] - mx) * (e[2] - my)
    end
    if sxx <= 0 then return nil end
    local b = sxy / sxx
    local rss = 0
    for _, e in ipairs(list) do
        local w = e[3] * n / sw
        rss = rss + w * (e[2] - my - b * (e[1] - mx)) ^ 2
    end
    return b, math.sqrt(rss / (n - 2) / sxx)
end

-- "5% faster than" / "5% slower than" / "about the same as" (a against b)
local function compareSpeed(a, b)
    if not b or b <= 0 then return "" end
    local d = (a - b) / b * 100
    if math.abs(d) < 2 then return "about the same as" end
    return string.format("%d%% %s than", math.floor(math.abs(d) + 0.5), d > 0 and "faster" or "slower")
end

-- Height of the notes (built and freed: for the views that need it before painting)
local function notesHeight(notes, width)
    local block = buildNotes(notes, width)
    for _, it in ipairs(block.items) do it.tb:free() end
    return block.h
end

-- Local midnight of a timestamp, and day index between 2 midnights (safe with DST changes)
local function midnight(ts)
    local t = os.date("*t", ts)
    return os.time{ year = t.year, month = t.month, day = t.day, hour = 0 }
end

local function dayIndex(from_midnight, ts)
    return math.floor((midnight(ts) - from_midnight) / 86400 + 0.5)
end

-- Midnight of the Monday of the week of a timestamp
local function weekStart(ts)
    local t = os.date("*t", ts)
    local back = (t.wday + 5) % 7 -- wday: 1 = Sunday ... 7 = Saturday; Monday -> 0
    return os.time{ year = t.year, month = t.month, day = t.day - back, hour = 0 }
end

local function dashedLine(bb, x1, y1, x2, y2, thickness, color)
    local len = math.max(math.abs(x2 - x1), math.abs(y2 - y1))
    local dash, gap = Screen:scaleBySize(8), Screen:scaleBySize(5)
    local pos = 0
    while pos <= len do
        if pos % (dash + gap) < dash then
            local t = len > 0 and pos / len or 0
            bb:paintRect(math.floor(x1 + (x2 - x1) * t), math.floor(y1 + (y2 - y1) * t), thickness, thickness, color)
        end
        pos = pos + 1
    end
end

-- Grey for a value between lo and hi: light (0xC8) for lo, black for hi
local function toneColor(v, lo, hi)
    local t = 1
    if hi > lo then t = (v - lo) / (hi - lo) end
    t = math.max(0, math.min(1, t))
    return Blitbuffer.Color8(math.floor(0xC8 * (1 - t)))
end

-- Months counted from year 0 (year * 12 + month - 1), to step through months easily
local function monthKey(t) return t.year * 12 + (t.month - 1) end

local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- ===== Data =====

local function loadData()
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local data = { sessions = {}, books = {}, book_list = {} }
    local ok, err = pcall(function()
        local conn = SQ3.open(db_location)
        -- The columns of wpm_stat_data may not be the same in every device (they were added over
        -- time): use the optional ones only if they exist, NULL otherwise
        local columns = {}
        local info = conn:exec("PRAGMA table_info(wpm_stat_data);")
        if info and info.name then
            for _, name in ipairs(info.name) do columns[tostring(name)] = true end
        end
        if not columns.id_book then
            data.no_table = true
            conn:close()
            return
        end
        local function col(name)
            return columns[name] and ("w." .. name) or "NULL"
        end
        local stmt = conn:prepare(string.format([[
            SELECT w.id_book, w.start_time, w.duration, w.wpm, %s, %s, %s, %s, %s, %s, %s, %s,
                   b.title, b.authors
            FROM   wpm_stat_data w
            LEFT JOIN book b ON b.id = w.id_book
            WHERE  w.duration > 0
            ORDER  BY w.start_time;
        ]], col("ref_start"), col("ref_end"), col("ref_total"), col("words"), col("read_secs"),
            col("font_name"), col("legibility"), col("pct_end")))
        local res, nb = stmt:reset():resultset("i")
        stmt:close()
        if not res then nb = 0 end -- no rows: resultset() may return nothing
        for i = 1, nb or 0 do
            local s = {
                id_book    = tonumber(res[1][i]) or 0,
                start_time = tonumber(res[2][i]) or 0,
                duration   = tonumber(res[3][i]) or 0,
                wpm        = tonumber(res[4][i]) or 0,
                ref_start  = tonumber(res[5][i]),
                ref_end    = tonumber(res[6][i]),
                ref_total  = tonumber(res[7][i]),
                words      = tonumber(res[8][i]),
                read_secs  = tonumber(res[9][i]),
                font_name  = res[10][i],
                legibility = tonumber(res[11][i]),
                pct_end    = tonumber(res[12][i]),
            }
            -- Pages read in the session (reference pages, both ends included), when known
            if s.ref_start and s.ref_end and s.ref_end >= s.ref_start then
                s.pages = s.ref_end - s.ref_start + 1
            else
                s.pages = 0
            end
            local book = data.books[s.id_book]
            if not book then
                local title = res[13][i]
                local authors = res[14][i]
                book = newAcc()
                book.id = s.id_book
                book.title = (title and tostring(title) ~= "") and tostring(title) or ("Book " .. s.id_book)
                book.authors = authors and tostring(authors):gsub("\n", ", ") or ""
                book.first_time = s.start_time
                book.min_wpm, book.max_wpm = nil, 0
                book.fonts = {}
                book.session_list = {}
                book.ref_sessions = 0 -- sessions with reference pages (what the session map needs)
                data.books[s.id_book] = book
                table.insert(data.book_list, book)
            end
            s.book = book
            table.insert(book.session_list, s)
            if s.ref_total and s.ref_total > 0 and s.ref_start and s.ref_end then
                book.ref_sessions = book.ref_sessions + 1
            end
            accAdd(book, s)
            book.sessions = book.sessions + 1
            book.pages = book.pages + s.pages
            book.last_time = s.start_time + s.duration
            -- How far you got: the reference page reached, or else the book progress saved (pct_end, in %)
            local pct
            if s.ref_end and s.ref_total and s.ref_total > 0 then
                pct = math.min(1, s.ref_end / s.ref_total)
            elseif s.pct_end and s.pct_end > 0 then
                pct = math.min(1, s.pct_end / 100)
            end
            if pct and (not book.progress or pct > book.progress) then book.progress = pct end
            if s.wpm > 0 and s.duration >= 300 then -- at least 5 minutes to count for the fastest / slowest
                if s.wpm > book.max_wpm then book.max_wpm = s.wpm end
                if not book.min_wpm or s.wpm < book.min_wpm then book.min_wpm = s.wpm end
            end
            if s.font_name and s.font_name ~= "" then
                book.fonts[s.font_name] = (book.fonts[s.font_name] or 0) + s.duration
            end
            table.insert(data.sessions, s)
        end
        conn:close()
    end)
    if not ok then
        logger.warn("LibrarySessionMap: error reading statistics.sqlite3:", err)
        return nil, "Could not read the statistics database:\n" .. tostring(err)
    end
    if data.no_table then
        return nil, "There is no wpm_stat_data table in the statistics database."
    end
    if #data.sessions == 0 then
        return nil, "There are no sessions in wpm_stat_data yet."
    end
    -- Totals
    local total = newAcc()
    data.max_wpm, data.min_wpm = 1, nil
    for _, s in ipairs(data.sessions) do
        accAdd(total, s)
        total.pages = total.pages + s.pages
        if s.wpm > data.max_wpm then data.max_wpm = s.wpm end
        if s.wpm > 0 and (not data.min_wpm or s.wpm < data.min_wpm) then data.min_wpm = s.wpm end
    end
    data.min_wpm = data.min_wpm or 0
    total.wpm = accWpm(total)
    data.total = total
    for _, book in ipairs(data.book_list) do
        book.wpm = accWpm(book)
    end
    -- Most recently read first
    table.sort(data.book_list, function(a, b) return a.last_time > b.last_time end)
    -- Time read per day (sessions split at midnight)
    data.day_secs = {} -- [midnight timestamp] = seconds
    for _, s in ipairs(data.sessions) do
        local t, left = s.start_time, s.duration
        while left > 0 do
            local day = midnight(t)
            local dt = os.date("*t", day)
            local next_day = os.time{ year = dt.year, month = dt.month, day = dt.day + 1, hour = 0 }
            local chunk = math.min(left, math.max(1, next_day - t))
            data.day_secs[day] = (data.day_secs[day] or 0) + chunk
            t, left = t + chunk, left - chunk
        end
    end
    return data
end

-- ===== Books: one entry per book, the most recently read first =====

local LibraryBooks = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

function LibraryBooks:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 16)
    self.bold_face = Font:getFace("smallinfofont", 16)
    self.small_face = Font:getFace("smallinfofont", 13)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.pad = Size.padding.large
    self.row_h = self.text_h + self.small_h + 3 * Size.padding.default
    self.items = self.parent.data.book_list
    self.rows_per_screen = math.max(1, math.floor((self.height - self.text_h) / self.row_h))
    self.first = 1
end

function LibraryBooks:hasScreens()
    return #self.items > self.rows_per_screen
end

function LibraryBooks:scrollScreen(dir)
    local new = self.first + dir * self.rows_per_screen
    if new > #self.items then new = 1 end -- past the last screen: back to the first one
    if new < 1 then return end
    self.first = new
end

-- Book at a screen position (or nil)
function LibraryBooks:getBookAt(x, y)
    if not self.dimen.y then return end
    local i = math.floor((y - self.dimen.y - Size.padding.small) / self.row_h)
    if i < 0 or i >= self.rows_per_screen then return end
    return self.items[self.first + i]
end

function LibraryBooks:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local W = self.width - 2 * self.pad
    local pct_w = textWidth("100%", self.face)
    local bar_w = math.floor(W * 0.22)
    local title_w = W - bar_w - pct_w - 2 * Size.padding.default
    local bar_h = math.floor(self.text_h * 0.6)
    local last = math.min(#self.items, self.first + self.rows_per_screen - 1)
    for i = self.first, last do
        local b = self.items[i]
        local ry = y + Size.padding.small + (i - self.first) * self.row_h
        local cx = x + self.pad
        paintText(bb, b.title, self.bold_face, cx, ry, title_w)
        -- How far you got: the furthest reference page of all its sessions
        local bx = cx + title_w + Size.padding.default
        local by = ry + math.floor((self.text_h - bar_h) / 2)
        if not b.progress then
            paintText(bb, "–", self.face, bx + bar_w + Size.padding.default, ry)
        end
        bb:paintBorder(bx, by, bar_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
        if b.progress then
            local pw = math.floor(b.progress * bar_w)
            if pw > 0 then bb:paintRect(bx, by, pw, bar_h, Blitbuffer.COLOR_BLACK) end
            paintText(bb, string.format("%d%%", math.floor(b.progress * 100 + 0.5)), self.face,
                      bx + bar_w + Size.padding.default, ry)
        end
        -- Second line: author, last read, sessions, time, wpm
        local parts = {}
        if b.authors ~= "" then table.insert(parts, b.authors) end
        table.insert(parts, os.date("%d/%m/%y", b.last_time))
        table.insert(parts, string.format("%d %s", b.sessions, b.sessions == 1 and "session" or "sessions"))
        table.insert(parts, shortDuration(b.secs))
        if b.wpm > 0 then table.insert(parts, string.format("%d wpm", b.wpm)) end
        paintText(bb, table.concat(parts, " · "), self.small_face, cx,
                  ry + self.text_h + Size.padding.default, W)
        if i < last then
            bb:paintRect(cx, ry + self.row_h - Size.padding.small, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    local nb_screens = math.ceil(#self.items / self.rows_per_screen)
    if nb_screens > 1 then
        local str = string.format("%d/%d", math.floor((self.first - 1) / self.rows_per_screen) + 1, nb_screens)
        paintText(bb, str, self.small_face, x + self.width - self.pad - textWidth(str, self.small_face),
                  y + self.height - self.small_h - Size.padding.small)
    end
end

-- ===== Calendar: six month calendars, each day shaded by the time read =====
-- Same look as the Reading Days view of the reading summary: rounded day squares with a small gap,
-- one gray per level of reading, days still to come drawn as an outline, today with a dark ring.
-- Under the months: the legend, a row of tiles (like the header) and one muted line.

local LibraryCalendar = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

-- Time read in a day -> level 0 (nothing) .. 4 (1 h or more)
local function dayLevel(secs)
    if not secs or secs < 60 then return 0 end
    if secs < 15 * 60 then return 1 end
    if secs < 30 * 60 then return 2 end
    if secs < 60 * 60 then return 3 end
    return 4
end

-- Fill of each level: 0 = a very light square (a day without reading), 4 = almost black
local LEVEL_FILL = { [0] = 0xEE, 0xC8, 0x9B, 0x64, 0x1E }
local COLOR_MUTED = Blitbuffer.Color8(0x6E)
local COLOR_TRACK = Blitbuffer.Color8(0xE1)
local MONTHS_PER_SCREEN = 6
local FULL_MONTH_NAMES = { "January", "February", "March", "April", "May", "June", "July",
                           "August", "September", "October", "November", "December" }
local LEGEND_LABELS = { "< 15m", "< 30m", "< 1h", "1h +" }

-- A rounded square (plain rectangle where the framebuffer has no rounded one)
local function roundedRect(bb, x, y, w, h, color, radius)
    if bb.paintRoundedRect and radius > 0 then
        bb:paintRoundedRect(x, y, w, h, color, radius)
    else
        bb:paintRect(x, y, w, h, color)
    end
end

-- Text in a color, returns its width
local function paintColored(bb, str, face, x, y, color, bold, max_width)
    local w = TextWidget:new{ text = str, face = face, padding = 0, fgcolor = color, bold = bold,
                              max_width = max_width }
    w:paintTo(bb, x, y)
    local width = w:getWidth()
    w:free()
    return width
end

-- A row of tiles (value in bold over a muted label, thin separators), as in the header
local function paintTiles(bb, x, y, w, tiles, value_face, label_face, value_h)
    local n = #tiles
    local tw = w / n
    for i, t in ipairs(tiles) do
        local tx = x + math.floor((i - 1) * tw)
        local cw = math.floor(i * tw) - math.floor((i - 1) * tw)
        local vw = math.min(cw, textWidth(t[1], value_face))
        paintColored(bb, t[1], value_face, tx + math.floor((cw - vw) / 2), y, Blitbuffer.COLOR_BLACK, true, cw)
        local lw = math.min(cw, textWidth(t[2], label_face))
        paintColored(bb, t[2], label_face, tx + math.floor((cw - lw) / 2), y + value_h + Size.padding.small,
                     COLOR_MUTED, false, cw)
        if i > 1 then
            bb:paintRect(tx, y + Size.padding.small, Size.line.thin, value_h, COLOR_TRACK)
        end
    end
end

function LibraryCalendar:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.title_face = Font:getFace("smallinfofont", 16)
    self.time_face = Font:getFace("smallinfofont", 13)
    self.letter_face = Font:getFace("smallinfofont", 11)
    self.num_face = Font:getFace("smallinfofont", 12)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.value_face = Font:getFace("smallinfofont", 18)
    self.title_h = TextWidget.getTextHeight("0", self.title_face)
    self.letter_h = TextWidget.getTextHeight("0", self.letter_face)
    self.num_h = TextWidget.getTextHeight("0", self.num_face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.value_h = TextWidget.getTextHeight("0", self.value_face)
    self.pad = Size.padding.large
    self.block_gap = Screen:scaleBySize(20)
    -- 2 columns x 3 rows of months in portrait, 3 x 2 in landscape
    self.cols = self.width < Screen:getHeight() and 2 or 3
    self.rows = MONTHS_PER_SCREEN / self.cols
    -- Room below the months: legend, tiles and one line
    self.legend_h = self.small_h
    self.tiles_h = self.value_h + Size.padding.small + self.small_h
    local below = 2 * Size.padding.large + self.legend_h + Size.padding.large + self.tiles_h
                  + Size.padding.large + self.small_h + Size.padding.default
    local W = self.width - 2 * self.pad
    local block_w = math.floor((W - (self.cols - 1) * self.block_gap) / self.cols)
    local block_h = math.floor((self.height - below - (self.rows - 1) * self.block_gap) / self.rows)
    self.head_h = self.title_h + Size.padding.default + self.letter_h + Size.padding.small
    -- One step per day (square + gap), 6 weeks at most
    self.step = math.max(Screen:scaleBySize(12), math.min(math.floor(block_w / 7),
        math.floor((block_h - self.head_h) / 6), Screen:scaleBySize(56)))
    self.sq_gap = math.max(2, math.floor(self.step * 0.12))
    self.block_h = self.head_h + 6 * self.step
    self.now_key = monthKey(os.date("*t", os.time()))
    self.first_key = monthKey(os.date("*t", data.sessions[1].start_time))
    self.offset = 0 -- in screens back from the current month
    -- Streaks, best day and average day (over all the data)
    local today = midnight(os.time())
    local days = {}
    local total = 0
    for day, secs in pairs(data.day_secs) do
        if secs >= 60 then table.insert(days, day) end
        total = total + secs
    end
    table.sort(days)
    self.days_read = #days
    local longest, run, prev = 0, 0, nil
    for _, day in ipairs(days) do
        if prev and dayIndex(prev, day) == 1 then run = run + 1 else run = 1 end
        if run > longest then longest = run end
        prev = day
    end
    self.longest = longest
    -- Current streak: counts until today (or yesterday, when today has nothing yet)
    local streak = 0
    local day = today
    if not (data.day_secs[day] and data.day_secs[day] >= 60) then
        day = midnight(today - 12 * 3600)
    end
    while data.day_secs[day] and data.day_secs[day] >= 60 do
        streak = streak + 1
        day = midnight(day - 12 * 3600)
    end
    self.streak = streak
    self.best_day, self.best_secs = nil, 0
    for d, secs in pairs(data.day_secs) do
        if secs > self.best_secs then self.best_day, self.best_secs = d, secs end
    end
    self.avg_day = self.days_read > 0 and total / self.days_read or 0
end

function LibraryCalendar:hasScreens()
    return self.now_key - MONTHS_PER_SCREEN >= self.first_key
end

function LibraryCalendar:scrollScreen(dir)
    -- dir 1 (swipe up): earlier months; past the oldest, back to the most recent
    local new = self.offset + dir
    if new < 0 then return end
    if self.now_key - new * MONTHS_PER_SCREEN < self.first_key then new = 0 end
    self.offset = new
end

-- Go to the screen of six months that has the month `key` (see monthKey); the screens stay aligned to the current month
function LibraryCalendar:showMonth(key)
    key = math.min(key, self.now_key)
    self.offset = math.max(0, math.floor((self.now_key - key) / MONTHS_PER_SCREEN))
end

-- Day (midnight timestamp) with reading under a screen position, or nil
function LibraryCalendar:getDayAt(px, py)
    for _, h in ipairs(self.day_hits or {}) do
        if px >= h.x and px < h.x + h.w and py >= h.y and py < h.y + h.h then
            return h.day
        end
    end
end

-- Month (key, see monthKey) under a screen position, or nil
function LibraryCalendar:getMonthAt(px, py)
    for _, h in ipairs(self.month_hits or {}) do
        if px >= h.x and px < h.x + h.w and py >= h.y and py < h.y + h.h then
            return h.key
        end
    end
end

-- One month at (mx, my); returns the days read and the time read in it
function LibraryCalendar:paintMonth(bb, mx, my, key, today)
    local data = self.parent.data
    local year, month = math.floor(key / 12), key % 12 + 1
    local step, gap = self.step, self.sq_gap
    local size = step - gap
    local radius = math.floor(size / 4)
    local ring = math.max(2, Screen:scaleBySize(2))
    local grid_w = 7 * step - gap
    -- The whole block of the month, for a tap on it (months before the first session have nothing to show)
    if key >= self.first_key then
        table.insert(self.month_hits, { x = mx, y = my, w = grid_w, h = self.block_h, key = key })
    end
    local first = os.time{ year = year, month = month, day = 1, hour = 0 }
    local lead = (os.date("*t", first).wday + 5) % 7 -- Monday = 0
    local nb_days = os.date("*t", os.time{ year = year, month = month + 1, day = 0, hour = 12 }).day

    -- Days first (the totals go in the title row)
    local gy = my + self.head_h
    local days_read, secs_read = 0, 0
    for d = 1, nb_days do
        local idx = lead + d - 1
        local cx = mx + (idx % 7) * step
        local cy = gy + math.floor(idx / 7) * step
        local day = os.time{ year = year, month = month, day = d, hour = 0 }
        local str = tostring(d)
        local nx = cx + math.floor((size - textWidth(str, self.num_face)) / 2)
        local ny = cy + math.floor((size - self.num_h) / 2)
        if day > today then
            -- A day still to come: only an outline and a light number
            roundedRect(bb, cx, cy, size, size, COLOR_TRACK, radius)
            roundedRect(bb, cx + Size.border.thin, cy + Size.border.thin, size - 2 * Size.border.thin,
                        size - 2 * Size.border.thin, Blitbuffer.COLOR_WHITE, math.max(0, radius - Size.border.thin))
            paintColored(bb, str, self.num_face, nx, ny, Blitbuffer.Color8(0x96))
        else
            local secs = data.day_secs[day]
            local level = dayLevel(secs)
            local fill = Blitbuffer.Color8(LEVEL_FILL[level])
            if level > 0 then
                days_read = days_read + 1
                secs_read = secs_read + secs
                -- Where this day is on the screen, for a tap (a whole step, gap included, is easier to hit)
                table.insert(self.day_hits, { x = cx, y = cy, w = step, h = step, day = day })
            end
            if day == today then
                -- Today: a dark ring around the color of the day
                roundedRect(bb, cx, cy, size, size, Blitbuffer.COLOR_BLACK, radius)
                roundedRect(bb, cx + ring, cy + ring, size - 2 * ring, size - 2 * ring, fill, math.max(0, radius - ring))
            else
                roundedRect(bb, cx, cy, size, size, fill, radius)
            end
            local fg = (level >= 3 and Blitbuffer.COLOR_WHITE) or (level == 0 and COLOR_MUTED) or Blitbuffer.COLOR_BLACK
            paintColored(bb, str, self.num_face, nx, ny, fg, day == today)
        end
    end

    -- Title row: the month on the left, its time on the right (the year only when it is not this year's)
    local time_str = secs_read > 0 and shortDuration(secs_read) or ""
    local time_w = time_str ~= "" and textWidth(time_str, self.time_face) or 0
    local name = FULL_MONTH_NAMES[month]
    if year ~= math.floor(self.now_key / 12) then name = name .. " " .. year end
    local name_max = grid_w - time_w - Size.padding.default
    if textWidth(name, self.title_face) > name_max then
        name = MONTH_NAMES[month] .. (year ~= math.floor(self.now_key / 12) and (" " .. year) or "")
    end
    paintColored(bb, name, self.title_face, mx, my, Blitbuffer.COLOR_BLACK, true, name_max)
    if time_w > 0 then
        paintColored(bb, time_str, self.time_face, mx + grid_w - time_w,
                     my + self.title_h - TextWidget.getTextHeight("0", self.time_face), COLOR_MUTED)
    end
    -- Weekday letters, muted
    local hy = my + self.title_h + Size.padding.default
    local letters = { "M", "T", "W", "T", "F", "S", "S" }
    for c = 0, 6 do
        local lw = textWidth(letters[c + 1], self.letter_face)
        paintColored(bb, letters[c + 1], self.letter_face, mx + c * step + math.floor((size - lw) / 2), hy, COLOR_MUTED)
    end
    -- A thin line under the title
    bb:paintRect(mx, hy - math.floor(Size.padding.default / 2), grid_w, Size.line.thin, COLOR_TRACK)
    return days_read, secs_read
end

function LibraryCalendar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local today = midnight(os.time())
    local newest = self.now_key - self.offset * MONTHS_PER_SCREEN
    local oldest = newest - MONTHS_PER_SCREEN + 1
    local grid_w = 7 * self.step - self.sq_gap
    -- Center the months across the width
    local used_w = self.cols * grid_w + (self.cols - 1) * self.block_gap
    local x0 = x + math.floor((self.width - used_w) / 2)
    local y0 = y + Size.padding.large
    local days_read, secs_read = 0, 0
    self.day_hits, self.month_hits = {}, {} -- rebuilt at every paint by paintMonth()
    for i = 0, MONTHS_PER_SCREEN - 1 do
        local key = oldest + i
        local mx = x0 + (i % self.cols) * (grid_w + self.block_gap)
        local my = y0 + math.floor(i / self.cols) * (self.block_h + self.block_gap)
        local d, s = self:paintMonth(bb, mx, my, key, today)
        days_read, secs_read = days_read + d, secs_read + s
    end
    local ly = y0 + self.rows * self.block_h + (self.rows - 1) * self.block_gap + Size.padding.large

    -- Legend, centered: [] < 15m  [] < 30m  [] < 1h  [] 1h +
    local sq = math.floor(self.small_h * 0.85)
    local sq_r = math.floor(sq / 4)
    local item_gap = Size.padding.large + Size.padding.default
    local legend_w = 0
    for i, label in ipairs(LEGEND_LABELS) do
        legend_w = legend_w + sq + Size.padding.small + textWidth(label, self.small_face) + (i > 1 and item_gap or 0)
    end
    local lx = x + math.floor((self.width - legend_w) / 2)
    for level = 1, 4 do
        roundedRect(bb, lx, ly + math.floor((self.small_h - sq) / 2), sq, sq, Blitbuffer.Color8(LEVEL_FILL[level]), sq_r)
        lx = lx + sq + Size.padding.small
        lx = lx + paintColored(bb, LEGEND_LABELS[level], self.small_face, lx, ly, COLOR_MUTED) + item_gap
    end

    -- Tiles: the six months shown, then the streaks and the best day
    local ty = ly + self.legend_h + Size.padding.large
    bb:paintRect(x + self.pad, ty, self.width - 2 * self.pad, Size.line.thin, COLOR_TRACK)
    ty = ty + Size.padding.large
    local tiles = {
        { tostring(days_read), days_read == 1 and "day read" or "days read" },
        { secs_read > 0 and shortDuration(secs_read) or "–", "read" },
        { string.format("%d d", self.streak), "streak" },
        { string.format("%d d", self.longest), "longest" },
        { self.best_day and shortDuration(self.best_secs) or "–",
          self.best_day and ("best · " .. os.date("%d/%m/%y", self.best_day)) or "best day" },
    }
    paintTiles(bb, x + self.pad, ty, self.width - 2 * self.pad, tiles, self.value_face, self.small_face, self.value_h)

    -- One muted line: the range shown and the totals of all the data
    local range
    if math.floor(oldest / 12) == math.floor(newest / 12) then
        range = string.format("%s – %s %d", MONTH_NAMES[oldest % 12 + 1], MONTH_NAMES[newest % 12 + 1],
                              math.floor(newest / 12))
    else
        range = string.format("%s %d – %s %d", MONTH_NAMES[oldest % 12 + 1], math.floor(oldest / 12),
                              MONTH_NAMES[newest % 12 + 1], math.floor(newest / 12))
    end
    local line = string.format("%s  ·  %d days read in all  ·  average day %s", range, self.days_read,
                               shortDuration(self.avg_day))
    local fy = ty + self.tiles_h + Size.padding.large
    local fw = math.min(self.width - 2 * self.pad, textWidth(line, self.small_face))
    paintColored(bb, line, self.small_face, x + math.floor((self.width - fw) / 2), fy, COLOR_MUTED, false,
                 self.width - 2 * self.pad)
end

-- ===== Sessions: every session of every book, the most recent first =====

local LibrarySessions = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

function LibrarySessions:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.row_h = math.floor(self.text_h * 1.7)
    self.pad = Size.padding.large
    self.sp = Size.padding.default
    self.items = {}
    for i = #data.sessions, 1, -1 do
        table.insert(self.items, data.sessions[i])
    end
    -- Columns: date | book | pages | duration | wpm bar | wpm
    local W = self.width - 2 * self.pad
    self.date_w = textWidth("00/00 00:00", self.face)
    self.pages_w = textWidth("000 p", self.face)
    self.dur_w = textWidth("0h00 min", self.face)
    self.num_w = textWidth("000", self.face)
    local rest = W - self.date_w - self.pages_w - self.dur_w - self.num_w - 5 * self.sp
    self.title_w = math.floor(rest * 0.62)
    self.bar_w = rest - self.title_w
    self.rows_per_screen = math.max(1, math.floor((self.height - Size.padding.small) / self.row_h))
    self.first = 1
end

LibrarySessions.scrollScreen = LibraryBooks.scrollScreen
LibrarySessions.hasScreens = LibraryBooks.hasScreens

function LibrarySessions:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local max_wpm = self.parent.data.max_wpm
    local bar_h = math.floor(self.text_h * 0.7)
    local last = math.min(#self.items, self.first + self.rows_per_screen - 1)
    for i = self.first, last do
        local s = self.items[i]
        local ry = y + Size.padding.small + (i - self.first) * self.row_h
        local ty = ry + math.floor((self.row_h - self.text_h) / 2)
        local by = ry + math.floor((self.row_h - bar_h) / 2)
        local cx = x + self.pad
        paintText(bb, os.date("%d/%m %H:%M", s.start_time), self.face, cx, ty)
        cx = cx + self.date_w + self.sp
        paintText(bb, s.book.title, self.face, cx, ty, self.title_w)
        cx = cx + self.title_w + self.sp
        paintText(bb, s.pages > 0 and string.format("%d p", s.pages) or "–", self.face, cx, ty)
        cx = cx + self.pages_w + self.sp
        paintText(bb, shortDuration(s.duration), self.face, cx, ty)
        cx = cx + self.dur_w + self.sp
        local ww = math.floor((s.wpm or 0) * self.bar_w / max_wpm)
        if ww > 0 then
            bb:paintRect(cx, by, ww, bar_h, Blitbuffer.COLOR_DARK_GRAY)
        end
        cx = cx + self.bar_w + self.sp
        paintText(bb, tostring(s.wpm or 0), self.face, cx, ty)
        -- Thin line between days
        local nxt = self.items[i + 1]
        if nxt and i < last and os.date("%Y%m%d", s.start_time) ~= os.date("%Y%m%d", nxt.start_time) then
            bb:paintRect(x + self.pad, ry + self.row_h - 1, self.width - 2 * self.pad, 1, Blitbuffer.COLOR_GRAY)
        end
    end
    local nb_screens = math.ceil(#self.items / self.rows_per_screen)
    if nb_screens > 1 then
        local str = string.format("%d/%d", math.floor((self.first - 1) / self.rows_per_screen) + 1, nb_screens)
        paintText(bb, str, self.face, x + self.width - self.pad - textWidth(str, self.face),
                  y + self.height - self.text_h - Size.padding.small)
    end
end

-- ===== Bars over time (months and weeks), shared by the Months and Speed views =====

-- buckets: list (oldest first) of { label = , acc = , key = }
local function paintBars(self, bb, x, y, buckets, value_of, max_value, tone_of, under_label, avg_value, notes_h)
    local face, th = self.face, self.text_h
    local cx0 = x + self.pad
    local cw = self.width - 2 * self.pad
    local cy0 = y + th + Size.padding.default
    local ch = self.height - 2 * th - 3 * Size.padding.default - (notes_h or 0)
    local base = cy0 + ch
    local n = math.max(1, #buckets)
    local slot = cw / n
    local gap = slot >= 6 and Screen:scaleBySize(3) or 0
    local label_every = math.max(1, math.ceil(textWidth("Mmm", face) * 1.3 / slot))
    for i, bk in ipairs(buckets) do
        local bx = cx0 + math.floor((i - 1) * slot)
        local bw = math.max(1, math.floor(i * slot) - math.floor((i - 1) * slot) - gap)
        local v = value_of(bk)
        if v and v > 0 and max_value > 0 then
            local bh = math.max(2, math.floor(v * ch / max_value))
            bb:paintRect(bx, base - bh, bw, bh, tone_of(bk))
            bb:paintRect(bx, base - bh, bw, Size.line.thick, Blitbuffer.COLOR_BLACK)
            if under_label and slot >= textWidth("00h", face) + 2 then
                local str = under_label(bk)
                paintText(bb, str, face, bx + math.floor((bw - textWidth(str, face)) / 2), base - bh - th - 2)
            end
        end
        if (n - i) % label_every == 0 and bk.label then
            local lw = textWidth(bk.label, face)
            paintText(bb, bk.label, face, math.max(cx0, math.min(bx + math.floor((bw - lw) / 2), cx0 + cw - lw)),
                      base + Size.line.thick + Size.padding.small)
        end
    end
    bb:paintRect(cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    if avg_value and max_value > 0 then
        local ay = base - math.floor(avg_value * ch / max_value)
        dashedLine(bb, cx0, ay, cx0 + cw, ay, Size.line.medium, Blitbuffer.COLOR_BLACK)
    end
    return base + th + 2 * Size.padding.default
end

-- Where you are in a view with several screens, centred: what is on the screen and "screen / screens" (1 = the
-- most recent one)
local function paintWhere(bb, what, screen, screens, face, x, y, width)
    local str = string.format("%s  ·  %d/%d", what, screen, screens)
    paintText(bb, str, face, x + math.max(0, math.floor((width - textWidth(str, face)) / 2)), y, width)
end

-- ===== Months: time read (height) and wpm (tone) per month =====

local LibraryMonths = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}


function LibraryMonths:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    self.months = {} -- [key] = acc
    for _, s in ipairs(data.sessions) do
        local key = monthKey(os.date("*t", s.start_time))
        local acc = self.months[key]
        if not acc then
            acc = newAcc()
            acc.books = {}
            self.months[key] = acc
        end
        accAdd(acc, s)
        acc.pages = acc.pages + s.pages
        acc.sessions = acc.sessions + 1
        acc.books[s.id_book] = true
    end
    self.first_key = monthKey(os.date("*t", data.sessions[1].start_time))
    self.last_key = monthKey(os.date("*t", os.time()))
    self.nb = 12
    self.offset = 0
    self.max_secs, self.best_key = 1, nil
    self.min_wpm, self.max_wpm = nil, 0
    for key, acc in pairs(self.months) do
        acc.wpm = accWpm(acc)
        if acc.secs > self.max_secs then self.max_secs = acc.secs; self.best_key = key end
        if acc.wpm > 0 and acc.secs >= 1800 then
            if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm end
            if not self.min_wpm or acc.wpm < self.min_wpm then self.min_wpm = acc.wpm end
        end
    end
    self.min_wpm = self.min_wpm or 0
end

function LibraryMonths:hasScreens()
    return self.last_key - self.nb >= self.first_key
end

function LibraryMonths:scrollScreen(dir)
    local new = self.offset + dir
    if new < 0 then return end
    if self.last_key - new * self.nb < self.first_key then new = 0 end -- past the oldest: newest again
    self.offset = new
end

local function keyLabel(key)
    local month = key % 12 + 1
    if month == 1 then
        return string.format("%s %02d", MONTH_NAMES[1], math.floor(key / 12) % 100)
    end
    return MONTH_NAMES[month]
end

function LibraryMonths:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local newest = self.last_key - self.offset * self.nb
    local buckets = {}
    for key = newest - self.nb + 1, newest do
        table.insert(buckets, { key = key, acc = self.months[key], label = keyLabel(key) })
    end
    local W = self.width - 2 * self.pad
    local notes = buildNotes(self:getNotes(), W)
    -- With several screens, a line between the chart and the notes says which months these are
    local where_h = self:hasScreens() and self.text_h or 0
    local ty = paintBars(self, bb, x, y, buckets,
        function(bk) return bk.acc and bk.acc.secs end, self.max_secs,
        function(bk) return toneColor(bk.acc.wpm, self.min_wpm, self.max_wpm) end,
        function(bk) return string.format("%dh", math.floor(bk.acc.secs / 3600 + 0.5)) end, nil, notes.h + where_h)
    if where_h > 0 then
        local function name(key) return string.format("%s %d", MONTH_NAMES[key % 12 + 1], math.floor(key / 12)) end
        paintWhere(bb, name(newest - self.nb + 1) .. " – " .. name(newest), self.offset + 1,
                   math.floor((self.last_key - self.first_key) / self.nb) + 1,
                   self.face, x + self.pad, ty - Size.padding.default, W)
    end
    paintNotes(bb, notes, x + self.pad, ty - Size.padding.default + where_h, W)
end

-- ===== Speed: wpm per week =====

local LibrarySpeed = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

function LibrarySpeed:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    self.weeks = {} -- [week start] = acc
    for _, s in ipairs(data.sessions) do
        local w = weekStart(s.start_time)
        local acc = self.weeks[w]
        if not acc then
            acc = newAcc()
            self.weeks[w] = acc
        end
        accAdd(acc, s)
    end
    self.max_wpm, self.best_week = 0, nil
    self.min_wpm, self.worst_week = nil, nil
    for w, acc in pairs(self.weeks) do
        acc.wpm = acc.secs >= 600 and accWpm(acc) or 0 -- at least 10 minutes in the week
        if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm; self.best_week = w end
        if acc.wpm > 0 and (not self.min_wpm or acc.wpm < self.min_wpm) then
            self.min_wpm = acc.wpm; self.worst_week = w
        end
    end
    self.min_wpm = self.min_wpm or 0
    self.top = math.max(100, math.ceil(self.max_wpm / 100) * 100)
    self.nb = math.max(8, math.min(26, math.floor((self.width - 2 * self.pad) / Screen:scaleBySize(22))))
    self.this_week = weekStart(os.time())
    self.first_week = weekStart(data.sessions[1].start_time)
    self.offset = 0
end

function LibrarySpeed:hasScreens()
    return self.this_week - self.nb * 7 * 86400 >= self.first_week
end

function LibrarySpeed:scrollScreen(dir)
    local new = self.offset + dir
    if new < 0 then return end
    if self.this_week - new * self.nb * 7 * 86400 < self.first_week then new = 0 end
    self.offset = new
end

-- Monday of the week i weeks before the week of `week` (calendar safe)
local function weeksBefore(week, i)
    local t = os.date("*t", week)
    return os.time{ year = t.year, month = t.month, day = t.day - 7 * i, hour = 0 }
end

function LibrarySpeed:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local data = self.parent.data
    local newest = weeksBefore(self.this_week, self.offset * self.nb)
    local buckets = {}
    local prev_month
    for i = self.nb - 1, 0, -1 do
        local w = weeksBefore(newest, i)
        local m = os.date("*t", w).month
        local label
        if m ~= prev_month then label = MONTH_NAMES[m] end
        prev_month = m
        table.insert(buckets, { key = w, acc = self.weeks[w], label = label })
    end
    local W = self.width - 2 * self.pad
    local notes = buildNotes(self:getNotes(), W)
    -- With several screens, a line between the chart and the notes says which weeks these are
    local where_h = self:hasScreens() and self.text_h or 0
    local ty = paintBars(self, bb, x, y, buckets,
        function(bk) return bk.acc and bk.acc.wpm end, self.top,
        function(bk) return toneColor(bk.acc.wpm, self.min_wpm, self.max_wpm) end,
        function(bk) return tostring(bk.acc.wpm) end,
        data.total.wpm, notes.h + where_h)
    if where_h > 0 then
        local t = os.date("*t", newest) -- Monday of the last week shown: up to its Sunday, or today
        local sunday = os.time{ year = t.year, month = t.month, day = t.day + 6, hour = 0 }
        local what = os.date("%d/%m/%y", weeksBefore(newest, self.nb - 1)) .. " – "
            .. os.date("%d/%m/%y", math.min(sunday, os.time()))
        paintWhere(bb, what, self.offset + 1,
                   math.floor((self.this_week - self.first_week) / (self.nb * 7 * 86400)) + 1,
                   self.face, x + self.pad, ty - Size.padding.default, W)
    end
    paintNotes(bb, notes, x + self.pad, ty - Size.padding.default + where_h, W)
end

-- ===== Hours: time read at each hour of the day, in all the books =====

local LibraryHours = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

function LibraryHours:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    self.hours = {}
    for h = 0, 23 do self.hours[h] = newAcc() end
    -- Each session split by the hours it covers
    for _, s in ipairs(data.sessions) do
        local t, left = s.start_time, s.duration
        while left > 0 do
            local lt = os.date("*t", t)
            local chunk = math.min(left, 3600 - (lt.min * 60 + lt.sec))
            if chunk <= 0 then chunk = math.min(left, 3600) end
            accAdd(self.hours[lt.hour], s, s.duration > 0 and chunk / s.duration or 1)
            t, left = t + chunk, left - chunk
        end
    end
    self.max_secs, self.min_wpm, self.max_wpm = 0, nil, 0
    for h = 0, 23 do
        local acc = self.hours[h]
        acc.wpm = accWpm(acc)
        if acc.secs > self.max_secs then self.max_secs = acc.secs; self.most = h end
        if acc.secs >= 300 and acc.wpm > 0 then -- at least 5 minutes to count for speed
            if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm; self.fastest = h end
            if not self.min_wpm or acc.wpm < self.min_wpm then self.min_wpm = acc.wpm; self.slowest = h end
        end
    end
    self.min_wpm = self.min_wpm or 0
end

function LibraryHours:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local cx0 = x + self.pad
    local cw = self.width - 2 * self.pad
    local notes = buildNotes(self:getNotes(), cw)
    local cy0 = y + th
    local ch = self.height - 3 * th - 2 * Size.padding.default - notes.h
    local base = cy0 + ch
    local slot = cw / 24
    local gap = slot >= 6 and Screen:scaleBySize(2) or 0
    for h = 0, 23 do
        local acc = self.hours[h]
        local bx = cx0 + math.floor(h * slot)
        local bw = math.max(1, math.floor((h + 1) * slot) - math.floor(h * slot) - gap)
        if acc.secs > 0 and self.max_secs > 0 then
            local bh = math.max(2, math.floor(acc.secs * ch / self.max_secs))
            bb:paintRect(bx, base - bh, bw, bh, toneColor(acc.wpm, self.min_wpm, self.max_wpm))
            bb:paintRect(bx, base - bh, bw, Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
        if h % 3 == 0 then
            local str = tostring(h)
            paintText(bb, str, face, bx + math.floor((bw - textWidth(str, face)) / 2),
                      base + Size.line.thick + Size.padding.small)
        end
    end
    bb:paintRect(cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    paintNotes(bb, notes, cx0, base + Size.line.thick + Size.padding.small + th, cw)
end

-- ===== Fonts: speed, time and pages with each font, in all the books =====

local LibraryFonts = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the LibrarySessionMap
}

function LibraryFonts:init()
    local data = self.parent.data
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    local by_font, order = {}, {}
    for _, s in ipairs(data.sessions) do
        local name = (s.font_name and s.font_name ~= "") and s.font_name or "—"
        local acc = by_font[name]
        if not acc then
            acc = newAcc()
            acc.name = name
            acc.leg_sum, acc.leg_n = 0, 0
            acc.books = {}
            by_font[name] = acc
            table.insert(order, acc)
        end
        accAdd(acc, s)
        acc.pages = acc.pages + s.pages
        acc.sessions = acc.sessions + 1
        acc.books[s.id_book] = true
        if s.legibility then
            acc.leg_sum = acc.leg_sum + s.legibility
            acc.leg_n = acc.leg_n + 1
        end
    end
    self.max_wpm = 1
    for _, acc in ipairs(order) do
        acc.wpm = accWpm(acc)
        acc.nb_books = 0
        for _ in pairs(acc.books) do acc.nb_books = acc.nb_books + 1 end
        if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm end
    end
    table.sort(order, function(a, b) return a.wpm > b.wpm end)
    self.rows = order
    self.row_h = math.floor(self.text_h * 2.6)
    self.notes_h = notesHeight(self:getNotes(), self.width - 2 * self.pad)
    self.rows_per_screen = math.max(1, math.floor((self.height - self.text_h - self.notes_h) / self.row_h))
    self.first = 1
end

function LibraryFonts:hasScreens()
    return #self.rows > self.rows_per_screen
end

function LibraryFonts:scrollScreen(dir)
    local new = self.first + dir * self.rows_per_screen
    if new > #self.rows then new = 1 end
    if new < 1 then return end
    self.first = new
end

function LibraryFonts:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local W = self.width - 2 * self.pad
    local name_w = math.floor(W * 0.32)
    local num_w = textWidth("000 wpm", face)
    local bar_w = W - name_w - num_w - 2 * Size.padding.default
    local bar_h = math.floor(th * 0.7)
    local last = math.min(#self.rows, self.first + self.rows_per_screen - 1)
    for i = self.first, last do
        local acc = self.rows[i]
        local ry = y + Size.padding.small + (i - self.first) * self.row_h
        local cx = x + self.pad
        paintText(bb, acc.name, face, cx, ry, name_w - Size.padding.small)
        cx = cx + name_w
        local ww = math.floor(acc.wpm * bar_w / self.max_wpm)
        local by = ry + math.floor((th - bar_h) / 2)
        bb:paintBorder(cx, by, bar_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
        if ww > 0 then
            bb:paintRect(cx, by, ww, bar_h, i == 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY)
        end
        cx = cx + bar_w + Size.padding.default
        paintText(bb, string.format("%d wpm", acc.wpm), face, cx, ry)
        local details = string.format("%s · %d pages · %d %s · %d %s", shortDuration(acc.secs), acc.pages,
            acc.sessions, acc.sessions == 1 and "session" or "sessions",
            acc.nb_books, acc.nb_books == 1 and "book" or "books")
        if acc.leg_n > 0 then
            details = details .. string.format(" · legibility %d", math.floor(acc.leg_sum / acc.leg_n + 0.5))
        end
        paintText(bb, details, self.small_face, x + self.pad + name_w, ry + th + Size.padding.small, bar_w + num_w)
        if i < last then
            bb:paintRect(x + self.pad, ry + self.row_h - Size.padding.small, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    -- The notes, under the rows (always at the same height, whatever the screen of rows shown). With several
    -- screens, a line above them says which fonts these are
    local ny = y + Size.padding.small + self.rows_per_screen * self.row_h
    if self:hasScreens() then
        paintWhere(bb, string.format("Fonts %d–%d of %d", self.first, last, #self.rows),
                   math.floor((self.first - 1) / self.rows_per_screen) + 1,
                   math.ceil(#self.rows / self.rows_per_screen), face, x + self.pad, ny, W)
        ny = ny + th
    end
    paintNotes(bb, buildNotes(self:getNotes(), W), x + self.pad, ny, W)
end

-- ===== The text under the Months view =====
function LibraryMonths:getNotes()
    local data = self.parent.data
    local notes = {}
    local function nbBooks(acc)
        local n = 0
        for _ in pairs(acc.books) do n = n + 1 end
        return n
    end
    local this, last = self.months[self.last_key], self.months[self.last_key - 1]
    -- This month, and against the last one
    if this then
        local head = string.format("This month: %s · %d pages · %d wpm · %d %s", shortDuration(this.secs), this.pages,
            this.wpm, nbBooks(this), nbBooks(this) == 1 and "book" or "books")
        table.insert(notes, { "head", head })
        -- The same days of the last month, to compare a month in progress fairly
        local day = tonumber(os.date("%d"))
        if last then
            local t = os.date("*t")
            local from = os.time{ year = t.year, month = t.month - 1, day = 1, hour = 0 }
            local to = os.time{ year = t.year, month = t.month - 1, day = day + 1, hour = 0 }
            local same = 0
            for _, s in ipairs(data.sessions) do
                if s.start_time >= from and s.start_time < to then same = same + s.duration end
            end
            local txt = string.format("Last month: %s at %d wpm.", shortDuration(last.secs), last.wpm)
            if same > 0 and day >= 5 then -- the first days of a month say little
                local d = (this.secs - same) / same * 100
                txt = txt .. string.format(" By day %d of it you had read %s: this month you are %s.", day,
                    shortDuration(same), math.abs(d) < 5 and "at the same pace"
                    or string.format("%d%% %s", math.floor(math.abs(d) + 0.5), d > 0 and "ahead" or "behind"))
            end
            table.insert(notes, { "line", txt })
        end
    else
        table.insert(notes, { "head", "Nothing read this month yet" })
    end
    -- The average month and the most read one
    local nb, secs = 0, 0
    for _, acc in pairs(self.months) do nb = nb + 1; secs = secs + acc.secs end
    if nb > 1 and self.best_key then
        table.insert(notes, { "line", string.format("In the %d months with reading you read %s a month on average. The most: %s %d, with %s.",
            nb, shortDuration(secs / nb), MONTH_NAMES[self.best_key % 12 + 1], math.floor(self.best_key / 12),
            shortDuration(self.months[self.best_key].secs)) })
    end
    -- Speed month after month (months with 30 minutes or more)
    local pts = {}
    for key, acc in pairs(self.months) do
        if acc.secs >= 1800 and acc.wpm > 0 then table.insert(pts, { key, acc.wpm, acc.secs }) end
    end
    local b, se = weightedSlope(pts)
    if b then
        if math.abs(b) > 2 * se then
            table.insert(notes, { "line", string.format("Your speed %s month after month: %+.1f ± %.1f wpm a month. The books you read weigh on this too.",
                b > 0 and "rises" or "drops", b, se) })
        else
            table.insert(notes, { "line", string.format("Your speed holds from month to month (%+.1f ± %.1f wpm a month, within the noise).", b, se) })
        end
    end
    table.insert(notes, { "muted", "One bar per month: its height is the time read, its tone the wpm (dark = faster; months under 30 minutes do not set the scale). The number on top: hours read. Swipe up: earlier months." })
    return notes
end

-- ===== The text under the Speed view =====
function LibrarySpeed:getNotes()
    local data = self.parent.data
    local notes = {}
    local avg = data.total.wpm
    local list = {}
    for _, s in ipairs(data.sessions) do
        local v, w = sessionSpeed(s)
        if v then table.insert(list, { v, w }) end
    end
    if #list == 0 or avg <= 0 then
        return { { "muted", "No session has a speed saved yet." } }
    end
    table.insert(notes, { "head", string.format("%d wpm on average · half of your reading time between %d and %d wpm",
        avg, math.floor(weightedQuantile(list, 0.25) + 0.5), math.floor(weightedQuantile(list, 0.75) + 0.5)) })
    -- This week, and the last 4 weeks against the 4 before
    local this = self.weeks[self.this_week]
    local parts = {}
    if this and this.wpm > 0 then
        table.insert(parts, string.format("This week: %d wpm in %s, %s your average.", this.wpm,
            shortDuration(this.secs), compareSpeed(this.wpm, avg)))
    end
    local function span(from_i, to_i)
        local acc = newAcc()
        for i = from_i, to_i do
            local w = self.weeks[weeksBefore(self.this_week, i)]
            if w then
                acc.words = acc.words + w.words; acc.read_secs = acc.read_secs + w.read_secs
                acc.wpm_dur = acc.wpm_dur + w.wpm_dur; acc.dur = acc.dur + w.dur; acc.secs = acc.secs + w.secs
            end
        end
        return acc
    end
    local recent, before = span(0, 3), span(4, 7)
    if recent.secs >= 1800 and before.secs >= 1800 then
        local r, b = accWpm(recent), accWpm(before)
        table.insert(parts, string.format("Last 4 weeks: %d wpm, %s the 4 before (%d wpm).", r, compareSpeed(r, b), b))
    end
    if #parts > 0 then table.insert(notes, { "line", table.concat(parts, " ") }) end
    -- Week after week
    local pts = {}
    for w, acc in pairs(self.weeks) do
        if acc.wpm > 0 then table.insert(pts, { w / (30.44 * 86400), acc.wpm, acc.secs }) end
    end
    local b, se = weightedSlope(pts)
    if b then
        if math.abs(b) > 2 * se then
            table.insert(notes, { "line", string.format("Over time your speed %s: %+.1f ± %.1f wpm a month.",
                b > 0 and "rises" or "drops", b, se) })
        else
            table.insert(notes, { "line", string.format("Over time your speed holds (%+.1f ± %.1f wpm a month, within the noise).", b, se) })
        end
    end
    if self.best_week and self.worst_week and self.best_week ~= self.worst_week then
        table.insert(notes, { "line", string.format("Fastest week: %s, %d wpm in %s · slowest: %s, %d wpm in %s.",
            os.date("%d/%m/%y", self.best_week), self.max_wpm, shortDuration(self.weeks[self.best_week].secs),
            os.date("%d/%m/%y", self.worst_week), self.min_wpm, shortDuration(self.weeks[self.worst_week].secs)) })
    end
    -- The book matters: fastest and slowest books (1 hour or more)
    local fast, slow
    for _, book in ipairs(data.book_list) do
        if book.secs >= 3600 and book.wpm > 0 then
            if not fast or book.wpm > fast.wpm then fast = book end
            if not slow or book.wpm < slow.wpm then slow = book end
        end
    end
    if fast and slow and fast ~= slow then
        table.insert(notes, { "line", string.format("The book weighs a lot: %s at %d wpm, %s at %d wpm (books with 1 hour or more).",
            fast.title, fast.wpm, slow.title, slow.wpm) })
    end
    table.insert(notes, { "muted", string.format("One bar per week (weeks with 10 minutes or more), its height the wpm, up to %d. Dashed: the average · tone: dark = faster. Swipe up: earlier weeks.", self.top) })
    return notes
end

-- ===== The text under the Hours view =====
local DAY_PARTS = {
    { "night", 0, 5, "at night" }, { "morning", 6, 11, "in the morning" },
    { "afternoon", 12, 17, "in the afternoon" }, { "evening", 18, 23, "in the evening" },
}

function LibraryHours:getNotes()
    local data = self.parent.data
    local notes = {}
    if not self.most then
        return { { "muted", "No reading saved yet." } }
    end
    local total = 0
    for h = 0, 23 do total = total + self.hours[h].secs end
    local most = self.hours[self.most]
    table.insert(notes, { "head", string.format("You read the most at %d h: %s, %d%% of all your reading", self.most,
        shortDuration(most.secs), math.floor(most.secs / math.max(1, total) * 100 + 0.5)) })
    local parts, best = {}, nil
    for _, dp in ipairs(DAY_PARTS) do
        local acc = newAcc()
        for h = dp[2], dp[3] do
            local a = self.hours[h]
            acc.secs = acc.secs + a.secs
            acc.words = acc.words + a.words
            acc.read_secs = acc.read_secs + a.read_secs
            acc.wpm_dur = acc.wpm_dur + a.wpm_dur
            acc.dur = acc.dur + a.dur
        end
        if acc.secs >= 60 then
            local wpm = accWpm(acc)
            table.insert(parts, string.format("%s %s (%d%%)%s", dp[1], shortDuration(acc.secs),
                math.floor(acc.secs / math.max(1, total) * 100 + 0.5), wpm > 0 and string.format(" at %d wpm", wpm) or ""))
            if acc.secs >= 1200 and wpm > 0 and (not best or wpm > best[2]) then best = { dp[4], wpm } end
        end
    end
    if #parts > 0 then
        local txt = table.concat(parts, " · ")
        table.insert(notes, { "line", txt:sub(1, 1):upper() .. txt:sub(2) .. "." })
    end
    local avg = data.total.wpm
    if best and avg > 0 then
        table.insert(notes, { "line", string.format("You are fastest %s: %d wpm, %s your average of %d wpm.",
            best[1], best[2], compareSpeed(best[2], avg), avg) })
    end
    if self.fastest and self.slowest and self.fastest ~= self.slowest then
        local function hourTxt(h, wpm)
            local secs = self.hours[h].secs
            local t = string.format("%d h, %d wpm in %s", h, wpm, shortDuration(secs))
            if secs < 1200 then t = t .. " (too little to trust)" end
            return t
        end
        table.insert(notes, { "line", "Fastest hour: " .. hourTxt(self.fastest, self.max_wpm) ..
            " · slowest: " .. hourTxt(self.slowest, self.min_wpm) .. "." })
    end
    table.insert(notes, { "muted", "One bar per hour of the day, all the books together: its height is the time read at that hour (sessions split by the hours they cover), its tone the wpm (dark = faster). Hours with less than 5 minutes do not count for speed." })
    return notes
end

-- ===== The text under the Fonts view =====
function LibraryFonts:getNotes()
    local named, total = {}, 0
    for _, acc in ipairs(self.rows) do
        total = total + acc.secs
        if acc.name ~= "—" then table.insert(named, acc) end
    end
    if #named == 0 then
        return { { "muted", "No session has a font saved." } }
    end
    local notes = {}
    local most = named[1]
    for _, acc in ipairs(named) do if acc.secs > most.secs then most = acc end end
    if #named == 1 then
        table.insert(notes, { "head", string.format("Everything in %s: %s at %d wpm", most.name,
            shortDuration(most.secs), most.wpm) })
        table.insert(notes, { "line", "With one font there is nothing to compare." })
    else
        table.insert(notes, { "head", string.format("Mostly in %s: %s, %d%% of your time, at %d wpm in %d %s",
            most.name, shortDuration(most.secs), math.floor(most.secs / math.max(1, total) * 100 + 0.5), most.wpm,
            most.nb_books, most.nb_books == 1 and "book" or "books") })
        local fast, slow = named[1], named[#named]
        if fast.wpm > 0 and slow.wpm > 0 and fast ~= slow then
            local d = (fast.wpm - slow.wpm) / fast.wpm * 100
            table.insert(notes, { "line", string.format("Fastest: %s at %d wpm · slowest: %s at %d wpm (%s).",
                fast.name, fast.wpm, slow.name, slow.wpm,
                d < 2 and "practically the same" or string.format("%d%% slower", math.floor(d + 0.5))) })
        end
        local short, one_book = {}, {}
        for _, acc in ipairs(named) do
            if acc.secs < 1200 then table.insert(short, acc.name)
            elseif acc.nb_books == 1 then table.insert(one_book, acc.name) end
        end
        if #short > 0 then
            table.insert(notes, { "line", string.format("Less than 20 minutes in %s: too little to say much.",
                table.concat(short, ", ")) })
        end
        if #one_book > 0 then
            table.insert(notes, { "line", string.format("Only one book in %s: its speed is mostly that book's.",
                table.concat(one_book, ", ")) })
        end
        table.insert(notes, { "line", "These are raw speeds over different books: a font used with easier books looks faster than it is. For a fair comparison, open a book's session map, long press on its table and go to Font (each font at the same place in the same book)." })
    end
    table.insert(notes, { "muted", "One row per font, the fastest first: the bar is its wpm (the fastest font = full width); under it, the time, pages, sessions and books read in it and their average legibility." })
    return notes
end

-- ===== Header: the totals of the library as a row of tiles =====

local LibraryHeader = Widget:extend{
    width = nil,
    data = nil,
}

function LibraryHeader:init()
    local data, t = self.data, self.data.total
    self.pad = Size.padding.large
    self.value_face = Font:getFace("smallinfofont", 20)
    self.label_face = Font:getFace("smallinfofont", 12)
    self.value_h = TextWidget.getTextHeight("0", self.value_face)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    local since = data.sessions[1].start_time
    self.tiles = {
        { tostring(#data.book_list), #data.book_list == 1 and "book" or "books" },
        { tostring(#data.sessions), "sessions" },
        { string.format("%d h", math.floor(t.secs / 3600)), "read" },
        { t.wpm > 0 and tostring(t.wpm) or "–", "wpm" },
        { string.format("%s %s", MONTH_NAMES[tonumber(os.date("%m", since))], os.date("%Y", since)), "since" },
    }
    self.height = Size.padding.default + self.value_h + Size.padding.small + self.label_h
                  + Size.padding.default + Size.line.medium + Size.padding.small
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function LibraryHeader:getSize()
    return { w = self.width, h = self.height }
end

function LibraryHeader:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local W = self.width - 2 * self.pad
    local n = #self.tiles
    local tw = W / n
    local ty = y + Size.padding.default
    for i, t in ipairs(self.tiles) do
        local tx = x + self.pad + math.floor((i - 1) * tw)
        local w = math.floor(i * tw) - math.floor((i - 1) * tw)
        local value = TextWidget:new{ text = t[1], face = self.value_face, bold = true, padding = 0, max_width = w }
        value:paintTo(bb, tx + math.floor((w - value:getWidth()) / 2), ty)
        value:free()
        local label = TextWidget:new{ text = t[2], face = self.label_face, padding = 0, max_width = w,
                                      fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        label:paintTo(bb, tx + math.floor((w - label:getWidth()) / 2), ty + self.value_h + Size.padding.small)
        label:free()
        if i > 1 then
            bb:paintRect(tx, ty + Size.padding.small, Size.line.thin,
                         self.value_h + self.label_h - Size.padding.small, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    -- A rule under the tiles, between the header and the view
    bb:paintRect(x + self.pad, y + self.height - Size.line.medium - Size.padding.small, W, Size.line.medium,
                 Blitbuffer.COLOR_BLACK)
end

-- ===== Book card: the details of one book, in a framed window over the map =====

local BookCard = InputContainer:extend{
    book = nil,
}

function BookCard:init()
    local b = self.book
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.pad = Screen:scaleBySize(18)
    self.width = math.floor(math.min(sw, sh) * 0.92)
    self.inner_w = self.width - 2 * self.pad
    self.title_face = Font:getFace("smallinfofont", 22)
    self.author_face = Font:getFace("smallinfofont", 16)
    self.value_face = Font:getFace("smallinfofont", 22)
    self.label_face = Font:getFace("smallinfofont", 12)
    self.text_face = Font:getFace("smallinfofont", 14)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    self.value_h = TextWidget.getTextHeight("0", self.value_face)
    self.text_h = TextWidget.getTextHeight("0", self.text_face)
    self.title_box = TextBoxWidget:new{
        text = b.title,
        face = self.title_face,
        bold = true,
        width = self.inner_w,
        height_adjust = true,
        height = 3 * TextWidget.getTextHeight("0", self.title_face),
        height_overflow_show_ellipsis = true,
    }
    self.author_h = b.authors ~= "" and TextWidget.getTextHeight("0", self.author_face) or 0
    -- Speed of each session (the most recent ones that fit, one bar each)
    self.spark_h = Screen:scaleBySize(70)
    local min_bar = Screen:scaleBySize(4)
    local fit = math.max(1, math.floor(self.inner_w / min_bar))
    self.bars = {}
    local list = b.session_list or {}
    for i = math.max(1, #list - fit + 1), #list do
        table.insert(self.bars, list[i])
    end
    -- Sections and their heights
    local gap = Screen:scaleBySize(14)
    self.gap = gap
    self.y_title = self.pad
    self.y_author = self.y_title + self.title_box:getSize().h + Size.padding.small
    self.y_progress = self.y_author + self.author_h + gap
    self.progress_h = Screen:scaleBySize(12)
    self.y_tiles = self.y_progress + self.progress_h + self.label_h + Size.padding.small + gap
    self.tiles_h = self.value_h + self.label_h + Size.padding.small
    self.y_spark = self.y_tiles + self.tiles_h + gap + Size.padding.default
    self.y_lines = self.y_spark + self.label_h + Size.padding.small + self.spark_h + self.label_h + gap
    self.lines = self:getLines()
    self.height = self.y_lines + #self.lines * (self.text_h + Size.padding.default) + self.pad
    self.dimen = Geom:new{
        x = math.floor((sw - self.width) / 2),
        y = math.max(0, math.floor((sh - self.height) / 2)),
        w = self.width,
        h = self.height,
    }
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = full } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
end

function BookCard:getLines()
    local b = self.book
    local lines = {}
    table.insert(lines, string.format("First read %s · last read %s", os.date("%d %b %Y", b.first_time),
        os.date("%d %b %Y, %H:%M", b.last_time)))
    local parts = {}
    local font, font_secs = nil, 0
    for name, secs in pairs(b.fonts) do
        if secs > font_secs then font, font_secs = name, secs end
    end
    if font then table.insert(parts, "Mostly in " .. font) end
    if b.min_wpm and b.max_wpm > b.min_wpm then
        table.insert(parts, string.format("sessions from %d to %d wpm", b.min_wpm, b.max_wpm))
    end
    if #parts > 0 then table.insert(lines, table.concat(parts, " · ")) end
    if b.sessions > 0 then
        table.insert(lines, string.format("Average session: %s", shortDuration(b.secs / b.sessions)))
    end
    if b.ref_sessions == 0 then
        table.insert(lines, "No reference pages saved for this book, so there is no session map.")
    end
    return lines
end

-- A value over its label, centered in a column
local function paintTile(self, bb, x, y, w, value, label)
    local vw = textWidth(value, self.value_face)
    paintText(bb, value, self.value_face, x + math.floor((w - vw) / 2), y, w)
    local lw = textWidth(label, self.label_face)
    local lbl = TextWidget:new{ text = label, face = self.label_face, padding = 0, max_width = w,
                                fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    lbl:paintTo(bb, x + math.floor((w - math.min(lw, w)) / 2), y + self.value_h + Size.padding.small)
    lbl:free()
end

local function paintMuted(bb, str, face, x, y, max_width)
    local w = TextWidget:new{ text = str, face = face, padding = 0, max_width = max_width,
                              fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    w:paintTo(bb, x, y)
    w:free()
end

function BookCard:paintTo(bb, x, y)
    local b = self.book
    local d = self.dimen
    local x0, y0 = d.x, d.y
    local ix = x0 + self.pad
    local W = self.inner_w
    -- Window: white, thick black border, a light shadow on the right and bottom
    local shadow = Screen:scaleBySize(4)
    bb:paintRect(x0 + shadow, y0 + shadow, d.w, d.h, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x0, y0, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x0, y0, d.w, d.h, Size.border.thick, Blitbuffer.COLOR_BLACK)
    -- Title and author
    self.title_box:paintTo(bb, ix, y0 + self.y_title)
    if self.author_h > 0 then
        paintMuted(bb, b.authors, self.author_face, ix, y0 + self.y_author, W)
    end
    -- Progress: bar over the whole width, with the percentage under its end
    local py = y0 + self.y_progress
    local ph = self.progress_h
    bb:paintRect(ix, py, W, ph, Blitbuffer.COLOR_LIGHT_GRAY)
    local pct = b.progress or 0
    if pct > 0 then
        bb:paintRect(ix, py, math.max(2, math.floor(W * pct)), ph, Blitbuffer.COLOR_BLACK)
    end
    local ptext = b.progress and string.format("%d%% of the book", math.floor(pct * 100 + 0.5)) or "progress unknown"
    local ptw = textWidth(ptext, self.label_face)
    local ptx = math.max(ix, math.min(ix + math.floor(W * pct) - math.floor(ptw / 2), ix + W - ptw))
    paintMuted(bb, ptext, self.label_face, ptx, py + ph + Size.padding.small)
    -- Tiles: sessions, time, pages, speed
    local tiles = {
        { tostring(b.sessions), b.sessions == 1 and "session" or "sessions" },
        { shortDuration(b.secs), "time read" },
        { tostring(b.pages), "pages" },
        { b.wpm > 0 and tostring(b.wpm) or "–", "wpm" },
    }
    local ty = y0 + self.y_tiles
    local tw = math.floor(W / #tiles)
    for i, t in ipairs(tiles) do
        local tx = ix + (i - 1) * tw
        paintTile(self, bb, tx, ty, tw, t[1], t[2])
        if i > 1 then
            bb:paintRect(tx, ty + Size.padding.small, Size.line.thin, self.tiles_h - Size.padding.small,
                         Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    bb:paintRect(ix, ty + self.tiles_h + math.floor(self.gap / 2), W, Size.line.thin, Blitbuffer.COLOR_LIGHT_GRAY)
    -- Speed of each session: one bar per session, oldest on the left, dashed line at the average
    local sy = y0 + self.y_spark
    paintMuted(bb, #self.bars < #(b.session_list or {}) and
        string.format("Speed of the last %d sessions", #self.bars) or "Speed of each session",
        self.label_face, ix, sy)
    local cy = sy + self.label_h + Size.padding.small
    local base = cy + self.spark_h
    local max_wpm = 1
    for _, s in ipairs(self.bars) do if s.wpm > max_wpm then max_wpm = s.wpm end end
    local n = math.max(1, #self.bars)
    local slot = W / n
    local bgap = slot >= 6 and math.max(1, math.floor(slot / 5)) or 0
    for i, s in ipairs(self.bars) do
        if s.wpm > 0 then
            local bx = ix + math.floor((i - 1) * slot)
            local bw = math.max(1, math.floor(i * slot) - math.floor((i - 1) * slot) - bgap)
            local bh = math.max(2, math.floor(s.wpm * self.spark_h / max_wpm))
            bb:paintRect(bx, base - bh, bw, bh, i == #self.bars and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY)
        end
    end
    bb:paintRect(ix, base, W, Size.line.medium, Blitbuffer.COLOR_BLACK)
    if b.wpm > 0 then
        local ay = base - math.floor(math.min(b.wpm, max_wpm) * self.spark_h / max_wpm)
        dashedLine(bb, ix, ay, ix + W, ay, Size.line.medium, Blitbuffer.COLOR_BLACK)
    end
    paintMuted(bb, string.format("max %d wpm · dashed: average %d", max_wpm, b.wpm), self.label_face,
               ix, base + Size.line.medium + Size.padding.small, W)
    -- Text lines
    for i, line in ipairs(self.lines) do
        paintText(bb, line, self.text_face, ix, y0 + self.y_lines + (i - 1) * (self.text_h + Size.padding.default), W)
    end
end

function BookCard:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function BookCard:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
BookCard.onTapClose = BookCard.onClose
BookCard.onSwipeClose = BookCard.onClose

-- ===== Day card: one day as in the Today view of the reading-stats window, in a framed window =====
-- Adapted from the Today view (buildTodayDayView, loadTodayData and TodayChart of top_reading_sessions): the total of
-- the day and how many books, when it started and stopped, the longest reading and the best hour, a stacked chart with
-- one bar per hour split in a segment per book (the rank number of each book is also in its badge in the list) and the
-- books of the day with their time. It is built here from the sessions already loaded (every book), so the session
-- in progress is not in it. A tap on the window switches between this look and the same day by hour (one row per hour
-- with reading, each stretch read drawn inside the hour), as in the Today view. Two fingers left / right (or a swipe
-- left / right): previous / next day. A tap outside the window, a swipe up or down, a multiswipe or Back closes it.

local DAY_MAX_BOOKS = 5       -- books listed under the chart
local DAY_SESSION_GAP = 120   -- seconds: readings closer than this are one session
local DAY_COLORS = { "red", "orange", "yellow", "green", "olive", "cyan", "blue", "purple" }

-- Look of the book with the given rank: colour screens, one colour per rank; black and white, solid dark with white
-- text or white with a thick outline, alternating. Returns text colour, fill colour and border width
local function dayRankStyle(rank)
    if Screen.isColorEnabled and Screen:isColorEnabled() then
        local ok, c = pcall(Blitbuffer.colorFromName, DAY_COLORS[(rank - 1) % #DAY_COLORS + 1])
        if ok and c then return Blitbuffer.COLOR_BLACK, c, Size.border.thin end
    end
    if rank % 2 == 1 then
        return Blitbuffer.COLOR_WHITE, Blitbuffer.Color8(48), Size.border.thin
    end
    return Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Screen:scaleBySize(2)
end

-- "1h 8m" / "25m"
local function hoursMinutes(secs)
    secs = math.max(0, math.floor(tonumber(secs) or 0))
    local h, m = math.floor(secs / 3600), math.floor((secs % 3600) / 60)
    if h > 0 then return string.format("%dh %dm", h, m) end
    return string.format("%dm", m)
end

-- What the day card shows, from the sessions (times in seconds from midnight): { total, first, last, books =
-- { { id, title, seconds, rank } }, hours = { [1..24] = { [rank] = seconds } }, best_hour, best_secs, longest,
-- longest_start, day_start }, or nil when nothing was read that day
local function loadDayData(data, day)
    local dt = os.date("*t", day)
    local day_end = os.time{ year = dt.year, month = dt.month, day = dt.day + 1, hour = 0 }
    local periods, by_book = {}, {}
    for _, s in ipairs(data.sessions) do -- oldest first
        if s.start_time + s.duration > day and s.start_time < day_end then
            local a = math.max(s.start_time, day) - day
            local f = math.min(s.start_time + s.duration, day_end) - day
            if f > a then
                table.insert(periods, { book = s.id_book, s = a, f = f })
                local b = by_book[s.id_book]
                if not b then
                    b = { id = s.id_book, title = s.book.title, seconds = 0 }
                    by_book[s.id_book] = b
                end
                b.seconds = b.seconds + (f - a)
            end
        end
    end
    if #periods == 0 then return nil end
    -- Books ranked by time (1 = the longest)
    local books = {}
    for _, b in pairs(by_book) do table.insert(books, b) end
    table.sort(books, function(a, b)
        if a.seconds ~= b.seconds then return a.seconds > b.seconds end
        return a.id < b.id
    end)
    local rank_of, total = {}, 0
    for i, b in ipairs(books) do
        b.rank = i
        rank_of[b.id] = i
        total = total + b.seconds
    end
    local out = { total = total, books = books, hours = {}, day_start = day, longest = 0, longest_start = 0 }
    for h = 1, 24 do out.hours[h] = {} end
    local hour_total = {}
    local cur_s, cur_f
    for _, p in ipairs(periods) do
        if not out.first or p.s < out.first then out.first = p.s end
        if not out.last or p.f > out.last then out.last = p.f end
        local rank = rank_of[p.book]
        for h = math.floor(p.s / 3600), math.floor((p.f - 1) / 3600) do
            if h >= 0 and h < 24 then
                local sec = math.min(p.f, (h + 1) * 3600) - math.max(p.s, h * 3600)
                if sec > 0 then
                    out.hours[h + 1][rank] = (out.hours[h + 1][rank] or 0) + sec
                    hour_total[h] = (hour_total[h] or 0) + sec
                end
            end
        end
        -- Readings less than DAY_SESSION_GAP apart count as one session
        if cur_f and p.s - cur_f <= DAY_SESSION_GAP then
            cur_f = math.max(cur_f, p.f)
        else
            cur_s, cur_f = p.s, p.f
        end
        if cur_f - cur_s > out.longest then
            out.longest, out.longest_start = cur_f - cur_s, cur_s
        end
    end
    out.best_hour, out.best_secs = 0, 0
    for h, sec in pairs(hour_total) do
        if sec > out.best_secs then out.best_hour, out.best_secs = h, sec end
    end
    -- The stretches read inside each hour (seconds from the start of the hour), readings that touch merged
    out.hour_segments = {}
    for h = 1, 24 do out.hour_segments[h] = {} end
    for _, p in ipairs(periods) do
        for h = math.floor(p.s / 3600), math.floor((p.f - 1) / 3600) do
            if h >= 0 and h < 24 then
                local a = math.max(p.s, h * 3600) - h * 3600
                local b = math.min(p.f, (h + 1) * 3600) - h * 3600
                if b > a then table.insert(out.hour_segments[h + 1], { a, b }) end
            end
        end
    end
    for h = 1, 24 do
        local list = out.hour_segments[h]
        table.sort(list, function(x, y) return x[1] < y[1] end)
        local merged = {}
        for _, seg in ipairs(list) do
            local last = merged[#merged]
            if last and seg[1] <= last[2] + DAY_SESSION_GAP / 4 then
                last[2] = math.max(last[2], seg[2])
            else
                table.insert(merged, { seg[1], seg[2] })
            end
        end
        out.hour_segments[h] = merged
    end
    return out
end

-- The hours of the day on their side: one row per hour with reading (the hours without it are skipped), the hour on
-- the left, the time on the right and, between them, the hour as a light track with each stretch read drawn where it
-- happened. The axis on top is in minutes. rows = { { hour, secs } }
local function dayHourRows(info)
    local totals, rows = {}, {}
    for h = 1, 24 do
        local t = 0
        for _, sec in pairs(info.hours[h]) do t = t + sec end
        totals[h] = t
        if t >= 30 then table.insert(rows, { hour = h, secs = t }) end
    end
    if #rows == 0 then -- very little reading: every hour that has some
        for h = 1, 24 do
            if totals[h] > 0 then table.insert(rows, { hour = h, secs = totals[h] }) end
        end
    end
    return rows
end

-- Green on a colour screen, dark grey on black and white
local function dayHoursFill()
    if Screen.isColorEnabled and Screen:isColorEnabled() then
        local ok, c = pcall(Blitbuffer.colorFromName, "green")
        if ok and c then return c end
    end
    return Blitbuffer.Color8(90)
end

local function paintDayHours(bb, x, y, w, rows, segments, face, row_h, current)
    local th = TextWidget.getTextHeight("0", face)
    local gap_l = Size.padding.large
    local label_w, value_w, peak, max_secs = 0, 0, nil, 0
    for _, r in ipairs(rows) do
        label_w = math.max(label_w, textWidth("00", face))
        value_w = math.max(value_w, textWidth(hoursMinutes(r.secs), face))
        if r.secs > max_secs then max_secs, peak = r.secs, r.hour end
    end
    label_w, value_w = label_w + gap_l, value_w + gap_l
    local plot_x, plot_w = x + label_w, w - label_w - value_w
    local top = y + th + Size.padding.small
    local rows_h = #rows * row_h
    -- Soft band behind the current hour
    for i, r in ipairs(rows) do
        if r.hour == current then
            bb:paintRect(x, top + (i - 1) * row_h, w, row_h, Blitbuffer.Color8(0xEE))
        end
    end
    -- Grid: 0, 30 and 60 minutes, the axis on top
    for i = 0, 2 do
        local gx = plot_x + math.floor(plot_w * i / 2)
        bb:paintRect(gx, top, Size.line.thin, rows_h, i == 0 and COLOR_MUTED or COLOR_TRACK)
        local str = tostring(30 * i)
        local tx = math.max(x, math.min(gx - math.floor(textWidth(str, face) / 2), x + w - textWidth(str, face)))
        paintColored(bb, str, face, tx, y, COLOR_MUTED)
    end
    local fill = dayHoursFill()
    local bar_h = math.floor(row_h * 0.62)
    local border = Size.border.thin
    for i, r in ipairs(rows) do
        local ry = top + (i - 1) * row_h
        local by = ry + math.floor((row_h - bar_h) / 2)
        bb:paintRect(plot_x, by, plot_w, bar_h, COLOR_TRACK)
        for _, seg in ipairs(segments[r.hour] or {}) do
            local sx = plot_x + math.floor(plot_w * seg[1] / 3600)
            local sw = math.max(3, math.floor(plot_w * (seg[2] - seg[1]) / 3600 + 0.5))
            sw = math.min(sw, plot_x + plot_w - sx)
            bb:paintRect(sx, by, sw, bar_h, Blitbuffer.COLOR_BLACK)
            if sw - 2 * border > 0 and bar_h - 2 * border > 0 then
                bb:paintRect(sx + border, by + border, sw - 2 * border, bar_h - 2 * border, fill)
            end
        end
        local ty = ry + math.floor((row_h - th) / 2)
        local ls = string.format("%02d", r.hour - 1)
        paintColored(bb, ls, face, x + label_w - gap_l - textWidth(ls, face), ty,
                     r.hour == current and Blitbuffer.COLOR_BLACK or COLOR_MUTED, r.hour == current or r.hour == peak)
        local vs = hoursMinutes(r.secs)
        paintColored(bb, vs, face, x + w - textWidth(vs, face), ty, Blitbuffer.COLOR_BLACK)
    end
end

-- Stacked bars of the day: one per hour, as tall as the minutes read in it, a segment per book (bottom: book 1)
local function paintDayChart(bb, x, y, w, h, hours, nb_books, face)
    local th = TextWidget.getTextHeight("0", face)
    local totals, max_total = {}, 0
    for i = 1, 24 do
        local t = 0
        for _, sec in pairs(hours[i]) do t = t + sec end
        totals[i] = t
        if t > max_total then max_total = t end
    end
    local max_min = max_total / 60
    -- Axis maximum in minutes: 15, 30, 60, or a multiple of 60
    local y_max = (max_min <= 15 and 15) or (max_min <= 30 and 30) or (math.ceil(max_min / 60) * 60)
    local gap_l = Size.padding.large
    local axis_w = textWidth(tostring(y_max), face) + gap_l
    local plot_top = y + th + Size.padding.small
    local plot_h = h - (th + Size.padding.small) - th - gap_l
    local plot_x, plot_w = x + axis_w, w - axis_w
    local base = plot_top + plot_h
    local slot = plot_w / 24
    local bar_w = math.max(2, math.floor(slot * 0.74))
    -- Grid: 0, half and full scale, with their labels
    for i = 0, 2 do
        local gy = base - math.floor(plot_h * i / 2)
        bb:paintRect(plot_x, gy, plot_w, Size.line.thin, i == 0 and COLOR_MUTED or COLOR_TRACK)
        local str = tostring(math.floor(y_max * i / 2))
        paintColored(bb, str, face, plot_x - gap_l - textWidth(str, face), gy - math.floor(th / 2), COLOR_MUTED)
    end
    for i = 1, 24 do
        local cx = plot_x + math.floor((i - 0.5) * slot)
        local bx = cx - math.floor(bar_w / 2)
        local cursor = base
        for rank = 1, nb_books do
            local sec = hours[i][rank]
            if sec and sec > 0 then
                local sh = math.max(2, math.floor(plot_h * (sec / 60) / y_max + 0.5))
                local _fg, fill, border = dayRankStyle(rank)
                local sy = cursor - sh
                local b = math.min(border, math.floor(bar_w / 2), math.floor(sh / 2))
                bb:paintRect(bx, sy, bar_w, sh, Blitbuffer.COLOR_BLACK)
                if b > 0 and sh - 2 * b > 0 then
                    bb:paintRect(bx + b, sy + b, bar_w - 2 * b, sh - 2 * b, fill)
                end
                cursor = sy
            end
        end
        if totals[i] >= 30 and cursor < base then
            local str = tostring(math.floor(totals[i] / 60 + 0.5))
            paintColored(bb, str, face, cx - math.floor(textWidth(str, face) / 2), cursor - th - 1, Blitbuffer.COLOR_BLACK)
        end
        if (i - 1) % 3 == 0 then
            local str = string.format("%02d", i - 1)
            paintColored(bb, str, face, cx - math.floor(textWidth(str, face) / 2), base + gap_l, COLOR_MUTED)
        end
    end
end

local DayCard = InputContainer:extend{
    modal = true,
    day = nil,    -- midnight timestamp of the day
    parent = nil, -- the LibrarySessionMap (its data)
    mode = "today", -- "today" (stacked chart and books) or "today_hours" (one row per hour)
}

function DayCard:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.pad = Screen:scaleBySize(18)
    self.width = math.floor(math.min(sw, sh) * 0.94)
    self.inner_w = self.width - 2 * self.pad
    self.title_face = Font:getFace("smallinfofont", 20)
    self.hero_face = Font:getFace("smallinfofont", 34)
    self.sub_face = Font:getFace("smallinfofont", 18)
    self.value_face = Font:getFace("smallinfofont", 20)
    self.label_face = Font:getFace("smallinfofont", 12)
    self.chart_face = Font:getFace("smallinfofont", 13)
    self.text_face = Font:getFace("smallinfofont", 15)
    self.title_h = TextWidget.getTextHeight("0", self.title_face)
    self.hero_h = TextWidget.getTextHeight("0", self.hero_face)
    self.sub_h = TextWidget.getTextHeight("0", self.sub_face)
    self.value_h = TextWidget.getTextHeight("0", self.value_face)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    self.text_h = TextWidget.getTextHeight("0", self.text_face)
    self.badge = self.text_h + Screen:scaleBySize(6)
    self.row_h = self.badge + Size.padding.large
    self.first_day = midnight(self.parent.data.sessions[1].start_time)
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = full } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
            MultiSwipeClose = { GestureRange:new{ ges = "multiswipe", range = full } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- Data and layout of the day shown (again after changing day: the number of books changes the height)
function DayCard:build()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.info = loadDayData(self.parent.data, self.day)
    self.title = os.date("%A %d %B %Y", self.day)
    local h = self.pad + self.title_h + Size.padding.large
    if not self.info then
        h = h + self.sub_h + Size.padding.large + self.pad
    else
        self.tiles_h = self.value_h + Size.padding.small + self.label_h
        h = h + self.hero_h + Size.padding.large + self.tiles_h + Size.padding.large
        if self.mode == "today_hours" then
            -- One row per hour with reading; the rows get thinner when they would not fit
            local ch = TextWidget.getTextHeight("0", self.chart_face)
            self.hour_rows = dayHourRows(self.info)
            local head = ch + Size.padding.small
            local natural = math.max(Screen:scaleBySize(26), ch + Size.padding.default)
            self.hour_row_h = math.max(ch + 2, math.min(natural,
                math.floor((math.floor(sh * 0.45) - head) / math.max(1, #self.hour_rows))))
            self.chart_h = head + #self.hour_rows * self.hour_row_h + Size.padding.small
            h = h + self.chart_h + self.pad
        else
            self.chart_h = math.min(Screen:scaleBySize(200), math.floor(sh * 0.26))
            local shown = math.min(#self.info.books, DAY_MAX_BOOKS)
            self.more = #self.info.books - shown
            h = h + self.chart_h + Size.padding.large + shown * self.row_h
                + (self.more > 0 and (self.label_h + Size.padding.large) or 0) + self.pad
        end
    end
    self.height = h
    self.dimen = Geom:new{
        x = math.floor((sw - self.width) / 2),
        y = math.max(0, math.floor((sh - self.height) / 2)),
        w = self.width,
        h = self.height,
    }
end

function DayCard:paintTo(bb, x, y)
    local d = self.dimen
    local x0, y0 = d.x, d.y
    local ix, W = x0 + self.pad, self.inner_w
    -- Window: white, thick black border, a light shadow on the right and bottom
    local shadow = Screen:scaleBySize(4)
    bb:paintRect(x0 + shadow, y0 + shadow, d.w, d.h, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x0, y0, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x0, y0, d.w, d.h, Size.border.thick, Blitbuffer.COLOR_BLACK)
    local cy = y0 + self.pad
    paintColored(bb, self.title, self.title_face, ix, cy, COLOR_MUTED, true, W)
    cy = cy + self.title_h + Size.padding.large
    local info = self.info
    if not info then
        local str = "No reading this day"
        paintColored(bb, str, self.sub_face, ix + math.floor((W - math.min(W, textWidth(str, self.sub_face))) / 2), cy,
                     Blitbuffer.COLOR_BLACK, true, W)
        return
    end
    local function clock(secs) return os.date("%H:%M", info.day_start + secs) end
    -- The total of the day, big, and how many books
    local total = string.format("%dh %02dm", math.floor(info.total / 3600), math.floor((info.total % 3600) / 60))
    local nb = #info.books
    local books = string.format("%d %s", nb, nb == 1 and "book" or "books")
    local gap = Size.padding.large
    local tw, bw = textWidth(total, self.hero_face), textWidth(books, self.sub_face)
    local hx = ix + math.max(0, math.floor((W - tw - gap - bw) / 2))
    paintColored(bb, total, self.hero_face, hx, cy, Blitbuffer.COLOR_BLACK, true)
    paintColored(bb, books, self.sub_face, hx + tw + gap, cy + self.hero_h - self.sub_h - Size.padding.small, COLOR_MUTED, true)
    cy = cy + self.hero_h + Size.padding.large
    -- Started, last read, longest reading and best hour
    paintTiles(bb, ix, cy, W, {
        { clock(info.first), "Started" },
        { clock(info.last), "Last read" },
        { hoursMinutes(info.longest), "Longest " .. clock(info.longest_start) },
        { hoursMinutes(info.best_secs), string.format("Best hour %02d", info.best_hour) },
    }, self.value_face, self.label_face, self.value_h)
    cy = cy + self.tiles_h + Size.padding.large
    if self.mode == "today_hours" then
        -- The same day by hour (the current hour has a band when the day is today)
        local now = os.date("*t")
        local d = os.date("*t", self.day)
        local is_today = d.year == now.year and d.yday == now.yday
        paintDayHours(bb, ix, cy, W, self.hour_rows, info.hour_segments, self.chart_face, self.hour_row_h,
                      is_today and (now.hour + 1) or nil)
        return
    end
    -- Chart of the hours
    paintDayChart(bb, ix, cy, W, self.chart_h, info.hours, nb, self.chart_face)
    cy = cy + self.chart_h + Size.padding.large
    -- The books: rank in a badge, title with a bar (share of the longest book), time on the right
    local longest = info.books[1].seconds
    local time_w = Screen:scaleBySize(70)
    local text_w = W - self.badge - time_w - 2 * Size.padding.large
    local shown = math.min(nb, DAY_MAX_BOOKS)
    for i = 1, shown do
        local b = info.books[i]
        local fg, fill, border = dayRankStyle(b.rank)
        local ry = cy + (i - 1) * self.row_h
        local radius = Screen:scaleBySize(6)
        roundedRect(bb, ix, ry, self.badge, self.badge, Blitbuffer.COLOR_BLACK, radius)
        roundedRect(bb, ix + border, ry + border, self.badge - 2 * border, self.badge - 2 * border, fill,
                    math.max(0, radius - border))
        local rs = tostring(b.rank)
        paintColored(bb, rs, self.text_face, ix + math.floor((self.badge - textWidth(rs, self.text_face)) / 2),
                     ry + math.floor((self.badge - self.text_h) / 2), fg, true)
        local tx = ix + self.badge + Size.padding.large
        paintText(bb, b.title, self.text_face, tx, ry, text_w)
        local bar_h = Screen:scaleBySize(5)
        local by = ry + self.text_h + Size.padding.small
        roundedRect(bb, tx, by, text_w, bar_h, COLOR_TRACK, math.floor(bar_h / 2))
        roundedRect(bb, tx, by, math.max(bar_h, math.floor(text_w * (longest > 0 and b.seconds / longest or 0))), bar_h,
                    Blitbuffer.Color8(30), math.floor(bar_h / 2))
        local ts = hoursMinutes(b.seconds)
        paintColored(bb, ts, self.text_face, ix + W - textWidth(ts, self.text_face), ry, Blitbuffer.COLOR_BLACK, true)
    end
    if self.more > 0 then
        paintColored(bb, string.format("+ %d more", self.more), self.label_face, ix,
                     cy + shown * self.row_h, COLOR_MUTED)
    end
end

-- Previous (-1) / next (+1) day: not past today, not before the first session
function DayCard:move(step)
    local t = os.date("*t", self.day)
    local nd = midnight(os.time{ year = t.year, month = t.month, day = t.day + step, hour = 12 })
    if nd > midnight(os.time()) or nd < self.first_day then return true end
    self.day = nd
    local old = self.dimen
    self:build()
    UIManager:setDirty("all", "ui", old) -- the old window may have been taller
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function DayCard:onTwoFingerSwipe(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return true
end

function DayCard:onSwipeClose(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return self:onClose()
end

function DayCard:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function DayCard:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
DayCard.onMultiSwipeClose = DayCard.onClose

-- A tap on the window: today <-> today by hour (as in the Today view); outside the window: close
function DayCard:onTapClose(_, ges)
    local d, p = self.dimen, ges and ges.pos
    if not p or p.x < d.x or p.x >= d.x + d.w or p.y < d.y or p.y >= d.y + d.h then
        return self:onClose()
    end
    if not self.info then return true end -- nothing to switch on an empty day
    self.mode = self.mode == "today_hours" and "today" or "today_hours"
    local old = self.dimen
    self:build()
    UIManager:setDirty("all", "ui", old)
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

-- ===== Month card: one month as a calendar, in a framed window over the calendar view =====
-- Adapted from the month view ("Reading Days": MonthGrid and buildMonthView) of the reading-stats window: rounded day
-- squares with their number, weekday letters on top, today with a dark ring, days to come as an outline, the legend
-- and a summary line under it. The squares use the levels of this calendar (< 15m ... 1h +), so a month looks the same
-- here as in the six months. Two fingers left / right (or a swipe left / right): previous / next month. A tap on a day
-- read: its sessions (DayCard). A tap outside the window, a swipe down, a multiswipe or a key closes it.

local MonthCard = InputContainer:extend{
    modal = true,
    year = nil,
    month = nil,
    parent = nil, -- the LibrarySessionMap (its data, and the window of a day)
}

function MonthCard:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.pad = Screen:scaleBySize(18)
    self.width = math.floor(math.min(sw, sh) * 0.94)
    self.inner_w = self.width - 2 * self.pad
    self.title_face = Font:getFace("smallinfofont", 22)
    self.num_face = Font:getFace("smallinfofont", 15)
    self.letter_face = Font:getFace("smallinfofont", 13)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.sum_face = Font:getFace("smallinfofont", 14)
    self.title_h = TextWidget.getTextHeight("0", self.title_face)
    self.num_h = TextWidget.getTextHeight("0", self.num_face)
    self.letter_h = TextWidget.getTextHeight("0", self.letter_face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.sum_h = TextWidget.getTextHeight("0", self.sum_face)
    self.first_key = monthKey(os.date("*t", self.parent.data.sessions[1].start_time))
    self.now_key = monthKey(os.date("*t", os.time()))
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = full } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
            MultiSwipeClose = { GestureRange:new{ ges = "multiswipe", range = full } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- Layout and totals of the month shown (again after changing month: the number of rows changes)
function MonthCard:build()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local year, month = self.year, self.month
    local data = self.parent.data
    self.step = math.min(math.floor(self.inner_w / 7), Screen:scaleBySize(56))
    self.sq_gap = math.max(2, math.floor(self.step * 0.1))
    local first = os.time{ year = year, month = month, day = 1, hour = 12 }
    self.lead = (os.date("*t", first).wday + 5) % 7 -- Monday = 0
    self.nb_days = os.date("*t", os.time{ year = year, month = month + 1, day = 0, hour = 12 }).day
    self.rows = math.ceil((self.lead + self.nb_days) / 7)
    -- Totals of the month (days already lived)
    local today = midnight(os.time())
    local secs, days_read = 0, 0
    for d = 1, self.nb_days do
        local day = os.time{ year = year, month = month, day = d, hour = 0 }
        local s = data.day_secs[day]
        if s and day <= today then
            secs = secs + s
            if dayLevel(s) > 0 then days_read = days_read + 1 end
        end
    end
    local current = monthKey({ year = year, month = month }) == self.now_key
    if secs > 0 then
        self.summary = string.format("%s  ·  %d %s  ·  %s a day", shortDuration(secs), days_read,
            days_read == 1 and "day read" or "days read",
            shortDuration(secs / (current and tonumber(os.date("%d")) or self.nb_days)))
    else
        self.summary = "Nothing read this month"
    end
    self.title = FULL_MONTH_NAMES[month] .. " " .. year
    self.head_h = self.letter_h + Size.padding.large
    self.legend_h = self.small_h
    self.height = self.pad + self.title_h + Size.padding.large + self.head_h + self.rows * self.step
                  + Size.padding.large + self.legend_h + Size.padding.large + self.sum_h + self.pad
    self.dimen = Geom:new{
        x = math.floor((sw - self.width) / 2),
        y = math.max(0, math.floor((sh - self.height) / 2)),
        w = self.width,
        h = self.height,
    }
    self.day_hits = {}
end

function MonthCard:paintTo(bb, x, y)
    local d = self.dimen
    local x0, y0 = d.x, d.y
    self.day_hits = {}
    -- Window: white, thick black border, a light shadow on the right and bottom
    local shadow = Screen:scaleBySize(4)
    bb:paintRect(x0 + shadow, y0 + shadow, d.w, d.h, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x0, y0, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x0, y0, d.w, d.h, Size.border.thick, Blitbuffer.COLOR_BLACK)
    local ix = x0 + self.pad
    local W = self.inner_w
    -- Title
    paintColored(bb, self.title, self.title_face, ix, y0 + self.pad, Blitbuffer.COLOR_BLACK, true, W)
    -- Weekday letters, then the days
    local step, gap = self.step, self.sq_gap
    local size = step - gap
    local radius = math.floor(size / 4)
    local ring = math.max(2, Screen:scaleBySize(2))
    local grid_w = 7 * step - gap
    local gx = ix + math.floor((W - grid_w) / 2)
    local ly = y0 + self.pad + self.title_h + Size.padding.large
    local letters = { "M", "T", "W", "T", "F", "S", "S" }
    for c = 0, 6 do
        local lw = textWidth(letters[c + 1], self.letter_face)
        paintColored(bb, letters[c + 1], self.letter_face, gx + c * step + math.floor((size - lw) / 2), ly, COLOR_MUTED)
    end
    local gy = ly + self.head_h
    local today = midnight(os.time())
    local data = self.parent.data
    for dnum = 1, self.nb_days do
        local idx = self.lead + dnum - 1
        local cx = gx + (idx % 7) * step
        local cy = gy + math.floor(idx / 7) * step
        local day = os.time{ year = self.year, month = self.month, day = dnum, hour = 0 }
        local str = tostring(dnum)
        local nx = cx + math.floor((size - textWidth(str, self.num_face)) / 2)
        local ny = cy + math.floor((size - self.num_h) / 2)
        if day > today then
            -- A day still to come: only an outline and a light number
            roundedRect(bb, cx, cy, size, size, COLOR_TRACK, radius)
            roundedRect(bb, cx + Size.border.thin, cy + Size.border.thin, size - 2 * Size.border.thin,
                        size - 2 * Size.border.thin, Blitbuffer.COLOR_WHITE, math.max(0, radius - Size.border.thin))
            paintColored(bb, str, self.num_face, nx, ny, Blitbuffer.Color8(0x96))
        else
            local level = dayLevel(data.day_secs[day])
            local fill = Blitbuffer.Color8(LEVEL_FILL[level])
            if level > 0 then
                table.insert(self.day_hits, { x = cx, y = cy, w = step, h = step, day = day })
            end
            if day == today then
                roundedRect(bb, cx, cy, size, size, Blitbuffer.COLOR_BLACK, radius)
                roundedRect(bb, cx + ring, cy + ring, size - 2 * ring, size - 2 * ring, fill, math.max(0, radius - ring))
            else
                roundedRect(bb, cx, cy, size, size, fill, radius)
            end
            local fg = (level >= 3 and Blitbuffer.COLOR_WHITE) or (level == 0 and COLOR_MUTED) or Blitbuffer.COLOR_BLACK
            paintColored(bb, str, self.num_face, nx, ny, fg, day == today)
        end
    end
    -- Legend, centered: [] < 15m  [] < 30m  [] < 1h  [] 1h +
    local ey = gy + self.rows * step + Size.padding.large
    local sq = math.floor(self.small_h * 0.85)
    local item_gap = Size.padding.large + Size.padding.default
    local legend_w = 0
    for i, label in ipairs(LEGEND_LABELS) do
        legend_w = legend_w + sq + Size.padding.small + textWidth(label, self.small_face) + (i > 1 and item_gap or 0)
    end
    local lx = x0 + math.floor((self.width - legend_w) / 2)
    for level = 1, 4 do
        roundedRect(bb, lx, ey + math.floor((self.small_h - sq) / 2), sq, sq, Blitbuffer.Color8(LEVEL_FILL[level]),
                    math.floor(sq / 4))
        lx = lx + sq + Size.padding.small
        lx = lx + paintColored(bb, LEGEND_LABELS[level], self.small_face, lx, ey, COLOR_MUTED) + item_gap
    end
    -- Summary, centered
    local sy = ey + self.legend_h + Size.padding.large
    local tw = math.min(W, textWidth(self.summary, self.sum_face))
    paintColored(bb, self.summary, self.sum_face, x0 + math.floor((self.width - tw) / 2), sy, COLOR_MUTED, false, W)
end

-- Previous (-1) / next (+1) month: not past the current month, not before the first session
function MonthCard:move(step)
    local key = monthKey({ year = self.year, month = self.month }) + step
    if key > self.now_key or key < self.first_key then return true end
    self.year, self.month = math.floor(key / 12), key % 12 + 1
    local old = self.dimen
    self:build()
    UIManager:setDirty("all", "ui", old) -- the old window may have been taller
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

local function monthStep(direction)
    return (direction == "west" and -1) or (direction == "east" and 1) or nil
end

function MonthCard:onTwoFingerSwipe(_, ges)
    local step = monthStep(ges and ges.direction)
    if step then return self:move(step) end
    return true
end

function MonthCard:onSwipeClose(_, ges)
    local direction = ges and ges.direction
    if direction == "south" then return self:onClose() end
    local step = monthStep(direction)
    if step then return self:move(step) end
    return true
end

function MonthCard:onTapClose(_, ges)
    local d = self.dimen
    local p = ges and ges.pos
    if not p or p.x < d.x or p.x >= d.x + d.w or p.y < d.y or p.y >= d.y + d.h then
        return self:onClose() -- outside the window
    end
    for _, h in ipairs(self.day_hits) do
        if p.x >= h.x and p.x < h.x + h.w and p.y >= h.y and p.y < h.y + h.h then
            self.parent:showDaySessions(h.day)
            break
        end
    end
    return true
end

function MonthCard:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function MonthCard:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
MonthCard.onMultiSwipeClose = MonthCard.onClose

-- ===== Heatmap card: the reading heatmap of the reading-stats window, in a framed window over the calendar =====
-- Adapted from the "Reading Heatmap" view (HeatmapGrid and buildHeatmapView of top_reading_sessions): one grid per year
-- (January 1st to December 31st, newest first), one column per week and one row per weekday (Monday first), the
-- month names on top, rounded squares, days still to come as an outline, the year with its time and days read on
-- its title row. The squares use the levels of the calendar (< 15m ... 1h +), so a day looks the same here and
-- there. Opened with a long press on the calendar. A tap on a month (a day square or the month name) closes it and
-- leaves the calendar on the screen that has that month (everything of the calendar keeps working). Two fingers left
-- / right (or a swipe left / right): older / newer years. A tap outside the window, a swipe up or down, a
-- multiswipe or Back closes it.

local HEATMAP_YEARS = 4     -- years shown at a time, newest first
local HEATMAP_MAX_COLS = 54 -- columns of the widest year: every year gets the same square size

local HeatmapCard = InputContainer:extend{
    modal = true,
    parent = nil, -- the LibrarySessionMap (its data, and the calendar to go back to)
}

function HeatmapCard:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.pad = Screen:scaleBySize(18)
    self.width = math.floor(math.min(sw, sh) * 0.94)
    self.inner_w = self.width - 2 * self.pad
    self.title_face = Font:getFace("smallinfofont", 20)
    self.year_face = Font:getFace("smallinfofont", 18)
    self.total_face = Font:getFace("smallinfofont", 13)
    self.label_face = Font:getFace("smallinfofont", 11)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.title_h = TextWidget.getTextHeight("0", self.title_face)
    self.year_h = TextWidget.getTextHeight("0", self.year_face)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    local now = os.date("*t")
    self.now_year = now.year
    self.first_year = os.date("*t", self.parent.data.sessions[1].start_time).year
    self.newest = self.now_year -- newest year of the page shown
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = full } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
            MultiSwipeClose = { GestureRange:new{ ges = "multiswipe", range = full } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- One year: its squares (column, row, level, month), the month marks and its totals. Weeks start on Monday.
function HeatmapCard:buildYear(year)
    local data = self.parent.data
    local today = midnight(os.time())
    local start_t = os.time{ year = year, month = 1, day = 1, hour = 12 }
    local end_t = os.time{ year = year, month = 12, day = 31, hour = 12 }
    local offset = (os.date("*t", start_t).wday - 2) % 7 -- Monday = 0
    local info = { year = year, cells = {}, marks = {}, total = 0, active = 0, cols = 1 }
    local index, ts = offset, start_t
    while ts <= end_t do
        local d = os.date("*t", ts)
        local day = midnight(ts)
        local col, row = math.floor(index / 7), index % 7
        local secs = data.day_secs[day] or 0
        local level = dayLevel(secs)
        table.insert(info.cells, { col = col, row = row, level = level, month = d.month, future = day > today })
        if day <= today and level > 0 then
            info.total = info.total + secs
            info.active = info.active + 1
        end
        if d.day == 1 then table.insert(info.marks, { col = col, month = d.month }) end
        info.cols = col + 1
        index = index + 1
        ts = ts + 86400
    end
    return info
end

-- Data and layout of the page of years shown (again after changing page: the number of years changes the height)
function HeatmapCard:build()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.label_w = Screen:scaleBySize(16)
    self.cell = math.max(4, math.min(math.floor((self.inner_w - self.label_w) / HEATMAP_MAX_COLS), Screen:scaleBySize(30)))
    self.gap = self.cell < 12 and 1 or math.max(2, math.floor(self.cell * 0.14))
    self.years = {}
    local oldest = math.max(self.first_year, self.newest - HEATMAP_YEARS + 1)
    local y = self.pad + self.title_h + Size.padding.large
    local head_h = math.max(self.year_h, TextWidget.getTextHeight("0", self.total_face))
    for year = self.newest, oldest, -1 do
        local info = self:buildYear(year)
        info.y = y                                   -- title row of the year (relative to the window)
        info.gy = y + head_h + Size.padding.small + self.label_h + Size.padding.small -- first row of squares
        y = info.gy + 7 * self.cell + Size.padding.large + Size.padding.default
        table.insert(self.years, info)
    end
    self.head_h = head_h
    self.legend_y = y
    self.height = y + self.small_h + self.pad
    self.title = oldest == self.newest and tostring(oldest) or string.format("%d – %d", oldest, self.newest)
    self.dimen = Geom:new{
        x = math.floor((sw - self.width) / 2),
        y = math.max(0, math.floor((sh - self.height) / 2)),
        w = self.width,
        h = self.height,
    }
end

function HeatmapCard:paintTo(bb, x, y)
    local d = self.dimen
    local x0, y0 = d.x, d.y
    local ix, W = x0 + self.pad, self.inner_w
    -- Window: white, thick black border, a light shadow on the right and bottom
    local shadow = Screen:scaleBySize(4)
    bb:paintRect(x0 + shadow, y0 + shadow, d.w, d.h, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x0, y0, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x0, y0, d.w, d.h, Size.border.thick, Blitbuffer.COLOR_BLACK)
    paintColored(bb, "Reading heatmap  ·  " .. self.title, self.title_face, ix, y0 + self.pad, COLOR_MUTED, true, W)
    local size = self.cell - self.gap
    local radius = math.floor(size / 4)
    local ring = math.max(2, Screen:scaleBySize(2))
    local today = midnight(os.time())
    local letters = { [1] = "T", [3] = "T", [5] = "S" } -- Tuesday, Thursday and Saturday, as in the reading-stats window
    for _, yr in ipairs(self.years) do
        -- Title row: the year on the left, its time and days read on the right
        local str = tostring(yr.year)
        paintColored(bb, str, self.year_face, ix, y0 + yr.y, yr.year == self.now_year and Blitbuffer.COLOR_BLACK or COLOR_MUTED, true)
        local tot = yr.active > 0 and string.format("%s  ·  %d %s", shortDuration(yr.total), yr.active,
            yr.active == 1 and "day read" or "days read") or "Nothing read"
        local tw = math.min(W - textWidth(str, self.year_face) - Size.padding.large, textWidth(tot, self.total_face))
        paintColored(bb, tot, self.total_face, ix + W - tw, y0 + yr.y + self.head_h - TextWidget.getTextHeight("0", self.total_face),
                     COLOR_MUTED, false, tw)
        -- Month names over the column where each month starts, weekday letters, squares
        local gx = ix + self.label_w
        local ly = y0 + yr.gy - self.label_h - Size.padding.small
        for _, mark in ipairs(yr.marks) do
            paintColored(bb, MONTH_NAMES[mark.month], self.label_face, gx + mark.col * self.cell, ly, COLOR_MUTED)
        end
        for r, letter in pairs(letters) do
            paintColored(bb, letter, self.label_face, ix,
                         y0 + yr.gy + r * self.cell + math.floor((self.cell - self.label_h) / 2), COLOR_MUTED)
        end
        for _, c in ipairs(yr.cells) do
            local cx, cy = gx + c.col * self.cell, y0 + yr.gy + c.row * self.cell
            if c.future then
                roundedRect(bb, cx, cy, size, size, COLOR_TRACK, radius)
                roundedRect(bb, cx + Size.border.thin, cy + Size.border.thin, size - 2 * Size.border.thin,
                            size - 2 * Size.border.thin, Blitbuffer.COLOR_WHITE, math.max(0, radius - Size.border.thin))
            else
                roundedRect(bb, cx, cy, size, size, Blitbuffer.Color8(LEVEL_FILL[c.level]), radius)
            end
        end
    end
    -- Legend, aligned to the right: [] < 15m  [] < 30m  [] < 1h  [] 1h +
    local ey = y0 + self.legend_y
    local sq = math.floor(self.small_h * 0.85)
    local item_gap = Size.padding.large + Size.padding.default
    local legend_w = 0
    for i, label in ipairs(LEGEND_LABELS) do
        legend_w = legend_w + sq + Size.padding.small + textWidth(label, self.small_face) + (i > 1 and item_gap or 0)
    end
    local lx = ix + W - legend_w
    for level = 1, 4 do
        roundedRect(bb, lx, ey + math.floor((self.small_h - sq) / 2), sq, sq, Blitbuffer.Color8(LEVEL_FILL[level]),
                    math.floor(sq / 4))
        lx = lx + sq + Size.padding.small
        lx = lx + paintColored(bb, LEGEND_LABELS[level], self.small_face, lx, ey, COLOR_MUTED) + item_gap
    end
end

-- The month (key, see monthKey) under a screen position (on a square or on the month names), or nil. Months still
-- to come and months before the first session give nil.
function HeatmapCard:getMonthAt(p)
    local d = self.dimen
    local gx = d.x + self.pad + self.label_w
    for _, yr in ipairs(self.years) do
        local top = d.y + yr.gy - self.label_h - Size.padding.small -- the row of month names
        local bottom = d.y + yr.gy + 7 * self.cell
        if p.y >= top and p.y < bottom then
            local col = math.floor((p.x - gx) / self.cell)
            if col < 0 or col >= yr.cols then return nil end
            local month
            if p.y < d.y + yr.gy then
                -- on the names: the month whose name starts at or before this column
                for _, mark in ipairs(yr.marks) do
                    if mark.col <= col then month = mark.month end
                end
            else
                local row = math.floor((p.y - d.y - yr.gy) / self.cell)
                for _, c in ipairs(yr.cells) do
                    if c.col == col and c.row == row then month = c.month break end
                end
            end
            if not month then return nil end
            local key = monthKey({ year = yr.year, month = month })
            local now_key = monthKey(os.date("*t", os.time()))
            if key > now_key or key < monthKey(os.date("*t", self.parent.data.sessions[1].start_time)) then return nil end
            return key
        end
    end
end

-- Older (-1) / newer (+1) years
function HeatmapCard:move(step)
    local new = self.newest + step * HEATMAP_YEARS
    if step < 0 and new < self.first_year + HEATMAP_YEARS - 1 and self.newest - HEATMAP_YEARS < self.first_year then
        return true -- nothing older
    end
    if new > self.now_year then return true end
    self.newest = new
    local old = self.dimen
    self:build()
    UIManager:setDirty("all", "ui", old) -- the old window may have been taller
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function HeatmapCard:onTwoFingerSwipe(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return true
end

function HeatmapCard:onSwipeClose(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return self:onClose()
end

function HeatmapCard:onTapClose(_, ges)
    local d, p = self.dimen, ges and ges.pos
    if not p or p.x < d.x or p.x >= d.x + d.w or p.y < d.y or p.y >= d.y + d.h then
        return self:onClose() -- outside the window
    end
    local key = self:getMonthAt(p)
    if key then
        UIManager:close(self)
        self.parent:showCalendarMonth(key) -- back to the calendar, on the screen of that month
    end
    return true
end

function HeatmapCard:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function HeatmapCard:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
HeatmapCard.onMultiSwipeClose = HeatmapCard.onClose

-- ===== Widget =====

local VIEWS = { "books", "calendar", "sessions", "months", "speed", "hours", "fonts" }
local VIEW_TITLES = {
    books = "Books",
    calendar = "Calendar",
    sessions = "Sessions",
    months = "Months",
    speed = "Speed",
    hours = "Time of day",
    fonts = "Fonts",
}
local VIEW_CLASSES = {
    books = LibraryBooks,
    calendar = LibraryCalendar,
    sessions = LibrarySessions,
    months = LibraryMonths,
    speed = LibrarySpeed,
    hours = LibraryHours,
    fonts = LibraryFonts,
}

local function nextIn(list, current)
    for i, v in ipairs(list) do
        if v == current then return list[i % #list + 1] end
    end
    return list[1]
end

local function prevIn(list, current)
    for i, v in ipairs(list) do
        if v == current then return list[(i - 2) % #list + 1] end
    end
    return list[1]
end

local LibrarySessionMap = InputContainer:extend{
    data = nil,
    pti = nil, -- the PageTextInfo plugin (to open the session map of a book)
}

function LibrarySessionMap:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.covers_fullscreen = true
    if Device:isTouchDevice() then
        local range = self.dimen
        self.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = range } },
            Swipe = { GestureRange:new{ ges = "swipe", range = range } },
            MultiSwipe = { GestureRange:new{ ges = "multiswipe", range = range } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = range } },
            Hold = { GestureRange:new{ ges = "hold", range = range } },
        }
    end
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            ScrollPageUp = { { Device.input.group.PgBack } },
            ScrollPageDown = { { Device.input.group.PgFwd } },
        }
    end
    self.title_bar = TitleBar:new{
        fullscreen = true,
        title = VIEW_TITLES.books,
        subtitle = "All books",
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:setView(nextIn(VIEWS, self.view_mode)) end,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    self.summary_frame = LibraryHeader:new{ width = self.dimen.w, data = self.data }
    self.content_top = self.title_bar:getHeight() + self.summary_frame:getSize().h
    self.content_height = self.dimen.h - self.content_top - Size.margin.small
    self.views = {} -- built when first shown, then kept (they remember their screen)
    self.view_mode = "books"
    self:refreshView()
end

function LibrarySessionMap:refreshView()
    if not VIEW_TITLES[self.view_mode] then self.view_mode = "books" end
    self.title_bar:setTitle(VIEW_TITLES[self.view_mode], true)
    local view = self.views[self.view_mode]
    if not view then
        view = VIEW_CLASSES[self.view_mode]:new{
            width = self.dimen.w,
            height = self.content_height,
            parent = self,
        }
        self.views[self.view_mode] = view
    end
    self.view_widget = view
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            self.title_bar,
            self.summary_frame,
            view,
        },
    }
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function LibrarySessionMap:setView(mode)
    self.view_mode = mode
    self:refreshView()
end

function LibrarySessionMap:showBookDetails(b)
    UIManager:show(BookCard:new{ book = b })
end

-- Book under a tap or a long press in the books view (or nil)
function LibrarySessionMap:getBookAt(ges)
    if self.view_mode == "books" and self.view_widget and ges.pos.y >= self.content_top then
        return self.view_widget:getBookAt(ges.pos.x, ges.pos.y)
    end
end

-- A day (midnight timestamp) as in the Today view of the reading-stats window, in a window over this one
function LibrarySessionMap:showDaySessions(day)
    UIManager:show(DayCard:new{ day = day, parent = self })
end

-- A month (key, see monthKey) as a calendar, in a window over this one
function LibrarySessionMap:showMonth(key)
    UIManager:show(MonthCard:new{ year = math.floor(key / 12), month = key % 12 + 1, parent = self })
end

-- The reading heatmap (all the years), in a window over this one
function LibrarySessionMap:showHeatmap()
    UIManager:show(HeatmapCard:new{ parent = self })
end

-- Back to the calendar on the screen that has the month `key` (a tap on a month of the heatmap)
function LibrarySessionMap:showCalendarMonth(key)
    if self.view_mode ~= "calendar" then self:setView("calendar") end
    if self.view_widget and self.view_widget.showMonth then self.view_widget:showMonth(key) end
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function LibrarySessionMap:onTap(_, ges)
    -- Taps never change the view. In the calendar: on a day with reading, its sessions; on the rest of a month, the month
    if self.view_mode == "calendar" and self.view_widget and ges.pos.y >= self.content_top then
        local day = self.view_widget:getDayAt(ges.pos.x, ges.pos.y)
        if day then
            self:showDaySessions(day)
        else
            local key = self.view_widget:getMonthAt(ges.pos.x, ges.pos.y)
            if key then self:showMonth(key) end
        end
        return true
    end
    -- In the books view: on a book, its session map (over this one)
    local b = self:getBookAt(ges)
    if b then
        if b.ref_sessions > 0 and self.pti and self.pti.onShowSessionBookMapForBook then
            self.pti:onShowSessionBookMapForBook(b.id, b.title, b.authors)
        else
            self:showBookDetails(b)
        end
    end
    return true
end

function LibrarySessionMap:onHold(_, ges)
    -- Long press on the calendar: the reading heatmap
    if self.view_mode == "calendar" and ges.pos.y >= self.content_top then
        self:showHeatmap()
        return true
    end
    -- Long press on a book: its details
    local b = self:getBookAt(ges)
    if b then self:showBookDetails(b) end
    return true
end

function LibrarySessionMap:onSwipe(_, ges)
    local direction = ges.direction
    -- One finger: left / right = next / previous view, up = next page of the view, down = close.
    -- Two fingers left / right turn the pages of the view, and so does one finger left / right at the very bottom
    -- (BOTTOM_SWIPE_RATIO). When the view has a single screen, the bottom changes the view like the rest.
    local turn = bottomSwipeDir(ges)
    local view = self.view_widget
    if turn and view and view.hasScreens and view:hasScreens() then
        return self:scrollView(turn)
    end
    if direction == "west" then
        self:setView(nextIn(VIEWS, self.view_mode))
    elseif direction == "east" then
        self:setView(prevIn(VIEWS, self.view_mode))
    elseif direction == "north" then
        return self:onScrollPageDown()
    elseif direction == "south" then
        return self:onClose()
    end
    return true
end

-- Two fingers left / right: next / previous page of the view. Up / down: nothing here
-- (and nothing below gets them)
function LibrarySessionMap:onTwoFingerSwipe(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then
        return self:onScrollPageDown()
    elseif direction == "east" then
        return self:onScrollPageUp()
    end
    return true
end

function LibrarySessionMap:scrollView(dir)
    local view = self.view_widget
    if view and view.scrollScreen then
        view:scrollScreen(dir)
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
    return true
end

function LibrarySessionMap:onScrollPageDown()
    return self:scrollView(1)
end

function LibrarySessionMap:onScrollPageUp()
    return self:scrollView(-1)
end

function LibrarySessionMap:onMultiSwipe()
    return self:onClose()
end

function LibrarySessionMap:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "full")
    return true
end

function LibrarySessionMap.show(pti)
    local data, err = loadData()
    if not data then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    UIManager:show(LibrarySessionMap:new{ data = data, pti = pti })
end

-- ===== Entry point =====

return function(PageTextInfo)
    function PageTextInfo:onShowLibrarySessionMap()
        local ok, err = xpcall(LibrarySessionMap.show, debug and debug.traceback or tostring, self)
        if not ok then
            logger.warn("LibrarySessionMap error:", err)
            UIManager:show(InfoMessage:new{ text = "Library session map error:\n" .. tostring(err):sub(1, 600) })
        end
        return true
    end
end

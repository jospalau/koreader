-- ==========================================================================
-- Requires
-- ==========================================================================

-- Core / device
local Device = require("device")
local Screen = require("device").screen
local Size = require("ui/size")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")

-- Widgets
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local FrameContainer = require("ui/widget/container/framecontainer")
local left_container = require("ui/widget/container/leftcontainer")
local right_container = require("ui/widget/container/rightcontainer")
local center_container = require("ui/widget/container/centercontainer")
local bottom_container = require("ui/widget/container/bottomcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextWidget = require("ui/widget/textwidget")

-- TextWidget that can draw its text rotated 90 degrees (reads bottom to top) with invert = true.
-- Self-contained: works with the stock TextWidget. invert is switched off while the base
-- TextWidget is called, so a modified TextWidget that rotates on its own does not rotate twice.
local RotatedTextWidget = TextWidget:extend{
    invert = false,
}

function RotatedTextWidget:getSize()
    local inv = self.invert
    self.invert = false
    local size = TextWidget.getSize(self)
    self.invert = inv
    if inv then
        return Geom:new{ w = size.h, h = size.w }
    end
    return size
end

function RotatedTextWidget:paintTo(bb, x, y)
    if not self.invert then
        return TextWidget.paintTo(self, bb, x, y)
    end
    self.invert = false
    local tmp, rot
    local ok, err = pcall(function()
        local size = TextWidget.getSize(self)
        local w, h = math.ceil(size.w), math.ceil(size.h)
        if w <= 0 or h <= 0 then return end
        -- 1. Text drawn normally on a white buffer
        tmp = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        tmp:fill(Blitbuffer.COLOR_WHITE)
        TextWidget.paintTo(self, tmp, 0, 0)
        -- 2. Rotated 90 degrees counter-clockwise into an alpha buffer: (i, j) -> (j, w-1-i)
        --    dark pixels become opaque, white ones transparent (antialiasing kept)
        rot = Blitbuffer.new(h, w, Blitbuffer.TYPE_BB8A)
        local fg = (self.fgcolor or Blitbuffer.COLOR_BLACK):getColor8().a
        for i = 0, w - 1 do
            for j = 0, h - 1 do
                local v = tmp:getPixel(i, j):getColor8().a
                rot:setPixel(j, w - 1 - i, Blitbuffer.Color8A(fg, 255 - v))
            end
        end
        -- 3. Only the text is painted, the background (picture, page) stays
        bb:alphablitFrom(rot, x, y, 0, 0, h, w)
    end)
    if tmp then tmp:free() end
    if rot then rot:free() end
    self.invert = true
    if not ok then
        require("logger").warn("TopBar: rotated text failed:", err)
    end
end
-- Bold markers of the PTF format. Only the modified TextWidget understands them: with the stock one they are
-- empty, so the text is shown without bold instead of with the raw marker characters (or crashing on nil)
local PTF_BOLD_START = TextWidget.PTF_BOLD_START and "\u{FFF2}" or ""
local PTF_BOLD_END = TextWidget.PTF_BOLD_END and "\u{FFF3}" or ""
local BD = require("ui/bidi")
local ProgressWidget = require("ui/widget/progresswidget")

-- ==========================================================================
-- Alternative progress bar (the line at the top of the bar)
-- ==========================================================================
-- It used to be drawn by a modified ui/widget/progresswidget.lua of KOReader (the "altbar" branch of its
-- paintTo). Now it is drawn here, so the top bar works with the stock progresswidget.lua and a KOReader
-- update that replaces that file does not break it. The drawing is the same as in the modified file:
--   - a thin fixed line: the middle third of the progress line, across the whole width
--   - the progress line: altbar_line_thickness thick, from the left up to the percentage
--   - ticks (chapters), altbar_ticks_height high, centered on the line: white the ones already read
--     (they cut the progress line), black the ones ahead
--   - option 2 (show_percentage): a small text above the end of the progress line (time_spent_book)
-- With altbar off, the stock drawing of ProgressWidget is used.
local AltProgressWidget = ProgressWidget:extend{
    altbar = nil,
    show_percentage = nil,
    time_spent_book = nil,
    altbar_ticks_height = 0,
    altbar_line_thickness = 0,
}

function AltProgressWidget:paintTo(bb, x, y)
    if not self.altbar then
        return ProgressWidget.paintTo(self, bb, x, y)
    end
    local my_size = self:getSize()
    if not self.dimen then
        self.dimen = Geom:new{ x = x, y = y, w = my_size.w, h = my_size.h }
    else
        self.dimen.x = x
        self.dimen.y = y
        self.dimen.w = my_size.w
        self.dimen.h = my_size.h
    end
    if self.dimen.w == 0 or self.dimen.h == 0 then return end

    local mirrored = BD.mirroredUILayout()
    if self.invert_direction then mirrored = not mirrored end

    local margin_h, margin_v, border = self.margin_h or 0, self.margin_v or 0, self.bordersize or 0
    local fill_width = my_size.w - 2 * (margin_h + border)
    local fill_y = y + margin_v + border
    local fill_height = my_size.h - 2 * (margin_v + border)
    local inner_x = x + margin_h + border

    -- Background of the widget itself (1 px high in the top bar: updateStyle(false, 1))
    if (self.radius or 0) == 0 then
        bb:paintRect(x, y, my_size.w, my_size.h, self.bordercolor)
        bb:paintRect(inner_x, fill_y, math.ceil(fill_width), math.ceil(fill_height), self.bgcolor)
    else
        bb:paintRoundedRect(x, y, my_size.w, my_size.h, self.bgcolor, self.radius)
        bb:paintBorder(math.floor(x), math.floor(y), my_size.w, my_size.h, border, self.bordercolor, self.radius)
    end

    -- Alternate pages (non-linear flows), as in the stock widget
    if self.alt and self.alt[1] ~= nil and self.last and self.last > 0 then
        for i = 1, #self.alt do
            local tick_x = fill_width * ((self.alt[i][1] - 1) / self.last)
            local width = fill_width * (self.alt[i][2] / self.last)
            if mirrored then tick_x = fill_width - tick_x - width end
            bb:paintRect(inner_x + math.floor(tick_x), fill_y, math.ceil(width), math.ceil(fill_height), self.altcolor)
        end
    end

    local pct = self.percentage
    local thick = self.altbar_line_thickness or 0
    if pct and pct >= 0 and pct <= 1 then
        local fill_x = inner_x
        if self.fill_from_right or (mirrored and not self.fill_from_right) then
            fill_x = math.floor(fill_x + fill_width * (1 - pct))
        end
        -- Fixed line: the middle third of the progress line
        bb:paintRect(fill_x, math.ceil(y - thick / 2 + thick / 3), self.width, math.ceil(thick / 3), self.bordercolor)
        -- Progress line
        bb:paintRect(fill_x, math.ceil(y - thick / 2), math.ceil(fill_width * pct), thick, self.bordercolor)
    end

    -- Ticks: white where already read (they cut the progress line), black ahead
    if self.ticks and self.last and self.last > 0 then
        local pageno = self.ui and self.ui.view and self.ui.view.footer and self.ui.view.footer.pageno
        local th = self.altbar_ticks_height or 0
        for _, tick in ipairs(self.ticks) do
            local tick_x = fill_width * (tick / self.last)
            if mirrored then tick_x = fill_width - tick_x end
            tick_x = math.floor(tick_x)
            local read = pageno and tick <= pageno
            bb:paintRect(inner_x + tick_x, math.ceil(y - th / 2), self.tick_width, th,
                read and Blitbuffer.COLOR_WHITE or self.bordercolor)
        end
    end

    -- Option 2: the text above the end of the progress line
    if pct and pct >= 0 and pct <= 1 and self.show_percentage and self.time_spent_book and self.time_spent_book ~= "" then
        local RenderText = require("ui/rendertext")
        local face_w = Font:getFace("myfont3", 10) or Font:getFace("cfont", 10)
        local face = Font:getFace("myfont3", 8) or Font:getFace("cfont", 8)
        local width_text = RenderText:sizeUtf8Text(0, Screen:getWidth(), face_w, self.time_spent_book, true).x
        RenderText:renderUtf8Text(bb, x + math.ceil(fill_width * pct) - width_text / 2, y - 4, face, self.time_spent_book, true)
    end
end

local InfoMessage = require("ui/widget/infomessage")
local MultiInputDialog = require("ui/widget/multiinputdialog")

-- Utilities and data
local _ = require("gettext")
local T = require("ffi/util").template
local ffiUtil = require("ffi/util")
local datetime = require("datetime")
local Math = require("optmath")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")

-- ==========================================================================
-- CornerIcon
-- ==========================================================================

-- Corner mark in the right corner of the screen. setText() takes the mode:
--   "free_double_tap" / "vocabulary" / "" (nothing)
-- and the setting "corner_mark_style" (Top bar menu) takes the design:
--                 free_double_tap           vocabulary
--   "classic":    solid triangle (dog-ear)  triangle with a white diagonal stripe
--   "bracket":    an L in the corner        two nested L
--   "symbols":    two dots (two taps)       the same two dots, underlined (highlight)
-- It sits in the top right corner, or in the bottom right one when the caller
-- paints it in the lower half of the screen (the bar is at the top or the
-- bookmark dog-ear is showing). It is drawn with plain rectangles, so there are
-- no fonts or image files, and it keeps the small part of the TextWidget
-- interface the top bar uses (setText, getSize, paintTo, free).
local CORNER_MARK_SIZE = 28 -- in dp, change it to make the mark bigger or smaller
-- Android (curved screen): the edges are hidden by the curve, so the mark is bigger to stay visible
local CORNER_MARK_SIZE_ANDROID = 44

local function cornerMarkSize()
    return Screen:scaleBySize(Device:isAndroid() and CORNER_MARK_SIZE_ANDROID or CORNER_MARK_SIZE)
end

local CornerIcon = Widget:extend{
    kind = "",
}

-- Read once and kept in the class, so the marks of the file manager (which has no top bar settings
-- loaded) use the same design. The menu changes CornerIcon.style directly
local function cornerMarkStyle()
    if CornerIcon.style == nil then
        local settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/topbar.lua")
        CornerIcon.style = settings:readSetting("corner_mark_style") or "classic"
    end
    return CornerIcon.style
end

function CornerIcon:init()
    self.dimen = Geom:new()
end

function CornerIcon:setText(kind)
    self.kind = kind or ""
end

function CornerIcon:getSize()
    if self.kind == "" then return Geom:new{ w = 0, h = 0 } end
    local size = cornerMarkSize()
    return Geom:new{ w = size, h = size }
end

function CornerIcon:paintTo(bb, x, y)
    if self.kind == "" then return end
    local size = cornerMarkSize()
    local width, height = Screen:getWidth(), Screen:getHeight()
    local top = y < height / 2
    self.dimen.x, self.dimen.y = x, y
    local style = cornerMarkStyle()
    if style == "bracket" then
        self:paintBracket(bb, size, top)
        return
    elseif style == "symbols" then
        self:paintSymbols(bb, size, top)
        return
    end
    local stripe = math.max(2, math.floor(size * 0.25)) -- width of the stripe and of the gap
    -- One row at a time: a row is shorter the further it is from the corner
    for i = 0, size - 1 do
        local row_w = size - i
        local row_y = top and i or (height - 1 - i)
        if self.kind == "vocabulary" then
            -- outer band along the long side, a gap, then the inner triangle
            local band = math.min(stripe, row_w)
            bb:paintRect(width - row_w, row_y, band, 1, Blitbuffer.COLOR_BLACK)
            local inner = row_w - math.min(2 * stripe, row_w)
            if inner > 0 then
                bb:paintRect(width - inner, row_y, inner, 1, Blitbuffer.COLOR_BLACK)
            end
        else
            bb:paintRect(width - row_w, row_y, row_w, 1, Blitbuffer.COLOR_BLACK)
        end
    end
end

-- A black rectangle placed from the corner: "right" pixels away from the right edge and "edge" pixels away
-- from the top (or bottom) edge, so every design mirrors itself in the lower corner
local function paintFromCorner(bb, top, right, edge, w, h)
    local x = Screen:getWidth() - right - w
    local y = top and edge or (Screen:getHeight() - edge - h)
    bb:paintRect(x, y, w, h, Blitbuffer.COLOR_BLACK)
end

-- L shaped frame of the corner
function CornerIcon:paintBracket(bb, size, top)
    local t = math.max(2, math.floor(size * 0.16)) -- thickness
    local len = math.floor(size * 0.80)            -- length of the arms
    local inset = math.floor(size * 0.12)          -- away from the edges (curved screens)
    local count = self.kind == "vocabulary" and 2 or 1
    for n = 0, count - 1 do
        local o = inset + n * 2 * t -- the inner L leaves a white gap as wide as the line
        local arm = len - n * 2 * t
        paintFromCorner(bb, top, o, o, arm, t) -- horizontal
        paintFromCorner(bb, top, o, o, t, arm) -- vertical
    end
end

-- Two dots for the two taps; for the vocabulary the same dots, underlined like a highlighted word
function CornerIcon:paintSymbols(bb, size, top)
    local inset = math.floor(size * 0.12)
    local r = math.max(2, math.floor(size * 0.17))
    local gap = math.max(2, math.floor(size * 0.12))
    local t = math.max(2, math.floor(size * 0.13))
    local d = 2 * r + 1
    local dots_edge = inset
    if self.kind == "vocabulary" then
        -- the line is under the dots in both corners, so in the lower one the dots move up
        local line_edge = inset
        if top then
            line_edge = inset + d + t
        else
            dots_edge = inset + 2 * t
        end
        paintFromCorner(bb, top, inset, line_edge, 2 * d + gap, t)
    end
    for n = 0, 1 do
        local right = inset + n * (d + gap)
        -- a disc, one row at a time
        for dy = -r, r do
            -- r + 0.5: no single pixel sticking out at the top and bottom
            local hw = math.floor(math.sqrt((r + 0.5) * (r + 0.5) - dy * dy))
            paintFromCorner(bb, top, right + r - hw, dots_edge + r + dy, 2 * hw + 1, 1)
        end
    end
end

function CornerIcon:free()
end

-- ==========================================================================
-- TopBar: class definition
-- ==========================================================================

-- self[4] = self.topbar in readerview.lua

local TopBar = WidgetContainer:extend{
    name = "Topbar",
    --is_enabled = G_reader_settings:isTrue("show_top_bar"),
    -- start_session_time = os.time(),
    -- initial_read_today = getReadToday(),
    -- initial_read_month = getReadThisMonth(),

    MARGIN_SIDES = Screen:scaleBySize(10),
    -- El margen de las pantallas, flushed o recessed no es perfecto. La pantalla suele empezar un poco más arriba en casi todos los dispositivos estando un poco por debajo del bezel
    -- Al menos los Kobos y el Boox Palma
    -- Podemos cambiar los márgenes
    -- Para verlo en detalle, es mejor no poner ningún estilo en las barras de progreso
    MARGIN_TOP = Screen:scaleBySize(9),
    MARGIN_BOTTOM = Screen:scaleBySize(9),
}

-- ==========================================================================
-- Local helpers
-- ==========================================================================

local getMem = function()
    -- local cmd = "cat /proc/$(pgrep luajit | head -1)/statm | awk '{ print $2 }'"
    -- local std_out = io.popen(cmd, "r")
    -- if std_out then
    --     local output = std_out:read("*all")
    --     std_out:close()
    --     return true, output
    -- end
    local stat = io.open("/proc/self/stat", "r")
    if stat == nil then return end

    local util = require("util")
    local t = util.splitToArray(stat:read("*line"), " ")
    stat:close()

    if #t == 0 then return 0 end

    return Math.round(tonumber(t[24]) / 256)
end

-- ==========================================================================
-- Statistics (statistics.sqlite3)
-- ==========================================================================

function TopBar:getReadingStreak()
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"

    local conn = SQ3.open(db_location)

    local exists = conn:rowexec("SELECT name FROM sqlite_master WHERE type='table' AND name='page_stat_data'")
    if exists == nil then
        conn:close()
        return 0
    end

    -- Get all distinct reading days as a comma-separated string
    local days_str = conn:rowexec([[
        SELECT GROUP_CONCAT(day) FROM (
            SELECT DISTINCT date(start_time, 'unixepoch', 'localtime') as day
            FROM page_stat_data
            ORDER BY day DESC
        )
    ]])

    conn:close()

    if not days_str then return 0 end

    local streak = 0
    local today = os.date("%Y-%m-%d")
    local expected = today

    for day in days_str:gmatch("[^,]+") do
        if day == expected then
            streak = streak + 1
            local t = os.time({
                year  = tonumber(expected:sub(1,4)),
                month = tonumber(expected:sub(6,7)),
                day   = tonumber(expected:sub(9,10)) - 1,
            })
            expected = os.date("%Y-%m-%d", t)
        else
            break
        end
    end

    return streak
end

function TopBar:getReadToday()
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    -- user_duration_format = "letters"

    local conn = SQ3.open(db_location)



    local sql_stmt = [[
        SELECT sum(sum_duration)
        FROM    (
                     SELECT sum(duration)    AS sum_duration
                     FROM   page_stat
                     WHERE  DATE(start_time,'unixepoch','localtime') = DATE('now', '0 day', 'localtime')
                     GROUP  BY id_book, page
                );
    ]]

    local read_today = conn:rowexec(string.format(sql_stmt))

    conn:close()

    if read_today == nil then
        read_today = 0
    end
    read_today = tonumber(read_today)


    return read_today
end

function TopBar:getReadTodayThisMonth(title)
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    -- user_duration_format = "letters"

    local conn = SQ3.open(db_location)

    local sql_stmt = ""

    -- For some reason, in the PocketBook platform when date is transformed to localtime, the time is 27 seconds behind
    -- $ date -d @1717016400
    -- Wed May 29 23:59:33 +03 2024
    -- It is not big deal, but it has been fixed for time read today to have accurate time
    if Device:isPocketBook() then
        sql_stmt = [[
            SELECT sum(duration)
            FROM wpm_stat_data
                WHERE DATE(start_time + 27, 'unixepoch', 'localtime') = DATE('now', '0 day', 'localtime')
        ]]
    else
        sql_stmt = [[
            SELECT sum(duration)
            FROM wpm_stat_data
                WHERE DATE(start_time, 'unixepoch', 'localtime') = DATE('now', '0 day', 'localtime')
        ]]
    end

    local read_today = conn:rowexec(string.format(sql_stmt))

    local sql_stmt = [[
        SELECT sum(duration)
        FROM wpm_stat_data
            WHERE DATE(start_time, 'unixepoch', 'localtime') >= DATE('now', 'localtime', 'start of month')
    ]]



    local read_month = conn:rowexec(sql_stmt)

    sql_stmt ="SELECT avg(wpm) FROM wpm_stat_data where wpm > 0"
    local avg_wpm = conn:rowexec(sql_stmt)

    if avg_wpm == nil then
        avg_wpm = 0
    end

    if title:match("'") then title = title:gsub("'", "''") end

    conn = SQ3.open(db_location)
    sql_stmt = "SELECT id FROM book where title like 'titles' order by id desc LIMIT 1;"
    local id_book = conn:rowexec(sql_stmt:gsub("titles", title))


    if id_book == nil then
        id_book = 0
    end
    id_book = tonumber(id_book)

    sql_stmt ="SELECT SUM(duration) FROM wpm_stat_data where id_book = ibp"


    local total_time_book = conn:rowexec(sql_stmt:gsub("ibp", id_book))

    if total_time_book == nil then
        total_time_book = 0
    end

    total_time_book = tonumber(total_time_book)

    sql_stmt ="SELECT COUNT(id_book) FROM wpm_stat_data where id_book = ibp"


    local sessions_current_book = conn:rowexec(sql_stmt:gsub("ibp", id_book))

    if sessions_current_book == nil then
        sessions_current_book = 0
    end

    sessions_current_book = tonumber(sessions_current_book)



    local sql_stmt = [[
        SELECT sum(duration)
        FROM wpm_stat_data
            WHERE DATE(start_time, 'unixepoch', 'localtime')
            BETWEEN DATE('now', 'localtime', 'start of month', '-1 month')
            AND DATE('now', 'localtime', 'start of month')
    ]]

    local read_last_month = conn:rowexec(sql_stmt)

    if read_last_month == nil then
        read_last_month = 0
    end
    read_last_month = tonumber(read_last_month)


    local sql_stmt = [[
        SELECT sum(duration)
        FROM wpm_stat_data
            WHERE strftime('%Y',DATE(datetime(start_time,'unixepoch'))) = 'year'
    ]]


    local read_year = conn:rowexec(sql_stmt:gsub("year", os.date("*t").year))

    if read_year == nil then
        read_year = 0
    end
    read_year = tonumber(read_year)

    conn:close()
    if read_today == nil then
        read_today = 0
    end
    read_today = tonumber(read_today)

    if read_month == nil then
        read_month = 0
    end
    read_month = tonumber(read_month)

    return read_today, read_month, total_time_book, avg_wpm, sessions_current_book, read_last_month, read_year
end

function TopBar:getReadThisYearSoFar()
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    -- user_duration_format = "letters"

    local conn = SQ3.open(db_location)



    local sql_stmt = "SELECT name FROM sqlite_master WHERE type='table' AND name='wpm_stat_data'"
    local exists_table = conn:rowexec(sql_stmt)
    local stats_table = {}
    if exists_table == nil then
        return 0
    end

    sql_stmt = [[
        SELECT sum(duration) AS sum_duration
        FROM   wpm_stat_data
        WHERE  DATE(start_time,'unixepoch','localtime') >= DATE('now', '-%d day','localtime');
    ]]

    local read_this_year = conn:rowexec(string.format(sql_stmt, os.date("*t").yday))

    if read_this_year == nil then
        read_this_year = 0
    end
    read_this_year = tonumber(read_this_year)

    if self.ui and self.ui.document and self.start_session_time then
        read_this_year = read_this_year + (os.time() - self.start_session_time)
    end
    conn:close()
    return math.ceil((read_this_year / 60 / 60) - (os.date("*t").yday * 2))

end

function TopBar:getTotalRead()
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    -- user_duration_format = "letters"

    local conn = SQ3.open(db_location)

    local sql_stmt = "SELECT name FROM sqlite_master WHERE type='table' AND name='wpm_stat_data'"
    local exists_table = conn:rowexec(sql_stmt)
    local stats_table = {}
    if exists_table == nil then
        return 0
    end

    local sql_stmt = [[
        SELECT sum(duration)
        FROM page_stat_data
    ]]

    local read_total = conn:rowexec(string.format(sql_stmt))

    conn:close()

    if read_total == nil then
        read_total = 0
    end
    read_total = tonumber(read_total)

    local Math = require("optmath")
    return Math.round(read_total / 60 / 60 / 24)
end

function TopBar:getBooksOpened()
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    -- user_duration_format = "letters"

    local conn = SQ3.open(db_location)

    local sql_stmt = "SELECT name FROM sqlite_master WHERE type='table' AND name='wpm_stat_data'"
    local exists_table = conn:rowexec(sql_stmt)
    local stats_table = {}
    if exists_table == nil then
        return 0
    end

    sql_stmt = [[
        SELECT count(id)
        FROM book
    ]]

    local total_books = conn:rowexec(string.format(sql_stmt))

    conn:close()

    if total_books == nil then
        total_books = 0
    end
    total_books = tonumber(total_books)

    return total_books
end

function TopBar:getTodayBookStats()
    local now_t = os.date("*t")
    local start_today_time = os.time{year=now_t.year, month=now_t.month, day=now_t.day, hour=0, min=0, sec=0}

    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local conn = SQ3.open(db_location)
    local sql_stmt = [[
        SELECT IFNULL(sum(duration), 0), IFNULL(sum(total_pages), 0)
        FROM   wpm_stat_data
        WHERE  start_time >= %d
    ]]
    local today_duration, today_pages =  conn:rowexec(string.format(sql_stmt, start_today_time))
    conn:close()
    if today_pages == nil then
        today_pages = 0
    end
    if today_duration == nil then
        today_duration = 0
    end
    today_duration = tonumber(today_duration)
    today_pages = tonumber(today_pages)

    return today_duration, today_pages
end

-- ==========================================================================
-- Book metadata
-- ==========================================================================

function TopBar:getDateAndVersion()
    local date_and_version_file_path = "./dateandversion"
    local date_and_version = io.open(date_and_version_file_path, "r")
    if date_and_version == nil then return "No dateandversion file" end

    local t = date_and_version:read("*line")
    return t
end

function TopBar:getPublicationDateBook()
    if not self.ui then return end
    local file_type = string.lower(string.match(self.ui.document.file, ".+%.([^.]+)") or "")
    if file_type == "epub" then
        local css_text = self.ui.document:getDocumentFileContent("OPS/styles/stylesheet.css")
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("stylesheet.css")
        end
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("OEBPS/css/style.css")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i css
        -- epub/css/
        -- epub/css/core.css
        -- epub/css/se.css
        -- epub/css/local.css
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("epub/css/core.css")
        end

        local opf_text = self.ui.document:getDocumentFileContent("OPS/Miscellaneous/content.opf")
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OPS/volume.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("volume.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/Miscellaneous/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i content
        -- epub/content.opf
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("epub/content.opf")
        end

        if opf_text == nil or not string.gmatch(opf_text, "<dc:date>(.-)</dc:date>")(1) then
            return ""
        else
            return string.gmatch(opf_text, "<dc:date>(.-)</dc:date>")(1):sub(1, 4)
        end
    end
end

function TopBar:getOriginBook()
    if not self.ui then return end
    local file_type = string.lower(string.match(self.ui.document.file, ".+%.([^.]+)") or "")
    if file_type == "epub" then
        local css_text = self.ui.document:getDocumentFileContent("OPS/styles/stylesheet.css")
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("stylesheet.css")
        end
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("OEBPS/css/style.css")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i css
        -- epub/css/
        -- epub/css/core.css
        -- epub/css/se.css
        -- epub/css/local.css
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("epub/css/core.css")
        end

        local opf_text = self.ui.document:getDocumentFileContent("OPS/Miscellaneous/content.opf")
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OPS/volume.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("volume.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/volume.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/Miscellaneous/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i content
        -- epub/content.opf
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("epub/content.opf")
        end

        local origin = string.match(opf_text, "<opf:meta property=\"calibre:user_metadata\">(.-)</opf:meta>")
        if origin ~= nil then
            origin = string.match(origin, "\"#origin\": {(.-)}")
            if origin ~= nil then
                origin = string.match(origin, " \"#value#\": \".-\"")
                origin = string.match(origin, ": .*")
                origin = origin:sub(4,origin:len() - 1)
            end
        end
        return origin
    end
end

-- ==========================================================================
-- Typography helpers
-- ==========================================================================

function TopBar:getXHeightRangeLabel(size_pt, xh_mm)
    local perfect_min = 1.7     -- A partir de aquí empieza a ser cómodo
    local perfect_max = 1.85    -- Más allá empieza a parecer visualmente grande
    local label

    if xh_mm < perfect_min then
      label = "low"
    elseif xh_mm <= perfect_max then
      label = "perfect"
    else
      label = "too big"
    end

    return string.format("fS: %.2fpt, xH: %.2fmm (%.2f–%.2f) [%s]", size_pt, xh_mm, perfect_min, perfect_max, label)
end

-- ==========================================================================
-- Lifecycle and session
-- ==========================================================================

function TopBar:init()
    if self.fm then return end
    self:initTypography()
    if not self.settings then self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/topbar.lua") end
    -- This is done in readerui.lua because the topbar is started in ReaderView when the menu has not yet been started by ReaderUI
    -- if not self.fm then
    --     self.ui.menu:registerToMainMenu(self)
    -- end
    -- La inicialización del objeto ocurre una única vez pero el método init ocurre cada vez que abrimos el documento
    TopBar.is_enabled = self.settings:isTrue("show_top_bar")
    -- TopBar.alt_bar = true
    if TopBar.preserved_start_session_time then
        self.start_session_time = TopBar.preserved_start_session_time
        TopBar.preserved_start_session_time = nil
    end

    if TopBar.preserved_initial_read_today then
        self.initial_read_today = TopBar.preserved_initial_read_today
        TopBar.preserved_initial_read_today = nil
    end

    if TopBar.preserved_initial_read_month then
        self.initial_read_month = TopBar.preserved_initial_read_month
        TopBar.preserved_initial_read_month = nil
    end

    if TopBar.preserved_initial_read_last_month then
        self.initial_read_last_month = TopBar.preserved_initial_read_last_month
        TopBar.preserved_initial_read_last_month = nil
    end

    if TopBar.preserved_initial_read_year then
        self.initial_read_year = TopBar.preserved_initial_read_year
        TopBar.preserved_initial_read_year = nil
    end

    if TopBar.preserved_initial_total_time_book then
        self.initial_total_time_book = TopBar.preserved_initial_total_time_book
        TopBar.preserved_initial_total_time_book = nil
    end

    if TopBar.preserved_avg_wpm ~= nil then
        self.avg_wpm = TopBar.preserved_avg_wpm
        TopBar.preserved_avg_wpm = nil
    end

    if TopBar.preserved_sessions_current_book ~= nil then
        self.sessions_current_book = TopBar.preserved_sessions_current_book
        TopBar.preserved_sessions_current_book = nil
    end

    if TopBar.preserved_show_alt_bar ~= nil then
        TopBar.alt_bar = TopBar.preserved_show_alt_bar
        TopBar.preserved_show_alt_bar = nil
    else
        TopBar.alt_bar = true
    end

    if TopBar.preserved_altbar_line_thickness ~= nil then
        TopBar.altbar_line_thickness = TopBar.preserved_altbar_line_thickness
        TopBar.preserved_altbar_line_thickness = nil
    else
        TopBar.altbar_line_thickness = 9
    end

    if TopBar.preserved_altbar_ticks_height ~= nil then
        TopBar.altbar_ticks_height = TopBar.preserved_altbar_ticks_height
        TopBar.preserved_altbar_ticks_height = nil
    else
        TopBar.altbar_ticks_height = 7
    end

    if TopBar.preserved_option ~= nil then
        TopBar.option = TopBar.preserved_option
        TopBar.preserved_option = nil
    else
        TopBar.option = 1
    end

    if TopBar.preserved_init_page ~= nil then
        self.init_page = TopBar.preserved_init_page
        TopBar.preserved_init_page = nil
    else
        self.init_page = nil
    end

    if TopBar.preserved_init_page_screens ~= nil then
        self.init_page_screens = TopBar.preserved_init_page_screens
        TopBar.preserved_init_page_screens = nil
    else
        self.init_page_screens = nil
    end

    if TopBar.preserved_initial_battery_lvl then
        self.initial_battery_lvl = TopBar.preserved_initial_battery_lvl
        TopBar.preserved_initial_battery_lvl = nil
    end

    self.ui:registerPostReaderReadyCallback(function()
        self.ui.menu:registerToMainMenu(self)
        if os.time() - self.start_session_time < 5 then
            self.start_session_time = os.time()
        end

        self:toggleBar()
        UIManager:nextTick(function()
            self.onPageUpdate = function(this, pageno)
                -- legibility: time of the session and measuring the page (also with bookends on)
                if self.legi then pcall(self.legi.onPageUpdate, self.legi) end
                if self.ui.bookends and self.ui.bookends.enabled then
                    return
                end
                self:toggleBar()
                return
            end
            -- the first page counts too: the session time starts now, not at the first page turn
            if self.legi then pcall(self.legi.onPageUpdate, self.legi) end
            -- self:toggleBar()
        end)
    end)

    self.daily_time_goal = self.settings:readSetting("daily_time_goal", 120)
    self.daily_pages_goal = self.settings:readSetting("daily_pages_goal", 120)

    self.space_after_alt_bar = self.settings:readSetting("space_after_alt_bar", 12)
end

-- ==========================================================================
-- Every minute: new day and refresh
-- ==========================================================================
-- It was in a modified readerfooter.lua (its auto refresh of every minute), lost when KOReader replaced that file.
-- Now the top bar does it itself, in every mode, with nothing to switch on:
--   1. statistics:checkNewDay() (only in my statistics plugin): after midnight it saves the session of the day
--      before and starts a new one; then resetSession() puts the counters of the top bar (today, month, year,
--      session) at the new day. So the session is split at 00:00-00:01 even without turning the page.
--   2. Top bar on or minimal: toggleBar() and a repaint of the top and bottom strips (session time, time left of
--      the daily goal...). Hidden: no repaint, nothing of the bar is shown.
-- The repaint is done only when the reader is the top widget (nothing over it), as the old code did.
-- Runs at second 1 of every minute; stopped while suspended and when the document is closed.
function TopBar:minuteTickBody()
    if not (self.ui and self.ui.document) then return end
    local st = self.ui.statistics
    local new_day = false
    if st and st.checkNewDay then
        local ok, res = pcall(st.checkNewDay, st)
        if not ok then require("logger").warn("TopBar tick: checkNewDay failed:", res) end
        new_day = ok and res
        if new_day then pcall(self.resetSession, self) end
    else
        require("logger").warn("TopBar tick: no statistics module")
    end
    -- Repaint only in the reader (no menu or dialog on top)
    local top_wg = UIManager:getTopmostVisibleWidget() or {}
    if top_wg.name ~= "ReaderUI" then return end
    local pti = self.ui.pagetextinfo
    local mode = TopBar.is_enabled and "on" or "minimal"
    if pti and pti.getTopBarMode then
        local ok, m = pcall(pti.getTopBarMode, pti)
        if ok and m then mode = m end
    end
    -- New day: one refresh of the whole screen, in every mode, with or without bookends
    if new_day then
        if mode == "on" then self:toggleBar() end
        UIManager:setDirty(self.view.dialog, "ui")
        return
    end
    -- bookends refreshes itself every minute
    if self.ui.bookends and self.ui.bookends.enabled then return end
    -- top bar on: every minute, toggle and refresh of its top and bottom strips only
    if mode == "on" then
        self:toggleBar()
        UIManager:setDirty(self.view.dialog, function()
            return "ui", Geom:new{ w = Screen:getWidth(), h = self:getHeight(), y = 0 }
        end)
        UIManager:setDirty(self.view.dialog, function()
            local h = self:getBottomHeight()
            return "ui", Geom:new{ w = Screen:getWidth(), h = h, y = Screen:getHeight() - h }
        end)
    end
end

function TopBar:scheduleMinuteTick()
    self._tick_off = nil
    if not self._minute_tick then
        self._minute_tick = function()
            self._tick_due = nil
            -- reschedule first: an error in the body cannot stop the chain
            self:scheduleMinuteTick()
            local ok, err = pcall(self.minuteTickBody, self)
            if not ok then require("logger").warn("TopBar tick failed:", err) end
        end
    end
    UIManager:unschedule(self._minute_tick)
    UIManager:scheduleIn(61 - tonumber(os.date("%S")), self._minute_tick)
    self._tick_due = true
end

function TopBar:unscheduleMinuteTick()
    self._tick_off = true
    self._tick_due = nil
    if self._minute_tick then UIManager:unschedule(self._minute_tick) end
end

function TopBar:onReaderReady()
    self:scheduleMinuteTick()
    self.initial_memory = getMem()

    local powerd = Device:getPowerDevice()
    if self.initial_battery_lvl == nil then
        self.initial_battery_lvl = powerd:getCapacity()
    end


    self:onSetDimensions()
    self.title = self.ui.document._document:getDocumentProps().title
    self.series = self.ui.document._document:getDocumentProps().series
    if self.series ~= "" then
        self.series = " ⋅ " .. PTF_BOLD_START .. self.series .. PTF_BOLD_END
    end

    -- if self.title:find('%[%d?.%d]') then
    --     self.series = self.title:sub(1, self.title:find('%[') - 2)
    --     self.series = "(" .. PTF_BOLD_START .. self.series .. " " ..  tonumber(self.ui.document._document:getDocumentProps().title:match("%b[]"):sub(2, self.ui.document._document:getDocumentProps().title:match("%b[]"):len() - 1)) .. PTF_BOLD_END .. ")"
    --     self.title = self.title:sub(self.title:find('%]') + 2, self.title:len())
    -- end
    if self.initial_read_today == nil and self.initial_read_month == nil and self.initial_total_time_book == nil and self.sessions_current_book == nil and self.read_last_month == nil and self.initial_read_year == nil then
        self.initial_read_today, self.initial_read_month, self.initial_total_time_book, self.avg_wpm, self.sessions_current_book, self.initial_read_last_month, self.initial_read_year = self:getReadTodayThisMonth(self.ui.document._document:getDocumentProps().title)
    end

    if self.start_session_time == nil then
        self.start_session_time = os.time()
    end

    local duration_raw = math.floor((os.time() - self.start_session_time))

    -- min_time_valid_session, min_pages_valid_session and _total_pages only exist in my statistics plugin
    local st = self.ui.statistics
    if st and st.min_time_valid_session and st.min_pages_valid_session and st._total_pages
        and (duration_raw < st.min_time_valid_session or st._total_pages < st.min_pages_valid_session) then
        self.start_session_time = os.time()
        self.init_page = nil
        self.init_page_screens = nil
    end

    self.wpm_session = 0
    if duration_raw > 0 and st and st._total_words then
        self.wpm_session = math.floor(st._total_words/duration_raw)
    end

    self.wpm_text = TextWidget:new{
        text = self.wpm_session .. "wpm",
        face = (Font:getFace("myfont3", 14) or Font:getFace("DroidSansMono.ttf", 14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")

    self.session_time_text = TextWidget:new{
        text = "",
        face = (Font:getFace("myfont3", 14) or Font:getFace("DroidSansMono.ttf", 14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    self.test_light_text = TextWidget:new{
        text = "",
        face = (Font:getFace("myfont3", 14) or Font:getFace("DroidSansMono.ttf", 14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    -- The indicator is painted in two pieces so the ● / ○ can sit on the same center line as the sun and the warm
    -- mark: the margin symbol, and the rest ("2 ☼1"). test_light_text keeps the whole text (its width is used to
    -- keep the title away from the indicator)
    self.margin_mark_text = TextWidget:new{
        text = "",
        face = (Font:getFace("myfont3", 14) or Font:getFace("DroidSansMono.ttf", 14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    self.light_rest_text = TextWidget:new{
        text = "",
        face = (Font:getFace("myfont3", 14) or Font:getFace("DroidSansMono.ttf", 14)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }


    local font = "cfont"
    if self.settings:nilOrFalse("use_system_font") then
        if not self.settings:nilOrFalse("font_times_progress") then
            font = self.settings:readSetting("font_times_progress")
        else
            font = "myfont3"
        end
    end
    local font_size= self.settings:readSetting("font_size_times_progress")
    and self.settings:readSetting("font_size_times_progress") or 12
    self.progress_book_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    local text_face = Font:getFace("NotoSans-Regular.ttf", font_size)
    local w = TextWidget:new{ text = "", face = text_face, }
    local forced_baseline = w:getBaseline()
    local forced_height = w:getSize().h
    w:free()

    self.current_page_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    self.chapter_pages_left_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    self.progress_chapter_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    self.times_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
        invert = false,
    }

    self.book_stats_text = TextWidget:new{
        text =  "",
        face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    self.typography_text = TextWidget:new{
        text =  "",
        face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    self.time_battery_text = RotatedTextWidget:new{
        text =  "",
        face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        invert = true,
    }

    self.goal_text = TextWidget:new{
        text =  "",
        face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }


    font = "cfont"
    if self.settings:nilOrFalse("use_system_font") then
        if not self.settings:nilOrFalse("font_title") then
            font = self.settings:readSetting("font_title")
        else
            font = "myfont3"
        end
    end

    font_size = self.settings:readSetting("font_size_title")
    and self.settings:readSetting("font_size_title")
    or 14

    local noto_sans_text_face = Font:getFace("NotoSans-Regular.ttf", font_size)
    local w = TextWidget:new{ text = "", face = noto_sans_text_face, }
    local forced_baseline = w:getBaseline()
    local forced_height = w:getSize().h
    w:free()

    self.title_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
        -- forced_baseline = forced_baseline,
        -- forced_height = forced_height,
    }

    self.series_text = TextWidget:new{
        text =  "",
        face = (Font:getFace(font, font_size - 8) or Font:getFace("DroidSansMono.ttf", font_size - 8)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
        -- forced_baseline = forced_baseline - 4,
        -- forced_height = forced_height,
    }

    self.chapter_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    -- self[1] = left_container:new{
    --     dimen = Geom:new{ w = self.wpm_text:getSize().w, self.wpm_text:getSize().h },
    --     self.wpm_text,
    -- }

    self.author_text = TextWidget:new{
        text =  "",
        face = (Font:getFace("myfont3", 8) or Font:getFace("DroidSansMono.ttf", 8)),
        bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    self.light_widget_container = left_container:new{
        dimen = Geom:new(),
        self.test_light_text,
    }

    self.progress_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.progress_book_text:getSize().w, self.progress_book_text:getSize().h },
        self.progress_book_text,
    }

    self.current_page_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.current_page_text:getSize().w, self.current_page_text:getSize().h },
        self.current_page_text,
    }

    self.chapter_pages_left_widget = bottom_container:new{
        dimen = Geom:new{ w = self.chapter_pages_left_text:getSize().w, self.chapter_pages_left_text:getSize().h },
        self.chapter_pages_left_text,
    }

    self.goal_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.goal_text:getSize().w, self.goal_text:getSize().h },
        self.goal_text,
    }

    -- Most of the container widgets used in the topbar (in fact, all currently drawn ones) are bottom containers.
    -- These containers make their child widgets grow upwards from their y coordinate on the screen:
    -- When bottom containers are placed at the bottom of the screen (like progress_widget_container),
    -- they are anchored to the bottom
    -- When bottom containers are placed at the top of the screen, we anchor them by the height of the
    -- contained text widget down from the topbar, so they can fit properly

    -- The following widget is different:
    -- This widget has always worked like this with two text widgets wrapped
    -- in left and right containers which center their child vertically
    -- To make this work, the containers have been modified to accept a no_center_vertically parameter,
    -- which shifts the y coordinate by the amount of space where we want to start drawing.
    -- This is 0 when defined, but later adjusted with Screen:scaleBySize(self.space_after_alt_bar).
    -- We could have used separate text widgets, since text widgets grow upwards from its y coordinate (which means downwards on the screen).
    -- In any case, one text widget uses a font size 4px smaller than the other,
    -- and to compensate (so it aligns with the other), we add 4px to this widget's no_center_vertically parameter
    self.title_and_series_widget_container = HorizontalGroup:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = self.border_size,
        padding = 0,
        margin = 0,
        radius = self.is_popout and math.floor(self.dimen.w * (1/20)) or 0,
        right_container:new{
            dimen = Geom:new{ w = self.title_text:getSize().w, self.title_text:getSize().h },
            no_center_vertically = 0,
            self.title_text,
        },
        left_container:new{
            dimen = Geom:new{ w = self.series_text:getSize().w, self.series_text:getSize().h },
            no_center_vertically = 0,
            self.series_text,
        }
    }

    self.stats_times_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.times_text,
    }

    self.progress_book_widget_container = left_container:new{
        dimen = Geom:new{ w = self.book_stats_text:getSize().w, self.book_stats_text:getSize().h },
        self.book_stats_text,
    }

    self.chapter_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.chapter_text,
    }

    self.progress_chapter_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.progress_chapter_text,
    }

    self.progress_bar_book = ProgressWidget:new{
        width = 200,
        height = 5,
        percentage = 0,
        tick_width = Screen:scaleBySize(1),
        ticks = nil, -- ticks will be populated in self:updateFooterText
        last = nil, -- last will be initialized in self:updateFooterText
    }

    self.progress_bar_book_widget_container = FrameContainer:new{
        left_container:new{
            dimen = Geom:new(),
            self.progress_bar_book,
        },
        -- background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
    }

    self.author_information_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.author_text:getSize().w, self.author_text:getSize().h },
        self.author_text,
    }

    self.progress_chapter_bar = ProgressWidget:new{
        width = 200,
        height = 5,
        percentage = 0,
        tick_width = Screen:scaleBySize(1),
        ticks = nil, -- ticks will be populated in self:updateFooterText
        last = nil, -- last will be initialized in self:updateFooterText
    }

    self.progress_chapter_bar_chapter_widget_container = FrameContainer:new{
        left_container:new{
            dimen = Geom:new(),
            self.progress_chapter_bar,
        },
        -- background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
    }

    -- self.main_progress_bar  = ProgressWidget:new{
    --     width = Screen:getSize().w,
    --     height = 5,
    --     percentage = 0,
    --     tick_width = Screen:scaleBySize(1),
    --     ticks = nil, -- ticks will be populated in self:updateFooterText
    --     last = nil, -- last will be initialized in self:updateFooterText
    --     altbar = true,
    --     altbar_position = 4,
    --     altbar_ticks_height = 12,
    --     altbar_line_thickness = 4,
    --     bordersize = 0,
    --     radius = 0,
    -- }

    -- AltProgressWidget: draws the alternative bar itself (see above), no modified progresswidget.lua needed
    self.main_progress_bar  = AltProgressWidget:new{
        width = Screen:getSize().w,
        height = 0,
        percentage = 0,
        -- bordercolor = Blitbuffer.COLOR_GRAY,
        tick_width = Screen:scaleBySize(1),
        ticks = nil, -- ticks will be populated in self:updateFooterText
        last = nil, -- last will be initialized in self:updateFooterText
        altbar_line_thickness = TopBar.altbar_line_thickness, -- Initial value, it is used in alternative
        -- factor = 1,
        altbar_ticks_height = TopBar.altbar_ticks_height,
        -- bordercolor = Blitbuffer.COLOR_WHITE,
    }

    self.progress_bar_widget_container = FrameContainer:new{
        left_container:new{
            dimen = Geom:new(),
            self.main_progress_bar,
        },
        -- background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
    }

    -- self.bottom_frame = FrameContainer:new{
    --     -- background = Blitbuffer.COLOR_WHITE,
    --     padding_bottom = 20,
    --     bordersize = 0,
    --     VerticalGroup:new{
    --         -- self.progress_book_text,
    --         self.progress_book_text,
    --     },
    -- }

    -- self.separator_line = LineWidget:new{
    --     background = Blitbuffer.COLOR_BLACK,
    --     style = "solid",
    --     dimen = Geom:new{
    --         w = Screen:getSize().w,
    --         h = Size.line.medium,
    --     }
    -- }

    self.battery_widget_container = left_container:new{
        dimen = Geom:new(),
        self.time_battery_text,
    }

    self.ignore_corners_widget_container = left_container:new{
        dimen = Geom:new(),
        CornerIcon:new{},
    }
    if Device:isAndroid() then
        TopBar.MARGIN_SIDES =  Screen:scaleBySize(20)
    end
    self.status_bar = self.view.footer_visible
    self.pub_date = self:getPublicationDateBook()
    -- getBookCharactersCount only exists in my crengine document (it returns characters, words)
    self.total_words = self.ui.document.getBookCharactersCount
        and select(2, self.ui.document:getBookCharactersCount()) or 0
    self.origin_book = self:getOriginBook()

end

function TopBar:onSetDimensions()
    self.width = Screen:getWidth()
end

function TopBar:onResume()
    self.initial_read_today, self.initial_read_month, self.initial_total_time_book, self.avg_wpm, self.sessions_current_book, self.initial_read_last_month, self.initial_read_year = self:getReadTodayThisMonth(self.ui.document._document:getDocumentProps().title)
    self.start_session_time = os.time()
    self.init_page = nil
    self.init_page_screens = nil
    local powerd = Device:getPowerDevice()
    self.initial_battery_lvl = powerd:getCapacity()
    self:toggleBar()
    self:scheduleMinuteTick()
end

function TopBar:onSuspend()
    self:unscheduleMinuteTick()
    -- local powerd = Device:getPowerDevice()
    -- if powerd:isFrontlightOn() then
    --     self.frontlight = " ☼"
    -- else
    --     self.frontlight = ""
    -- end
    -- self.afterSuspend = true
    self.last_frontlight = self.frontlight
end

function TopBar:onPreserveCurrentSession()
    -- Can be called before ReaderUI:reloadDocument() to not reset the current session
    TopBar.preserved_start_session_time = self.start_session_time
    TopBar.preserved_initial_read_today = self.initial_read_today
    TopBar.preserved_initial_read_month = self.initial_read_month
    TopBar.preserved_initial_read_last_month = self.initial_read_last_month
    TopBar.preserved_initial_read_year = self.initial_read_year
    TopBar.preserved_initial_total_time_book = self.initial_total_time_book
    TopBar.preserved_avg_wpm = self.avg_wpm
    TopBar.preserved_sessions_current_book = self.sessions_current_book
    TopBar.preserved_show_alt_bar = self.alt_bar
    TopBar.preserved_altbar_line_thickness = self.main_progress_bar.altbar_line_thickness
    TopBar.preserved_altbar_ticks_height = self.main_progress_bar.altbar_ticks_height
    TopBar.preserved_option = self.option
    TopBar.preserved_init_page = self.init_page
    TopBar.preserved_init_page_screens = self.init_page_screens
    TopBar.preserved_initial_battery_lvl = self.initial_battery_lvl
end

function TopBar:resetSession()
    self.initial_read_today, self.initial_read_month, self.initial_total_time_book, self.avg_wpm, self.sessions_current_book, self.initial_read_last_month, self.initial_read_year = self:getReadTodayThisMonth(self.title)
    local now_ts = os.time()
    self.start_session_time = now_ts
    self.init_page = nil
    self.init_page_screens = nil
    self:toggleBar()
end

-- ==========================================================================
-- Visibility and switching
-- ==========================================================================

function TopBar:onToggleShowTopBar()
    local show_top_bar = self.settings:isTrue("show_top_bar")
    self.settings:saveSetting("show_top_bar", not show_top_bar)
    self.settings:flush()
    TopBar.is_enabled = not show_top_bar
    self:toggleBar()
end

function TopBar:showTopBar()
    self.settings:saveSetting("show_top_bar", true)
    self.settings:flush()
    TopBar.is_enabled = true
    self:toggleBar()
end

function TopBar:hideTopBar()
    self.settings:saveSetting("show_top_bar", false)
    self.settings:flush()
    TopBar.is_enabled = false
end

function TopBar:quickToggleOnOff(put_off)
    self.settings:saveSetting("show_top_bar", put_off)
    self.settings:flush()
    TopBar.is_enabled = put_off
    self:toggleBar()
    UIManager:setDirty(self.view.dialog, function()
        return self.view.currently_scrolling and "fast" or "ui",
        Geom:new{ w = Screen:getWidth(), h = self:getHeight(), y = 0}
    end)
    UIManager:setDirty(self.view.dialog, function()
        return self.view.currently_scrolling and "fast" or "ui",
        Geom:new{ w = Screen:getWidth(),
        h = self:getBottomHeight(),
        y = Screen:getHeight() - self:getBottomHeight()}
    end)
end

function TopBar:onSwitchTopBar()
    if not TopBar.is_enabled then
        self.settings:saveSetting("show_top_bar", true)
        self.settings:flush()
        TopBar.is_enabled = true
        TopBar.alt_bar = true
        self.main_progress_bar.altbar_ticks_height = 5
        self.main_progress_bar.altbar_line_thickness = 9
        TopBar.option = 1
        self:toggleBar()

        UIManager:setDirty(self.view.dialog, function()
            return self.view.currently_scrolling and "fast" or "ui",
            Geom:new{ w = Screen:getWidth(), h = self:getHeight(true), y = 0}
        end)
        UIManager:setDirty(self.view.dialog, function()
            return self.view.currently_scrolling and "fast" or "ui",
            Geom:new{ w = Screen:getWidth(),
            h = self:getBottomHeight(),
            y = Screen:getHeight(true) - self:getBottomHeight()}
        end)
        return
    end
    if self.settings:isTrue("show_top_bar") then
        -- Cycle: 1 -> 2 -> 3 -> top bar off. There was an option 4 (the bar without the progress line),
        -- it is gone: the progress line is always shown now
        if TopBar.option == 1 then
            self.main_progress_bar.altbar_ticks_height = 16
            self.main_progress_bar.altbar_line_thickness = 6
            TopBar.option = 2
            -- self.main_progress_bar.factor = 3
        elseif TopBar.option == 2 then
            self.main_progress_bar.altbar_ticks_height = -1
            self.main_progress_bar.altbar_line_thickness = -1
            -- self.main_progress_bar.factor = -1
            TopBar.alt_bar = false
            TopBar.option = 3
        -- We don't want to cycle disabling/enabling the topbar
        -- since there is a swipe gesture in the page text info plugin
        -- to toggle it on and off
        -- elseif TopBar.is_enabled then
        --     TopBar.is_enabled = false
        -- Although we do it here. First we disable it and then
        -- we let it ready to start from the beginning
        else
            self.settings:saveSetting("show_top_bar", false)
            self.settings:flush()
            TopBar.is_enabled = false
            TopBar.alt_bar = true
            self.main_progress_bar.altbar_ticks_height = 5
            self.main_progress_bar.altbar_line_thickness = 9
            TopBar.option = 1
        end
        self:toggleBar()

        -- TopBar.is_enabled = not TopBar.is_enabled
        -- self:toggleBar()
        -- UIManager:setDirty("all", "partial")
        UIManager:setDirty(self.view.dialog, function()
            return self.view.currently_scrolling and "fast" or "ui",
            Geom:new{ w = Screen:getWidth(), h = self:getHeight(true), y = 0}
        end)
        UIManager:setDirty(self.view.dialog, function()
            return self.view.currently_scrolling and "fast" or "ui",
            Geom:new{ w = Screen:getWidth(),
            h = self:getBottomHeight(),
            y = Screen:getHeight(true) - self:getBottomHeight()}
        end)
    end
end

function TopBar:resetLayout()
    -- if self.wpm_text then
    --     self:toggleBar()
    -- end
end

-- ==========================================================================
-- Fonts and layout
-- ==========================================================================

function TopBar:changeAllWidgetFaces()
    local font = "cfont"
    if self.settings:nilOrFalse("use_system_font") then
        if not self.settings:nilOrFalse("font_times_progress") then
            font = self.settings:readSetting("font_times_progress")
        else
            font = "myfont3"
        end
    end

    local font_size= self.settings:readSetting("font_size_times_progress")
    and self.settings:readSetting("font_size_times_progress") or 12
    self.progress_book_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    local text_face = Font:getFace("NotoSans-Regular.ttf", font_size)
    local w = TextWidget:new{ text = "", face = text_face, }
    local forced_baseline = w:getBaseline()
    local forced_height = w:getSize().h
    w:free()

    self.current_page_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    self.progress_chapter_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }

    self.times_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
        invert = false,
    }

    self.progress_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.progress_book_text:getSize().w, self.progress_book_text:getSize().h },
        self.progress_book_text,
    }

    self.current_page_widget_container = bottom_container:new{
        dimen = Geom:new{ w = self.current_page_text:getSize().w, self.current_page_text:getSize().h },
        self.current_page_text,
    }

    self.progress_chapter_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.progress_chapter_text,
    }

    self.stats_times_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.times_text,
    }

    font = "cfont"
    if self.settings:nilOrFalse("use_system_font") then
        if not self.settings:nilOrFalse("font_title") then
            font = self.settings:readSetting("font_title")
        else
            font = "myfont3"
        end
    end

    font_size = self.settings:readSetting("font_size_title")
    and self.settings:readSetting("font_size_title")
    or 14

    local noto_sans_text_face = Font:getFace("NotoSans-Regular.ttf", font_size)
    local w = TextWidget:new{ text = "", face = noto_sans_text_face, }
    local forced_baseline = w:getBaseline()
    local forced_height = w:getSize().h
    w:free()

    self.title_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
    }

    self.series_text = TextWidget:new{
        text =  "",
        face = (Font:getFace(font, font_size - 8) or Font:getFace("DroidSansMono.ttf", font_size - 8)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
    }

    self.chapter_text = TextWidget:new{
        text =  "",
        face = Font:getFace(font, font_size) or Font:getFace("DroidSansMono.ttf", font_size),
        fgcolor = Blitbuffer.COLOR_BLACK,
        bold = true,
        forced_baseline = forced_baseline,
        forced_height = forced_height,
    }
    self.title_and_series_widget_container = HorizontalGroup:new{
        -- align = "top",
        background = Blitbuffer.COLOR_WHITE,
        bordersize = self.border_size,
        padding = 0,
        margin = 0,
        radius = self.is_popout and math.floor(self.dimen.w * (1/20)) or 0,
        right_container:new{
            dimen = Geom:new{ w = self.title_text:getSize().w, self.title_text:getSize().h },
            no_center_vertically = 0,
            self.title_text,
        },
        left_container:new{
            dimen = Geom:new{ w = self.series_text:getSize().w, self.series_text:getSize().h },
            no_center_vertically = 0,
            self.series_text,
        }
    }
    self.chapter_widget_container = bottom_container:new{
        dimen = Geom:new(),
        self.chapter_text,
    }

    self:toggleBar()
end

-- The progress line is always shown, so the height always counts it. Some callers still pass true
-- (it was max_height): it is ignored
function TopBar:getHeight()
    return Screen:scaleBySize(self.space_after_alt_bar)
        + self.progress_bar_widget_container:getSize().h
        + self.title_and_series_widget_container[1][1]._height
end

function TopBar:getBottomHeight()
    return self.chapter_widget_container[1]:getSize().h
end

-- ==========================================================================
-- Margin indicator (● correct margins / ○ wrong margins)
-- ==========================================================================

-- Horizontal margin the book needs with the top bar (unscaled, as stored in the settings)
TopBar.EXPECTED_SIDE_MARGIN = 15
-- TopBar.EXPECTED_SIDE_MARGIN_ANDROID = 20 -- no Android special case in the indicators any more
-- Pixels of rounding allowed between the stored margin and what the bar measures
TopBar.MARGIN_TOLERANCE_PX = 1

-- True when the current page margins leave exactly the room the top bar uses:
-- left/right = the expected side margin, top = top bar height, bottom = chapter line height.
-- Margins are saved unscaled and applied with Screen:scaleBySize() (see onSetPageMargins() in
-- readertypeset.lua), so the comparison is done in screen pixels: the saved value is scaled
-- and compared with what the bar really measures, allowing a pixel of rounding.
-- Before it did unscaleBySize(height) == saved margin, which failed by rounding with the
-- right margins on many DPIs
-- Margins the current preset of the page text info plugin wants (PageTextInfo.margin_presets,
-- cycled with the tap top left), or nil when there is no plugin or the margins match no preset.
-- Uses the plugin's own rules, so both always agree:
--   - the preset is recognized by its left and right margins (getCurrentPresetIndex)
--   - top bar "hidden" and a preset with hidden_top_bottom (preset 4): that value top and bottom
--   - custombg picture at the bottom: the bottom margin is the picture one (getPictureBottomMargin)
-- Presets (left, top, right, bottom, font x-height), unscaled:
--   1 = 15/15/15/15, 1.80mm   2 = 35/50/35/50, 1.80mm   3 = 42/60/42/60, 1.80mm
--   4 = 100/50/100/50, 1.35mm (15/15 top/bottom with the top bar "hidden")
function TopBar:getExpectedPresetMargins()
    local pti = self.ui and self.ui.pagetextinfo
    if not (pti and pti.getCurrentPresetIndex and pti.margin_presets) then return nil end
    local ok, idx = pcall(pti.getCurrentPresetIndex, pti)
    if not ok or not idx then return nil end
    local p = pti.margin_presets[idx]
    local t = { p[1], p[2], p[3], p[4] }
    if p.hidden_top_bottom and pti.getTopBarMode and pti:getTopBarMode() == "hidden" then
        t[2], t[4] = p.hidden_top_bottom, p.hidden_top_bottom
    end
    if pti.getPictureBottomMargin then
        local ok_pic, picture_bottom = pcall(pti.getPictureBottomMargin, pti)
        if ok_pic and picture_bottom then t[4] = picture_bottom end
    end
    return t, idx
end

-- ● when the current margins are exactly the ones of the current preset (see above).
-- Values are compared as saved (unscaled), the same way applyMargins() in the plugin does, so
-- no tolerance is needed here.
-- Without the plugin, the old check is used (side margins 15/20, top = bar height,
-- bottom = chapter line height), compared in pixels with a little tolerance
function TopBar:marginsMatchTopBar()
    local configurable = self.ui and self.ui.document and self.ui.document.configurable
    if not configurable or not configurable.h_page_margins then return false end

    local expected = self:getExpectedPresetMargins()
    if expected then
        return configurable.h_page_margins[1] == expected[1]
            and configurable.t_page_margin == expected[2]
            and configurable.h_page_margins[2] == expected[3]
            and configurable.b_page_margin == expected[4]
    end
    if self.ui and self.ui.pagetextinfo and self.ui.pagetextinfo.margin_presets then
        -- plugin present but the margins are not any preset
        return false
    end

    -- Fallback without the page text info plugin

    -- local side = Device:isAndroid() and TopBar.EXPECTED_SIDE_MARGIN_ANDROID or TopBar.EXPECTED_SIDE_MARGIN
    local side = TopBar.EXPECTED_SIDE_MARGIN

    -- getHeight() reads the title _height: make sure it is up to date with the current font/text
    local title_widget = self.title_and_series_widget_container[1][1]
    if title_widget.updateSize then title_widget:updateSize() end

    local function close(saved, needed_px)
        if saved == nil or needed_px == nil then return false end
        return math.abs(Screen:scaleBySize(saved) - needed_px) <= TopBar.MARGIN_TOLERANCE_PX
    end

    return configurable.h_page_margins[1] == side
        and configurable.h_page_margins[2] == side
        and close(configurable.t_page_margin, self:getHeight())
        and close(configurable.b_page_margin, self:getBottomHeight())
end

-- Repaint the indicator when the margins change. The value in configurable is updated by the
-- config dialog/ReaderTypeset while the event is going around, so it is read on the next tick.
-- These handlers return nothing so the event keeps going to ReaderTypeset
function TopBar:refreshMarginIndicator()
    -- if not TopBar.is_enabled then return end
    -- The indicator is shown in every top bar mode, so it is refreshed in all of them
    UIManager:nextTick(function()
        if not (self.ui and self.ui.document) then return end
        self:toggleBar()
        UIManager:setDirty(self.view.dialog, function()
            return "ui", Geom:new{ w = Screen:getWidth(), h = self:getHeight(), y = 0 }
        end)
    end)
end

-- Light (☼) and margins (● / ○) indicator text. The same in every top bar mode
-- (enabled, minimal and hidden), called from both branches of toggleBar()
function TopBar:updateLightAndMarginIndicator(light_on)
    local powerd = Device:getPowerDevice()
    if self.last_frontlight ~= nil then
        self.frontlight = self.last_frontlight
        self.last_frontlight = nil
    else
        if light_on or powerd:isFrontlightOn() then
            self.frontlight = " ☼"
        else
            self.frontlight = ""
        end
    end
    -- Warm frontlight, next to the sun: "☼ ◐" = the light is warm (any warmth above 0).
    -- Only with the light on (the warmth does nothing with it off) and above 0
    -- The warm mark is not a character any more: ◐ came from a fallback font, with other metrics, and it was
    -- not aligned with ● and ☼. It is drawn by paintWarmMark(), centered on the lowercase line of the text.
    -- local warmth = ""
    -- if self.frontlight ~= "" then
    --     warmth = self:getWarmthText()
    -- end
    self.warm_on = self.frontlight ~= "" and self:getWarmthText() ~= ""
    -- Number of the current margin preset of page text info (1-4) next to the margins symbol: "● 2 ☼".
    -- The preset is recognized by the left and right margins, as the plugin does, so with "○ 2" the side
    -- margins are the ones of preset 2 but top or bottom are not. No number: the margins are no preset.
    local preset = self:getCurrentPresetText()
    -- The leading space is gone so the indicator sits closer to the left edge
    -- if self:marginsMatchTopBar() then
    --     self.test_light_text:setText(" ● " .. self.frontlight)
    -- else
    --     self.test_light_text:setText(" ○ " .. self.frontlight)
    -- end
    -- Frontlight level right after the sun ("☼12"), only with the light on
    local level = ""
    if self.frontlight ~= "" then
        level = self:getLightLevelText()
    end
    local mark = self:marginsMatchTopBar() and "●" or "○"
    self.test_light_text:setText(mark .. preset .. self.frontlight .. level) -- frontlight already starts with a space
    self.margin_mark_text:setText(mark)
    self.light_rest_text:setText(preset .. self.frontlight .. level)
end

-- Current frontlight level (the step of the light dialog), or "" when it cannot be read or the
-- setting "Show frontlight level" is off. Not called with the light off
-- Not the intensity any more, but the step of the frontlight cycle of page text info (two fingers up:
-- off -> 1 -> 2 -> off), so "☼1" / "☼2". Off: no sun at all. Light on at a level that is not a step
-- (changed with the slider): just "☼". Previous version (raw intensity):
-- local level
-- if powerd.frontlightIntensity then
--     local ok, v = pcall(powerd.frontlightIntensity, powerd)
--     if ok and type(v) == "number" then level = v end
-- end
-- if level == nil and type(powerd.fl_intensity) == "number" then level = powerd.fl_intensity end
-- if level == nil then return "" end
-- return tostring(math.floor(level + 0.5))
function TopBar:getLightLevelText()
    if self.settings and not self.settings:nilOrTrue("show_light_level") then return "" end
    local pti = self.ui and self.ui.pagetextinfo
    if not (pti and pti.getCurrentFrontlightStep) then return "" end
    local ok, step = pcall(pti.getCurrentFrontlightStep, pti)
    if ok and type(step) == "number" and step > 0 then return tostring(step) end
    return ""
end

-- "N" with the number of the current margin preset of the page text info plugin, "" when there is no
-- plugin or the side margins are not any preset
function TopBar:getCurrentPresetText()
    local pti = self.ui and self.ui.pagetextinfo
    if not (pti and pti.getCurrentPresetIndex) then return "" end
    local ok, idx = pcall(pti.getCurrentPresetIndex, pti)
    -- right after the mark, without a space ("●2 ☼1"), the same as the light level goes right after the sun
    if ok and idx then return tostring(idx) end
    return ""
end

-- The warm mark copies the ● of the indicator: same size and same height on screen.
-- Before, it was centered on the x-height of the font (baseline - x-height / 2), but ● (and ☼) can come
-- from a fallback font with other metrics, so it was not aligned. Now the ● is rendered once off screen and
-- its real ink (the dark pixels) is measured, so the mark lands exactly where the ● is, whatever the fonts.
-- Previous version kept for reference:
-- TopBar.WARM_MARK_SCALE = 1.1
-- local xh = face.ftsize:getXHeight() or 0
-- local xh_px = (xh < 1) and (xh * face.size) or xh
-- local r = math.max(2, math.floor(xh_px * TopBar.WARM_MARK_SCALE / 2 + 0.5))
-- local cy = text_top + tw:getBaseline() - math.floor(xh_px / 2 + 0.5)

-- Vertical ink of "●" in the indicator face: top and bottom rows (from the top of the text widget) and
-- its width. Cached per face, it is measured only when the font changes.
function TopBar:getDotInk()
    local face = self.test_light_text.face
    if self._dot_ink and self._dot_ink.face == face then return self._dot_ink end
    local w = TextWidget:new{ text = "●", face = face, fgcolor = Blitbuffer.COLOR_BLACK }
    local size = w:getSize()
    local ink = { face = face }
    if size.w > 0 and size.h > 0 then
        local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        w:paintTo(bb, 0, 0)
        local top, bottom, left, right
        for yy = 0, size.h - 1 do
            for xx = 0, size.w - 1 do
                if bb:getPixel(xx, yy):getColor8().a < 0x80 then
                    top = top or yy
                    bottom = yy
                    if not left or xx < left then left = xx end
                    if not right or xx > right then right = xx end
                end
            end
        end
        bb:free()
        if top then
            ink.top, ink.bottom = top, bottom
            ink.w = right - left + 1
        end
    end
    w:free()
    if not ink.top then
        -- nothing measured: middle of the widget, half its height
        local h = math.max(size.h, 2)
        ink.top = math.floor(h / 4)
        ink.bottom = ink.top + math.floor(h / 2)
        ink.w = ink.bottom - ink.top + 1
    end
    self._dot_ink = ink
    return ink
end

-- Radius of the mark: the same size as the ●
function TopBar:getWarmMarkRadius()
    local ink = self:getDotInk()
    local d = math.min(ink.bottom - ink.top + 1, ink.w)
    return math.max(2, math.floor((d - 1) / 2))
end

-- Width the warm mark takes after the text (gap + circle), 0 when it is not shown.
-- Used to keep the centered title away from it
function TopBar:getWarmMarkWidth()
    if not self.warm_on then return 0 end
    return Screen:scaleBySize(3) + 2 * self:getWarmMarkRadius() + 1
end

-- Draws ◐ (left half filled, right half only the outline) right after the indicator text.
-- text_right: where the text ends (x). center_y: the center line of the indicator, the same one the ● and the sun
-- are centered on.
-- Only black pixels are painted, so a custombg background below is kept.
function TopBar:paintWarmMark(bb, text_right, center_y)
    bb = self:toneCanvas(bb)
    local r = self:getWarmMarkRadius()
    local cx = text_right + Screen:scaleBySize(3) + r
    local cy = center_y
    local t = math.max(1, Screen:scaleBySize(1)) -- outline thickness
    local ri = r - t
    local black = Blitbuffer.COLOR_BLACK
    for dy = -r, r do
        local hw = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        local row = cy + dy
        if math.abs(dy) >= ri then
            -- top and bottom of the outline: the whole row
            bb:paintRect(cx - hw, row, 2 * hw + 1, 1, black)
        else
            local ihw = math.floor(math.sqrt(ri * ri - dy * dy) + 0.5)
            -- left half filled, up to the middle line included
            bb:paintRect(cx - hw, row, hw + 1, 1, black)
            -- right half: only the outline
            if hw > ihw then
                bb:paintRect(cx + ihw + 1, row, hw - ihw, 1, black)
            end
        end
    end
end

-- Top and bottom rows of the dark pixels of a text widget, between the columns x0 and x1 (from the top of the widget)
function TopBar:getInkRows(widget, x0, x1)
    local size = widget:getSize()
    if size.w <= 0 or size.h <= 0 then return nil end
    local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    widget:paintTo(bb, 0, 0)
    local top, bottom
    for yy = 0, size.h - 1 do
        for xx = math.max(0, x0), math.min(size.w, x1) - 1 do
            if bb:getPixel(xx, yy):getColor8().a < 0x80 then
                top = top or yy
                bottom = yy
            end
        end
    end
    bb:free()
    return top, bottom
end

-- Where the ink of each piece of the indicator is, measured on what is really drawn, so it does not depend on the
-- fonts (● and ☼ can come from fallback fonts with other metrics): the middle row of the margin symbol and of
-- the sun, or of the whole rest when the light is off, from the top of its own widget. Cached until the texts or the
-- face change.
function TopBar:getIndicatorCenters()
    local mark, rest = self.margin_mark_text, self.light_rest_text
    local cache = self._indicator_centers
    if cache and cache.face == mark.face and cache.mark == mark.text and cache.rest == rest.text then
        return cache
    end
    cache = { face = mark.face, mark = mark.text, rest = rest.text }
    local top, bottom = self:getInkRows(mark, 0, mark:getSize().w)
    if top then cache.mark_c = (top + bottom) / 2 end
    if rest.text ~= "" then
        local x0, x1 = 0, rest:getSize().w
        local sun_at = rest.text:find("☼", 1, true)
        if sun_at then
            local prefix = rest.text:sub(1, sun_at - 1)
            if prefix ~= "" then
                local p = TextWidget:new{ text = prefix, face = rest.face, fgcolor = Blitbuffer.COLOR_BLACK }
                x0 = p:getSize().w
                p:free()
            end
            local sun = TextWidget:new{ text = "☼", face = rest.face, fgcolor = Blitbuffer.COLOR_BLACK }
            x1 = x0 + sun:getSize().w
            sun:free()
        end
        top, bottom = self:getInkRows(rest, x0, x1)
        if top then cache.rest_c = (top + bottom) / 2 end
    end
    self._indicator_centers = cache
    return cache
end

-- " wNN" with the current frontlight warmth (0-100), or "" when the device has no warm light,
-- the warmth is 0 or the setting "Show frontlight warmth" is off
-- First version: only with hasNaturalLight() and frontlightWarmth(), and nothing at warmth 0.
-- It did not show on some devices (hasNaturalLight() false or no frontlightWarmth() even with warm light),
-- and at 0 it looked missing. Now the warmth is looked for in several places and 0 is shown too (w0)
-- if self.settings and not self.settings:nilOrTrue("show_warmth_indicator") then return "" end
-- if not (Device.hasNaturalLight and Device:hasNaturalLight()) then return "" end
-- local powerd = Device:getPowerDevice()
-- if not (powerd and powerd.frontlightWarmth) then return "" end
-- local ok, warmth = pcall(powerd.frontlightWarmth, powerd)
-- if not ok or not warmth or warmth <= 0 then return "" end
-- return " w" .. math.floor(warmth + 0.5)
function TopBar:getWarmth()
    local powerd = Device:getPowerDevice()
    if not powerd then return nil end
    -- 1. the getter of BasePowerD
    if powerd.frontlightWarmth then
        local ok, w = pcall(powerd.frontlightWarmth, powerd)
        if ok and type(w) == "number" then return w end
    end
    -- 2. other getters some platforms have
    for _, name in ipairs({ "getWarmth", "frontlightWarmthHW" }) do
        if type(powerd[name]) == "function" then
            local ok, w = pcall(powerd[name], powerd)
            if ok and type(w) == "number" then return w end
        end
    end
    -- 3. the field kept by powerd
    if type(powerd.fl_warmth) == "number" then return powerd.fl_warmth end
    return nil
end

-- Symbol shown next to the sun when the light is warm (warmth above 0). Change it here if the font
-- does not have it (it is in the same block as ● ○ ◎, which the indicator already uses)
TopBar.WARM_SYMBOL = "◐"

-- Only whether the light is warm or not, not the level: WARM_SYMBOL when warmth > 0, nothing otherwise
-- Before it showed the level:
-- if not has_natural and warmth <= 0 then return "" end
-- return " w" .. math.floor(warmth + 0.5)
function TopBar:getWarmthText()
    if self.settings and not self.settings:nilOrTrue("show_warmth_indicator") then return "" end
    local has_natural = Device.hasNaturalLight and Device:hasNaturalLight()
    local warmth = self:getWarmth()
    local logger = require("logger")
    logger.dbg("TopBar warmth indicator: hasNaturalLight =", has_natural, "warmth =", warmth)
    if warmth == nil or warmth <= 0 then return "" end
    return " " .. TopBar.WARM_SYMBOL
end

-- Repaint the indicator when the warmth changes from a gesture or the dispatcher (DeviceListener
-- handles these events, so the new value is read on the next tick). They return nothing so the
-- event keeps going. Changing it with the frontlight dialog slider is picked up on the next page turn
function TopBar:refreshWarmthIndicator()
    UIManager:nextTick(function()
        if not (self.ui and self.ui.document) then return end
        self:toggleBar()
        UIManager:setDirty(self.view.dialog, function()
            return "ui", Geom:new{ w = Screen:getWidth(), h = self:getHeight(), y = 0 }
        end)
    end)
end

function TopBar:onIncreaseFlWarmth() self:refreshWarmthIndicator() end
-- Same for the frontlight level (gestures / dispatcher actions)
function TopBar:onIncreaseFlIntensity() self:refreshWarmthIndicator() end
function TopBar:onDecreaseFlIntensity() self:refreshWarmthIndicator() end
function TopBar:onSetFlIntensity() self:refreshWarmthIndicator() end
function TopBar:onDecreaseFlWarmth() self:refreshWarmthIndicator() end
function TopBar:onSetFlWarmth() self:refreshWarmthIndicator() end
function TopBar:onFrontlightWarmthChanged() self:refreshWarmthIndicator() end

-- Paints the indicator top left. With the bar enabled it goes on the title line (MARGIN_TOP, as
-- before); in minimal and hidden there is no title, so it goes at the base top margin (9)
-- Called from paintTo(), paintToDisabled() and the "hidden" paint of the page text info plugin
-- Position of the indicator (dp, unscaled). INDICATOR_LEFT: distance from the left edge of the screen, the
-- same on every device (it does not follow MARGIN_SIDES, which is bigger on Android). INDICATOR_TOP: distance
-- from the top of the screen to the top of the ● with the bar in minimal or hidden mode (with the bar enabled
-- it stays on the title line)
-- TopBar.INDICATOR_SHIFT_LEFT = 4 -- before: MARGIN_SIDES - 4, so 6 dp, or 16 dp on Android
TopBar.INDICATOR_LEFT = 6
-- Android (curved screen): a bit further right so the curve does not hide the indicator
TopBar.INDICATOR_LEFT_ANDROID = 24
TopBar.INDICATOR_TOP = 6 -- was 3, too close to the top edge
-- With the bar enabled the indicator sits on the title line; this lowers it a little from there (dp)
TopBar.INDICATOR_ENABLED_DOWN = 3

-- Pixels (scaled) added on top of the automatic gap between ● / ○ and the preset number (see getPresetGap). 0: exactly
-- the gap between ☼ and the light level. Before it was a fixed 2 (8 px against 4 after ☼), then 0 (2 px against 4):
-- the side bearings of ● and ☼ differ, so the gap is now measured on their ink
TopBar.PRESET_GAP = 0

-- Leftmost and rightmost columns with ink of a text widget, or nil
function TopBar:getInkCols(widget)
    local size = widget:getSize()
    if size.w <= 0 or size.h <= 0 then return nil end
    local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    widget:paintTo(bb, 0, 0)
    local left, right
    for xx = 0, size.w - 1 do
        for yy = 0, size.h - 1 do
            if bb:getPixel(xx, yy):getColor8().a < 0x80 then
                left = left or xx
                right = xx
                break
            end
        end
    end
    bb:free()
    return left, right
end

-- Pixels to add after ● / ○ so the ink gap to the preset number is the same as the one between ☼ and the light level
-- (each symbol has its own blank space on the sides, so the same text spacing gives different gaps). Measured on
-- what is drawn, cached per face and mark
function TopBar:getPresetGap()
    local face, mark = self.margin_mark_text.face, self.margin_mark_text.text
    local c = self._preset_gap
    if c and c.face == face and c.mark == mark then return c.dx end
    local function piece(text)
        local w = TextWidget:new{ text = text, face = face, fgcolor = Blitbuffer.COLOR_BLACK }
        local l, r = self:getInkCols(w)
        local width = w:getSize().w
        w:free()
        return l, r, width
    end
    local dx = 0
    local _, dot_r, dot_w = piece(mark)
    local _, sun_r, sun_w = piece("☼")
    local dig_l = piece("2")
    if dot_r and sun_r and dig_l then
        -- gap after the symbol = its blank right side + the blank left side of the digit
        local gap_sun = (sun_w - 1 - sun_r) + dig_l
        local gap_dot = (dot_w - 1 - dot_r) + dig_l
        dx = gap_sun - gap_dot
    end
    self._preset_gap = { face = face, mark = mark, dx = dx }
    return dx
end

function TopBar:paintLightAndMarginIndicator(bb, x, y)
    -- The daily goal badges go wherever this indicator is painted with the bar disabled (minimal included)
    self:paintBottomBadges(bb, x)
    if not (self.light_widget_container and self.test_light_text and self.margin_mark_text and self.light_rest_text) then return end
    -- Setting "Show light and margins indicator" (Top bar menu), on by default
    if self.settings and not self.settings:nilOrTrue("show_light_margin_indicator") then return end
    -- Not shown with bookends on: it paints its own texts in that area
    if self.ui and self.ui.bookends and self.ui.bookends.enabled then return end
    -- local py
    -- if TopBar.is_enabled then
    --     py = y + TopBar.MARGIN_TOP
    -- else
    --     py = y + Screen:scaleBySize(9)
    -- end
    -- self.light_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, py)
    -- The text is painted here directly, so the exact top of the text is known and the warm mark can be put
    -- at the same height as the ●.
    -- Left: INDICATOR_LEFT from the edge, in every mode and on every device (no Android case).
    -- Top:
    --   bar enabled -> as before, centered on MARGIN_TOP, the line of the title
    --   minimal / hidden -> the ● starts INDICATOR_TOP from the top of the screen (measured on its ink,
    --                       so it does not depend on the font)
    -- local text_x = x + math.max(0, TopBar.MARGIN_SIDES - Screen:scaleBySize(TopBar.INDICATOR_SHIFT_LEFT))
    local indicator_left = Device:isAndroid() and TopBar.INDICATOR_LEFT_ANDROID or TopBar.INDICATOR_LEFT
    local text_x = x + Screen:scaleBySize(indicator_left)
    local dot = self:getDotInk()
    -- The center line of the indicator: the ●/○, the sun, the number and the warm mark are all centered on it.
    -- It is where the middle of the ● was before (the position did not change, only the pieces that were off it)
    local center_y
    if TopBar.is_enabled then
        local py = y + TopBar.MARGIN_TOP + Screen:scaleBySize(TopBar.INDICATOR_ENABLED_DOWN)
        center_y = py + math.floor((0 - self.test_light_text:getSize().h) / 2) + math.floor((dot.top + dot.bottom) / 2 + 0.5)
    else
        center_y = y + Screen:scaleBySize(TopBar.INDICATOR_TOP) + math.floor((dot.bottom - dot.top) / 2 + 0.5)
    end
    -- Vertical justification on: a small mark after the indicator, whatever its style
    if self:isVerticalJustifyOn() then
        local left = text_x + self:getBaseIndicatorWidth() + Screen:scaleBySize(TopBar.JUSTIFY_MARK_GAP)
        -- classic style: the text after the ● is moved by the preset gap (see below), the mark goes with it
        if self:getIndicatorStyle() == "classic" and self.light_rest_text.text:match("^%d") then
            left = left + self:getPresetGap() + Screen:scaleBySize(TopBar.PRESET_GAP)
        end
        local size = dot.bottom - dot.top + 1
        local mark_y = center_y
        -- hanging style with the bar disabled: the strips hang from the top edge, so does the mark
        if self:getIndicatorStyle() == "hanging" and not TopBar.is_enabled then
            mark_y = y + math.floor(size / 2)
        end
        if self:getIndicatorStyle() == "badges" then
            self:paintJustifyBadge(bb, text_x + self:getBaseIndicatorWidth() + self:getBadgeMetrics().gap, center_y)
        else
            self:paintJustifyMark(bb, left, mark_y, size)
        end
    end
    -- Compact style: a small drawing instead of the text (see paintCompactIndicator)
    if self:getIndicatorStyle() == "compact" then
        self:paintCompactIndicator(bb, text_x, center_y)
        return
    end
    if self:getIndicatorStyle() == "badges" then
        self:paintBadgesIndicator(bb, text_x, center_y)
        return
    end
    -- Hanging style: strips (see paintHangingIndicator). Minimal / hidden: they hang from the top edge of the
    -- screen. Bar enabled: they start where the ● of the classic indicator starts (the title line), a bit lower
    if self:getIndicatorStyle() == "hanging" then
        local top = y
        if TopBar.is_enabled then
            top = center_y - math.floor((dot.bottom - dot.top) / 2 + 0.5)
        end
        self:paintHangingIndicator(bb, text_x, top)
        return
    end
    local centers = self:getIndicatorCenters()
    local mark_w = self.margin_mark_text:getSize().w
    local rest_w = self.light_rest_text:getSize().w
    self:paintToned(self.margin_mark_text, self.margin_mark_text, bb, text_x,
        center_y - math.floor((centers.mark_c or ((dot.top + dot.bottom) / 2)) + 0.5))
    -- extra gap between ● and the preset number, so it looks like the one between ☼ and the light level
    local dx = self.light_rest_text.text:match("^%d")
        and (self:getPresetGap() + Screen:scaleBySize(TopBar.PRESET_GAP)) or 0
    if self.light_rest_text.text ~= "" then
        local rest_c = centers.rest_c or centers.mark_c or ((dot.top + dot.bottom) / 2)
        self:paintToned(self.light_rest_text, self.light_rest_text, bb, text_x + mark_w + dx,
            center_y - math.floor(rest_c + 0.5))
    end
    if self.warm_on then
        self:paintWarmMark(bb, text_x + mark_w + dx + rest_w, center_y)
    end
end

-- ==========================================================================
-- Indicator style: "classic" (the text ●2 ☼1 ◐) or "compact" (a small drawing)
-- ==========================================================================

function TopBar:getIndicatorStyle()
    return self.settings and self.settings:readSetting("indicator_style") or "classic"
end

-- Vertical justification mark: three lines of the same length, as high as the ●
TopBar.JUSTIFY_MARK_GAP = 5 -- dp between the indicator and the mark

function TopBar:isVerticalJustifyOn()
    return self.ui and self.ui.rolling and G_reader_settings:isTrue("vertical_justify") or false
end

function TopBar:paintJustifyMark(bb, left, center_y, size)
    bb = self:toneCanvas(bb)
    local t = math.max(1, math.floor(size / 7 + 0.5)) -- thickness of each line
    local top = center_y - math.floor(size / 2)
    for i = 0, 2 do
        bb:paintRect(left, top + math.floor(i * (size - t) / 2 + 0.5), size, t, Blitbuffer.COLOR_BLACK)
    end
end

-- Badges style: one more badge, a solid square with the three lines in white
function TopBar:paintJustifyBadge(bb, left, center_y)
    bb = self:toneCanvas(bb)
    local m = self:getBadgeMetrics()
    local top = center_y - math.floor(m.side / 2)
    bb:paintRect(left, top, m.side, m.side, Blitbuffer.COLOR_BLACK)
    local w, t = 5 * m.cell, m.cell -- same pixel size and height as the digits
    local x = left + math.floor((m.side - w) / 2)
    local y = top + math.floor((m.side - 5 * t) / 2)
    for i = 0, 2 do
        bb:paintRect(x, y + 2 * i * t, w, t, Blitbuffer.COLOR_WHITE)
    end
end

-- Width the indicator takes top left, used to keep the centered title away from it
function TopBar:getIndicatorWidth()
    local width = self:getBaseIndicatorWidth()
    if self:isVerticalJustifyOn() and self:getIndicatorStyle() == "badges" then
        local m = self:getBadgeMetrics()
        width = width + m.gap + m.side
    elseif self:isVerticalJustifyOn() then
        width = width + Screen:scaleBySize(TopBar.JUSTIFY_MARK_GAP) + self:getDotInk().bottom - self:getDotInk().top + 1
    end
    return width
end

function TopBar:getBaseIndicatorWidth()
    if self:getIndicatorStyle() == "compact" then
        return self:getCompactIndicatorWidth()
    end
    if self:getIndicatorStyle() == "hanging" then
        return self:getHangingIndicatorWidth()
    end
    if self:getIndicatorStyle() == "badges" then
        return self:getBadgesIndicatorWidth()
    end
    return self.test_light_text:getSize().w + self:getWarmMarkWidth()
end

-- Compact indicator: a tiny drawing of the page, with the light next to it
--
--    ┌──────┐   \ | /
--    │ ════ │  -- ◐ --      page: the text lines are inset by the real margins of the book
--    │ ════ │   / | \             solid outline + black lines = margins of the preset (●)
--    │ ══   │                     dotted outline + gray lines = they are not (○)
--    └──────┘                sun:  only with the light on. Step 1 = 4 rays, step 2 = 8 rays,
--     ▮ ╷ ╷ ╷                       another level = no rays. Warm light: half filled disc (◐)
--                            pips: one per margin preset, the current one is the long one.
--                                  All short: the margins are no preset
--
-- Everything is drawn with paintRect: no fonts, so it looks the same on every device. Sizes in dp
TopBar.COMPACT_PAGE_W = 10
TopBar.COMPACT_PAGE_H = 13
-- The real margins are tiny at this size, so they are drawn this many times bigger (so the presets look different)
TopBar.COMPACT_MARGIN_MAGNIFY = 3
TopBar.COMPACT_SUN_R = 3     -- radius of the disc of the sun
TopBar.COMPACT_RAY = 2       -- length of the rays
TopBar.COMPACT_GAP = 3       -- between the page and the sun
TopBar.COMPACT_PIP_GAP = 2   -- between the page and the preset pips
TopBar.COMPACT_PIP_H = 3     -- height of the pip of the current preset (the others are one line)

function TopBar:getCompactMetrics()
    local m = {}
    m.t = math.max(1, Screen:scaleBySize(1)) -- line thickness
    m.page_w = Screen:scaleBySize(TopBar.COMPACT_PAGE_W)
    m.page_h = Screen:scaleBySize(TopBar.COMPACT_PAGE_H)
    m.r = math.max(2, Screen:scaleBySize(TopBar.COMPACT_SUN_R))
    m.ray = math.max(1, Screen:scaleBySize(TopBar.COMPACT_RAY))
    -- rays go from d0 to d1 - 1 from the center of the sun, one line away from the disc
    m.d0 = m.r + m.t + 1
    m.d1 = m.d0 + m.ray
    m.sun_box = 2 * (m.d1 - 1) + 1
    m.gap = Screen:scaleBySize(TopBar.COMPACT_GAP)
    m.pip_gap = Screen:scaleBySize(TopBar.COMPACT_PIP_GAP)
    m.pip_h = math.max(2, Screen:scaleBySize(TopBar.COMPACT_PIP_H))
    return m
end

function TopBar:getCompactIndicatorWidth()
    local m = self:getCompactMetrics()
    local w = m.page_w
    if self.frontlight and self.frontlight ~= "" then
        w = w + m.gap + m.sun_box
    end
    return w
end

-- Insets (left, top, right, bottom) of the text lines inside the page, from the real margins of the book.
-- iw, ih: room inside the outline. Each inset is at least 1 px and at most a third of the room
function TopBar:getCompactInsets(iw, ih)
    local c = self.ui and self.ui.document and self.ui.document.configurable
    if not (c and c.h_page_margins) then return 1, 1, 1, 1 end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local function inset(margin, screen, room)
        if type(margin) ~= "number" or screen <= 0 then return 1 end
        local v = math.floor(Screen:scaleBySize(margin) / screen * room * TopBar.COMPACT_MARGIN_MAGNIFY + 0.5)
        return math.max(1, math.min(v, math.floor(room / 3)))
    end
    return inset(c.h_page_margins[1], sw, iw), inset(c.t_page_margin, sh, ih),
        inset(c.h_page_margins[2], sw, iw), inset(c.b_page_margin, sh, ih)
end

function TopBar:paintCompactPage(bb, px, py, m, match)
    local black = Blitbuffer.COLOR_BLACK
    local t, w, h = m.t, m.page_w, m.page_h
    if match then
        bb:paintRect(px, py, w, t, black)
        bb:paintRect(px, py + h - t, w, t, black)
        bb:paintRect(px, py, t, h, black)
        bb:paintRect(px + w - t, py, t, h, black)
    else
        -- dotted outline
        local step = 2 * t
        for i = 0, w - 1, step do
            local len = math.min(t, w - i)
            bb:paintRect(px + i, py, len, t, black)
            bb:paintRect(px + i, py + h - t, len, t, black)
        end
        for i = 0, h - 1, step do
            local len = math.min(t, h - i)
            bb:paintRect(px, py + i, t, len, black)
            bb:paintRect(px + w - t, py + i, t, len, black)
        end
    end
    -- text lines inside the margins, every 4th one shorter (end of a paragraph)
    local room_w, room_h = w - 2 * t, h - 2 * t
    local l, top, r, b = self:getCompactInsets(room_w, room_h)
    local ix, iy = px + t + l, py + t + top
    local iw, ih = room_w - l - r, room_h - top - b
    if iw < 1 or ih < 1 then return end
    local color = match and black or Blitbuffer.COLOR_DARK_GRAY
    local pitch = 2 * t
    local n = 0
    for yy = iy, iy + ih - t, pitch do
        n = n + 1
        local lw = (n % 4 == 0) and math.max(1, math.floor(iw * 0.6)) or iw
        bb:paintRect(ix, yy, lw, t, color)
    end
end

-- One pip per margin preset under the page; the current one is longer
function TopBar:paintCompactPips(bb, px, py, m, count, current)
    if not count or count < 1 then return end
    local black = Blitbuffer.COLOR_BLACK
    local slots = 2 * count - 1
    local pw = math.max(1, math.floor(m.page_w / slots))
    local x0 = px + math.floor((m.page_w - pw * slots) / 2)
    for i = 1, count do
        local ph = (i == current) and m.pip_h or m.t
        bb:paintRect(x0 + (i - 1) * 2 * pw, py, pw, ph, black)
    end
end

-- Sun: the disc (half filled when warm, like ◐) and 0, 4 or 8 rays
function TopBar:paintCompactSun(bb, cx, cy, m, rays, warm)
    local black = Blitbuffer.COLOR_BLACK
    local r, t = m.r, m.t
    local ri = r - t
    for dy = -r, r do
        local hw = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        local row = cy + dy
        if not warm or math.abs(dy) >= ri then
            bb:paintRect(cx - hw, row, 2 * hw + 1, 1, black)
        else
            local ihw = math.floor(math.sqrt(ri * ri - dy * dy) + 0.5)
            bb:paintRect(cx - hw, row, hw + 1, 1, black)
            if hw > ihw then
                bb:paintRect(cx + ihw + 1, row, hw - ihw, 1, black)
            end
        end
    end
    if rays < 4 then return end
    local d0, d1, ray = m.d0, m.d1, m.ray
    local h = math.floor(t / 2)
    bb:paintRect(cx - h, cy - d1 + 1, t, ray, black) -- up
    bb:paintRect(cx - h, cy + d0, t, ray, black)     -- down
    bb:paintRect(cx - d1 + 1, cy - h, ray, t, black) -- left
    bb:paintRect(cx + d0, cy - h, ray, t, black)     -- right
    if rays < 8 then return end
    -- diagonals, a bit shorter so they stay inside the same box
    local a = math.floor(d0 * 0.7071 + 0.5)
    local b = math.max(a, math.floor((d1 - 1) * 0.7071 + 0.5))
    for k = a, b do
        bb:paintRect(cx + k - h, cy - k - h, t, t, black)
        bb:paintRect(cx - k - h, cy - k - h, t, t, black)
        bb:paintRect(cx + k - h, cy + k - h, t, t, black)
        bb:paintRect(cx - k - h, cy + k - h, t, t, black)
    end
end

-- left: x of the left edge. center_y: the center line of the classic indicator, the page is centered on it
function TopBar:paintCompactIndicator(bb, left, center_y)
    bb = self:toneCanvas(bb)
    local m = self:getCompactMetrics()
    local py = center_y - math.floor(m.page_h / 2)
    self:paintCompactPage(bb, left, py, m, self:marginsMatchTopBar())

    local pti = self.ui and self.ui.pagetextinfo
    if pti and pti.margin_presets then
        local current = tonumber(self:getCurrentPresetText())
        self:paintCompactPips(bb, left, py + m.page_h + m.pip_gap, m, #pti.margin_presets, current)
    end

    if self.frontlight and self.frontlight ~= "" then
        local step = tonumber(self:getLightLevelText()) or 0
        local rays = (step >= 2 and 8) or (step == 1 and 4) or 0
        local cx = left + m.page_w + m.gap + math.floor(m.sun_box / 2)
        self:paintCompactSun(bb, cx, center_y, m, rays, self.warm_on)
    end
end

-- ==========================================================================
-- Hanging indicator: strips hanging from the top edge of the screen
-- ==========================================================================
--
--    ▇▇▇   │          chain (margins): one link per preset number (preset 3 = 3 links),
--          ●            ending in a swallowtail like the ribbon bookmark of a book.
--    ▇▇▇   ●            solid = margins of the preset, outline only = they are not.
--                       no preset = only the swallowtail, in outline
--    ▇▇▇              cord (light), like the pull cord of a lamp, only with the light on:
--    ▇ ▇                one bead per step (step 2 = 2 beads), a thicker cord = warm light,
--                       dashed cord with one hollow bead = another level (slider)
--
-- Both hang from the very top of the screen, so they read as strips and not as text. Drawn with
-- paintRect only (no fonts) and only black pixels, so a custombg picture is kept. Sizes in dp
TopBar.HANG_RIBBON_W = 9     -- width of the chain
TopBar.HANG_LINK_H = 3       -- height of one link
TopBar.HANG_LINK_GAP = 1     -- space between links
TopBar.HANG_TAIL_H = 6       -- the swallowtail at the end of the chain
TopBar.HANG_NOTCH = 3        -- depth of the swallowtail cut
TopBar.HANG_GAP = 4          -- between the chain and the cord
TopBar.HANG_BULB_R = 3       -- radius of a bead
TopBar.HANG_CORD_TOP = 4     -- cord above the first bead
TopBar.HANG_BEAD_GAP = 3     -- cord between beads
TopBar.HANG_CORD_OTHER = 6   -- dashed cord, another level
TopBar.HANG_CORD_WARM = 3    -- width of the cord with warm light (1 dp otherwise)

function TopBar:getHangingMetrics()
    -- everything in whole pixels: with a fractional size the cord and the beads could round to
    -- different columns and the cord would not run through the middle of the beads
    local function px(v, min) return math.max(min or 0, math.floor(Screen:scaleBySize(v) + 0.5)) end
    local m = {}
    m.t = px(1, 1)
    m.w = px(TopBar.HANG_RIBBON_W)
    m.link = math.max(3 * m.t, px(TopBar.HANG_LINK_H))
    m.link_gap = px(TopBar.HANG_LINK_GAP, 1)
    m.tail = px(TopBar.HANG_TAIL_H)
    m.notch = px(TopBar.HANG_NOTCH, 2)
    m.gap = px(TopBar.HANG_GAP)
    m.r = px(TopBar.HANG_BULB_R, 2)
    m.cord_warm = px(TopBar.HANG_CORD_WARM, 3)
    m.cord_top = px(TopBar.HANG_CORD_TOP)
    m.bead_gap = px(TopBar.HANG_BEAD_GAP, 1)
    m.cord_other = px(TopBar.HANG_CORD_OTHER)
    return m
end

function TopBar:getHangingIndicatorWidth()
    local m = self:getHangingMetrics()
    local w = m.w
    if self.frontlight and self.frontlight ~= "" then
        w = w + m.gap + 2 * m.r + 1
    end
    return w
end

-- One link of the chain: a block, solid or in outline
function TopBar:paintHangingLink(bb, left, top, m, solid)
    local black = Blitbuffer.COLOR_BLACK
    local t, w, h = m.t, m.w, m.link
    if solid then
        bb:paintRect(left, top, w, h, black)
    else
        bb:paintRect(left, top, w, t, black)
        bb:paintRect(left, top + h - t, w, t, black)
        bb:paintRect(left, top, t, h, black)
        bb:paintRect(left + w - t, top, t, h, black)
    end
end

-- The swallowtail at the end of the chain: left and right parts of each row (the cut takes the middle)
function TopBar:paintHangingTail(bb, left, top, m, solid)
    local black = Blitbuffer.COLOR_BLACK
    local t, w, h, notch = m.t, m.w, m.tail, math.min(m.notch, m.tail - 1)
    local half = math.floor(w / 2)
    for k = 0, h - 1 do
        local cut = 0
        if k >= h - notch then
            cut = math.floor((k - (h - notch) + 1) * half / notch + 0.5)
        end
        local lw = half - cut        -- left part: [0, lw)
        local rx = w - (half - cut)  -- right part: [rx, w)
        local row = top + k
        if solid then
            if cut == 0 then
                bb:paintRect(left, row, w, 1, black)
            elseif lw > 0 then
                bb:paintRect(left, row, lw, 1, black)
                bb:paintRect(left + rx, row, w - rx, 1, black)
            end
        else
            if k < t or cut == 0 and k >= h - t then
                bb:paintRect(left, row, w, 1, black) -- top edge
            else
                local side = math.min(t, math.max(lw, 1))
                bb:paintRect(left, row, side, 1, black)
                bb:paintRect(left + w - side, row, side, 1, black)
                if cut > 0 and lw > t then
                    bb:paintRect(left + lw - t, row, t, 1, black)
                    bb:paintRect(left + rx, row, t, 1, black)
                end
            end
        end
    end
end

-- The chain: one link per preset number, then the swallowtail
function TopBar:paintHangingChain(bb, left, top, m, match, preset)
    local n = preset and math.max(0, math.min(preset, 6)) or 0
    local solid = match and n > 0
    local y = top
    for _ = 1, n do
        self:paintHangingLink(bb, left, y, m, solid)
        y = y + m.link + m.link_gap
    end
    self:paintHangingTail(bb, left, y, m, solid)
end

-- A ring of radius r and thickness t centered on (cx, cy): 2 r + 1 pixels across
function TopBar:paintHangingRing(bb, cx, cy, r, t)
    local black = Blitbuffer.COLOR_BLACK
    local ri = r - t
    for dy = -r, r do
        local hw = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        local row = cy + dy
        if math.abs(dy) > ri then
            bb:paintRect(cx - hw, row, 2 * hw + 1, 1, black)
        else
            local ihw = math.floor(math.sqrt(ri * ri - dy * dy) + 0.5)
            bb:paintRect(cx - hw, row, hw - ihw, 1, black)
            bb:paintRect(cx + ihw + 1, row, hw - ihw, 1, black)
        end
    end
end

-- A bead: full disc, or a ring when hollow
function TopBar:paintHangingBead(bb, cx, cy, m, hollow)
    if hollow then
        self:paintHangingRing(bb, cx, cy, m.r, m.t)
        return
    end
    self:paintCompactSun(bb, cx, cy, { r = m.r, t = m.t }, 0, false)
end

-- The lamp cord: one bead per step, or a dashed cord with a hollow bead for another level.
-- The cord is an odd number of pixels wide, centered on cx like the beads (2 r + 1 across)
function TopBar:paintHangingCord(bb, cx, top, m, step, warm)
    local black = Blitbuffer.COLOR_BLACK
    -- warm light: a thicker cord. Never wider than the beads
    local base = warm and math.min(m.cord_warm, 2 * m.r - 1) or m.t
    local h = math.floor(base / 2)
    local t = 2 * h + 1
    local x = cx - h
    local n = math.max(0, math.min(step or 0, 4))
    if n == 0 then
        local len = m.cord_other
        local dash = 2 * t
        for yy = 0, len - 1, 2 * dash do
            bb:paintRect(x, top + yy, t, math.min(dash, len - yy), black)
        end
        self:paintHangingBead(bb, cx, top + len + m.r, m, true)
        return
    end
    local pitch = 2 * m.r + 1 + m.bead_gap
    local first = top + m.cord_top + m.r
    local last = first + (n - 1) * pitch
    -- the cord runs through all the beads
    bb:paintRect(x, top, t, last - first + first - top, black)
    for i = 0, n - 1 do
        self:paintHangingBead(bb, cx, first + i * pitch, m, false)
    end
end

-- left: x of the left edge of the indicator. top: the top of the screen (the strips hang from it)
function TopBar:paintHangingIndicator(bb, left, top)
    bb = self:toneCanvas(bb)
    local m = self:getHangingMetrics()
    local preset = tonumber(self:getCurrentPresetText())
    self:paintHangingChain(bb, left, top, m, self:marginsMatchTopBar(), preset)
    if self.frontlight and self.frontlight ~= "" then
        -- the step of page text info, read directly: the cord shows it even with "Show frontlight step" off
        local step = 0
        local pti = self.ui and self.ui.pagetextinfo
        if pti and pti.getCurrentFrontlightStep then
            local ok, s = pcall(pti.getCurrentFrontlightStep, pti)
            if ok and type(s) == "number" then step = s end
        end
        local cx = left + m.w + m.gap + m.r
        self:paintHangingCord(bb, cx, top, m, step, self.warm_on)
    end
end

-- ==========================================================================
-- Badges indicator: a square for the page (margins) and a circle for the light, each with its number
-- ==========================================================================
--
--    square: number = margin preset ("-" no preset). Solid = margins of the preset, outline = they are not
--    circle: only with the light on. Number = frontlight step (a small dot: another level).
--            Solid = warm light, outline = not warm
--
-- Drawn with paintRect only: the digits are a 3x5 pixel font, so no fonts are needed
TopBar.BADGE_SIZE = 14 -- side of the square and diameter of the circle, in dp
TopBar.BADGE_GAP = 3   -- between both

-- Rows of each glyph, 3 bits per row (4 = left, 2 = middle, 1 = right)
local BADGE_GLYPHS = {
    ["1"] = { 2, 6, 2, 2, 7 },
    ["2"] = { 7, 1, 7, 4, 7 },
    ["3"] = { 7, 1, 7, 1, 7 },
    ["4"] = { 5, 5, 7, 1, 1 },
    ["5"] = { 7, 4, 7, 1, 7 },
    ["6"] = { 7, 4, 7, 5, 7 },
    ["7"] = { 7, 1, 1, 2, 2 },
    ["8"] = { 7, 5, 7, 5, 7 },
    ["9"] = { 7, 5, 7, 1, 7 },
    ["0"] = { 7, 5, 5, 5, 7 },
    ["+"] = { 0, 2, 7, 2, 0 },
    ["-"] = { 0, 0, 7, 0, 0 },
}

-- Color of the indicators on a color screen: the "accent" tone of the pagetextinfo views (reading_common), with
-- "In color" (Page text info > Pixel dashboard). nil: black and white, as always
function TopBar:getToneColor(name)
    local Common = package.loaded["reading_common"] -- loaded by pagetextinfo
    if not (Common and Screen.isColorEnabled and Screen:isColorEnabled()
            and G_reader_settings:nilOrTrue("pagetextinfo_pixel_color")) then
        return nil
    end
    return Common.uiColor(name or "accent"), Common
end

-- Buffer on which what is painted black (dark gray) takes the tone; bb itself without color
function TopBar:toneCanvas(bb)
    local accent, Common = self:getToneColor()
    if not accent then return bb end
    local bar = self:getToneColor("bar")
    return setmetatable({}, {
        __index = function(_t, k)
            if k == "paintRect" then
                return function(_self, x, y, w, h, color)
                    if color == Blitbuffer.COLOR_BLACK then color = accent
                    elseif color == Blitbuffer.COLOR_DARK_GRAY then color = bar end
                    return Common.rect(bb, x, y, w, h, color)
                end
            end
            local v = bb[k]
            if type(v) == "function" then
                return function(_self, ...) return v(bb, ...) end
            end
            return v
        end,
    })
end

-- Paints a text widget with the tone, and leaves its color as it was
function TopBar:paintToned(widget, text_widget, bb, x, y)
    local tone = self:getToneColor()
    if not tone then return widget:paintTo(bb, x, y) end
    local old = text_widget.fgcolor
    text_widget.fgcolor = tone
    widget:paintTo(bb, x, y)
    text_widget.fgcolor = old
end

function TopBar:getBadgeMetrics()
    local m = {}
    -- odd size, so the circle and the glyph have a middle pixel
    m.side = math.floor(Screen:scaleBySize(TopBar.BADGE_SIZE) / 2) * 2 + 1
    m.t = math.max(1, math.floor(Screen:scaleBySize(1.5) + 0.5)) -- outline
    m.cell = math.max(1, math.floor(m.side * 0.6 / 5))         -- one pixel of the glyph
    m.gap = Screen:scaleBySize(TopBar.BADGE_GAP)
    return m
end

function TopBar:getBadgesIndicatorWidth()
    local m = self:getBadgeMetrics()
    if self.frontlight and self.frontlight ~= "" then
        return 2 * m.side + m.gap
    end
    return m.side
end

-- A glyph centered in the badge whose top left corner is (left, top)
function TopBar:paintBadgeGlyph(bb, left, top, m, glyph, color)
    local rows = BADGE_GLYPHS[glyph]
    if not rows then return end
    local x0 = left + math.floor((m.side - 3 * m.cell) / 2)
    local y0 = top + math.floor((m.side - 5 * m.cell) / 2)
    for row, bits in ipairs(rows) do
        for col = 0, 2 do
            if math.floor(bits / 2 ^ (2 - col)) % 2 == 1 then
                bb:paintRect(x0 + col * m.cell, y0 + (row - 1) * m.cell, m.cell, m.cell, color)
            end
        end
    end
end

function TopBar:paintBadgesIndicator(bb, left, center_y)
    bb = self:toneCanvas(bb)
    local m = self:getBadgeMetrics()
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local side, t = m.side, m.t
    local half = math.floor(side / 2)
    local top = center_y - half

    -- margins
    local preset = self:getCurrentPresetText()
    local match = self:marginsMatchTopBar()
    if match then
        bb:paintRect(left, top, side, side, black)
    else
        bb:paintRect(left, top, side, t, black)
        bb:paintRect(left, top + side - t, side, t, black)
        bb:paintRect(left, top, t, side, black)
        bb:paintRect(left + side - t, top, t, side, black)
    end
    self:paintBadgeGlyph(bb, left, top, m, preset ~= "" and preset or "-", match and white or black)

    -- light
    if not (self.frontlight and self.frontlight ~= "") then return end
    local cleft = left + side + m.gap
    local cx = cleft + half
    if self.warm_on then
        for dy = -half, half do
            local hw = math.floor(math.sqrt((half + 0.5) * (half + 0.5) - dy * dy))
            bb:paintRect(cx - hw, center_y + dy, 2 * hw + 1, 1, black)
        end
    else
        local ri = half - t
        for dy = -half, half do
            local hw = math.floor(math.sqrt((half + 0.5) * (half + 0.5) - dy * dy))
            if math.abs(dy) > ri then
                bb:paintRect(cx - hw, center_y + dy, 2 * hw + 1, 1, black)
            else
                local ihw = math.floor(math.sqrt((ri + 0.5) * (ri + 0.5) - dy * dy))
                bb:paintRect(cx - hw, center_y + dy, hw - ihw, 1, black)
                bb:paintRect(cx + ihw + 1, center_y + dy, hw - ihw, 1, black)
            end
        end
    end
    local color = self.warm_on and white or black
    local step = self:getLightLevelText()
    if BADGE_GLYPHS[step] then
        self:paintBadgeGlyph(bb, cleft, top, m, step, color)
    else
        -- another level (or "Show frontlight step" off): a dot in the middle
        local d = m.cell + 2 * math.floor(m.cell / 2)
        bb:paintRect(cx - math.floor(d / 2), center_y - math.floor(d / 2), d, d, color)
    end
end

-- ==========================================================================
-- Number badge and page badges (bottom center, bar disabled)
-- ==========================================================================

-- Width of a number badge: a square side at least, wider when the digits need it
function TopBar:getNumberBadgeWidth(m, text)
    local text_w = #text * 4 * m.cell - m.cell -- 3 columns per glyph and 1 between them
    local pad = math.max(2 * m.t, math.floor((m.side - 5 * m.cell) / 2))
    local w = math.max(m.side, text_w + 2 * pad)
    return w + (w - text_w) % 2, text_w
end

-- A number in a box, or in a circle (a pill when wider) with round = true. Outline, or solid with white digits.
-- Returns the width
function TopBar:paintNumberBadge(bb, left, center_y, m, text, solid, round)
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local side, t, cell = m.side, m.t, m.cell
    local half = math.floor(side / 2)
    local top = center_y - half
    local w, text_w = self:getNumberBadgeWidth(m, text)
    -- blank pixels at each end of a row of a shape with radius r
    local function inset(r, dy)
        if not round then return 0 end
        return r - math.floor(math.sqrt((r + 0.5) * (r + 0.5) - dy * dy))
    end
    for dy = -half, half do
        local o = inset(half, dy)
        local row = center_y + dy
        if solid or math.abs(dy) > half - t then
            bb:paintRect(left + o, row, w - 2 * o, 1, black)
        else
            local edge = t + inset(half - t, dy) - o
            bb:paintRect(left + o, row, edge, 1, black)
            bb:paintRect(left + w - o - edge, row, edge, 1, black)
        end
    end
    -- paintBadgeGlyph() centers a glyph in a square badge: shift so that it starts at glyph_x
    local offset = math.floor((side - 3 * cell) / 2)
    local glyph_x = left + math.floor((w - text_w) / 2)
    for i = 1, #text do
        self:paintBadgeGlyph(bb, glyph_x - offset, top, m, text:sub(i, i), solid and white or black)
        glyph_x = glyph_x + 4 * cell
    end
    return w
end

TopBar.PAGE_BADGE_FRAME = true -- true: box around the page number and circle around the chapter pages

-- Metrics of the bottom badges: the ones of the indicator
function TopBar:getNumberBadgeMetrics()
    return self:getBadgeMetrics()
end

-- Metrics of the chapter badge: same size and outline as the page one, smaller digits
function TopBar:getSmallBadgeMetrics()
    local m = self:getBadgeMetrics()
    m.cell = math.max(1, m.cell - 1)
    return m
end

-- The number in the pixel digits of the indicator, on a white buffer of exactly its size
function TopBar:getBadgeText(m, text)
    local cell = m.cell
    local w, h = #text * 4 * cell - cell, 5 * cell -- 3 columns per glyph and 1 between them
    local buf = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    buf:fill(Blitbuffer.COLOR_WHITE)
    -- paintBadgeGlyph() centers a glyph in a square badge: one as high as the glyph starts one cell to the left
    local glyph = { side = h, cell = cell }
    for i = 1, #text do
        self:paintBadgeGlyph(buf, (i - 1) * 4 * cell - cell, 0, glyph, text:sub(i, i), Blitbuffer.COLOR_BLACK)
    end
    return { buf = buf, bw = w, bh = h, x = 0, y = 0, w = w, h = h }
end

-- Size of a number badge: a square side at least, wider when the digits need it. The parity follows the digits, so
-- the blank is the same on opposite sides
function TopBar:getNumberBadgeSize(m, ink, round)
    local h = m.side + (m.side - ink.h) % 2
    -- a true circle while the corners of the digits fit inside the outline, a pill when they do not
    if round and math.sqrt(ink.w * ink.w + ink.h * ink.h) <= h - 2 * m.t then
        return h, h
    end
    local w = math.max(h, ink.w + 2 * (m.t + Screen:scaleBySize(2)))
    return w + (w - ink.w) % 2, h
end

-- A rounded shape (hard edges, like the indicator) with its top left corner at (left, top), only where it is drawn (a custombg picture is
-- kept). radius 0: a box. filled(x, y) says which parts besides the outline are black. ink: digits on top of it,
-- white when the shape is solid
function TopBar:paintBadgeShape(bb, left, top, w, h, radius, t, filled, ink, solid)
    local buf = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8A)
    local tx = ink and math.floor((w - ink.w) / 2) - ink.x
    local ty = ink and math.floor((h - ink.h) / 2) - ink.y
    local tone = self:getToneColor()
    for yy = 0, h - 1 do
        for xx = 0, w - 1 do
            -- distance from the center of the pixel to the border (negative inside)
            local qx = math.abs(xx + 0.5 - w / 2) - (w / 2 - radius)
            local qy = math.abs(yy + 0.5 - h / 2) - (h / 2 - radius)
            local ox, oy = math.max(qx, 0), math.max(qy, 0)
            local d = math.sqrt(ox * ox + oy * oy) + math.min(math.max(qx, qy), 0) - radius
            local outer = d <= 0 and 1 or 0
            local inner = d <= -t and 1 or 0
            local alpha = (solid or (filled and filled(xx, yy))) and outer or (outer - inner)
            local digit = 0
            if ink then
                local ix, iy = xx - tx, yy - ty
                if ix >= 0 and iy >= 0 and ix < ink.bw and iy < ink.bh then
                    digit = 1 - ink.buf:getPixel(ix, iy):getColor8().a / 255
                end
            end
            local gray = 0
            if solid then
                gray = digit * 255
            else
                alpha = math.max(alpha, digit)
            end
            if not tone then
                buf:setPixel(xx, yy, Blitbuffer.Color8A(math.floor(gray + 0.5), math.floor(alpha * 255 + 0.5)))
            else
                -- the same shape on the screen: black -> tone, white stays white, soft edges mixed with what is under
                local sx, sy = left + xx, top + yy
                if alpha > 0 and sx >= 0 and sy >= 0 and sx < bb:getWidth() and sy < bb:getHeight() then
                    local white = gray / 255
                    local r = tone.r + (255 - tone.r) * white
                    local g = tone.g + (255 - tone.g) * white
                    local b = tone.b + (255 - tone.b) * white
                    if alpha < 1 then
                        local under = bb:getPixel(sx, sy):getColorRGB32()
                        r = under.r + (r - under.r) * alpha
                        g = under.g + (g - under.g) * alpha
                        b = under.b + (b - under.b) * alpha
                    end
                    bb:setPixel(sx, sy, Blitbuffer.ColorRGB32(math.floor(r + 0.5), math.floor(g + 0.5),
                        math.floor(b + 0.5), 0xFF))
                end
            end
        end
    end
    if not tone then bb:alphablitFrom(buf, left, top, 0, 0, w, h) end
    buf:free()
end

-- A number in a box, or in a circle (a pill when wider) with round = true. Outline, or solid with white digits.
-- ink comes from getBadgeText() and is freed here. Returns the width and the height
function TopBar:paintNumberBadge(bb, left, center_y, m, ink, solid, round)
    local w, h = self:getNumberBadgeSize(m, ink, round)
    self:paintBadgeShape(bb, left, center_y - math.floor(h / 2), w, h, round and h / 2 or 0, m.t, nil, ink, solid)
    ink.buf:free()
    return w, h
end

-- The same numbers without frames: both sit on the same bottom line and are centered as one group
function TopBar:paintPlainNumbers(bb, center_x, center_y, page_ink, left_ink)
    local gap = Screen:scaleBySize(5)
    local total = page_ink.w + (left_ink and gap + left_ink.w or 0)
    local left = center_x - math.floor(total / 2)
    local bottom = center_y - math.floor(page_ink.h / 2) + page_ink.h
    local function paint(ink, x)
        -- 1 px of room around the dark pixels, for the soft edges of the digits (radius and outline 0: no shape)
        self:paintBadgeShape(bb, x - 1, bottom - ink.h - 1, ink.w + 2, ink.h + 2, 0, 0, nil, ink, false)
        ink.buf:free()
    end
    paint(page_ink, left)
    if left_ink then paint(left_ink, left + page_ink.w + gap) end
end

-- box: page number. Box and circle are centered on the screen as one group
-- circle (smaller number): pages left in the chapter
function TopBar:paintPageBadges(bb, center_x, center_y)
    local page = self.current_page_text.text:match("%d+")
    if not page then return end -- empty with the status bar on
    local m, small = self:getNumberBadgeMetrics(), self:getSmallBadgeMetrics()
    local page_ink = self:getBadgeText(m, page)
    local pages_left = self.chapter_pages_left_text.text:match("%d+")
    local left_ink = pages_left and self:getBadgeText(small, pages_left)
    if not TopBar.PAGE_BADGE_FRAME then
        self:paintPlainNumbers(bb, center_x, center_y, page_ink, left_ink)
        return
    end
    -- both badges and the gap between them are centered together
    local total = self:getNumberBadgeSize(m, page_ink)
    if left_ink then
        total = total + m.gap + self:getNumberBadgeSize(small, left_ink, true)
    end
    local left = center_x - math.floor(total / 2)
    local w = self:paintNumberBadge(bb, left, center_y, m, page_ink, false, false)
    if left_ink then
        self:paintNumberBadge(bb, left + w + m.gap, center_y, small, left_ink, false, true)
    end
end

-- ==========================================================================
-- Daily goal badges (bottom left, bar disabled)
-- ==========================================================================
--
--    box:    minutes left to the daily time goal (outline). Goal reached: solid, "+N" minutes over it
--    circle: fills clockwise with the part of the goal already read, solid when reached
--
-- Same size, outline and pixel digits as the badges indicator

-- left: x of the left edge. center_y: the center line of both badges
function TopBar:paintGoalBadges(bb, left, center_y)
    local done, goal = self.goal_done_minutes, self.daily_time_goal
    if not (done and goal) then return end
    local m = self:getNumberBadgeMetrics()
    local reached = done >= goal

    -- box with the number
    local text = reached and ("+" .. (done - goal)) or tostring(goal - done)
    local w, h = self:paintNumberBadge(bb, left, center_y, m, self:getBadgeText(m, text), reached, false)

    -- progress circle, filled clockwise from 12 o'clock
    local angle = 2 * math.pi * (reached and 1 or done / goal)
    local function filled(xx, yy)
        return angle > 0 and math.atan2(xx + 0.5 - h / 2, h / 2 - yy - 0.5) % (2 * math.pi) <= angle
    end
    self:paintBadgeShape(bb, left + w + m.gap, center_y - math.floor(h / 2), h, h, h / 2, m.t, filled, nil, reached)
end

TopBar.BOTTOM_LINE_UP = 6 -- dp between the screen bottom and the goal box; raise it to move the whole bottom line up

-- Center line shared by the goal badges and the page numbers
function TopBar:getGoalBadgesCenter()
    local side = self:getBadgeMetrics().side
    return Screen:getHeight() - Screen:scaleBySize(TopBar.BOTTOM_LINE_UP) - (side - math.floor(side / 2))
end

function TopBar:paintBottomBadges(bb, x)
    if TopBar.is_enabled or self.fm or self.status_bar then return end
    if self.ui and self.ui.bookends and self.ui.bookends.enabled then return end
    if self.settings:nilOrTrue("goal_badges") and self.goal_text.text ~= "" then
        self:paintGoalBadges(bb, x + TopBar.MARGIN_SIDES, self:getGoalBadgesCenter())
    end
end

function TopBar:onSetPageMargins() self:refreshMarginIndicator() end
function TopBar:onSetPageHorizMargins() self:refreshMarginIndicator() end
function TopBar:onSetPageTopMargin() self:refreshMarginIndicator() end
function TopBar:onSetPageBottomMargin() self:refreshMarginIndicator() end
-- Sent by the plugin's applyMargins()/onAdjustBottomMargin() when it changes top and bottom together
function TopBar:onSetPageTopAndBottomMargin() self:refreshMarginIndicator() end

-- ==========================================================================
-- Refresh events
-- ==========================================================================

-- A bookmark moves the corner mark between the top and the bottom corner, but ReaderBookmark:onToggleBookmark()
-- only refreshes the dog-ear region (top right), so the lower corner was painted but not shown on screen.
-- On the next tick, when view.dogear_visible is already updated, both corners are refreshed.
-- Returns nothing so the event keeps going
function TopBar:onAnnotationsModified()
    UIManager:nextTick(function()
        if not (self.ui and self.ui.document) then return end
        local size = cornerMarkSize() + Screen:scaleBySize(2)
        for __, corner_y in ipairs({ 0, Screen:getHeight() - size }) do
            UIManager:setDirty(self.view.dialog, function()
                return "ui", Geom:new{ x = Screen:getWidth() - size, y = corner_y, w = size, h = size }
            end)
        end
    end)
end

function TopBar:onFrontlightStateChanged()
    local top_widget_container = UIManager:getTopmostVisibleWidget() or {}
    if not Device.screen_saver_mode and top_widget_container.name == "ReaderUI" then
        self:toggleBar()
        -- local Screen = require("device").screen
        -- self:paintTo(Screen.bb, 0, 0)
        -- UIManager:setDirty(self, "ui")
        -- Repaint the whole reader in those areas (page + bar), not the bar alone on top of what was on
        -- screen: painting only the bar left the old light level under the new one ("2" over "1")
        -- UIManager:widgetRepaint(self, 0, 0)
        UIManager:setDirty(self.view.dialog, function()
            return "ui",
            Geom:new{ w = Screen:getWidth(), h = self:getHeight(), y = 0}
        end)
        UIManager:setDirty(self.view.dialog, function()
            return "ui",
            Geom:new{ w = Screen:getWidth(),
            h = self:getBottomHeight(),
            y = Screen:getHeight() - self:getBottomHeight()}
        end)
    end
end

-- Defined in the init() function using registerPostReaderReadyCallback() after nextTick()
-- so it is not called several times when opening the document by other sources using registerPostReaderReadyCallback()
-- function TopBar:onPageUpdate()
--     self:toggleBar()
-- end

function TopBar:onPosUpdate(new_pos)
    self:toggleBar()
end

-- ==========================================================================
-- Rendering
-- ==========================================================================

function TopBar:toggleBar(light_on)
    -- the minute tick starts here too, in case ReaderReady did not reach the top bar
    if not self._tick_due and not self._tick_off and not self.fm then self:scheduleMinuteTick() end
    if self.init_page == nil and self.ui.pagemap:wantsPageLabels() then
        self.init_page = self.ui.pagemap:getCurrentPageLabel(true)
    end

    if self.init_page_screens == nil then
        self.init_page_screens = self.view.footer.pageno
    end

    if TopBar.is_enabled then
        local user_duration_format = "modern"
        -- A single "now" for the whole refresh, so every counter is computed against the same instant
        local now = os.time()
        local elapsed = now - self.start_session_time
        local session_time = datetime.secondsToClockDuration(user_duration_format, elapsed, false)

        local function toHoursOrDays(seconds)
            if seconds >= 86400 then
                return string.format("%.1fd", seconds / 86400)
            elseif seconds >= 3600 then
                return string.format("%.1fh", seconds / 3600)
            else
                return string.format("%.0fm", seconds / 60)
            end
        end

        local duration_raw = math.floor(elapsed)
        -- duration_raw is 0 right after opening or resuming: skip the division (it would give inf/nan wpm)
        if self.ui.statistics and self.ui.statistics._total_words and duration_raw > 0 then
            self.wpm_session = math.floor(self.ui.statistics._total_words / duration_raw)
        end
        self.wpm_text:setText(self.wpm_session .. "wpm")

        local read_today_s  = self.initial_read_today + elapsed
        local read_month_s  = self.initial_read_month + elapsed
        local read_lmonth_s = self.initial_read_last_month
        local read_year_s   = self.initial_read_year + elapsed
        local read_book_s   = self.initial_total_time_book + elapsed

        local read_today      = toHoursOrDays(read_today_s)
        local read_month      = toHoursOrDays(read_month_s)
        local read_last_month = toHoursOrDays(read_lmonth_s)
        local read_year       = toHoursOrDays(read_year_s)
        local read_book       = toHoursOrDays(read_book_s)

        self.session_time_text:setText(datetime.secondsToHour(now, G_reader_settings:isTrue("twelve_hour_clock")))

        -- Page labels (stable page numbers) when the book has them, rendered screen pages otherwise.
        -- Resolved once here and reused by the progress text, the current page and the session pages
        local current_page, last_page, init_page
        if self.ui.pagemap:wantsPageLabels() then
            current_page = self.ui.pagemap:getCurrentPageLabel(true)
            last_page    = self.ui.pagemap:getLastPageLabel(true)
            init_page    = self.init_page
        else
            current_page = self.view.footer.pageno
            last_page    = self.view.footer.pages
            init_page    = self.init_page_screens
        end

        self.progress_book_text:setText(("%d de %d"):format(current_page, last_page))
        self.current_page_text:setText(("%d"):format(current_page))

        local pages_session = current_page - init_page
        local sep = "·"

        self.times_text_text = toHoursOrDays(duration_raw) .. "(" .. pages_session .. "p)" .. sep .. read_today .. sep .. read_month .. sep .. read_last_month .. sep .. read_year
        self.times_text:setText(self.times_text_text)


        local powerd = Device:getPowerDevice()
        local batt_lvl = tostring(powerd:getCapacity())


        local time = datetime.secondsToHour(now, G_reader_settings:isTrue("twelve_hour_clock"))
        self.time_battery_text_text = time .. "|" .. batt_lvl .. "%"

        local words = "?w"
        local file_type = string.lower(string.match(self.ui.document.file, ".+%.([^.]+)") or "")

        local title = self.title
        -- if (title:find("([0-9,]+w)") ~= nil) then
        --     words = self.title:match("([0-9,]+w)"):gsub("w",""):gsub(",","")
        --     local hours_to_read = tonumber(words)/(self.avg_wpm * 60)
        --     local progress =  math.floor(100/hours_to_read * 10)/10
        --     words = title:match("([0-9,]+w)"):gsub("w",""):gsub(",","") .. "w"
        --     self.book_stats_text:setText(words .. "|" .. tostring(progress) .. "%|" .. read_book)
        --     title = title:sub(1, title:find('%(')-2, title:len())
        -- end
        -- title = PTF_BOLD_START .. title .. " with " .. words .. PTF_BOLD_END
        -- if self.series == "" then
        --     title = PTF_BOLD_START .. title .. PTF_BOLD_END
        -- else
        --     title = PTF_BOLD_START .. title .. " (" .. self.series .. ")" .. PTF_BOLD_END
        -- end


        local font_face = self.ui.document._document:getFontFace()
        local plugin = self.ui.pagetextinfo
        -- Real loadable name (works for "NV ..." fonts); old guess as fallback
        local legi = self.legi
        local current_face = (legi and legi:getFaceName())
            or (font_face:gsub("%s+", "") .. "-Regular")
        local display_dpi = Device:getDeviceScreenDPI() or Screen:getDPI()
        -- Rounded to an integer px, same as ptToPx() in the popup
        local size_px = math.floor(display_dpi * self.ui.document.configurable.font_size / 72 + 0.5)
        -- Configured pt used directly (going through the rounded px would shift it slightly)
        local size_pt = self.ui.document.configurable.font_size
        -- 4th arg true, same as the popup
        local face_base = Font:getFace(current_face, size_px, 0, true)
        local x_height = 0
        local x_height_mm = 0
        local x_height_with_range = "N/A"
        local line_height = 0
        local leading_factor_text = "N/A"
        if face_base ~= nil then
            -- If getXHeight() < 1 it is a ratio, otherwise it is already in px.
            -- Kept fractional: no intermediate rounding.
            local xh = face_base.ftsize:getXHeight()
            x_height = (xh < 1) and (xh * size_px) or xh
            -- Unrounded; getXHeightRangeLabel already formats with %.2f
            x_height_mm = x_height * 25.4 / display_dpi

            -- Same x-height calculation as the fonts menu (font_selection_menu.lua:
            -- getFontXHeightInfo for the font in use), so the top bar and that menu agree.
            -- If it can't be obtained, the plain value above is kept.
            local xi = legi and self.ui.font and legi:getFontXHeightInfo(self.ui.font.font_face)
            if xi and xi.mm then
                x_height_mm = xi.mm
                x_height = xi.mm * display_dpi / 25.4  -- keep the leading factor consistent
            end

            -- Previous version: EFFECTIVE x-height (font x book font-size factor, e.g. rem)
            -- from the settings menu (plugin:getXHeightMm()).
            -- local eff_mm = plugin and plugin.getXHeightMm and plugin:getXHeightMm()
            -- if eff_mm then
            --     x_height_mm = eff_mm
            --     x_height = eff_mm * display_dpi / 25.4  -- keep the leading factor consistent
            -- end

            x_height_with_range = self:getXHeightRangeLabel(size_pt, x_height_mm)
            -- (rest unchanged: line_spacing_factor, leading_factor, etc.)
            -- Falls back to 100 (no extra spacing) if line_spacing is nil
            local line_spacing_factor = (self.ui.document.configurable.line_spacing or 100) / 100
            local x_height2, ascender, descender = face_base.ftsize:getAscDesc()
            -- How many times the x_height fits in the line height
            -- The line height is the distance from one baseline line to the other
            -- Unrounded here; rounding happens only in the %.2f below
            -- rem books: the text is drawn at size x factor of the book (xi.rem, set by getFontXHeightInfo, which
            -- already scaled x_height), so the 1.2 em line is that much smaller too
            local rem_factor = (xi and xi.rem) or 1
            local leading_factor = (legi and legi:estimateLeading(size_px, rem_factor,
                self.ui.document.configurable.line_spacing, x_height)) or 0 -- 1.2em: line-height of all Calibre books
            -- Real distance between lines, measured on the page (typography.lua / legibility.lua), so the line-height
            -- of the book counts. Until it is measured (a moment after opening or changing settings) the 1.2 em
            -- estimate is shown with "~"
            local measured = legi and legi:getMeasuredLeading()
            if measured then leading_factor = measured.lf end
            -- %.2f rounds (1.679 -> 1.68), same as the popup
            leading_factor_text = string.format("%s%.2f (%s)", measured and "" or "~", leading_factor,
                legi and legi:classifyLeading(leading_factor, x_height2, ascender, descender) or "?")
        end

        -- No words (stock crengine) or no average wpm: 0% instead of a division by zero
        local hours_to_read = (tonumber(self.total_words) or 0)/((tonumber(self.avg_wpm) or 0) * 60)
        local progress = 0
        if hours_to_read > 0 and hours_to_read < math.huge then
            progress = math.floor(100/hours_to_read * 10)/10
        end
        self.total_wordsk = tostring(math.floor((tonumber(self.total_words) or 0)/1000))
        self.book_stats_text:setText(self.total_wordsk .. "kw|"
        .. tostring(self.sessions_current_book) .. "s|" .. tostring(progress) .. "%|"
        .. read_book)

        self.typography_text:setText(x_height_with_range .. ", lF: " .. leading_factor_text)
        title = PTF_BOLD_START .. title .. PTF_BOLD_END
        self.title_text:setText(title)
        self.series_text:setText(self.series)


        -- One TOC lookup instead of two
        local toc_title = self.ui.toc:getTocTitleByPage(self.view.footer.pageno)
        local chapter = toc_title ~= ""
        and PTF_BOLD_START .. toc_title .. PTF_BOLD_END or ""


        -- self.separator_line.dimen.w = self.main_progress_bar.width
        -- -- progress bars size slightly bigger than the font size
        -- self.progress_bar_book.height = Font:getFace("myfont4").size + 10
        -- self.progress_chapter_bar.height = Font:getFace("myfont4").size + 10

        -- self.progress_bar_book.height = self.title_text:getSize().h
        -- self.progress_chapter_bar.height = self.title_text:getSize().h

        self.progress_bar_book.height = self.progress_book_text.face.size
        self.progress_chapter_bar.height = self.chapter_text.face.size

        if Device:isAndroid() then
            self.progress_bar_book.width = 150
            self.progress_chapter_bar.width = 150
        else
            self.progress_bar_book.width = 250
            self.progress_chapter_bar.width = 250
        end

        self.progress_bar_book.width = self.progress_book_text:getSize().w
        -- if chapter:len() <= 30 then
        --     self.chapter_text:setText(chapter)
        -- else
        --     self.chapter_text:setText(chapter:gsub(1, 30) .. "…")
        -- end
        self.chapter_text:setText(chapter)
        if self.option == 1 then
            -- authors - pub date [- origin] - book stats - typography
            -- pub_date is nil for non-epub files (getPublicationDateBook), so fall back to ""
            local author_parts = {
                self.ui.document._document:getDocumentProps().authors or "",
                self.pub_date or "",
            }
            if self.origin_book and  self.origin_book ~= "" then
                table.insert(author_parts, self.origin_book)
            end
            table.insert(author_parts, self.book_stats_text.text)
            table.insert(author_parts, self.typography_text.text)
            self.author_text:setText(table.concat(author_parts, " - "))
        else
            self.author_text:setText("")
        end


        local left = self.ui.toc:getChapterPagesLeft(self.view.footer.pageno) or self.ui.document:getTotalPagesLeft(self.view.footer.pageno)
        local left_time = (self.ui.statistics and self.ui.statistics:getTimeForPages(left) or _("N/A"))

        self.progress_chapter = self.view.footer:getChapterProgress(false)
        self.progress_chapter_text:setText(self.progress_chapter) -- .. " " .. left_time)

        -- Title font settings, read once: used to fit the chapter text and later to align title and series
        local title_font = self.settings:readSetting("font_title") or "Consolas-Regular.ttf"
        local title_font_size = self.settings:readSetting("font_size_title") or 14

        -- Room for the chapter at the bottom. paintTo() starts it at the screen center, or right after
        -- the times text when that one goes past the center, so it has to end before the chapter
        -- progress text on the right. Still capped at 40% of the screen as before
        local screen_w = Screen:getWidth()
        local times_w = self.stats_times_widget_container[1]:getSize().w
        local chapter_start
        if times_w + TopBar.MARGIN_SIDES > math.floor(screen_w / 2) then
            chapter_start = times_w + TopBar.MARGIN_SIDES + 3
        else
            chapter_start = math.floor(screen_w / 2)
        end
        local chapter_end = screen_w - TopBar.MARGIN_SIDES - self.progress_chapter_text:getSize().w - Screen:scaleBySize(6)
        local chapter_max_w = math.max(math.min(screen_w * 40 * (1/100), chapter_end - chapter_start), Screen:scaleBySize(20))

        local text_widget_container = TextWidget:new{
            text = self.chapter_widget_container[1].text:gsub(" ", "\u{00A0}"), -- no-break-space
            max_width = chapter_max_w,
            face = (Font:getFace(title_font, title_font_size) or Font:getFace("DroidSansMono.ttf", title_font_size)),

            bold = true,
        }
        local fitted_text, __ = text_widget_container:getFittedText()
        self.chapter_widget_container[1].text = fitted_text
        text_widget_container:free()

        --self.progress_chapter_text:setText(self.series)

        -- -- Option 1 for the three bars
        -- self.progress_bar_book:updateStyle(false, nil)


        -- self.progress_chapter_bar:updateStyle(false, nil)

        -- With or without white bordercolor
        -- self.main_progress_bar:updateStyle(false, nil)
        -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_WHITE


        -- -- Option 2 for the three bars
        -- self.main_progress_bar:updateStyle(false, 10) -- Optionally the size
        -- self.progress_bar_book.bgcolor = Blitbuffer.COLOR_DARK_GRAY
        -- self.progress_bar_book.fillcolor = Blitbuffer.COLOR_BLACK


        -- self.progress_chapter_bar.bgcolor = Blitbuffer.COLOR_DARK_GRAY
        -- self.progress_chapter_bar.fillcolor = Blitbuffer.COLOR_BLACK

        -- -- With or without white bordercolor
        -- self.main_progress_bar.bgcolor = Blitbuffer.COLOR_DARK_GRAY
        -- self.main_progress_bar.fillcolor = Blitbuffer.COLOR_BLACK
        -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_WHITE


        -- -- Other options just for top bar
        -- self.main_progress_bar:updateStyle(false, 5)
        -- self.main_progress_bar.bgcolor = Blitbuffer.COLOR_BLACK
        -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_WHITE
        -- self.main_progress_bar.fillcolor = Blitbuffer.COLOR_DARK_GRAY

        -- Same inverted. I like this one
        -- self.main_progress_bar:updateStyle(false, 5)
        -- self.main_progress_bar.bgcolor = Blitbuffer.COLOR_DARK_GRAY
        -- self.main_progress_bar.fillcolor = Blitbuffer.COLOR_BLACK
        -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_WHITE


        -- self.main_progress_bar:updateStyle(false, 1)
        -- self.main_progress_bar.bgcolor = Blitbuffer.COLOR_WHITE
        -- self.main_progress_bar.fillcolor = Blitbuffer.COLOR_DARK_GRAY
        -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_BLACK


        self.main_progress_bar.width = self.width - 2 * TopBar.MARGIN_SIDES
        -- No scaled because margins are saved not scaled even though they are scaled
        -- when set (see onSetPageMargins() in readertypeset.lua)

        -- How far we want the tile and series widget. There is a menu entry to set it up, default 12px
        -- self.space_after_alt_bar = 12
        if self.alt_bar then
            -- Begin alternative progress bar
            -- This last configuration goes with the separation line. Everything is hardcoded because it is difficult to make it proportional
            self.main_progress_bar:updateStyle(false, 1)
            self.main_progress_bar.bgcolor = Blitbuffer.COLOR_WHITE
            self.main_progress_bar.bordercolor = Blitbuffer.COLOR_BLACK
            self.main_progress_bar.fillcolor = Blitbuffer.COLOR_BLACK
            self.main_progress_bar.altbar = true
            self.main_progress_bar.show_percentage = self.option == 2
            self.main_progress_bar.ui = self.ui
            -- Multiple of 3 onwards because we want the line to be a third in the middle of the progress thick line
            -- self.main_progress_bar.altbar_line_thickness = 3
            -- self.main_progress_bar.altbar_line_thickness = 6


            -- self.main_progress_bar.altbar_line_thickness is the line height (thickness) of the progress bar line
            -- self.main_progress_bar.altbar_line_thickness/3 is the line height (thickness) of the fixed static bar line calculated in the widget
            -- We need a minimum tick height of self.main_progress_bar.altbar_line_thickness/3
            -- And then we add a little bit more, an even number, to have the same tick size up and down the line
            -- self.main_progress_bar.altbar_ticks_height = (self.main_progress_bar.altbar_line_thickness/3) + 4 -- Line size, not progress line

            -- Factor variable is not used. I finally hardcoded the value of altbar_ticks_height and altbar_line_thickness
            -- for the only two configurations I like
            -- Both parameteres are initialized when creating progress_bar2 and onSwitchTopBar() changes

            -- self.main_progress_bar.factor = 3
            -- The factor plays well with any value which final product is even (3, 9, 15, 21). So even values. More size, higher ticks. I am using a value of 3 with altbar_line_thickness 3 and 6
            -- A factor of 1 also works and we can alternate it
            -- factor 1 with altbar_line_thickness 3 and factor 3 with altbar_line_thickness 6
            self.main_progress_bar.tick_width = 2 -- Not scaled, we want 2px size for ticks width
            -- End alternative progress bar
        else
            self.main_progress_bar.altbar = false
            -- self.main_progress_bar.height = 20 -- Not scaled
            self.main_progress_bar:setHeight(10)
            -- self.main_progress_bar:updateStyle(false, 10)
            -- self.main_progress_bar.bgcolor = Blitbuffer.COLOR_DARK_GRAY
            -- self.main_progress_bar.fillcolor = Blitbuffer.COLOR_BLACK
            -- self.main_progress_bar.bordercolor = Blitbuffer.COLOR_WHITE
            self.main_progress_bar.bgcolor = Blitbuffer.COLOR_WHITE
            self.main_progress_bar.fillcolor = Blitbuffer.COLOR_DARK_GRAY
            self.main_progress_bar.bordercolor = Blitbuffer.COLOR_BLACK
            self.main_progress_bar.bordersize = Screen:scaleBySize(1)
        end
        -- Before: getBookStat(id_curr_book) here, several SQLite queries on every page turn, and its result was
        -- only checked against nil (what is shown is the pages left of the chapter, already in "left").
        -- Now only whether the book is in the statistics, with no query
        -- local time_spent_book = nil
        -- if self.ui.statistics and self.ui.statistics.id_curr_book then
        --     time_spent_book = self.ui.statistics:getBookStat(self.ui.statistics.id_curr_book)
        -- end
        if not (self.ui.statistics and self.ui.statistics.id_curr_book) then
            self.main_progress_bar.time_spent_book = ""
        else
            -- self.main_progress_bar.time_spent_book = time_spent_book[4][2]
            -- self.main_progress_bar.time_spent_book =  math.floor(self.view.footer.pageno / self.view.footer.pages*1000)/10 .. "%"
            self.main_progress_bar.time_spent_book =  tostring(left)
        end


        self.progress_bar_book.last = self.pages or self.ui.document:getPageCount()
        -- self.progress_bar_book.ticks = self.ui.toc:getTocTicksFlattened()
        self.main_progress_bar.last = self.pages or self.ui.document:getPageCount()
        self.main_progress_bar.ticks = self.ui.toc:getTocTicksFlattened()
        self.progress_bar_book:setPercentage(self.view.footer.pageno / self.view.footer.pages)
        self.main_progress_bar:setPercentage(self.view.footer.pageno / self.view.footer.pages)
        self.progress_chapter_bar:setPercentage(self.view.footer:getChapterProgress(true))
        -- self.progress_bar_book.height = self.title_text:getSize().h
        -- self.progress_chapter_bar.height = self.title_text:getSize().h

        if self.ui.gestures.ignore_hold_corners then
            -- If page text info plugin highlight_all_words_vocabulary_builder_and_notes setting is true, then self.ui.gestures.ignore_hold_corners will be true so the corner words can be double tapped
            if self.ui.pagetextinfo and self.ui.pagetextinfo.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
                self.ignore_corners = "vocabulary"
            else
                self.ignore_corners = "free_double_tap"
            end
        else
            self.ignore_corners = ""
            -- if self.ui.pagetextinfo and self.ui.pagetextinfo.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
            --     self.ignore_corners = "vocabulary"
            -- else
            --     self.ignore_corners = ""
            -- end
        end

        -- ○ ◎ ● ◐ ◑ ◒ ◓
        local configurable = self.ui.document.configurable
        -- powerd already obtained above for the battery level

        -- if self.last_frontlight ~= nil then
        --     self.frontlight = self.last_frontlight
        --     self.last_frontlight = nil
        -- else
        --     if light_on or powerd:isFrontlightOn() then
        --         self.frontlight = " ☼"
        --     else
        --         self.frontlight = ""
        --     end
        -- end
        -- local side_margins = 15
        -- if Device:isAndroid() then
        --     side_margins = 20
        -- end
        -- if configurable.h_page_margins[1] == side_margins and configurable.t_page_margin == Screen:unscaleBySize(self:getHeight())
        --     and configurable.h_page_margins[2] == side_margins and configurable.b_page_margin == Screen:unscaleBySize(self:getBottomHeight()) then
        -- Moved to marginsMatchTopBar(): ● when the margins are the ones of the current preset of the
        -- page text info plugin (margin_presets 1-4); without the plugin, the old check in pixels
        -- if self:marginsMatchTopBar() then
        --     self.test_light_text:setText(" ● " .. self.frontlight)
        -- else
        --     self.test_light_text:setText(" ○ " .. self.frontlight)
        -- end
        -- Frontlight and margins now in updateLightAndMarginIndicator(), shared by every top bar mode
        self:updateLightAndMarginIndicator(light_on)

        -- Keep the centered title + series between the light indicator (top left) and the page
        -- progress (top right). The title is centered, so it gets the same room on both sides, sized
        -- by the wider of the two side widgets. Long titles are cut with an ellipsis instead of
        -- being drawn over them
        local side_w = math.max(self:getIndicatorWidth(), self.progress_book_text:getSize().w)
        local title_max_w = self.width - 2 * (TopBar.MARGIN_SIDES + side_w + Screen:scaleBySize(8))
            - self.series_text:getSize().w
        title_max_w = math.max(title_max_w, Screen:scaleBySize(40))
        if self.title_text.max_width ~= title_max_w then
            self.title_text.max_width = title_max_w
            self.title_text:free() -- the text did not change, so force the size to be computed again
        end


        -- Title/series alignment: the imaginary line through the middle of the lowercase letters
        -- (half the x-height above the baseline) has to be the same for both texts.
        --
        -- Faces: taken from the widgets themselves. Rebuilding them from font_title/Consolas did not
        -- match when "Use system font" is on (cfont) or when no font_title is set (myfont3)
        -- local size_big = title_font_size
        -- local size_small = size_big - 8
        -- local face_big = Font:getFace(title_font, size_big)
        -- local face_small = Font:getFace(title_font, size_small)
        local face_big = self.title_text.face
        local face_small = self.series_text.face

        -- BIG
        local w = TextWidget:new{ text = "x", face = face_big, bold = true }  -- same bold as the real widget
        local baseline_big = w:getBaseline()
        local height_big = w:getSize().h
        w:free()

        -- SMALL  ← AQUÍ ESTABA TU ERROR
        w = TextWidget:new{ text = "x", face = face_small, bold = true }
        local baseline_small = w:getBaseline()
        local height_small = w:getSize().h
        w:free()

        -- x-height in real pixels. getXHeight() can be a ratio (< 1) or already px (see the
        -- typography block above), and the ratio must be multiplied by face.size (px, screen-scaled),
        -- not by the font size setting (pt), which is what was used before
        local function xHeightPx(face)
            local xh = face.ftsize:getXHeight() or 0
            return (xh < 1) and (xh * face.size) or xh
        end
        local x_height_big = xHeightPx(face_big)
        local x_height_small = xHeightPx(face_small)

        -- Middle of the lowercase letters, measured from the top of each widget
        local x_center_big = baseline_big - x_height_big / 2
        local x_center_small = baseline_small - x_height_small / 2
        -- How much lower than the title the series widget has to start so both middles match.
        -- Before it subtracted the whole x-height difference, which aligned the tops of the
        -- lowercase letters (series a bit too high), not their middles
        local baseline_diff = math.floor(x_center_big - x_center_small + 0.5)
        -- local baseline_diff = baseline_big - baseline_small - math.floor(x_height_big - x_height_small + 0.5) -- Same baseline for both texts and then center x-heights
        -- local baseline_diff = baseline_big - baseline_small - math.floor(x_height_big)
        TopBar.MARGIN_TOP = Screen:scaleBySize(9) + Screen:scaleBySize(self.space_after_alt_bar)
        self.title_and_series_widget_container[1].no_center_vertically = Screen:scaleBySize(self.space_after_alt_bar)
        self.title_and_series_widget_container[2].no_center_vertically = Screen:scaleBySize(self.space_after_alt_bar) + baseline_diff -- compensation

    else
        self.session_time_text:setText("")
        self.progress_book_text:setText("")
        self.current_page_text:setText("")
        self.chapter_pages_left_text:setText("")
        self.goal_text:setText("")
        self.times_text:setText("")
        self.time_battery_text:setText("")
        self.title_text:setText("")
        self.series_text:setText("")
        self.chapter_text:setText("")
        self.progress_chapter_text:setText("")
        self.book_stats_text:setText("")
        self.typography_text:setText("")
        self.author_text:setText("")
        -- self.test_light_text:setText("")
        -- The light and margins indicator is kept in every mode (minimal and hidden too)
        self:updateLightAndMarginIndicator(light_on)
        self.progress_bar_book.width = 0
        self.main_progress_bar.width = 0
        self.progress_chapter_bar.width = 0
        self.times_text_text = ""
        self.time_battery_text_text = ""
        local configurable = self.ui.document.configurable
        local powerd = Device:getPowerDevice()
        -- if self.last_frontlight ~= nil then
        --     self.frontlight = self.last_frontlight
        --     self.last_frontlight = nil
        -- else
        --     if light_on or powerd:isFrontlightOn() then
        --         self.frontlight = " ☼"
        --     else
        --         self.frontlight = ""
        --     end
        -- end
        -- if Device:isAndroid() then
        --     if configurable.h_page_margins[1] == 20 and configurable.t_page_margin == 9 + 6 and configurable.h_page_margins[2] == 20 and configurable.b_page_margin == 15 then
        --         self.test_light_text:setText(" ● " .. self.frontlight)
        --     else
        --         self.test_light_text:setText(" ○ " .. self.frontlight)
        --     end
        -- else
        --     if configurable.h_page_margins[1] == 15 and configurable.t_page_margin == 9 + 6 and configurable.h_page_margins[2] == 15 and configurable.b_page_margin == 15 then
        --         self.test_light_text:setText(" ● " .. self.frontlight)
        --     else
        --         self.test_light_text:setText(" ○ " .. self.frontlight)
        --     end
        -- end
        if not self.status_bar then
            if self.ui.pagemap:wantsPageLabels() then
                self.current_page_text:setText(("%d"):format(self.ui.pagemap:getCurrentPageLabel(true)))
            else
                self.current_page_text:setText(("%d"):format(self.view.footer.pageno))
            end

            -- Before: getTodayBookStats() here, a SQLite query on every page turn. What is saved for today only
            -- changes between sessions (the session in progress is added below with start_session_time), so it
            -- is read once per session and day: again after a resume / new session (start_session_time changes)
            -- or after midnight (the date changes)
            -- local today_duration, __ = self:getTodayBookStats()
            local cache_key = os.date("%Y-%m-%d") .. "|" .. tostring(self.start_session_time)
            if self._today_stats_key ~= cache_key then
                self._today_stats_duration = self:getTodayBookStats()
                self._today_stats_key = cache_key
            end
            local today_duration = self._today_stats_duration
            today_duration = today_duration + os.time() - self.start_session_time
            local today_duration_number = math.ceil(today_duration / 60)
            self.goal_done_minutes = today_duration_number
            local text = (self.daily_time_goal - today_duration_number) .. "m"

            if today_duration_number >= self.daily_time_goal then
                text = "⚑ " .. (today_duration_number - self.daily_time_goal) .. "m"
            end
            self.goal_text:setText(text)
            local chapter_pages_left = self.ui.toc:getChapterPagesLeft(self.view.footer.pageno) or self.ui.document:getTotalPagesLeft(self.view.footer.pageno)
            self.chapter_pages_left_text:setText("\u{200A}" .. chapter_pages_left)
        end
        if self.ui.gestures.ignore_hold_corners then
            -- If page text info plugin highlight_all_words_vocabulary_builder_and_notes setting is true, then self.ui.gestures.ignore_hold_corners will be true so the corner words can be double tapped
            if self.ui.pagetextinfo and self.ui.pagetextinfo.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
                self.ignore_corners = "vocabulary"
            else
                self.ignore_corners = "free_double_tap"
            end
        else
            self.ignore_corners = ""
            -- if self.ui.pagetextinfo and self.ui.pagetextinfo.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
            --     self.ignore_corners = "vocabulary"
            -- else
            --     self.ignore_corners = ""
            -- end
        end
    end
end

function TopBar:paintVerticalClock(bb, x, y)
    if self.fm or not self.settings:isTrue("vertical_clock") then return end
    -- Fresh time and battery on every paint
    local text = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
        .. "|" .. tostring(Device:getPowerDevice():getCapacity()) .. "%"
    local widget = self.time_battery_text
    widget:setText(text)
    local size = widget:getSize()
    -- Left margin, vertically centered, reading bottom to top
    widget:paintTo(bb, x + Screen:scaleBySize(2), y + math.floor((Screen:getHeight() - size.h) / 2))
end

function TopBar:paintTo(bb, x, y)
    self:paintVerticalClock(bb, x, y)
    -- if self.ui and self.ui.bookends and self.ui.bookends.enabled then return end
    if self.status_bar and self.status_bar == true then
        -- Light and margins indicator, also in this mode
        if not self.fm then self:paintLightAndMarginIndicator(bb, x, y) end
        -- self.battery_widget_container[1]:setText(self.time_battery_text_text:reverse())
        -- self.battery_widget_container:paintTo(bb, x - self.battery_widget_container[1]:getSize().w - TopBar.MARGIN_BOTTOM - Screen:scaleBySize(12), y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))
        -- self.stats_times_widget_container[1]:setText(self.times_text_text:reverse())
        -- self.stats_times_widget_container:paintTo(bb, x - Screen:getHeight() + TopBar.MARGIN_BOTTOM + Screen:scaleBySize(12), y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))

        self.ignore_corners_widget_container[1]:setText(self.ignore_corners)
        local duration_raw =  math.floor(((os.time() - self.start_session_time)/60)* 100) / 100
        local wpm = 0
        -- _total_words only exists in my statistics plugin
        if self.ui.statistics and self.ui.statistics._total_words and self.ui.statistics._total_words > 0 and duration_raw > 0 then
            wpm = math.floor(self.ui.statistics._total_words/duration_raw)
        end
        local wpm_frame = FrameContainer:new{
            left_container:new{
                dimen = Geom:new(),
                TextWidget:new{
                    text = wpm .. "wpm",
                    face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
                    fgcolor = Blitbuffer.COLOR_GRAY,
                }
            },
            -- background = Blitbuffer.COLOR_WHITE,
            bordersize = 0,
            padding = 0,
        }

        local mem = getMem()
        -- local result, mem_result = getMem("cat /proc/$(pgrep luajit | head -1)/statm | awk '{ print $2 }'")
        -- if result and mem_result then
        --     mem = Math.round(tonumber(mem_result) * 4 / 1024)
        -- end

        -- local mem = collectgarbage("count")
        -- mem = Math.round(tonumber(mem)/ 1024)

        local mem_frame = left_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text = mem .. "MB",
                face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
                fgcolor = Blitbuffer.COLOR_GRAY,
            }
        }
        local mem_diff = math.abs(self.initial_memory - mem)
        local mem_frame_diff = left_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text = mem_diff .. "MB",
                face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
                fgcolor = Blitbuffer.COLOR_GRAY,
            }
        }

        local powerd = Device:getPowerDevice()
        local battery_lvl = powerd:getCapacity()

        local battery_frame = left_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text = battery_lvl .. "%",
                face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
                fgcolor = Blitbuffer.COLOR_GRAY,
            }
        }

        local battery_frame_diff = left_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text = (self.initial_battery_lvl - battery_lvl) .. "%",
                face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
                fgcolor = Blitbuffer.COLOR_GRAY,
            }
        }
        if self.view.footer.settings.bar_top or self.view.dogear_visible then
            if Device:isAndroid() then
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            else
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            end
        else
            if Device:isAndroid() then
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), y + Screen:scaleBySize(6))
            else
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), y + Screen:scaleBySize(6))
            end
        end
        if self.view.footer.settings.bar_top then
            -- self.stats_times_widget_container:paintTo(bb, x + Screen:scaleBySize(4), Screen:getHeight() -  Screen:scaleBySize(6))
            self.author_information_widget_container:paintTo(bb, x + self.author_information_widget_container[1]:getSize().w/2 + Screen:scaleBySize(4), y + Screen:getHeight())


            if Device:isAndroid() then
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            else
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            end
            if self.settings:isTrue("show_battery_and_memory_info") then
                battery_frame_diff:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
                battery_frame:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
                mem_frame_diff:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
                mem_frame:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - mem_frame[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
            end
            if self.ui.gestures.ignore_hold_corners and self.ui.gestures.ignore_hold_corners == false and self.settings:isTrue("show_battery_and_memory_info") then
                battery_frame_diff:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w, Screen:getHeight() - Screen:scaleBySize(8))
                battery_frame:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w, Screen:getHeight() - Screen:scaleBySize(8))
                mem_frame_diff:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
                mem_frame:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - mem_frame[1]:getSize().w - Screen:scaleBySize(6), Screen:getHeight() - Screen:scaleBySize(8))
            end
        else
            self.author_information_widget_container:paintTo(bb, x + self.author_information_widget_container[1]:getSize().w/2 + Screen:scaleBySize(4), y + self.author_information_widget_container[1]._height)
            if self.settings:isTrue("show_battery_and_memory_info") then
                battery_frame_diff:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
                battery_frame:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
                mem_frame_diff:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
                mem_frame:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - mem_frame[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
            end
            if self.ui.gestures.ignore_hold_corners and self.ui.gestures.ignore_hold_corners == false and self.settings:isTrue("show_battery_and_memory_info") then
                battery_frame_diff:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w, y + Screen:scaleBySize(9))
                battery_frame:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w, y + Screen:scaleBySize(9))
                mem_frame_diff:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
                mem_frame:paintTo(bb, x + Screen:getWidth() - battery_frame_diff[1]:getSize().w - Screen:scaleBySize(6) - battery_frame[1]:getSize().w - Screen:scaleBySize(6) - mem_frame_diff[1]:getSize().w - Screen:scaleBySize(6) -  mem_frame[1]:getSize().w - Screen:scaleBySize(6), y + Screen:scaleBySize(9))
            end
        end
        return
    end
    if not self.fm then
        -- The alignment is good but there are things to take into account
        -- - Any screen side in any screen type, flushed or recessed are not aligned with the frame, they can be a little bit hidden. It depends on the devices
        -- - There are some fonts that are bigger than its em square so the aligment may be not right. For instance Bitter Pro descender overpass its bottom limits
        if self.main_progress_bar.altbar then
            self.progress_bar_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, y + Screen:scaleBySize(12))
        else
            self.progress_bar_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, y + Screen:scaleBySize(9))
            -- self.progress_bar_widget_container:paintTo(bb, x, Screen:getHeight() - Screen:scaleBySize(12))
        end
        -- self.light_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, y + TopBar.MARGIN_TOP)
        self:paintLightAndMarginIndicator(bb, x, y) -- same place (MARGIN_TOP) with the bar enabled

        -- self[21].dimen = Geom:new{ w = self[21][1]:getSize().w, self[21][1]:getSize().h }
        self.author_information_widget_container:paintTo(bb, x + self.author_information_widget_container[1]:getSize().w/2 + Screen:scaleBySize(4), y + self.author_information_widget_container[1]._height)

        -- Top center
        self.title_and_series_widget_container[1][1]:updateSize()
        self.title_and_series_widget_container:paintTo(bb, x + Screen:getWidth()/2 + self.title_and_series_widget_container[1][1]:getSize().w/2 - self.title_and_series_widget_container[2][1]:getSize().w/2,
        y + TopBar.MARGIN_TOP) -- + self.title_and_series_widget_container[1][1]._baseline_h * 0.3) -- Visually compensates for excess internal top spacing
        -- self.title_and_series_widget_container:paintTo(bb, x + Screen:getWidth()/2, y + 20)

        if self.settings:isTrue("show_topbar_separators") then
            LineWidget = require("ui/widget/linewidget")
            local topbar_height = self:getHeight()
            local separator_line1 = LineWidget:new{
                dimen = Geom:new{
                    w = Screen:getWidth(),
                    h = Size.line.thick,
                }
            }
            separator_line1:paintTo(bb, x, y + topbar_height)
            separator_line1:paintTo(bb, x, (y + Screen:scaleBySize(self.space_after_alt_bar) - y + topbar_height) / 2)
            separator_line1:paintTo(bb, x, y + Screen:scaleBySize(self.space_after_alt_bar))
        end

        -- Top right

        self.ignore_corners_widget_container[1]:setText(self.ignore_corners)
        if self.view.dogear_visible then
            if Device:isAndroid() then
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            else
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            end
        else
            if Device:isAndroid() then
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), y + Screen:scaleBySize(6))
            else
                self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), y + Screen:scaleBySize(6))
            end
        end

        self.progress_widget_container.dimen = Geom:new{ w = self.progress_widget_container[1]:getSize().w, self.progress_widget_container[1]:getSize().h } -- The text width change and we need to adjust the container dimensions to be able to align it on the right

        -- Same space as the title below the alternative bar (it was a fixed 12, the default of
        -- space_after_alt_bar, so it drifted from the title when that setting was changed)
        self.progress_widget_container:paintTo(bb, Screen:getWidth() - self.progress_widget_container:getSize().w - TopBar.MARGIN_SIDES, y +  self.progress_widget_container[1]._height + Screen:scaleBySize(self.space_after_alt_bar))



        -- For the bottom components it is better to use frame containers.
        -- It is better to position them without the dimensions simply passing x and y to the paintTo method
        -- Bottom left
        -- self.stats_times_widget_container.dimen.w = self.stats_times_widget_container[1]:getSize().w
        -- self.stats_times_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, Screen:getHeight() - TopBar.MARGIN_BOTTOM)


        -- Bottom left, commented for the moment, I put here times
        -- self.progress_book_widget_container.dimen.w = self.progress_book_widget_container[1]:getSize().w
        -- self.progress_book_widget_container:paintTo(bb, x + TopBar.MARGIN_SIDES, Screen:getHeight() - TopBar.MARGIN_BOTTOM)

        -- if self.option == 1 then
        self.stats_times_widget_container[1]:setText(self.times_text_text)
        self.stats_times_widget_container:paintTo(bb, x + math.floor(self.stats_times_widget_container[1]:getSize().w / 2) + TopBar.MARGIN_SIDES, Screen:getHeight())
        -- end

        -- -- Comment inverted info for the moment
        -- -- This is inverted to be shown in left margin
        -- self.stats_times_widget_container[1]:setText(self.times_text_text:reverse())
        -- -- When inverted, the text is positioned to the end of the screen
        -- -- So, we take that position as a reference to position it later
        -- -- Inverted aligned to side left center
        -- -- self.stats_times_widget_container:paintTo(bb, x - Screen:getHeight()/2 - self.stats_times_widget_container[1]:getSize().w/2, y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))

        -- -- Inverted aligned to side left top
        -- -- Remember to set invert = true for self.times_text_text
        -- self.stats_times_widget_container:paintTo(bb, x - Screen:getHeight() + TopBar.MARGIN_BOTTOM + Screen:scaleBySize(12), y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))



        -- print(string.byte(self.chapter_widget_container [1].text, 1,-1))
        -- Bottom center
        if self.chapter_widget_container[1].text ~= "" then
            -- self.chapter_widget_container:paintTo(bb, x + Screen:getWidth()/2 - self.chapter_widget_container[1]:getSize().w/2, Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            if self.stats_times_widget_container[1]:getSize().w  + TopBar.MARGIN_SIDES > math.floor(Screen:getWidth() / 2) then
                self.chapter_widget_container:paintTo(bb, x + self.stats_times_widget_container[1]:getSize().w + math.floor(self.chapter_widget_container[1]:getSize().w / 2) + TopBar.MARGIN_SIDES + 3, Screen:getHeight())
            else
                self.chapter_widget_container:paintTo(bb, x + math.floor(Screen:getWidth() / 2) + math.floor(self.chapter_widget_container[1]:getSize().w / 2), Screen:getHeight())
            end
            -- end
        end

        -- Bottom right
        -- Use progress bar
        -- self.progress_chapter_bar_chapter_widget_container:paintTo(bb, x + Screen:getWidth() - self.progress_chapter_bar_chapter_widget_container[1][1]:getSize().w - TopBar.MARGIN_SIDES, Screen:getHeight() - TopBar.MARGIN_BOTTOM)
        self.progress_chapter_widget_container:paintTo(bb, x + Screen:getWidth() - math.floor(self.progress_chapter_widget_container[1]:getSize().w / 2) - TopBar.MARGIN_SIDES, Screen:getHeight())
        -- Comment inverted info for the moment
        -- self.battery_widget_container[1]:setText(self.time_battery_text_text:reverse())


        -- -- Inverted aligned to side left bottom
        -- -- self.battery_widget_container:paintTo(bb, x - self.battery_widget_container[1]:getSize().w, y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))
        --self.battery_widget_container:paintTo(bb, x - self.battery_widget_container[1]:getSize().w - TopBar.MARGIN_BOTTOM - Screen:scaleBySize(12), y + TopBar.MARGIN_SIDES/2 + Screen:scaleBySize(3))


        -- self.progress_chapter_widget_container.dimen.w = self.progress_chapter_widget_container[1]:getSize().w
        -- -- La barra de progreso de abajo a la derecha se muestra siempre y queremos mover el texto unos pocos píxeles a la izquierda
        -- self.progress_chapter_widget_container:paintTo(bb, x + Screen:getWidth() - self.progress_chapter_widget_container:getSize().w - TopBar.MARGIN_SIDES - 20, Screen:getHeight() - TopBar.MARGIN_BOTTOM)

        -- text_container2:paintTo(bb, x + Screen:getWidth() - text_container2:getSize().w - 20, y + 20)
        -- text_container2:paintTo(bb, x + Screen:getWidth()/2 - text_container2:getSize().w/2, y + 20)
    else
        local collate_widget_container = bottom_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text =  "",
                face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
        }
        local reverse_collate_widget_container = bottom_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text =  "",
                face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
        }
        if self.collection then
            if ffiUtil.realpath(DataStorage:getSettingsDir() .. "/calibre.lua") then
                local sort_by_mode = self.collection_collate
                local collate_symbol = ""
                if sort_by_mode == "strcoll" then
                    collate_symbol = "Name"
                elseif sort_by_mode == "finished" then
                    collate_symbol = "F"
                elseif sort_by_mode == "publication_date" then
                    collate_symbol = "PD"
                elseif sort_by_mode == "word_count" then
                    collate_symbol = "WC"
                elseif sort_by_mode == "gr_rating" then
                    collate_symbol = "GRR"
                elseif sort_by_mode == "gr_votes" then
                    collate_symbol = "GRV"
                elseif sort_by_mode == "series" then
                    collate_symbol = "S"
                elseif sort_by_mode == "not_manual_sorting" then
                    collate_symbol = "Set manual sorting"
                elseif sort_by_mode == "manual_sorting" then
                    collate_symbol = "Set manual sorting"
                else
                    collate_symbol = "Sort"
                end
                collate_widget_container[1]:setText(collate_symbol)
                collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1]:getSize().w / 2 - TopBar.MARGIN_SIDES, Screen:getHeight())
                local reverse_collate_mode = G_reader_settings:readSetting("reverse_collate")
                if reverse_collate_mode == nil then
                    reverse_collate_widget_container[1]:setText("")
                elseif not reverse_collate_mode then
                    reverse_collate_widget_container[1]:setText("↓")
                else
                    reverse_collate_widget_container[1]:setText("↑")
                end
                -- collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1][1]:getSize().w - TopBar.MARGIN_SIDES, y + Screen:scaleBySize(6))
                reverse_collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1]:getSize().w - reverse_collate_widget_container[1]:getSize().w / 2 - TopBar.MARGIN_SIDES, Screen:getHeight())

            else
                collate_widget_container[1]:setText("?")
                collate_widget_container:paintTo(bb, x + Screen:getWidth() - TopBar.MARGIN_SIDES, Screen:getHeight())
            end
        else
            local times_text_widget_container = RotatedTextWidget:new{
                text =  "",
                face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                fgcolor = Blitbuffer.COLOR_BLACK,
                invert = true,
            }

            local powerd = Device:getPowerDevice()
            local batt_lvl = tostring(powerd:getCapacity())



            local time = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))

            local last_file = "None"
            if G_reader_settings:readSetting("lastfile") ~= nil then
                last_file = G_reader_settings:readSetting("lastfile")
            end


            -- local time_battery_text_text = time .. "|" .. batt_lvl .. "%|" ..  last_file

            -- times_text_widget_container:setText(time_battery_text_text:reverse())
            -- times_text_widget_container:paintTo(bb, x - times_text_widget_container:getSize().w - TopBar.MARGIN_BOTTOM - Screen:scaleBySize(12), y)


            local books_information_widget_container = bottom_container:new{
                dimen = Geom:new(),
                TextWidget:new{
                    text =  "",
                    face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                    bold = true,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                },
            }

            -- local FileManagerFileSearcher = require("apps/filemanager/filemanagerfilesearcher")
            -- local _, files = self:getList("*.epub")
            -- books_information_widget_container[1]:setText("TF: " .. tostring(#files))

            local stats_year = TopBar:getReadThisYearSoFar()
            if stats_year > 0 then
                stats_year = "+" .. stats_year
            end
            -- times[1]:setText(time .. "|" .. batt_lvl .. "%")
            -- times_widget_container[1]:setText("BDB: " .. TopBar:getBooksOpened() .. ", TR: " .. TopBar:getTotalRead() .. "d" .. " ΔL " .. stats_year .. "h")
            -- times.dimen = Geom:new{ w = times[1]:getSize().w, h = times[1].face.size }
            -- times_widget_container:paintTo(bb, x + times_widget_container[1]:getSize().w / 2 + TopBar.MARGIN_SIDES,
            -- Screen:getHeight() - books_information_widget_container[1]:getSize().h)

            local version_widget_container =
            bottom_container:new{
                dimen = Geom:new(),
                TextWidget:new{
                    text =  "aa",
                    face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                    bold = true,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                },
            }
            version_widget_container[1]:setText(TopBar:getDateAndVersion() .. ". BDB:" .. TopBar:getBooksOpened() .. "·TR:" .. TopBar:getTotalRead() .. "d" .. "·ΔL:" .. stats_year .. "h")
            if not G_reader_settings:isTrue("simpleui_enabled") then
                -- version_widget_container:paintTo(bb, x + version_widget_container[1]:getSize().w / 2 + TopBar.MARGIN_SIDES,
                -- Screen:getHeight()
                -- - books_information_widget_container[1]:getSize().h - 10)
                -- - times_widget_container[1]:getSize().h)
            else
                -- version_widget_container:paintTo(bb, x + version_widget_container[1]:getSize().w / 2 + TopBar.MARGIN_SIDES,
                -- Screen:getHeight())
                -- - times_widget_container[1]:getSize().h)
            end
            if ffiUtil.realpath(require("datastorage"):getSettingsDir() .. "/stats.lua") then
                local ok, stats = pcall(dofile, require("datastorage"):getSettingsDir() .. "/stats.lua")
                local last_days = ""
                for k, v in pairs(stats["stats_last_days"]) do
                    last_days = v > 0 and last_days .. " ● " or last_days .. " ○ "
                end
                -- local execute = io.popen("find " .. G_reader_settings:readSetting("home_dir") .. " -iname '*.epub' | wc -l" )
                -- local execute2 = io.popen("find " .. G_reader_settings:readSetting("home_dir") .. " -iname '*.epub.lua' -exec ls {} + | wc -l")
                -- books_information_widget_container[1]:setText("TB: " .. execute:read('*a') .. "TBC: " .. execute2:read('*a'))

                books_information_widget_container[1]:setText("T:" .. stats["total_books"]
                .. "·F:" .. stats["total_books_finished"]
                .. "·FTM:" .. stats["total_books_finished_this_month"]
                .. "·FTY:" .. stats["total_books_finished_this_year"]
                .. "·FLY:" .. stats["total_books_finished_last_year"]
                .. "·MR:" .. stats["total_books_mbr"]
                .. "·TR:" .. stats["total_books_tbr"])
                -- .. ", LD:" .. last_days
                -- .. stats_year)
            else
                books_information_widget_container[1]:setText("No stats.lua file in home dir")
            end

            local fm = require("apps/filemanager/filemanager").instance
            if not G_reader_settings:isTrue("simpleui_enabled") then
                -- books_information_widget_container:paintTo(bb, x + books_information_widget_container[1]:getSize().w / 2 + TopBar.MARGIN_SIDES, Screen:getHeight() - 10)
            else
                -- books_information_widget_container:paintTo(bb, x + version_widget_container[1]:getSize().w
                -- + books_information_widget_container[1]:getSize().w / 2 + TopBar.MARGIN_SIDES, Screen:getHeight())
            end


            local times_widget_container =
            bottom_container:new{
                dimen = Geom:new(),
                TextWidget:new{
                    text =  "",
                    face = (Font:getFace("myfont3", 12) or Font:getFace("DroidSansMono.ttf", 12)),
                    bold = true,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                },
            }
            if self.fm and not self.history then
                if ffiUtil.realpath(DataStorage:getSettingsDir() .. "/calibre.lua") then
                    local sort_by_mode = G_reader_settings:readSetting("collate")
                    local collate_symbol = ""
                    if sort_by_mode == "strcoll" then
                        collate_symbol = "Name"
                    elseif sort_by_mode == "finished" then
                        collate_symbol = "F"
                    elseif sort_by_mode == "publication_date" then
                        collate_symbol = "PD"
                    elseif sort_by_mode == "word_count" then
                        collate_symbol = "WC"
                    elseif sort_by_mode == "gr_rating" then
                        collate_symbol = "GRR"
                    elseif sort_by_mode == "gr_votes" then
                        collate_symbol = "GRV"
                    elseif sort_by_mode == "series" then
                        collate_symbol = "S"
                    else
                        collate_symbol = "O"
                    end
                    collate_widget_container[1]:setText(collate_symbol)
                    -- collate:paintTo(bb, x + Screen:getWidth() - collate[1]:getSize().w - TopBar.MARGIN_SIDES, y + Screen:scaleBySize(6))
                    collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1]:getSize().w / 2- TopBar.MARGIN_SIDES, Screen:getHeight())

                    local reverse_collate_mode = G_reader_settings:readSetting("reverse_collate")
                    if reverse_collate_mode then
                        reverse_collate_widget_container[1]:setText("↓")
                    else
                        reverse_collate_widget_container[1]:setText("↑")
                    end
                    -- collate:paintTo(bb, x + Screen:getWidth() - collate[1]:getSize().w - TopBar.MARGIN_SIDES, y + Screen:scaleBySize(6))
                    reverse_collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1]:getSize().w - reverse_collate_widget_container[1]:getSize().w /2 - TopBar.MARGIN_SIDES, Screen:getHeight())

                else
                    collate_widget_container[1]:setText("?")
                    collate_widget_container:paintTo(bb, x + Screen:getWidth() - collate_widget_container[1]:getSize().w / 2- TopBar.MARGIN_SIDES, Screen:getHeight())
                end
                local ignore_double_tap_frame_widget_container = left_container:new{
                    dimen = Geom:new(),
                    CornerIcon:new{},
                }

                local fm = require("apps/filemanager/filemanager").instance
                if not fm.disable_double_tap then
                    ignore_double_tap_frame_widget_container[1]:setText("free_double_tap")
                else
                    ignore_double_tap_frame_widget_container[1]:setText("")
                end
                ignore_double_tap_frame_widget_container:paintTo(bb, x + Screen:getWidth() - ignore_double_tap_frame_widget_container[1]:getSize().w - Screen:scaleBySize(2), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
            end
        end
    end
end

function TopBar:paintToDisabled(bb, x, y)
    -- Light and margins indicator, also with the bar disabled (minimal)
    self:paintLightAndMarginIndicator(bb, x, y)
    self.ignore_corners_widget_container[1]:setText(self.ignore_corners)
    if (self.status_bar and self.status_bar == true and self.view.footer.settings.bar_top) or self.view.dogear_visible then
        if Device:isAndroid() then
            self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
        else
            self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), Screen:getHeight() - TopBar.MARGIN_BOTTOM)
        end
    else
        if Device:isAndroid() then
            self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(20), y + Screen:scaleBySize(6))
        else
            self.ignore_corners_widget_container:paintTo(bb, x + Screen:getWidth() - self.ignore_corners_widget_container[1]:getSize().w - Screen:scaleBySize(2), y + Screen:scaleBySize(6))
        end
    end
    if not (self.ui.bookends and self.ui.bookends.enabled) then
        if not self.settings:nilOrTrue("goal_badges") then
            self:paintToned(self.goal_widget_container, self.goal_widget_container[1], bb,
                x + TopBar.MARGIN_SIDES + self.goal_widget_container[1]:getSize().w / 2, Screen:getHeight())
        end
        if self.settings:nilOrTrue("page_badges") then
            self:paintPageBadges(bb, x + math.floor(Screen:getWidth() / 2), self:getGoalBadgesCenter())
        else
            self:paintToned(self.current_page_widget_container, self.current_page_widget_container[1], bb,
                x + math.floor(Screen:getWidth() / 2), Screen:getHeight())-- - TopBar.MARGIN_BOTTOM_CURRENT_PAGE)
        end
    end

    local font = "cfont"
    if self.settings:nilOrFalse("use_system_font") then
        font = self.settings:readSetting("font_times_progress") or "myfont3"
    end

    local font_size = self.settings:readSetting("font_size_times_progress")
    and self.settings:readSetting("font_size_times_progress") or 12


    local face_big = Font:getFace(
        font,
        font_size
    ) or Font:getFace("DroidSansMono.ttf", font_size)

    local face_small = Font:getFace(
        font,
        font_size - 6
    ) or Font:getFace("DroidSansMono.ttf", font_size - 6)

    local size_big = font_size
    local size_small = size_big - 6

    local function get_metrics_px(face)
        local xh, asc, desc = face.ftsize:getAscDesc()
        local px = face.size -- tamaño real en píxeles
        return
            xh  * px,
            asc * px,
            desc * px
    end

    local xh_big, asc_big = get_metrics_px(face_big)
    local xh_small, asc_small = get_metrics_px(face_small)

    local center_big = asc_big - xh_big / 2
    local center_small = asc_small - xh_small / 2

    local center_offset = math.floor(center_big - center_small + 0.5)

    -- self.chapter_pages_left_text = TextWidget:new{
    --     text = self.chapter_pages_left_text.text,
    --     face = Font:getFace(font, size_small),
    --     fgcolor = Blitbuffer.COLOR_BLACK,
    --     -- forced_baseline = self.current_page_widget_container[1].forced_baseline - size_big,
    --     -- forced_baseline = self.current_page_widget_container[1].forced_baseline + size_small,
    --     -- forced_baseline = self.current_page_widget_container[1].forced_baseline - center_offset,
    --     forced_baseline = self.current_page_widget_container[1].forced_baseline,
    --     forced_height = self.current_page_widget_container[1].forced_height,
    -- }


    self.chapter_pages_left_text.face = (Font:getFace(font, size_small) or Font:getFace("DroidSansMono.ttf", size_small))
    -- self.chapter_pages_left_text.forced_baseline = self.current_page_widget_container[1].forced_baseline - size_big
    -- self.chapter_pages_left_text.forced_baseline = self.current_page_widget_container[1].forced_baseline + size_small
    -- self.chapter_pages_left_text.forced_baseline = self.current_page_widget_container[1].forced_baseline - center_offset
    self.chapter_pages_left_text.forced_baseline = self.current_page_widget_container[1].forced_baseline
    self.chapter_pages_left_text.forced_height = self.current_page_widget_container[1].forced_height

    -- self.chapter_pages_left_widget = bottom_container:new{
    --     dimen = Geom:new(),
    --         self.chapter_pages_left_text,
    -- }

    local parent_width =  math.floor(self.current_page_widget_container[1]:getSize().w / 2)
    local parent_x = x + math.floor(Screen:getWidth() / 2)
    local x_pos = parent_x + parent_width + math.floor(self.chapter_pages_left_widget[1]:getSize().w / 2)
    local y_pos = Screen:getHeight()
    if not (self.ui.bookends and self.ui.bookends.enabled) and not self.settings:nilOrTrue("page_badges") then
        self:paintToned(self.chapter_pages_left_widget, self.chapter_pages_left_text, bb, x_pos, y_pos)
    end
end

-- ==========================================================================
-- Main menu
-- ==========================================================================

-- This is called after self.ui.menu:registerToMainMenu(self) in the init method
-- But in this case registerToMainMenu() needs to be called in readerui.lua because the menu is still not available
-- We do it in the init() function using a registerPostReaderReadyCallback() function
function TopBar:addToMainMenu(menu_items)
    local Event = require("ui/event")
    local FontList = require("fontlist")
    local table_fonts = {}
    for _, font_path in ipairs(FontList:getFontList()) do
        if font_path:match("([^/]+%-Regular%.[ot]tf)$") then
            font_path = font_path:match("([^/]+%-Regular%.[ot]tf)$")
            table.insert(table_fonts, {
                text = font_path,
                checked_func = function()
                    return self.settings:readSetting("font_title") == font_path
                end,
                callback = function()
                    local face = Font:getFace(font_path, self.settings:readSetting("font_size_title")
                    and self.settings:readSetting("font_size_title") or 14)
                    local face_series = Font:getFace(font_path, self.settings:readSetting("font_size_title")
                    and self.settings:readSetting("font_size_title") - 8 or 6)
                    self.settings:saveSetting("font_title", font_path)
                    self:changeAllWidgetFaces()
                    UIManager:setDirty("all", "ui")
                    self.settings:flush()
                    return true
                end,
            })
        end
    end
    local table_fonts_times_progress = {}
    for _, font_path in ipairs(FontList:getFontList()) do
        if font_path:match("([^/]+%-Regular%.[ot]tf)$") then
            font_path = font_path:match("([^/]+%-Regular%.[ot]tf)$")
            table.insert(table_fonts_times_progress, {
                text = font_path,
                checked_func = function()
                    return self.settings:readSetting("font_times_progress") == font_path
                end,
                callback = function()
                    self.settings:saveSetting("font_times_progress", font_path)
                    self:changeAllWidgetFaces()
                    UIManager:setDirty("all", "ui")
                    self.settings:flush()
                    return true
                end,
            })
        end
    end
    menu_items.topbar = {
        text = _("Top bar"),
        sorting_hint = "typeset",
        sub_item_table = {
            {
                text = _("Show top bar"),
                checked_func = function() return self.settings:isTrue("show_top_bar") end,
                callback = function()
                    UIManager:broadcastEvent(Event:new("ToggleShowTopBar"))
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text_func = function()
                    return T(_("Space after alternative bar: %1"), self.space_after_alt_bar)
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local InputDialog = require("ui/widget/inputdialog")
                    local space_after_alt_bar
                    space_after_alt_bar = InputDialog:new{
                        title = _("Set space after alternative bar"),
                        input = self.space_after_alt_bar,
                        input_type = "number",
                        input_hint = _("Pxs after alternative bar (default is 12px)"),
                        buttons =  {
                            {
                                {
                                    text = _("Cancel"),
                                    id = "close",
                                    callback = function()
                                        UIManager:close(space_after_alt_bar)
                                    end,
                                },
                                {
                                    text = _("OK"),
                                    -- keep_menu_open = true,
                                    callback = function()
                                        local px = space_after_alt_bar:getInputValue()
                                        if not px or px < 0 or px > 140 then -- Max top margin value (creoptions.lua)
                                            px = 12
                                        end
                                        self.space_after_alt_bar = px
                                        self.settings:saveSetting("space_after_alt_bar", px)
                                        self.settings:flush()
                                        UIManager:close(space_after_alt_bar)
                                        touchmenu_instance:updateItems()
                                        self:toggleBar()
                                        UIManager:setDirty("all", "ui")
                                    end,
                                },
                            },
                        },
                    }
                    UIManager:show(space_after_alt_bar)
                    space_after_alt_bar:onShowKeyboard()
                end,
            },
            {
                text = _("Enable show separator lines"),
                checked_func = function()
                    return self.settings:isTrue("show_topbar_separators")
                end,
                help_text = _([[Show space_after_alt_bar and top bar height separator lines]]),
                callback = function()
                    local show_topbar_separators = not self.settings:isTrue("show_topbar_separators")
                    self.settings:saveSetting("show_topbar_separators", show_topbar_separators)
                    self.settings:flush()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text = _("Use system font"),
                checked_func = function()
                    return self.settings:isTrue("use_system_font")
                end,
                help_text = _([[Use the select UI System font for the top bar widgets]]),
                callback = function()
                    local use_system_font = not self.settings:isTrue("use_system_font")
                    self.settings:saveSetting("use_system_font", use_system_font)
                    self:changeAllWidgetFaces()
                    UIManager:setDirty("all", "ui")
                    self.settings:flush()
                    return true
                end,
            },
            {
                text = _("Show vertical clock (trial)"),
                checked_func = function() return self.settings:isTrue("vertical_clock") end,
                help_text = _([[Time and battery (12:34|87%) rotated, reading bottom to top, in the left margin.
Drawn by the top bar itself, it does not need a modified TextWidget.]]),
                callback = function()
                    self.settings:saveSetting("vertical_clock", not self.settings:isTrue("vertical_clock"))
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text = _("Show light and margins indicator"),
                checked_func = function() return self.settings:nilOrTrue("show_light_margin_indicator") end,
                help_text = _([[Top left indicator, in every top bar mode (on, minimal and hidden), not shown with bookends on:
● the margins are the ones of the current margin preset, ○ they are not
1-4 next to it: the current margin preset of page text info (none: the margins are no preset)
☼ the frontlight is on, with the step of the frontlight cycle next to it (☼1, ☼2)
◐ the frontlight is warm (warmth above 0)]]),
                callback = function()
                    local show = self.settings:nilOrTrue("show_light_margin_indicator")
                    self.settings:saveSetting("show_light_margin_indicator", not show)
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text_func = function()
                    local style = self:getIndicatorStyle()
                    local names = { compact = _("compact drawing"), hanging = _("hanging strips"), badges = _("badges") }
                    return T(_("Indicator style: %1"), names[style] or _("classic"))
                end,
                enabled_func = function()
                    return self.settings:nilOrTrue("show_light_margin_indicator")
                end,
                sub_item_table = {
                    {
                        text = _("Classic (●2 ☼1 ◐)"),
                        radio = true,
                        checked_func = function() return self:getIndicatorStyle() == "classic" end,
                        callback = function()
                            self.settings:saveSetting("indicator_style", "classic")
                            self.settings:flush()
                            self:toggleBar()
                            UIManager:setDirty("all", "ui")
                        end,
                    },
                    {
                        text = _("Compact drawing"),
                        radio = true,
                        checked_func = function() return self:getIndicatorStyle() == "compact" end,
                        help_text = _([[A tiny page top left:
the text lines inside it follow the real margins of the book
solid outline: margins of the preset (●), dotted outline: they are not (○)
pips under the page: the margin presets, the long one is the current one
sun next to it with the light on: 4 rays step 1, 8 rays step 2, half filled disc = warm light]]),
                        callback = function()
                            self.settings:saveSetting("indicator_style", "compact")
                            self.settings:flush()
                            self:toggleBar()
                            UIManager:setDirty("all", "ui")
                        end,
                    },
                    {
                        text = _("Badges"),
                        radio = true,
                        checked_func = function() return self:getIndicatorStyle() == "badges" end,
                        help_text = _([[A square for the margins and a circle for the light:
square: the margin preset number (- none); solid = margins of the preset, outline = they are not
circle, only with the light on: the frontlight step (a dot: another level); solid = warm light]]),
                        callback = function()
                            self.settings:saveSetting("indicator_style", "badges")
                            self.settings:flush()
                            self:toggleBar()
                            UIManager:setDirty("all", "ui")
                        end,
                    },
                    {
                        text = _("Hanging strips"),
                        radio = true,
                        checked_func = function() return self:getIndicatorStyle() == "hanging" end,
                        help_text = _([[Strips hanging from the top edge of the screen, top left:
chain (margins): one link per preset number (3 links = preset 3), ending in a swallowtail; solid = margins of the preset, outline only = they are not; only the swallowtail = no preset
cord (light), like a lamp pull cord, only with the light on: one bead per step (2 beads = step 2), a thicker cord = warm light, dashed cord with a hollow bead = another level]]),
                        callback = function()
                            self.settings:saveSetting("indicator_style", "hanging")
                            self.settings:flush()
                            self:toggleBar()
                            UIManager:setDirty("all", "ui")
                        end,
                    },
                },
            },
            {
                text = _("Show page and chapter pages as badges"),
                checked_func = function() return self.settings:nilOrTrue("page_badges") end,
                help_text = _([[Bottom center, with the bar disabled (not in minimal):
box: page number
circle: pages left in the chapter
Off: the plain numbers]]),
                callback = function()
                    self.settings:saveSetting("page_badges", not self.settings:nilOrTrue("page_badges"))
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text = _("Show frontlight step"),
                checked_func = function() return self.settings:nilOrTrue("show_light_level") end,
                enabled_func = function()
                    return self.settings:nilOrTrue("show_light_margin_indicator")
                end,
                help_text = _([[Show the step of the frontlight cycle of page text info (two fingers up: off, 1, 2) right after the sun of the light indicator (☼1, ☼2). Nothing with the light off, only the sun when the light is at another level.]]),
                callback = function()
                    local show = self.settings:nilOrTrue("show_light_level")
                    self.settings:saveSetting("show_light_level", not show)
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text = _("Show frontlight warmth"),
                checked_func = function() return self.settings:nilOrTrue("show_warmth_indicator") end,
                enabled_func = function()
                    return self.settings:nilOrTrue("show_light_margin_indicator")
                end,
                help_text = _([[Show ◐ next to the sun of the light indicator when the frontlight is warm (warmth above 0). Only with the light on.]]),
                callback = function()
                    local show = self.settings:nilOrTrue("show_warmth_indicator")
                    self.settings:saveSetting("show_warmth_indicator", not show)
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text_func = function()
                    local names = { bracket = _("brackets"), symbols = _("symbols") }
                    return T(_("Corner mark style: %1"), names[cornerMarkStyle()] or _("classic"))
                end,
                help_text = _([[Mark in the right corner for free double tap and for highlight vocabulary.]]),
                sub_item_table = (function()
                    local items = {}
                    for __, style in ipairs({
                        { "classic", _("Classic (triangle / striped triangle)") },
                        { "bracket", _("Brackets (one L / two L)") },
                        { "symbols", _("Symbols (two dots / underlined dots)") },
                    }) do
                        table.insert(items, {
                            text = style[2],
                            radio = true,
                            checked_func = function() return cornerMarkStyle() == style[1] end,
                            callback = function()
                                CornerIcon.style = style[1]
                                self.settings:saveSetting("corner_mark_style", style[1])
                                self.settings:flush()
                                self:toggleBar()
                                UIManager:setDirty("all", "ui")
                            end,
                        })
                    end
                    return items
                end)(),
            },
            {
                text = _("Show battery and memory info"),
                checked_func = function() return self.settings:isTrue("show_battery_and_memory_info") end,
                callback = function()
                    local show_battery_and_memory_info = self.settings:isTrue("show_battery_and_memory_info")
                    self.settings:saveSetting("show_battery_and_memory_info", not show_battery_and_memory_info)
                    self.settings:flush()
                    self:toggleBar()
                    UIManager:setDirty("all", "ui")
                    return true
                end,
            },
            {
                text = _("Daily goal configuration"),
                sorting_hint = ("more_tools"),
                sub_item_table = {
                    {
                        text_func = function()
                            return T(_("Time goal: %1"), self.daily_time_goal)
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            local InputDialog = require("ui/widget/inputdialog")
                            local daily_time_goal
                            daily_time_goal = InputDialog:new{
                                title = _("Set time goal"),
                                input = self.daily_time_goal,
                                input_type = "number",
                                input_hint = _("Time goal (default is 120 minutes)"),
                                buttons =  {
                                    {
                                        {
                                            text = _("Cancel"),
                                            id = "close",
                                            callback = function()
                                                UIManager:close(daily_time_goal)
                                            end,
                                        },
                                        {
                                            text = _("OK"),
                                            -- keep_menu_open = true,
                                            callback = function()
                                                local goal = daily_time_goal:getInputValue()
                                                if goal and goal < 0 or goal > 10000 then
                                                    goal = 120
                                                end
                                                if not goal then
                                                    goal = goal
                                                end
                                                self.daily_time_goal = goal
                                                self.settings:saveSetting("daily_time_goal", goal)
                                                self.settings:flush()
                                                UIManager:close(daily_time_goal)
                                                touchmenu_instance:updateItems()
                                                self:toggleBar()
                                                UIManager:setDirty("all", "ui")
                                            end,
                                        },
                                    },
                                },
                            }
                            UIManager:show(daily_time_goal)
                            daily_time_goal:onShowKeyboard()
                        end,
                    },
                    {
                        text_func = function()
                            return T(_("Pages goal: %1"), self.daily_pages_goal)
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            local InputDialog = require("ui/widget/inputdialog")
                            local daily_pages_goal
                            daily_pages_goal = InputDialog:new{
                                title = _("Set pages goal"),
                                input = self.daily_pages_goal,
                                input_type = "number",
                                input_hint = _("Pages goal (default is 120 minutes)"),
                                buttons =  {
                                    {
                                        {
                                            text = _("Cancel"),
                                            id = "close",
                                            callback = function()
                                                UIManager:close(daily_pages_goal)
                                            end,
                                        },
                                        {
                                            text = _("OK"),
                                            -- keep_menu_open = true,
                                            callback = function()
                                                local goal = daily_pages_goal:getInputValue()
                                                if goal and goal < 0 or goal > 10000 then
                                                    goal = 120
                                                end
                                                if not goal then
                                                    goal = goal
                                                end
                                                self.daily_pages_goal = goal
                                                self.settings:saveSetting("daily_pages_goal", goal)
                                                self.settings:flush()
                                                UIManager:close(daily_pages_goal)
                                                touchmenu_instance:updateItems()
                                                self:toggleBar()
                                                UIManager:setDirty("all", "ui")
                                            end,
                                        },
                                    },
                                },
                            }
                            UIManager:show(daily_pages_goal)
                            daily_pages_goal:onShowKeyboard()
                        end,
                    },
                    {
                        text = _("Show daily goal as badges"),
                        checked_func = function() return self.settings:nilOrTrue("goal_badges") end,
                        help_text = _([[Bottom left, with the bar disabled (minimal too):
box: minutes left to the daily time goal; solid with +N once reached
circle: the part of the goal already read]]),
                        callback = function()
                            self.settings:saveSetting("goal_badges", not self.settings:nilOrTrue("goal_badges"))
                            self.settings:flush()
                            self:toggleBar()
                            UIManager:setDirty("all", "ui")
                            return true
                        end,
                    }
                },
            },
            {
                text_func = function()
                    return T(_("Title and chapter font: %1"), self.settings:readSetting("font_title") and self.settings:readSetting("font_title") or "Default: Consolas-Regular.ttf")
                end,
                sub_item_table = table_fonts,
            },
            {
                text_func = function()
                    return T(_("Title and chapter font size: %1"), self.settings:readSetting("font_size_title") and self.settings:readSetting("font_size_title") or 12)
                end,
                text = _("Title and chapter font size"),
                sub_item_table = {
                    {
                        text_func = function()
                            return T(_("Item font size: %1"), self.settings:readSetting("font_size_title") and self.settings:readSetting("font_size_title") or 12)
                        end,
                        callback = function(touchmenu_instance)
                            local SpinWidget = require("ui/widget/spinwidget")
                            local items_font = SpinWidget:new{
                                title_text = _("Item font size"),
                                value = self.settings:readSetting("font_size_title")
                                and self.settings:readSetting("font_size_title")
                                or 12,
                                value_min = 8,
                                value_max = 36,
                                default_value = 12,
                                keep_shown_on_apply = true,
                                callback = function(spin)
                                    local new_font_size = spin.value
                                    self.settings:saveSetting("font_size_title", new_font_size)
                                    local face = Font:getFace(self.settings:readSetting("font_title")
                                    and self.settings:readSetting("font_title") or "Consolas-Regular.ttf", new_font_size)
                                    local face_series = Font:getFace(self.settings:readSetting("font_title")
                                    and self.settings:readSetting("font_title") or "Consolas-Regular.ttf", new_font_size - 8)
                                    self:changeAllWidgetFaces()
                                    UIManager:setDirty("all", "ui")
                                    self.settings:flush()
                                    touchmenu_instance:updateItems()

                                end,
                            }
                            UIManager:show(items_font)
                        end,
                        keep_menu_open = true,
                    },
                },
            },
            {
                text_func = function()
                    return T(_("Times and progress font: %1"), self.settings:readSetting("font_times_progress") and self.settings:readSetting("font_times_progress") or "Default: Consolas-Regular.ttf")
                end,
                sub_item_table = table_fonts_times_progress,
            },
            {
                text_func = function()
                    return T(_("Times and progress font size: %1"), self.settings:readSetting("font_size_times_progress") and self.settings:readSetting("font_size_times_progress") or 10)
                end,
                text = _("Times and progress font size"),
                sub_item_table = {
                    {
                        text_func = function()
                            return T(_("Item font size: %1"), self.settings:readSetting("font_size_times_progress") and self.settings:readSetting("font_size_times_progress") or 10)
                        end,
                        callback = function(touchmenu_instance)
                            local SpinWidget = require("ui/widget/spinwidget")
                            local items_font = SpinWidget:new{
                                title_text = _("Item font size"),
                                value = self.settings:readSetting("font_size_times_progress")
                                and self.settings:readSetting("font_size_times_progress")
                                or 10,
                                value_min = 6,
                                value_max = 18,
                                default_value = 10,
                                keep_shown_on_apply = true,
                                callback = function(spin)
                                    self.settings:saveSetting("font_size_times_progress", spin.value)
                                    self:changeAllWidgetFaces()
                                    UIManager:setDirty("all", "ui")
                                    self.settings:flush()
                                    touchmenu_instance:updateItems()
                                end,
                            }
                            UIManager:show(items_font)
                        end,
                        keep_menu_open = true,
                    },
                },
            }
        },
    }
end

-- ==========================================================================
-- File manager: collection collate
-- ==========================================================================

function TopBar:setCollectionCollate(collate)
    self.collection_collate = collate
end

function TopBar:getCollectionCollate()
    return self.collection_collate
end

-- ==========================================================================
-- Typography and legibility: the top bar owns one Typography object (typography.lua, same folder), self.legi. It
-- holds the x-height of the font with the rem factor of the book, the line spacing (formula, bands, word, estimate),
-- the measurement of the page with legibility.lua (pixel analysis and grade) and the averages of the reading session.
-- Everyone asks it through the top bar:  ui.view.topbar.legi:getMeasuredLeading(), :getFontXHeightInfo(face)...
-- ==========================================================================
local Typography
do
    local ok, mod = pcall(require, "apps/reader/modules/typography")
    if ok then Typography = mod else require("logger").warn("TopBar: typography.lua not loaded:", mod) end
end

-- Made when the top bar is made (see init); nil if typography.lua could not be loaded
function TopBar:initTypography()
    if Typography and not self.legi then
        self.legi = Typography.new{ ui = self.ui, topbar = self }
    end
end

function TopBar:onCloseDocument()
    self:unscheduleMinuteTick()
    if self.legi then pcall(self.legi.onCloseDocument, self.legi) end
end

return TopBar

--[[
Session book map
================
A book map like the KOReader one, but built from wpm_stat_data and its stable reference pages
(ref_total, ref_start, ref_end), so it does not get out of place when the font, the margins or
the CSS change the number of pages of the book.

Nine views. Swipe left / right: next / previous view. The menu icon at the top left also goes to the next one:
table -> grid -> chapters -> list -> speed -> progress -> hours -> fonts -> map.
Taps never change the view; a tap outside the table window closes. It always opens on the table.
Screens (pages) of a view: swipe up, two fingers left / right, or one finger left / right at the bottom of the
screen (BOTTOM_SWIPE_RATIO). The typography window too. In a view with
a single screen, one finger left / right changes the view wherever it starts.

Table
- The Reading History Popup Table Plus (its code is inside this file), full screen, as it is.
  Its page bar works with taps; swipe up: next page of the table (after the last, the first).
- Tap on a day: its sessions, one row each (start time instead of the date), in a window over the table.
  Any tap, swipe or key closes it.
- Two fingers up or down, in the table or in the window of a day: newest first <-> oldest first. Both use
  the same order, kept while KOReader runs (it starts newest first).
- Long press on the table: the typography window of the book (below).

Grid (calendar-like)
- One square per reference page. Its tone is the wpm of the session that read it:
  light grey = slowest session of the book, black = fastest one. Empty squares: not read.
- Hatched: pages of the session in progress (not saved yet in wpm_stat_data).
- Thick frame: current position. Black bar on the left edge of a square: a part starts on that page (full
  height) or a chapter (half height, at the top).
- Rows of 10 pages when possible. Swipe up: next screen if the book does not fit in one (after the last, the first).

Chapters (the grid, by chapter)
- One row per chapter (parts and chapters): its title, pages read and time, one square per page with the tones
  of the grid, and the speed in that chapter (a session in two chapters is shared out by its pages).
- Bold title: the chapter you are in. Tap on a square: the same card as in the grid.
- Two fingers up / down, or pinch in / spread out: smaller / bigger rows (3 sizes; the smaller ones leave out pages and time).
- Swipe up: next screen. It opens on the screen of the current position.

Map (like the KOReader book map)
- Every saved session is a block of bars, alternating black / dark grey, so each session can be told
  apart from the next one. The height of the bars is the wpm of the session (the fastest one = full height).
- Hatched: session in progress. Triangle: current position. Chapters on top.
- Swipe up or two fingers left: scroll down (at the bottom, back to the top); two fingers right:
  scroll up.
- Two fingers up / down: smaller / bigger page slots. Long press: one more chapter level (after the
  deepest, none).

List
- One row per session, the most recent on top (the session in progress first, hatched):
  date, where in the book (black on the whole book), pages, duration, wpm bar and wpm.
- A thin line between days. Swipe up: next screen (after the last, the first).

Speed
- The book from left to right; each session is a bar from its first to its last page, as high
  as its wpm. Dashed line: average wpm. Ticks under the axis: parts. Triangle: current position.

Progress
- One bar per day since the first session: the furthest page reached that day (dark: you read
  that day, light: you did not). Dashed line: when you would finish at the pace of the last 14 days.
  Thin lines: where each part starts. Under it: today's pages and time, pace, forecast...

Hours
- One bar per hour of the day: time read at that hour (sessions split by the hours they cover),
  tone = wpm at that hour. The most read hour, the fastest and the slowest one.

Fonts
- One row per font, the fastest first: wpm bar, time, pages, sessions and average legibility.

Typography (a window opened with a long press on the table, not one of the views)
- Speed against one setting at a time; two fingers left / right (or the page keys): x-height -> characters per
  line -> line spacing -> legibility -> font. Any tap, swipe or key closes it.
- Numbers: a dot per session (x = the value, y = wpm, size = reading time, shade = where in the book it started:
  light = start, black = end), a black line at the wpm of each value, one row per value (sessions, time, wpm,
  average place @%), and a fit weighted by reading time, wpm = a + b * value + c * place in the book, so the
  setting is not credited with the speed changing along the book. "no clear effect": within 2 standard errors.
- Font: one row per font with its wpm at the average place in the book, ± 1 standard error (a thin line on
  the bar), the wpm it was read at and its average place.

Grid, chapters and map: tap on a page to see a card with where it is (part, chapter, section, page of the chapter) and the
sessions that read it (date, time, pages, wpm, font...), with buttons to go to that page or to the chapter start.
Chapters are put on the stable pages with the reader's page map (the page where each one really starts).
In every view: swipe up or two fingers left = next screen (next table page...), two fingers right =
previous screen. Swipe down, any multiswipe or the close button: close.

From the library map (file manager), a tap on a book opens this map for that book, even if it is
not open: everything but the book map view (it needs the document), with no session in progress.

Usage: copy this file to the pagetextinfo plugin folder and add to main.lua, next to the other modules:
    require("session_book_map")(PageTextInfo)
Then onTwoFingerSwipe in main.lua calls self:onShowSessionBookMap() for the two fingers swipe down.
]]

local Blitbuffer = require("ffi/blitbuffer")
local BookMapWidget = require("ui/widget/bookmapwidget")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Event = require("ui/event")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local VerticalSpan = require("ui/widget/verticalspan")
local DataStorage = require("datastorage")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local Size = require("ui/size")
local SQ3 = require("lua-ljsqlite3/init")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local util = require("util")
local Common = require("reading_common") -- shared with the other reading views
local Screen = Device.screen

local BookMapRow = BookMapWidget.BookMapRow

-- ===== Debug timing =====
-- true: log (logger.dbg, crash.log with debug logging on) how long each step of opening the map takes:
-- the data check, the table (save of the session, queries, layout) and the other views (TOC, header...)
local DEBUG_TIMES = false

-- true: when the map is opened, the statistics plugin's insertDB() is called (it flushes the pages in memory to
-- page_stat_data, only once the session is valid: 3 minutes and 3 pages; it does not reset the session or save it in
-- wpm_stat_data). false: it is not called; the time and pages of the session in progress are the same, they are read
-- from memory and from the database.
local SAVE_SESSION_ON_OPEN = true

local UITime = require("ui/time")

-- Starts a timer; call the returned function with a label to log the ms since the start
local function debugTimer()
    if not DEBUG_TIMES then return function() end end
    local start = UITime.now()
    return function(label)
        logger.dbg(string.format("SessionBookMap: %s %.1f ms", label, UITime.to_ms(UITime.since(start))))
    end
end

-- ===== Helpers =====

local formatDuration = Common.longDuration

-- A one finger swipe that starts in this bottom part of the screen turns the screens, like two fingers do

-- +1 (next screen, swipe left) or -1 (previous, swipe right) for a horizontal swipe that starts at the bottom, nil
-- for any other
local bottomSwipeDir = Common.bottomSwipeDir

-- Layout page (1..nb_pages) -> range of reference pages (1..ref_total)
local function layoutToRef(page, nb_pages, ref_total)
    local first = math.floor((page - 1) * ref_total / nb_pages) + 1
    local last = math.max(first, math.floor(page * ref_total / nb_pages))
    first = math.max(1, math.min(first, ref_total))
    last = math.max(1, math.min(last, ref_total))
    return first, last
end

-- Stable (reference) page label where a TOC item starts, as the reader numbers them (the same numbers as
-- ref_start / ref_end), or nil when the book has no page map or the label is not a number (roman numerals
-- of the front matter...). Before, the chapters were put on the stable pages in proportion to the layout
-- pages (layoutToRef), but stable pages count characters and layout pages screens, so they are not
-- proportional: chapters came out several pages off, and more so the shorter they were.
local function tocItemStableLabel(ui, item, offset)
    if not (ui and ui.pagemap and ui.document) then return nil end
    local label
    -- The label the reader shows on the chapter's first screen. When a screen has the end of one stable page
    -- and the start of the next, KOReader shows the LAST one (getPageMapCurrentPageLabel, getPageLastLabel),
    -- and the statistics plugin saves the sessions and the position with that same label (getCurrentRefPage).
    pcall(function()
        if item.page and ui.pagemap.getPageLastLabel then
            label = tonumber((ui.pagemap:getPageLastLabel(item.page)))
        end
    end)
    if not label then
        pcall(function()
            local xp = item.xpointer
            if not xp and item.page and ui.document.getPageXPointer then
                xp = ui.document:getPageXPointer(item.page)
            end
            if xp then label = tonumber((ui.pagemap:getXPointerPageLabel(xp, true))) end
        end)
    end
    if label then label = label + (offset or 0) end
    return label
end

-- The sessions (ref_start, ref_end) and the current position use the numbers of the statistics plugin
-- (getCurrentRefPage); the chapters use the labels of the page map. If the plugin counts the pages another way
-- (their position in the page map instead of their label, front matter in roman numerals...), both are off by
-- a constant: it is measured here at the current position (the plugin's number minus the page map label of
-- the same place) and added to every chapter, so chapters and sessions use the same numbers.
local function refLabelOffset(ui)
    local offset = 0
    pcall(function()
        local stats = ui and ui.statistics
        if not (stats and stats.getCurrentRefPage and ui.pagemap) then return end
        local plugin_ref = tonumber(stats:getCurrentRefPage())
        -- (getCurrentPageLabel returns label, idx, count: the extra parentheses keep only the label; without them
        -- tonumber() took idx as the BASE, read the label wrongly and shifted every chapter by a large constant)
        local label = tonumber((ui.pagemap:getCurrentPageLabel(true)))
        if plugin_ref and label then offset = plugin_ref - label end
    end)
    -- A difference of one page is not a different numbering: the screen shows the end of one stable page and
    -- the start of the next, and the plugin and the page map each take a different one of the two. A real difference in numbering (index instead of label, roman front matter) is several pages.
    if math.abs(offset) <= 1 then offset = 0 end
    return offset
end

-- debug: logs every chapter with logger.dbg ([SBM-TOC]): layout page, page map label, plugin offset and the
-- stable page used. On together with DEBUG_TIMES
local DEBUG_TOC = DEBUG_TIMES

-- Pages of a TOC never go back: an item that falls before the previous one (a label that could not be
-- read, numbering that restarts) is put on the previous one, so the chapter spans never get reversed
local function makeMonotonic(toc)
    local prev = 1
    for _, item in ipairs(toc) do
        if item.page < prev then item.page = prev end
        prev = item.page
    end
end

-- ===== Chapter cache =====
-- Outside the reader there is no document, so no TOC. The reader saves the chapters of each book
-- here (settings/session_map_toc.lua) when the session map is opened and when the book is closed,
-- and the map opened from the file manager reads them back. Each chapter is kept as a share of the
-- book (0..1), so it is put on whatever reference total the sessions use.
-- Entries are keyed by the partial MD5 of the book, and also by "id:<id in statistics.sqlite3>".
local TocCache = { file = DataStorage:getSettingsDir() .. "/session_map_toc.lua" }

function TocCache.open()
    if not TocCache.settings then
        TocCache.settings = require("luasettings"):open(TocCache.file)
    end
    return TocCache.settings
end

function TocCache.get(md5, id_book)
    local ok, entry = pcall(function()
        local st = TocCache.open()
        return (md5 and st:readSetting(md5)) or (id_book and st:readSetting("id:" .. id_book))
    end)
    if ok and type(entry) == "table" and type(entry.items) == "table" then return entry end
end

-- True when this book has no entry yet
function TocCache.missing(ui)
    local md5 = ui.doc_settings and ui.doc_settings:readSetting("partial_md5_checksum")
    local id = ui.statistics and ui.statistics.id_curr_book
    return TocCache.get(md5, id) == nil
end

-- Saves the TOC of the open book. `fill`: false to skip it when the TOC was not built yet (closing
-- the book should stay fast); it is then built only if the book has no entry at all.
function TocCache.save(ui, fill, only_if_changed)
    if not (ui and ui.document and ui.toc) then return end
    local ok, err = pcall(function()
        if not ui.toc.toc then
            if fill == false and not TocCache.missing(ui) then return end
            ui.toc:fillToc()
        end
        local nb_pages = ui.document:getPageCount()
        if not nb_pages or nb_pages <= 0 then return end
        local items = {}
        local ref_total
        pcall(function() ref_total = tonumber((ui.pagemap:getLastPageLabel(true))) end)
        local offset = refLabelOffset(ui)
        for _, item in ipairs(ui.toc.toc or {}) do
            if item.page and item.depth then
                table.insert(items, {
                    title = ui.toc:cleanUpTocTitle(item.title, true),
                    pos = (item.page - 1) / nb_pages,
                    depth = item.depth,
                    -- the real stable page where it starts (pos is only the fallback)
                    ref = ref_total and tocItemStableLabel(ui, item, offset) or nil,
                })
            end
        end
        local entry = { items = items, depth = ui.toc.toc_depth or 0, saved = os.time(), ref_total = ref_total }
        local st = TocCache.open()
        local md5 = ui.doc_settings and ui.doc_settings:readSetting("partial_md5_checksum")
        local id = ui.statistics and ui.statistics.id_curr_book
        if only_if_changed then
            local old = TocCache.get(md5, id)
            if old and old.depth == entry.depth and old.ref_total == entry.ref_total and #old.items == #items then
                local same = true
                for i, item in ipairs(items) do
                    local o = old.items[i]
                    if not o or o.title ~= item.title or o.depth ~= item.depth or o.ref ~= item.ref
                       or math.abs((tonumber(o.pos) or -1) - item.pos) > 1e-6 then
                        same = false
                        break
                    end
                end
                if same then return end
            end
        end
        if md5 then st:saveSetting(md5, entry) end
        if id then st:saveSetting("id:" .. id, entry) end
        st:flush()
    end)
    if not ok then logger.warn("SessionBookMap: could not save the chapters:", err) end
end

-- Reference pages read in a session: ref_start is the page where the session started (it is read
-- in the session, at least its end), ref_end the page where it finished: ref_start .. ref_end.
-- A page shared by 2 sessions in a row gets the color of the latest one.
local function sessionRange(s, ref_total)
    local first, last = s.ref_start, s.ref_end
    -- A session saved with another reference total: put it on the scale in use
    if s.ref_total and s.ref_total > 0 and s.ref_total ~= ref_total then
        first = math.floor(first * ref_total / s.ref_total + 0.5)
        last = math.floor(last * ref_total / s.ref_total + 0.5)
    end
    if last < first then
        first, last = s.ref_end, s.ref_end
    end
    first = math.max(1, math.min(first, ref_total))
    last = math.max(1, math.min(last, ref_total))
    return first, last
end

-- ===== Data =====

local function loadData(ui, session)
    local stats = ui.statistics
    local id_book = stats and stats.id_curr_book
    if not id_book then
        return nil, "Statistics are not enabled for this book."
    end
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local data = { sessions = {}, current_pages = {} }
    local ok, err = pcall(function()
        local conn = SQ3.open(db_location)
        -- The columns of wpm_stat_data may not be the same in every device (they were added over
        -- time): use the optional ones only if they exist, NULL otherwise
        local columns = {}
        local info = conn:exec("PRAGMA table_info(wpm_stat_data);")
        if info and info.name then
            for _, name in ipairs(info.name) do columns[tostring(name)] = true end
        end
        for _, needed in ipairs({ "ref_start", "ref_end", "ref_total" }) do
            if not columns[needed] then
                data.missing_column = needed
            end
        end
        if data.missing_column then
            conn:close()
            return
        end
        local function col(name)
            return columns[name] and name or "NULL"
        end
        local stmt = conn:prepare(string.format([[
            SELECT start_time, duration, wpm, ref_start, ref_end, ref_total, %s,
                   %s, %s, %s, %s, %s, %s, %s
            FROM   wpm_stat_data
            WHERE  id_book = ? AND ref_total > 0 AND ref_start IS NOT NULL AND ref_end IS NOT NULL
            ORDER  BY start_time;
        ]], col("ref_pages"), col("words"), col("read_secs"), col("font_name"), col("legibility"),
            col("xh_mm"), col("cpl"), col("lf")))
        local res, nb = stmt:reset():bind(id_book):resultset("i")
        stmt:close()
        if not res then nb = 0 end -- no rows: resultset() may return nothing
        for i = 1, nb or 0 do
            table.insert(data.sessions, {
                start_time = tonumber(res[1][i]) or 0,
                duration   = tonumber(res[2][i]) or 0,
                wpm        = tonumber(res[3][i]) or 0,
                ref_start  = tonumber(res[4][i]) or 0,
                ref_end    = tonumber(res[5][i]) or 0,
                ref_total  = tonumber(res[6][i]) or 0,
                ref_pages  = tonumber(res[7][i]),
                words      = tonumber(res[8][i]),
                read_secs  = tonumber(res[9][i]),
                font_name  = res[10][i],
                legibility = tonumber(res[11][i]),
                xh_mm      = tonumber(res[12][i]),
                cpl        = tonumber(res[13][i]),
                lf         = tonumber(res[14][i]),
            })
        end
        -- Time of a saved session = the time really read (read_secs: pages counted as read, as the session in progress
        -- is measured), not the wall-clock duration the plugin also saves (it includes skipped pages and pauses). The
        -- wall-clock one stays in wall_duration. Old rows without read_secs keep the wall-clock one.
        for _, s in ipairs(data.sessions) do
            s.wall_duration = s.duration
            if s.read_secs and s.read_secs > 0 then s.duration = s.read_secs end
        end
        -- MD5 of the book (to find its chapters in the cache when it is not open)
        pcall(function()
            local st = conn:prepare("SELECT md5 FROM book WHERE id = ?;")
            local r = st:reset():bind(id_book):resultset("i")
            st:close()
            if r and r[1] and r[1][1] then data.md5 = tostring(r[1][1]) end
        end)
        -- Pages and time of the session in progress already flushed to page_stat_data (layout pages,
        -- with the number of pages they had when they were read). It uses the start of the session
        -- taken BEFORE insertDB(): insertDB() puts start_current_period back to "now", so with it
        -- these queries found nothing
        data.current_db_pages = {}
        if session and session.start then
            stmt = conn:prepare([[
                SELECT DISTINCT page, total_pages
                FROM   page_stat_data
                WHERE  id_book = ? AND start_time >= ?;
            ]])
            res, nb = stmt:reset():bind(id_book, session.start):resultset("i")
            stmt:close()
            if not res then nb = 0 end -- no rows yet in this session
            for i = 1, nb or 0 do
                table.insert(data.current_db_pages, { tonumber(res[1][i]), tonumber(res[2][i]) })
            end
            -- (the time of the session, session.duration, is counted in snapshotSession(), before insertDB())
        end
        conn:close()
    end)
    if not ok then
        logger.warn("SessionBookMap: error reading statistics.sqlite3:", err)
        return nil, "Could not read the statistics database:\n" .. tostring(err)
    end
    if data.missing_column then
        return nil, "The wpm_stat_data table on this device has no " .. data.missing_column .. " column."
    end
    -- A new book (nothing saved yet) opens too, with the session in progress only, as long as the open book has
    -- stable pages: they give the scale of the map
    local reader_total = session and session.now_ref_total
    if #data.sessions == 0 and not (reader_total and reader_total > 0) then
        return nil, "This book has no sessions with reference pages in wpm_stat_data yet."
    end
    -- The scale in use: the reader's stable pages now (book open), else the one of the most recent
    -- session. Sessions saved with another total are put on it (sessionRange)
    local newest = data.sessions[#data.sessions]
    data.ref_total = newest and newest.ref_total
    if session and session.now_ref_total and session.now_ref_total > 0 then
        data.ref_total = session.now_ref_total
    end
    -- The session in progress is already a row of wpm_stat_data (saved by insertDB): it must not be
    -- added a second time, neither in the table nor in the map
    if session and session.start then
        for _, s in ipairs(data.sessions) do
            if s.start_time >= session.start then session.stored = true break end
        end
    end
    return data
end

-- ===== Row: a BookMapRow with session colors and the session in progress hatched =====

local SessionRow = BookMapRow:extend{}

function SessionRow:init()
    BookMapRow.init(self)
    -- BookMapRow:init() adds, in page order, at most one marker per page (no page_texts and
    -- no extended_sep_pages are given): one for each read page, and one for an unread page
    -- following a read one when there are page separators. Walk them the same way to give
    -- each read page the color of its session.
    local idx = 0
    local prev_page_was_read = true
    for page = self.start_page, self.end_page do
        local info = self.session_by_page[page]
        if info then
            idx = idx + 1
            local marker = self.pages_markers[idx]
            if marker then
                marker.color = (info.idx % 2 == 1) and Common.ink("black") or Common.ink("dark")
                -- A 1px gap at the first page of a session, so 2 sessions in a row can be told apart
                if page == info.first_page and not self.with_page_sep and marker.w >= 3 then
                    marker.x = marker.x + 1
                    marker.w = marker.w - 1
                end
            end
            prev_page_was_read = true
        else
            if self.with_page_sep and not prev_page_was_read then
                idx = idx + 1
            end
            prev_page_was_read = false
        end
    end
    -- Session in progress: hatched slots, painted over everything
    self.hatches = {}
    local h = math.ceil(self.span_height * 0.8)
    for page = self.start_page, self.end_page do
        if self.current_pages[page] then
            local x = self:getPageX(page)
            local w = self:getPageX(page, true) - x
            table.insert(self.hatches, {
                x = x, y = self.pages_frame_height - self.pages_frame_border - h + 1,
                w = w, h = h,
            })
        end
    end
end

-- The book map paints its bars with bb:paintRect(), which fills colours as grays: it paints on this stand-in of the
-- buffer, whose paintRect() goes through Common.rect(); everything else is the real buffer's
local function colorProxy(bb)
    return setmetatable({}, {
        __index = function(_t, k)
            if k == "paintRect" then
                return function(_self, ...) return Common.rect(bb, ...) end
            end
            local v = bb[k]
            if type(v) == "function" then
                return function(_self, ...) return v(bb, ...) end
            end
            return v
        end,
    })
end

function SessionRow:paintTo(bb, x, y)
    if Common.colorOn() then
        BookMapRow.paintTo(self, colorProxy(bb), x, y)
    else
        BookMapRow.paintTo(self, bb, x, y)
    end
    local stripe = math.max(1, math.ceil(self.span_height / 10))
    for _, hatch in ipairs(self.hatches) do
        bb:hatchRect(x + self.pages_frame_offset_x + hatch.x, y + hatch.y, hatch.w, hatch.h,
                     stripe, Blitbuffer.COLOR_BLACK)
    end
end

-- ===== Grid: one square per reference page, the tone is the wpm of the session that read it =====

local SessionGrid = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionGrid:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.total = p.ref_total
    self.pad = Size.padding.large
    self.gap = Screen:scaleBySize(3)
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.legend_h = self.text_h + 2 * Size.padding.default
    local area_w = self.width - 2 * self.pad
    local area_h = self.height - self.legend_h - Size.padding.small
    -- Biggest square size that fits the whole book, with rows of 10 pages when possible
    local min_cell = Screen:scaleBySize(6)
    local cell, cols
    for c = math.floor(Screen:scaleBySize(40)), min_cell, -1 do
        local n = math.floor((area_w + self.gap) / c)
        if n >= 10 then n = n - n % 10 end
        if n >= 1 and math.ceil(self.total / n) * c <= area_h then
            cell, cols = c, n
            break
        end
    end
    if not cell then -- too many pages for one screen: smallest squares, browsed by screens
        cell = min_cell
        cols = math.floor((area_w + self.gap) / cell)
        if cols >= 10 then cols = cols - cols % 10 end
    end
    self.cell, self.cols = cell, cols
    self.nb_rows = math.ceil(self.total / cols)
    self.rows_per_screen = math.max(1, math.floor(area_h / cell))
    self.grid_w = cols * cell - self.gap
    self.x0 = self.pad + math.floor((area_w - self.grid_w) / 2)
    self.y0 = Size.padding.small
    -- Start on the screen that has the current position
    local cur_row = math.floor((p.cur_ref_page - 1) / cols)
    self.first_row = math.floor(cur_row / self.rows_per_screen) * self.rows_per_screen
    -- Chapter starts (first level shown in the TOC)
    self.chapter_start = {}
    local top_depth
    for _, item in ipairs(p.toc) do
        if not top_depth or item.depth < top_depth then top_depth = item.depth end
    end
    -- 1: first level of the TOC (parts, or chapters if there are no parts), 2: the level below it
    for _, item in ipairs(p.toc) do
        local level = item.depth - top_depth + 1
        if level <= 2 and (not self.chapter_start[item.page] or level < self.chapter_start[item.page]) then
            self.chapter_start[item.page] = level
        end
    end
end

function SessionGrid:hasScreens()
    return self.nb_rows > self.rows_per_screen
end

function SessionGrid:scrollScreen(dir)
    local new = self.first_row + dir * self.rows_per_screen
    if new >= self.nb_rows then new = 0 end -- past the last screen: back to the first one
    if new < 0 then return end
    self.first_row = new
end

-- wpm -> grey level (0 black .. 0xC8 light grey): the slowest session light grey, the fastest one black
function SessionGrid:wpmValue(wpm)
    local p = self.parent
    local t = 1
    if p.max_wpm > p.min_wpm then
        t = (wpm - p.min_wpm) / (p.max_wpm - p.min_wpm)
    end
    t = math.max(0, math.min(1, t))
    return math.floor(0xC8 * (1 - t))
end

function SessionGrid:wpmColor(wpm)
    local p = self.parent
    if Common.colorOn() then
        -- green ramp of the color screens: same scale as the gray one (slowest light, fastest dark; reversed at night)
        local t = 1
        if p.max_wpm > p.min_wpm then t = (wpm - p.min_wpm) / (p.max_wpm - p.min_wpm) end
        return Common.toneColor(math.max(0, math.min(1, t)), 0, 1)
    end
    return Blitbuffer.Color8(self:wpmValue(wpm))
end

function SessionGrid:getCellRect(page)
    local idx = page - 1
    local row = math.floor(idx / self.cols) - self.first_row
    if row < 0 or row >= self.rows_per_screen then return end
    local col = idx % self.cols
    return self.x0 + col * self.cell, self.y0 + row * self.cell, self.cell - self.gap
end

function SessionGrid:getPageAt(x, y)
    if not self.dimen.x then return end
    x, y = x - self.dimen.x - self.x0, y - self.dimen.y - self.y0
    if x < 0 or y < 0 then return end
    local col, row = math.floor(x / self.cell), math.floor(y / self.cell)
    if col >= self.cols or row >= self.rows_per_screen then return end
    local page = (self.first_row + row) * self.cols + col + 1
    if page > self.total then return end
    return page
end

function SessionGrid:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local border = Size.border.thin
    local stripe = math.max(1, math.floor(self.cell / 5))
    local first_page = self.first_row * self.cols + 1
    local last_page = math.min(self.total, (self.first_row + self.rows_per_screen) * self.cols)
    for page = first_page, last_page do
        local cx, cy, s = self:getCellRect(page)
        if cx then
            cx, cy = x + cx, y + cy
            local info = p.session_by_page[page]
            if info then
                Common.rect(bb, cx, cy, s, s, self:wpmColor(info.wpm))
            else
                bb:paintBorder(cx, cy, s, s, border, Blitbuffer.COLOR_GRAY)
            end
            if p.current_pages[page] then
                bb:hatchRect(cx, cy, s, s, stripe, Blitbuffer.COLOR_BLACK)
            end
            if self.chapter_start[page] then
                -- Chapter start: a black bar on the left edge INSIDE the square of the page where it starts
                -- (in the gap between two squares it looked like it belonged to the one before or after),
                -- with a white line next to it so it stands out on dark squares too.
                -- First TOC level (parts): as tall as the square. Second level (chapters): half, at its top.
                local level = self.chapter_start[page]
                local bw = math.max(2, math.floor(s / 6))
                local bh = (level == 1) and s or math.ceil(s / 2)
                Common.rect(bb, cx, cy, bw, bh, Blitbuffer.COLOR_BLACK)
                Common.rect(bb, cx + bw, cy, math.max(1, math.floor(bw / 2)), bh, Blitbuffer.COLOR_WHITE)
            end
            if page == p.cur_ref_page then
                -- Current position: a thick frame around the square
                local fw = math.max(2, math.floor(self.gap * 1.5))
                bb:paintBorder(cx - fw, cy - fw, s + 2 * fw, s + 2 * fw, fw, Blitbuffer.COLOR_BLACK)
            end
        end
    end
    self:paintLegend(bb, x, y)
end

function SessionGrid:paintLegend(bb, x, y)
    local p = self.parent
    local ly = y + self.height - self.legend_h + Size.padding.default
    local lx = x + self.pad
    local sw = self.text_h
    local function text(str)
        local w = TextWidget:new{ text = str, face = self.face, padding = 0 }
        w:paintTo(bb, lx, ly)
        lx = lx + w:getWidth() + Size.padding.default
        w:free()
    end
    -- Slow ... fast scale
    text(string.format("%d wpm", p.min_wpm))
    for i = 0, 5 do
        Common.rect(bb, lx, ly, sw, sw, self:wpmColor(p.min_wpm + (p.max_wpm - p.min_wpm) * i / 5))
        lx = lx + sw + 1
    end
    lx = lx + Size.padding.default
    text(string.format("%d wpm", p.max_wpm))
    lx = lx + Size.padding.large
    -- Session in progress
    bb:hatchRect(lx, ly, sw, sw, math.max(1, math.floor(sw / 5)), Blitbuffer.COLOR_BLACK)
    lx = lx + sw + Size.padding.small
    text("current")
    lx = lx + Size.padding.default
    -- Unread
    bb:paintBorder(lx, ly, sw, sw, Size.border.thin, Blitbuffer.COLOR_GRAY)
    lx = lx + sw + Size.padding.small
    text("unread")
    -- Screens, when the book does not fit in one
    local nb_screens = math.ceil(self.nb_rows / self.rows_per_screen)
    if nb_screens > 1 then
        lx = lx + Size.padding.default
        text(string.format("%d/%d", math.floor(self.first_row / self.rows_per_screen) + 1, nb_screens))
    end
end

-- ===== Shared drawing helpers for the list and speed views =====

local paintText = Common.paintText

local textWidth = Common.textWidth

local shortDuration = Common.shortDuration

-- ===== Notes: the text under the charts =====
-- A list of { kind, text }: "head" (bold, the main finding), "line" (a point, with a small square before it)
-- or "muted" (how to read the chart, in grey). Long lines wrap. buildNotes() measures them (so the chart can
-- leave room), paintNotes() draws them under a thin rule and frees them.


local buildNotes = Common.buildNotes

local paintNotes = Common.paintNotes

-- ===== Figures for the notes =====

-- Speed of a session and its weight: words / reading time when saved, else the wpm saved and the duration
local sessionSpeed = Common.sessionSpeed

-- Weighted quantile (q in 0..1) of a list of { v, w }
local weightedQuantile = Common.weightedQuantile

-- Weighted line y = a + b x over a list of { x, y, w }: returns b and its standard error (nil with < 4 points)
local weightedSlope = Common.weightedSlope

-- "5% faster" / "5% slower" / "the same" (a against b)
local compareSpeed = Common.compareSpeed

local function sessionPages(s)
    return (s.last_page or 0) - (s.first_page or 0) + 1
end

-- ===== List: one row per session, the most recent on top =====

local SessionList = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionList:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.row_h = math.floor(self.text_h * 1.7)
    self.pad = Size.padding.large
    self.sp = Size.padding.default
    -- Rows: the session in progress (if any) first, then the saved ones, most recent first
    self.items = {}
    if p.nb_current > 0 then
        local first, last
        for page in pairs(p.current_pages) do
            if not first or page < first then first = page end
            if not last or page > last then last = page end
        end
        table.insert(self.items, {
            current = true, first_page = first, last_page = last,
            wpm = p.session_wpm or 0,
            duration = p.session and p.session.duration or 0,
        })
    end
    for i = #p.data.sessions, 1, -1 do
        table.insert(self.items, p.data.sessions[i])
    end
    -- Columns: date | position in the book | pages | duration | wpm bar | wpm
    local W = self.width - 2 * self.pad
    self.date_w = textWidth("00/00 00:00", self.face)
    self.range_w = textWidth("0000–0000", self.face)
    self.dur_w = textWidth("0h00 min", self.face)
    self.num_w = textWidth("000", self.face)
    local rest = W - self.date_w - self.range_w - self.dur_w - self.num_w - 5 * self.sp
    self.pos_w = math.floor(rest * 0.45)
    self.bar_w = rest - self.pos_w
    self.rows_per_screen = math.max(1, math.floor((self.height - Size.padding.small) / self.row_h))
    self.first = 1
end

function SessionList:hasScreens()
    return #self.items > self.rows_per_screen
end

SessionList.scrollScreen = Common.scrollRows

function SessionList:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local max_wpm = math.max(p.max_wpm, p.session_wpm or 0, 1)
    local bar_h = math.floor(self.text_h * 0.7)
    local last = math.min(#self.items, self.first + self.rows_per_screen - 1)
    for i = self.first, last do
        local s = self.items[i]
        local ry = y + Size.padding.small + (i - self.first) * self.row_h
        local ty = ry + math.floor((self.row_h - self.text_h) / 2)
        local by = ry + math.floor((self.row_h - bar_h) / 2)
        local cx = x + self.pad
        -- Date
        paintText(bb, s.current and "Now" or os.date("%d/%m %H:%M", s.start_time), self.face, cx, ty)
        cx = cx + self.date_w + self.sp
        -- Position in the book: the whole book in light grey, the session in black
        bb:paintBorder(cx, by, self.pos_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
        local sx = cx + math.floor((s.first_page - 1) * self.pos_w / p.ref_total)
        local sw = math.max(2, math.ceil((s.last_page - s.first_page + 1) * self.pos_w / p.ref_total))
        if s.current then
            bb:hatchRect(sx, by, sw, bar_h, math.max(1, math.floor(bar_h / 4)), Blitbuffer.COLOR_BLACK)
        else
            Common.rect(bb, sx, by, sw, bar_h, Common.ink("black"))
        end
        cx = cx + self.pos_w + self.sp
        -- Pages
        local range = s.first_page == s.last_page and tostring(s.first_page)
                      or string.format("%d–%d", s.first_page, s.last_page)
        paintText(bb, range, self.face, cx, ty)
        cx = cx + self.range_w + self.sp
        -- Duration
        paintText(bb, shortDuration(s.duration), self.face, cx, ty)
        cx = cx + self.dur_w + self.sp
        -- wpm bar (the fastest session of the book = full width) and number
        local ww = math.floor((s.wpm or 0) * self.bar_w / max_wpm)
        if ww > 0 then
            if s.current then
                bb:hatchRect(cx, by, ww, bar_h, math.max(1, math.floor(bar_h / 4)), Blitbuffer.COLOR_BLACK)
            else
                Common.rect(bb, cx, by, ww, bar_h, Common.ink("dark"))
            end
        end
        cx = cx + self.bar_w + self.sp
        paintText(bb, tostring(s.wpm or 0), self.face, cx, ty)
        -- Thin line between days
        local nxt = self.items[i + 1]
        if nxt and i < last and not nxt.current then
            local d1 = s.current and os.date("%Y%m%d") or os.date("%Y%m%d", s.start_time)
            if d1 ~= os.date("%Y%m%d", nxt.start_time) then
                Common.rect(bb, x + self.pad, ry + self.row_h - 1, self.width - 2 * self.pad, 1, Blitbuffer.COLOR_GRAY)
            end
        end
    end
    -- Screen number, when the list does not fit in one
    local nb_screens = math.ceil(#self.items / self.rows_per_screen)
    if nb_screens > 1 then
        local str = string.format("%d/%d", math.floor((self.first - 1) / self.rows_per_screen) + 1, nb_screens)
        paintText(bb, str, self.face, x + self.width - self.pad - textWidth(str, self.face),
                  y + self.height - self.text_h - Size.padding.small)
    end
end

-- ===== Speed: the book from left to right, the height is the wpm of each session =====

local SessionSpeed = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionSpeed:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
end

-- The text under the speed chart
function SessionSpeed:getNotes()
    local p = self.parent
    local notes = {}
    local list, trend = {}, {}
    local n = 0
    for _, s in ipairs(p.data.sessions) do
        local v, w = sessionSpeed(s)
        if v then
            n = n + 1
            table.insert(list, { v, w })
            table.insert(trend, { 100 * ((s.first_page or 1) - 1) / math.max(1, p.ref_total), v, w })
        end
    end
    if n == 0 then
        return { { "muted", "No session of this book has a speed saved yet." } }
    end
    local avg = p.avg_wpm
    local q1, q3 = weightedQuantile(list, 0.25), weightedQuantile(list, 0.75)
    table.insert(notes, { "head", string.format("%d wpm on average over %d %s · half of your reading time between %d and %d wpm",
        avg, n, n == 1 and "session" or "sessions", math.floor(q1 + 0.5), math.floor(q3 + 0.5)) })
    -- The last sessions against the average
    local k = math.min(5, n)
    if n > k then
        local words, secs = 0, 0
        for i = #list - k + 1, #list do
            words = words + list[i][1] * list[i][2]
            secs = secs + list[i][2]
        end
        local recent = words / secs
        table.insert(notes, { "line", string.format("Your last %d sessions: %d wpm, %s your average.", k,
            math.floor(recent + 0.5), compareSpeed(recent, avg)) })
    end
    -- Along the book
    local b, se = weightedSlope(trend)
    if b then
        local per10, se10 = b * 10, se * 10
        if math.abs(b) > 2 * se then
            table.insert(notes, { "line", string.format("Along the book you get %s: %+.1f ± %.1f wpm for every 10%% read.",
                b > 0 and "faster" or "slower", per10, se10) })
        else
            table.insert(notes, { "line", string.format("Your speed holds along the book (%+.1f ± %.1f wpm per 10%%, within the noise).",
                per10, se10) })
        end
    end
    -- Fastest and slowest sessions of 5 minutes or more
    local fast, slow
    for _, s in ipairs(p.data.sessions) do
        local v, w = sessionSpeed(s)
        if v and (s.duration or 0) >= 300 then
            if not fast or v > fast[1] then fast = { v, s } end
            if not slow or v < slow[1] then slow = { v, s } end
        end
    end
    if fast and slow and fast[2] ~= slow[2] then
        local function desc(e)
            local s = e[2]
            return string.format("%d wpm (%s, pages %d–%d, %s)", math.floor(e[1] + 0.5), os.date("%d/%m", s.start_time),
                s.first_page, s.last_page, shortDuration(s.duration))
        end
        table.insert(notes, { "line", "Fastest session: " .. desc(fast) .. " · slowest: " .. desc(slow) .. "." })
    end
    -- The session in progress
    if p.nb_current > 0 and p.session_wpm and p.session_wpm > 0 then
        table.insert(notes, { "line", string.format("This session: %d wpm so far, %s your average.", p.session_wpm,
            compareSpeed(p.session_wpm, avg)) })
    end
    table.insert(notes, { "muted", "Each bar is a session, from its first to its last page, as high as its wpm. Dashed: the average · hatched: this session · triangle: where you are · ticks: parts of the book." })
    return notes
end

function SessionSpeed:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local face = self.face
    local th = self.text_h
    local notes = buildNotes(self:getNotes(), self.width - 2 * self.pad)
    -- Y scale: round up to the next 100 wpm
    local top_wpm = math.max(p.max_wpm, p.session_wpm or 0, 100)
    top_wpm = math.ceil(top_wpm / 100) * 100
    local label_w = textWidth("000", face) + Size.padding.small
    local cx0 = x + self.pad + label_w           -- chart left
    local cw = self.width - 2 * self.pad - label_w -- chart width
    local cy0 = y + th                           -- chart top
    local ch = self.height - 3 * th - 2 * Size.padding.default - notes.h -- chart height
    local base = cy0 + ch                        -- y of 0 wpm
    local function yOf(wpm) return base - math.floor(wpm * ch / top_wpm) end
    local function xOf(page) return cx0 + math.floor((page - 1) * cw / p.ref_total) end
    -- Grid lines every 100 wpm, with labels
    for v = 0, top_wpm, 100 do
        local ly = yOf(v)
        if v > 0 then
            for gx = cx0, cx0 + cw, Screen:scaleBySize(6) do
                Common.rect(bb, gx, ly, Screen:scaleBySize(2), 1, Blitbuffer.COLOR_GRAY)
            end
        end
        local str = tostring(v)
        paintText(bb, str, face, cx0 - Size.padding.small - textWidth(str, face), ly - math.floor(th / 2))
    end
    -- Sessions: one bar each, from its first to its last page, as high as its wpm
    for i, s in ipairs(p.data.sessions) do
        if s.wpm > 0 then
            local bx = xOf(s.first_page)
            local bw = math.max(1, xOf(s.last_page + 1) - bx - 1)
            local by = yOf(s.wpm)
            Common.rect(bb, bx, by, bw, base - by,
                         (i % 2 == 1) and Common.ink("dark") or Common.ink("gray5"))
            Common.rect(bb, bx, by, bw, Size.line.thick, Blitbuffer.COLOR_BLACK) -- top edge
        end
    end
    -- Session in progress: hatched
    if p.nb_current > 0 and p.session_wpm and p.session_wpm > 0 then
        local first, last
        for page in pairs(p.current_pages) do
            if not first or page < first then first = page end
            if not last or page > last then last = page end
        end
        local bx = xOf(first)
        local bw = math.max(2, xOf(last + 1) - bx - 1)
        local by = yOf(p.session_wpm)
        bb:hatchRect(bx, by, bw, base - by, Screen:scaleBySize(3), Blitbuffer.COLOR_BLACK)
    end
    -- Average: dashed black line, with its value at the right
    if p.avg_wpm > 0 then
        local ay = yOf(p.avg_wpm)
        local dash, gapd = Screen:scaleBySize(10), Screen:scaleBySize(6)
        for gx = cx0, cx0 + cw, dash + gapd do
            Common.rect(bb, gx, ay, math.min(dash, cx0 + cw - gx), Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
        local str = string.format("average %d", p.avg_wpm)
        local sw = textWidth(str, face)
        Common.rect(bb, cx0 + cw - sw - 2 * Size.padding.small, ay - th - Size.padding.small,
                     sw + 2 * Size.padding.small, th, Blitbuffer.COLOR_WHITE)
        paintText(bb, str, face, cx0 + cw - sw - Size.padding.small, ay - th - Size.padding.small)
    end
    -- X axis, parts of the book (first TOC level) as ticks, current position as a triangle
    Common.rect(bb, cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    local top_depth
    for _, item in ipairs(p.toc) do
        if not top_depth or item.depth < top_depth then top_depth = item.depth end
    end
    for _, item in ipairs(p.toc) do
        if item.depth == top_depth then
            Common.rect(bb, xOf(item.page), base, Size.line.thick, math.floor(th / 2), Blitbuffer.COLOR_BLACK)
        end
    end
    local tri = math.floor(th * 0.6)
    local tx = xOf(p.cur_ref_page)
    for row = 0, tri - 1 do -- small upward triangle under the axis
        Common.rect(bb, tx - row, base + Size.line.thick + 1 + row, 2 * row + 1, 1, Blitbuffer.COLOR_BLACK)
    end
    -- X labels: first page, quarters, last page
    local ly = base + Size.line.thick + tri + Size.padding.small
    for q = 0, 4 do
        local page = math.max(1, math.floor(p.ref_total * q / 4))
        local str = tostring(page)
        local sw = textWidth(str, face)
        local lx = xOf(page) - math.floor(sw / 2)
        lx = math.max(cx0, math.min(lx, cx0 + cw - sw))
        paintText(bb, str, face, lx, ly)
    end
    paintNotes(bb, notes, x + self.pad, ly + th, self.width - 2 * self.pad)
end

-- ===== Helpers for the progress, hours and fonts views =====

-- wpm of a group of sessions: words / reading time when saved, else the average wpm weighted by duration
local function groupWpm(words, read_secs, wpm_dur, dur)
    if read_secs > 0 and words > 0 then
        return math.floor(words / (read_secs / 60))
    elseif dur > 0 then
        return math.floor(wpm_dur / dur)
    end
    return 0
end

local newAcc = Common.newAcc

local accAdd = Common.accAdd

local accWpm = Common.accWpm

-- Local midnight of a timestamp, and day index between 2 midnights (safe with DST changes)
local midnight = Common.midnight

local dayIndex = Common.dayIndex

local dashedLine = Common.dashedLine

-- ===== Progress: furthest page reached each day, and when the book would be finished =====

local SessionProgress = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionProgress:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.pad = Size.padding.large
    local sessions = p.data.sessions
    -- (a new book has no saved session yet: it starts today)
    self.first_mid = midnight(sessions[1] and sessions[1].start_time or os.time())
    local now = os.time()
    self.today_idx = dayIndex(self.first_mid, now)
    -- Furthest page reached at the end of each day, and days with reading
    self.progress, self.read_day = {}, {}
    local furthest = 0
    local si = 1
    for d = 0, self.today_idx do
        while si <= #sessions and dayIndex(self.first_mid, sessions[si].start_time) <= d do
            furthest = math.max(furthest, sessions[si].last_page)
            self.read_day[d] = true
            si = si + 1
        end
        self.progress[d] = furthest
    end
    -- Today: where you are now
    self.progress[self.today_idx] = math.max(self.progress[self.today_idx], p.cur_ref_page)
    if p.nb_current > 0 then self.read_day[self.today_idx] = true end
    -- Pages read in a session, as the reading history table counts them: ref_pages (ref_end - ref_start), on the
    -- reference total in use. Not last - first + 1: the page where a session stops is the one where the next starts,
    -- and it was counted twice
    local function sessionRefPages(s)
        if s.ref_pages then
            local scale = (s.ref_total and s.ref_total > 0) and p.ref_total / s.ref_total or 1
            return s.ref_pages * scale
        end
        return math.max(0, s.last_page - s.first_page)
    end
    -- Pages per hour of reading in the book (counted reading time)
    local all_pages, all_secs = 0, 0
    for _, s in ipairs(sessions) do
        local secs = (s.read_secs and s.read_secs > 0) and s.read_secs or s.duration or 0
        if secs > 0 then
            all_pages = all_pages + sessionRefPages(s)
            all_secs = all_secs + secs
        end
    end
    self.pages_per_hour = all_secs > 0 and all_pages / all_secs * 3600 or nil
    -- The page the first session started on
    -- (in a new book: the page before the first one of the session in progress, else where you are)
    local start_page = sessions[1] and sessions[1].first_page
    if not sessions[1] then
        for page in pairs(p.current_pages) do
            if not start_page or page - 1 < start_page then start_page = page - 1 end
        end
        start_page = start_page or p.cur_ref_page
    end
    self.start_page = math.max(0, start_page or 0)
    -- Today: pages and time, with the session in progress (unless it is already one of the saved ones)
    self.today_pages, self.today_secs = 0, 0
    for _, s in ipairs(sessions) do
        if dayIndex(self.first_mid, s.start_time) == self.today_idx then
            self.today_pages = self.today_pages + sessionRefPages(s)
            self.today_secs = self.today_secs + (s.duration or 0)
        end
    end
    if p.session and not p.session.stored then
        self.today_secs = self.today_secs + (p.session.duration or 0)
        self.today_pages = self.today_pages + math.max(0, (p.nb_current or 0) - 1)
    end
    -- Pace: how far you really advanced in the last 14 days (or since the first session), a day. Pages read again do
    -- not count: they bring the end no closer
    local window = math.min(14, self.today_idx + 1)
    local from = now - window * 86400
    self.window_secs = 0
    for _, s in ipairs(sessions) do
        if s.start_time >= from then
            self.window_secs = self.window_secs + (s.duration or 0)
        end
    end
    if p.nb_current > 0 and p.session then
        self.window_secs = self.window_secs + (p.session.duration or 0)
    end
    local before = self.today_idx - window
    local from_page = before >= 0 and self.progress[before] or self.start_page
    self.pace = math.max(0, self.progress[self.today_idx] - from_page) / window
    self.left = math.max(0, p.ref_total - p.cur_ref_page)
    if self.pace > 0 and self.left > 0 then
        self.days_left = math.ceil(self.left / self.pace)
        self.finish_idx = self.today_idx + math.min(self.days_left, 365)
    end
    -- Where the parts start, for lines across the chart: the first level entries of the TOC that have chapters
    -- under them. The other first level entries (cover, dedication, about the author...) are not parts. A TOC with
    -- a single level: all its entries, only when they are few (many chapters would hide the bars)
    local toc = p.toc or {}
    local top_depth
    for _, item in ipairs(toc) do
        if not top_depth or item.depth < top_depth then top_depth = item.depth end
    end
    local with_chapters, all_top = {}, {}
    for i, item in ipairs(toc) do
        if item.depth == top_depth and item.page > 1 then
            table.insert(all_top, item)
            if toc[i + 1] and toc[i + 1].depth > top_depth then table.insert(with_chapters, item) end
        end
    end
    self.parts = #with_chapters > 0 and with_chapters or all_top
    if #self.parts > 12 then self.parts = {} end
end

-- The text under the progress chart
function SessionProgress:getNotes()
    local p = self.parent
    local notes = {}
    local pct = p.cur_ref_page / math.max(1, p.ref_total) * 100
    if self.left == 0 then
        table.insert(notes, { "head", "Book finished" })
    else
        table.insert(notes, { "head", string.format("%.1f%% read · page %d of %d · %d pages left", pct, p.cur_ref_page,
            p.ref_total, self.left) })
    end
    -- Today
    if self.today_secs > 0 or self.today_pages > 0 then
        local pages = math.floor(self.today_pages + 0.5)
        table.insert(notes, { "line", string.format("Today: %d %s in %s.", pages, pages == 1 and "page" or "pages",
            shortDuration(self.today_secs)) })
    else
        table.insert(notes, { "line", "Today: nothing read yet." })
    end
    -- Pace and finish date
    local window = math.min(14, self.today_idx + 1)
    if self.left > 0 then
        if self.finish_idx then
            table.insert(notes, { "line", string.format("Last %d %s: %.0f pages and %s of reading a day. At this pace you finish in about %d %s, around %s.",
                window, window == 1 and "day" or "days", self.pace, shortDuration(self.window_secs / window),
                self.days_left, self.days_left == 1 and "day" or "days",
                os.date("%d/%m", self.first_mid + self.finish_idx * 86400 + 43200)) })
        else
            table.insert(notes, { "line", "No reading in the last 14 days: there is no pace to make a forecast." })
        end
    end
    -- What is left, in hours of reading at your speed in this book
    if self.pages_per_hour and self.pages_per_hour > 0 and self.left > 0 then
        table.insert(notes, { "line", string.format("You read %.0f pages an hour in this book: what is left is about %s of reading.",
            self.pages_per_hour, shortDuration(self.left / self.pages_per_hour * 3600)) })
    end
    -- Regularity
    local days = self.today_idx + 1
    local read = 0
    for d = 0, self.today_idx do if self.read_day[d] then read = read + 1 end end
    local streak = 0
    local d = self.read_day[self.today_idx] and self.today_idx or self.today_idx - 1
    while d >= 0 and self.read_day[d] do streak = streak + 1; d = d - 1 end
    local reg = string.format("Since %s: you read on %d of %d days (%d%%)", os.date("%d/%m", self.first_mid), read, days,
        math.floor(read / days * 100 + 0.5))
    if streak > 1 then reg = reg .. string.format(", the last %d in a row", streak) end
    table.insert(notes, { "line", reg .. "." })
    -- Best day
    local best_d, best = nil, 0
    for dd = 0, self.today_idx do
        local gain = self.progress[dd] - (dd > 0 and self.progress[dd - 1] or self.start_page)
        if gain > best then best_d, best = dd, gain end
    end
    if best_d then
        table.insert(notes, { "line", string.format("Best day: %s, %d pages (%.1f%% of the book).",
            os.date("%d/%m", self.first_mid + best_d * 86400 + 43200), best, best / math.max(1, p.ref_total) * 100) })
    end
    table.insert(notes, { "muted", "Each bar is a day: the furthest page reached by its end. Dark: you read that day · light: you did not · dashed: the forecast at the pace of the last 14 days (new pages reached) · thin lines: where each part starts." })
    return notes
end

function SessionProgress:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local face, th = self.face, self.text_h
    local notes = buildNotes(self:getNotes(), self.width - 2 * self.pad)
    local label_w = textWidth("0000", face) + Size.padding.small
    local cx0 = x + self.pad + label_w
    local cw = self.width - 2 * self.pad - label_w
    -- A column on the right of the chart for the names of the parts, the short ones: "Part IV: The Talisman"
    -- gives "Part IV". Its width does not depend on how many days are left
    local part_names, part_w = {}, 0
    for i, item in ipairs(self.parts) do
        local title = item.title or ""
        part_names[i] = title:match("^%s*(.-)%s*:") or title
        if part_names[i] ~= "" then
            part_w = math.max(part_w, textWidth(part_names[i], self.small_face))
        end
    end
    part_w = math.min(part_w, math.floor(cw * 0.18)) -- longer names are cut
    if part_w > 0 then cw = cw - part_w - Size.padding.small end
    local cy0 = y + th
    local ch = self.height - 3 * th - 2 * Size.padding.default - notes.h
    local base = cy0 + ch
    local last_idx = math.max(self.today_idx, self.finish_idx or 0)
    local nb_days = last_idx + 1
    local day_w = cw / nb_days
    local function xOf(d) return cx0 + math.floor(d * day_w) end
    local function yOf(page) return base - math.floor(page * ch / p.ref_total) end
    -- Y grid and labels: 0, half, last page. No half way line when the parts have theirs
    local grid = #self.parts > 0 and { 0, p.ref_total } or { 0, math.floor(p.ref_total / 2), p.ref_total }
    for _, page in ipairs(grid) do
        local ly = yOf(page)
        if page > 0 then
            for gx = cx0, cx0 + cw, Screen:scaleBySize(6) do
                Common.rect(bb, gx, ly, Screen:scaleBySize(2), 1, Blitbuffer.COLOR_GRAY)
            end
        end
        local str = tostring(page)
        paintText(bb, str, face, cx0 - Size.padding.small - textWidth(str, face), ly - math.floor(th / 2))
    end
    -- One bar per day up to today: dark on days you read, light on days you did not
    for d = 0, self.today_idx do
        local bx = xOf(d)
        local bw = math.max(1, xOf(d + 1) - bx - (day_w >= 4 and 1 or 0))
        local by = yOf(self.progress[d])
        if self.progress[d] > 0 then
            Common.rect(bb, bx, by, bw, base - by,
                         self.read_day[d] and Common.ink("dark") or Common.ink("light"))
        end
    end
    -- Where each part starts: a thin line across the chart, with its name at its right end, outside the chart.
    -- A name that would run into the one below it is left out
    local label_y
    for i, item in ipairs(self.parts) do
        local ly = yOf(item.page)
        Common.rect(bb, cx0, ly, cw, Size.line.thin, Blitbuffer.COLOR_DARK_GRAY)
        if part_names[i] ~= "" and (not label_y or label_y - ly >= self.small_h) then
            paintText(bb, part_names[i], self.small_face, cx0 + cw + Size.padding.small,
                      ly - math.floor(self.small_h / 2), part_w)
            label_y = ly
        end
    end
    -- Forecast: dashed line from today to the last page
    if self.finish_idx then
        dashedLine(bb, xOf(self.today_idx + 1), yOf(self.progress[self.today_idx]),
                   xOf(self.finish_idx + 1) - 1, yOf(p.ref_total), Size.line.thick + 1, Blitbuffer.COLOR_BLACK)
    end
    Common.rect(bb, cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    -- X labels: first day, today, finish day
    local ly = base + Size.line.thick + Size.padding.small
    local labels = {
        { 0, os.date("%d/%m", self.first_mid) },
        { self.today_idx, "today" },
    }
    if self.finish_idx then
        table.insert(labels, { self.finish_idx, os.date("%d/%m", self.first_mid + self.finish_idx * 86400 + 43200) })
    end
    local prev_end = -1
    for _, l in ipairs(labels) do
        local sw = textWidth(l[2], face)
        local lx = xOf(l[1]) + math.floor(day_w / 2) - math.floor(sw / 2)
        lx = math.max(cx0, math.min(lx, cx0 + cw - sw))
        if lx > prev_end + Size.padding.small then
            paintText(bb, l[2], face, lx, ly)
            prev_end = lx + sw
        end
    end
    paintNotes(bb, notes, x + self.pad, ly + th, self.width - 2 * self.pad)
end

-- ===== Hours: when you read this book, and how fast =====

local SessionHours = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionHours:init()
    Common.hoursInit(self, self.parent:sessionsWithCurrent())
end

-- The text under the hours chart

function SessionHours:getNotes()
    return Common.hoursNotes(self, self.parent.avg_wpm, {
        empty = "No reading saved in this book yet.",
        head = "You read this book the most at %d h: %s, %d%% of your time",
        muted = "One bar per hour of the day: its height is the time read at that hour (sessions split by the hours they cover), its tone the wpm (" .. Common.dk() .. " = faster). Hours with less than 5 minutes do not count for speed.",
    })
end

SessionHours.paintTo = Common.hoursPaint

-- ===== Fonts: speed, time and pages with each font =====

local SessionFonts = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionFonts:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    -- Pages of a session as the table counts them: ref_pages (ref_end - ref_start), on the reference total in use. Not
    -- last - first + 1: the page where a session stops is the one where the next starts, and it was counted twice
    local ref_total = self.parent.ref_total
    local function sessionPagesOf(s)
        if s.ref_pages then
            local scale = (s.ref_total and s.ref_total > 0 and ref_total) and ref_total / s.ref_total or 1
            return s.ref_pages * scale
        end
        return math.max(0, (s.last_page or 0) - (s.first_page or 0))
    end
    self.rows, self.max_wpm = Common.byFont(self.parent:sessionsWithCurrent(), sessionPagesOf)
    self.row_h = math.floor(self.text_h * 2.6)
end

-- The text under the fonts
function SessionFonts:getNotes()
    local rows = self.rows
    local named = {}
    local total = 0
    for _, acc in ipairs(rows) do
        total = total + acc.secs
        if acc.name ~= "—" then table.insert(named, acc) end
    end
    if #named == 0 then
        return { { "muted", "The sessions of this book have no font saved." } }
    end
    local notes = {}
    local most = named[1]
    for _, acc in ipairs(named) do if acc.secs > most.secs then most = acc end end
    if #named == 1 then
        table.insert(notes, { "head", string.format("All this book in %s: %s at %d wpm", most.name,
            shortDuration(most.secs), most.wpm) })
        table.insert(notes, { "line", "With one font there is nothing to compare. Read some sessions in another font to see if it changes your speed." })
    else
        table.insert(notes, { "head", string.format("Mostly in %s: %s, %d%% of your time, at %d wpm", most.name,
            shortDuration(most.secs), math.floor(most.secs / math.max(1, total) * 100 + 0.5), most.wpm) })
        local fast, slow = named[1], named[#named] -- rows are sorted by wpm
        if fast.wpm > 0 and slow.wpm > 0 and fast ~= slow then
            local d = (fast.wpm - slow.wpm) / fast.wpm * 100
            table.insert(notes, { "line", string.format("Fastest: %s at %d wpm · slowest: %s at %d wpm (%s).",
                fast.name, fast.wpm, slow.name, slow.wpm,
                d < 2 and "practically the same" or string.format("%d%% slower", math.floor(d + 0.5))) })
        end
        local short = {}
        for _, acc in ipairs(named) do
            if acc.secs < 1200 then table.insert(short, acc.name) end
        end
        if #short > 0 then
            table.insert(notes, { "line", string.format("Less than 20 minutes in %s: too little to say much.",
                table.concat(short, ", ")) })
        end
        table.insert(notes, { "line", "These are raw speeds: a font used only at the start or the end of the book, or in a few sessions, can look faster or slower than it is." })
        table.insert(notes, { "line", "For a fair comparison (each font at the same place in the book, with its ±): long press on the reading history table, then two fingers to Font." })
    end
    table.insert(notes, { "muted", "One row per font, the fastest first: the bar is its wpm (the fastest font = full width); under it, the time, pages and sessions read in it and their average legibility." })
    return notes
end

function SessionFonts:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local W = self.width - 2 * self.pad
    local notes = buildNotes(self:getNotes(), W)
    local name_w = math.floor(W * 0.32)
    local num_w = textWidth("000 wpm", face)
    local bar_w = W - name_w - num_w - 2 * Size.padding.default
    local bar_h = math.floor(th * 0.7)
    local max_rows = math.max(1, math.floor((self.height - th - notes.h) / self.row_h))
    for i = 1, math.min(#self.rows, max_rows) do
        local acc = self.rows[i]
        local ry = y + Size.padding.small + (i - 1) * self.row_h
        local cx = x + self.pad
        paintText(bb, acc.name, face, cx, ry, name_w - Size.padding.small)
        cx = cx + name_w
        local ww = math.floor(acc.wpm * bar_w / self.max_wpm)
        local by = ry + math.floor((th - bar_h) / 2)
        bb:paintBorder(cx, by, bar_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
        if ww > 0 then
            Common.rect(bb, cx, by, ww, bar_h, i == 1 and Common.ink("black") or Common.ink("dark"))
        end
        cx = cx + bar_w + Size.padding.default
        paintText(bb, string.format("%d wpm", acc.wpm), face, cx, ry)
        -- Second line: time, pages, sessions, legibility
        local details = string.format("%s · %d pages · %d %s", shortDuration(acc.secs), math.floor(acc.pages + 0.5),
            acc.sessions, acc.sessions == 1 and "session" or "sessions")
        if acc.leg_n > 0 then
            details = details .. string.format(" · legibility %d", math.floor(acc.leg_sum / acc.leg_n + 0.5))
        end
        paintText(bb, details, self.small_face, x + self.pad + name_w, ry + th + Size.padding.small, bar_w + num_w)
        if i < math.min(#self.rows, max_rows) then
            Common.rect(bb, x + self.pad, ry + self.row_h - Size.padding.small, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    local shown = math.min(#self.rows, max_rows)
    paintNotes(bb, notes, x + self.pad, y + Size.padding.small + shown * self.row_h, W)
end

-- ===== Predicted speed (for what has not been read yet) =====
-- In this order: the speed in this book (20 minutes saved or more); else in the other books of similar complexity
-- (score within SPREAD, from calibre.lua or book_complexity.lua, 20 minutes or more); else in all the other books.
-- The session in progress is not used: a few pages say little.
local Predict = { SPREAD = 10, MIN_SECS = 1200 }

-- Complexity score and words of a book file, nil when unknown
function Predict.bookInfo(file)
    local function load(global, name)
        local t = rawget(_G, global)
        if type(t) == "table" and next(t) ~= nil then return t end
        if Predict[name] == nil then
            local ok, data = pcall(dofile, DataStorage:getSettingsDir() .. "/" .. name .. ".lua")
            Predict[name] = ok and type(data) == "table" and data or false
        end
        return Predict[name] or {}
    end
    local name = file:match("([^/]+)$") or file
    local row = load("calibre_data", "calibre")[name]
    local entry = load("book_complexity", "book_complexity")[name]
    if type(row) ~= "table" then row = {} end
    if type(entry) ~= "table" then entry = {} end
    local words = tonumber(row.words) or 0
    if words <= 0 then words = tonumber(entry.words_calc) or 0 end
    return tonumber(row.complexity_score) or tonumber(entry.score), words > 0 and words or nil
end

-- { wpm, source, words (of this book, may be nil) }, or nil
function Predict.compute(map)
    local DocSettings = require("docsettings")
    local function md5Of(file)
        local ok, md5 = pcall(function() return DocSettings:open(file):readSetting("partial_md5_checksum") end)
        return ok and md5 or nil
    end
    local history = require("readhistory").hist or {}
    local file = map.ui.document and map.ui.document.file
    if not file and map.data.md5 then -- opened from the library: find the file of the book
        for _, item in ipairs(history) do
            if item.file and md5Of(item.file) == map.data.md5 then file = item.file break end
        end
    end
    local score, words
    if file then score, words = Predict.bookInfo(file) end

    if map.total_read_secs >= Predict.MIN_SECS and map.total_words > 0 then
        return { wpm = map.total_words * 60 / map.total_read_secs, source = "this book", words = words }
    end

    -- words and reading time of every other book, by MD5
    local books = {}
    local conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
    local ok, err = pcall(function()
        local stmt = conn:prepare([[
            SELECT b.md5, SUM(w.words), SUM(w.read_secs)
            FROM wpm_stat_data w JOIN book b ON b.id = w.id_book
            WHERE w.words > 0 AND w.read_secs > 0 AND w.id_book <> ?
            GROUP BY b.md5;
        ]])
        local res, nb = stmt:reset():bind(map.ui.statistics and map.ui.statistics.id_curr_book or -1):resultset("i")
        stmt:close()
        for i = 1, res and nb or 0 do
            books[tostring(res[1][i])] = { words = tonumber(res[2][i]) or 0, secs = tonumber(res[3][i]) or 0 }
        end
    end)
    conn:close()
    if not ok then error(err, 0) end

    local function speed(list)
        local w, secs = 0, 0
        for _, b in pairs(list) do w, secs = w + b.words, secs + b.secs end
        if secs >= Predict.MIN_SECS then return w * 60 / secs end
    end
    if score then
        local similar = {}
        for _, item in ipairs(history) do
            if item.file and item.file ~= file then
                local other = Predict.bookInfo(item.file)
                -- the sidecar is only opened for the books that are close enough
                if other and math.abs(other - score) <= Predict.SPREAD then
                    local md5 = md5Of(item.file)
                    if md5 and md5 ~= map.data.md5 then similar[md5] = books[md5] end
                end
            end
        end
        local wpm = speed(similar)
        if wpm then return { wpm = wpm, source = "similar books", words = words } end
    end
    local wpm = speed(books)
    if wpm then return { wpm = wpm, source = "all books", words = words } end
end

-- The prediction of a map, worked out once
function Predict.of(map)
    if map.prediction == nil then
        local ok, result = pcall(Predict.compute, map)
        if not ok then logger.warn("SessionBookMap: no speed prediction:", result) end
        map.prediction = ok and result or false
    end
    return map.prediction or nil
end

-- ===== Chapters: the squares of the grid, one row per chapter, with its speed and time =====

-- The chapters as consecutive page ranges: { title, level, first, last, header }. Two levels at most (parts and
-- chapters): a part that is only its title page is a header with no squares
local function chapterSegments(toc, ref_total)
    local top
    for _, item in ipairs(toc) do
        if not top or item.depth < top then top = item.depth end
    end
    if not top then return {} end
    local list = {}
    for _, item in ipairs(toc) do
        local level = item.depth - top + 1
        if level <= 2 then
            table.insert(list, { title = item.title or "", level = level, first = item.page })
        end
    end
    -- Pages before the first chapter
    if list[1].first > 1 then table.insert(list, 1, { title = "Start", level = 1, first = 1 }) end
    for i, seg in ipairs(list) do
        local nxt = list[i + 1]
        seg.last = nxt and math.max(seg.first, nxt.first - 1) or ref_total
        seg.header = seg.level == 1 and nxt ~= nil and nxt.level == 2 and nxt.first - seg.first <= 1
    end
    return list
end

-- Sizes, from the normal one to the smallest (two fingers up / down): font of the rows, square and gap between
-- squares, space between rows, and whether pages and time are written under the title
local CHAPTER_ZOOMS = {
    { font = 14, cell = 11, gap = 2, pad = "default", details = true },
    { font = 13, cell = 9, gap = 2, pad = "small", details = false },
    { font = 10, cell = 7, gap = 1, pad = "small", details = false },
}
local _chapter_zoom = 1 -- the size in use, kept while KOReader runs

-- Height of a capital letter above the baseline: what the eye takes as the middle of a line of text. The line box
-- of a font is no good for that, every font splits it differently
local function capHeight(face)
    local ok, glyph = pcall(function() return require("ui/rendertext"):getGlyph(face, string.byte("H")) end)
    if ok and glyph and glyph.t and glyph.t > 0 then return glyph.t end
    return math.floor(TextWidget.getTextHeight("0", face) / 2)
end

-- Text with its baseline at y = baseline. align_right: x is where it ends
local function paintOnBaseline(bb, str, face, x, baseline, max_width, bold, align_right)
    local w = TextWidget:new{ text = str, face = face, bold = bold, padding = 0, max_width = max_width }
    if align_right then x = x - w:getWidth() end
    w:paintTo(bb, x, baseline - w:getBaseline())
    w:free()
end

local SessionChapters = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

-- Same tones and legend as the grid
SessionChapters.wpmValue = SessionGrid.wpmValue
SessionChapters.wpmColor = SessionGrid.wpmColor
SessionChapters.paintLegend = SessionGrid.paintLegend

function SessionChapters:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.pad = Size.padding.large
    self.face = Font:getFace("smallinfofont", 14)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.legend_h = self.text_h + 2 * Size.padding.default
    self.hits = {}
    self.segments = chapterSegments(p.toc, p.ref_total)
    -- Speed and time of each chapter: each session shared out by the pages it has in it
    for _, seg in ipairs(self.segments) do
        if not seg.header then
            local acc = newAcc()
            for _, s in ipairs(p.data.sessions) do
                local n = math.min(seg.last, s.last_page) - math.max(seg.first, s.first_page) + 1
                if n > 0 then accAdd(acc, s, n / (s.last_page - s.first_page + 1)) end
            end
            local read, now = 0, 0
            for page = seg.first, seg.last do
                if p.session_by_page[page] or p.current_pages[page] then read = read + 1 end
                if p.current_pages[page] then now = now + 1 end
            end
            -- the session in progress
            if now > 0 then
                local secs = p.session and p.session.duration or 0
                local wpm = p.session_wpm or 0
                accAdd(acc, { duration = secs, wpm = wpm,
                    words = wpm > 0 and wpm * secs / 60 or nil, read_secs = secs }, now / p.nb_current)
            end
            seg.wpm, seg.secs, seg.read = accWpm(acc), acc.secs, read
        end
    end
    self:layout()
end

-- Everything that depends on the size: columns, height of each row and the screens
function SessionChapters:layout()
    local p = self.parent
    local zoom = CHAPTER_ZOOMS[_chapter_zoom]
    self.details = zoom.details
    self.row_face = Font:getFace("smallinfofont", zoom.font)
    self.row_text_h = TextWidget.getTextHeight("0", self.row_face)
    self.row_pad = Size.padding[zoom.pad]
    self.cap_h = capHeight(self.row_face)
    self.small_cap_h = capHeight(self.small_face)
    -- Columns: title (pages and time under it, in the normal size) | squares | wpm
    local W = self.width - 2 * self.pad
    self.gap = Screen:scaleBySize(zoom.gap)
    self.cell = Screen:scaleBySize(zoom.cell)
    self.name_w = math.floor(W * 0.36)
    self.num_w = textWidth("≈000 wpm", self.row_face)
    self.strip_x = self.pad + self.name_w + Size.padding.default
    local strip_w = W - self.name_w - self.num_w - 2 * Size.padding.default
    self.cols = math.max(1, math.floor((strip_w + self.gap) / self.cell))
    local title_h = self.row_text_h + (self.details and self.small_h or 0)
    for _, seg in ipairs(self.segments) do
        if seg.header then
            seg.h = self.row_text_h + self.row_pad
        else
            local lines = math.ceil((seg.last - seg.first + 1) / self.cols)
            -- with 2 or more lines of squares, more room so they do not touch the separators
            seg.h = math.max(title_h, lines * self.cell) + self.row_pad * (lines > 1 and 2 or 1)
        end
    end
    local area_h = self.height - self.legend_h - 2 * Size.padding.small
    self.screens = { 1 }
    local used = 0
    for i, seg in ipairs(self.segments) do
        local need = seg.h
        -- a part title never stays alone at the bottom of a screen
        if seg.header and self.segments[i + 1] then need = need + self.segments[i + 1].h end
        if used > 0 and used + need > area_h then
            table.insert(self.screens, i)
            used = 0
        end
        used = used + seg.h
    end
    -- The last segment of each screen. The last screen is then filled from the end, repeating rows of the one
    -- before, so it is not left almost empty
    local n = #self.screens
    self.screen_ends = {}
    for i = 1, n do self.screen_ends[i] = (self.screens[i + 1] or (#self.segments + 1)) - 1 end
    if n > 1 then
        local k, h = self.screens[n], 0
        for i = k, #self.segments do h = h + self.segments[i].h end
        while k > 1 and h + self.segments[k - 1].h <= area_h do
            k = k - 1
            h = h + self.segments[k].h
        end
        self.screens[n] = k
    end
    -- Start on the screen that has the current position
    local screen = 1
    for i, first in ipairs(self.screens) do
        if self.segments[first] and self.segments[first].first <= p.cur_ref_page then screen = i end
    end
    -- (first_row, nb_rows and rows_per_screen: what paintLegend() reads to write "screen / screens")
    self.first_row, self.nb_rows, self.rows_per_screen = screen - 1, #self.screens, 1
end

function SessionChapters:hasScreens()
    return self.nb_rows > 1 -- nb_rows: here the number of screens
end

function SessionChapters:scrollScreen(dir)
    local new = self.first_row + dir
    if new >= self.nb_rows then new = 0 end -- past the last screen: back to the first one
    if new < 0 then return end
    self.first_row = new
end

-- dir 1: smaller, -1: bigger. Returns false when it is already the smallest / biggest
function SessionChapters:zoom(dir)
    local new = math.max(1, math.min(#CHAPTER_ZOOMS, _chapter_zoom + dir))
    if new == _chapter_zoom then return false end
    _chapter_zoom = new
    self:layout()
    return true
end

-- The page of the square at screen position (x, y), or nil
function SessionChapters:getPageAt(x, y)
    for _, hit in ipairs(self.hits) do
        if x >= hit.x and y >= hit.y and y < hit.y + hit.h then
            local col, line = math.floor((x - hit.x) / self.cell), math.floor((y - hit.y) / self.cell)
            if col < self.cols then
                local page = hit.first + line * self.cols + col
                if page <= hit.last then return page end
            end
        end
    end
end

function SessionChapters:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local left, W = x + self.pad, self.width - 2 * self.pad
    self.hits = {}
    if #self.segments == 0 then
        paintText(bb, "No chapters saved for this book.", self.face, left, y + self.text_h, W)
        return
    end
    local s = self.cell - self.gap
    local border = Size.border.thin
    local stripe = math.max(1, math.floor(self.cell / 5))
    local ry = y + Size.padding.small
    local first = self.screens[self.first_row + 1]
    local last = self.screen_ends[self.first_row + 1] or 0
    local half_pad = math.floor(self.row_pad / 2)
    local guess = Predict.of(p)
    for i = first, last do
        local seg = self.segments[i]
        -- The room of the row: between the separator above it and the one below
        local top, room = ry - half_pad, seg.h - 1
        -- baseline of a line of text centred in it
        local mid_baseline = top + math.floor((room + self.cap_h) / 2)
        local indent = seg.level == 2 and Screen:scaleBySize(8) or 0
        local here = p.cur_ref_page >= seg.first and p.cur_ref_page <= seg.last
        if seg.header then
            paintOnBaseline(bb, seg.title, self.row_face, left, mid_baseline, W, true)
        else
            local total = seg.last - seg.first + 1
            -- predicted time of a chapter not read yet (the predicted speed is only in the header)
            local estimate
            if seg.read == 0 and guess and guess.words then
                estimate = "≈" .. shortDuration(guess.words * total / p.ref_total / guess.wpm * 60)
            end
            -- Title, with pages and time under it: both lines centred as one block
            local title_baseline = mid_baseline
            if self.details then
                title_baseline = top + math.floor((room - self.cap_h - self.small_h) / 2) + self.cap_h
            end
            paintOnBaseline(bb, seg.title, self.row_face, left + indent, title_baseline, self.name_w - indent, here)
            if self.details then
                local unread = string.format("%d pages", total)
                if estimate then unread = unread .. " · " .. estimate end
                local details = seg.read == 0 and unread
                    or string.format("%d/%d pages · %s", seg.read, total, shortDuration(seg.secs))
                paintOnBaseline(bb, details, self.small_face, left + indent, title_baseline + self.small_h,
                                self.name_w - indent)
            end
            -- One square per page, all the lines of squares centred in the row
            local lines = math.ceil(total / self.cols)
            local sx, sy = x + self.strip_x, top + math.floor((room - (lines * self.cell - self.gap)) / 2)
            table.insert(self.hits, { x = sx, y = sy, h = lines * self.cell, first = seg.first, last = seg.last })
            for page = seg.first, seg.last do
                local k = page - seg.first
                local cx = sx + (k % self.cols) * self.cell
                local cy = sy + math.floor(k / self.cols) * self.cell
                local info = p.session_by_page[page]
                if info then
                    Common.rect(bb, cx, cy, s, s, self:wpmColor(info.wpm))
                else
                    bb:paintBorder(cx, cy, s, s, border, Blitbuffer.COLOR_GRAY)
                end
                if p.current_pages[page] then
                    bb:hatchRect(cx, cy, s, s, stripe, Blitbuffer.COLOR_BLACK)
                end
                if page == p.cur_ref_page then
                    -- Current position: a thick frame around the square
                    local fw = math.max(2, self.gap)
                    bb:paintBorder(cx - fw, cy - fw, s + 2 * fw, s + 2 * fw, fw, Blitbuffer.COLOR_BLACK)
                end
            end
            local num = seg.wpm > 0 and string.format("%d wpm", seg.wpm)
                -- small rows have no second line: the time goes here
                or (not self.details and estimate) or "–"
            paintOnBaseline(bb, num, self.row_face, x + self.width - self.pad, mid_baseline, nil, false, true)
        end
        ry = ry + seg.h
        if i < last and not seg.header then
            Common.rect(bb, left, ry - half_pad - 1, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    self:paintLegend(bb, x, y)
end

-- ===== Typography: speed against the x-height, the font, the line length... =====
-- One variable at a time (TYPO_VARS). A number (x-height, characters per line, line spacing, legibility):
--   a dot per session (x = the value, y = speed, size = time read, shade = where in the book: light at the
--   start, black at the end), the sessions grouped by value, and a weighted fit
--     wpm = a + b * value + c * position in the book
--   so the effect of the variable is told apart from the speed changing along the book (both often move
--   together: a setting is changed at some point and kept).
-- The font (a name, not a number): one row per font, with its wpm put at the average place in the book
--   (wpm of the font - c * (its average place - the average place of all), c = the change of speed along the
--   book within each font), and its ± (1 standard error).
-- Each session weighs its reading time.

local TYPO_VARS = {
    { key = "xh_mm", title = "x-height", unit = "mm", label = "%.2f mm", bin = 0.001,
      effect = "x-height: %+.0f ± %.0f wpm per mm", scale = 1 },
    { key = "cpl", title = "Characters per line", unit = "cpl", label = "%.0f cpl", bin = 2,
      effect = "line length: %+.0f ± %.0f wpm per 10 characters", scale = 10 },
    { key = "lf", title = "Line spacing", unit = "", label = "%.2f", bin = 0.02,
      effect = "line spacing: %+.0f ± %.0f wpm per 0.1", scale = 0.1 },
    { key = "legibility", title = "Legibility", unit = "", label = "%.0f", bin = 2,
      effect = "legibility: %+.0f ± %.0f wpm per 10 points", scale = 10 },
    { key = "font_name", title = "Font", categorical = true },
}

-- Solves the 3x3 system A x = v (Gauss with pivoting). Returns nil when it is singular
local function solve3(A, v)
    local M = {}
    for i = 1, 3 do M[i] = { A[i][1], A[i][2], A[i][3], v[i] } end
    for c = 1, 3 do
        local p = c
        for r = c + 1, 3 do
            if math.abs(M[r][c]) > math.abs(M[p][c]) then p = r end
        end
        if math.abs(M[p][c]) < 1e-12 then return nil end
        M[c], M[p] = M[p], M[c]
        for r = 1, 3 do
            if r ~= c then
                local f = M[r][c] / M[c][c]
                for k = c, 4 do M[r][k] = M[r][k] - f * M[c][k] end
            end
        end
    end
    return { M[1][4] / M[1][1], M[2][4] / M[2][2], M[3][4] / M[3][3] }
end

local function inverse3(A)
    local cols = {}
    for j = 1, 3 do
        local e = { 0, 0, 0 }
        e[j] = 1
        cols[j] = solve3(A, e)
        if not cols[j] then return nil end
    end
    return { { cols[1][1], cols[2][1], cols[3][1] },
             { cols[1][2], cols[2][2], cols[3][2] },
             { cols[1][3], cols[2][3], cols[3][3] } }
end

-- A round step for about n ticks between lo and hi (1, 2 or 5 times a power of 10)
local function niceStep(lo, hi, n)
    local raw = (hi - lo) / n
    if raw <= 0 then return 1 end
    local mag = 10 ^ math.floor((math.log(raw) / math.log(10)))
    for _, m in ipairs({ 1, 2, 5, 10 }) do
        if raw <= m * mag then return m * mag end
    end
    return 10 * mag
end

local function tickLabel(v, step)
    if step >= 1 then return string.format("%.0f", v) end
    local decimals = math.max(0, math.ceil(-(math.log(step) / math.log(10)) - 1e-9))
    return string.format("%." .. decimals .. "f", v)
end

-- "+40 ± 52": the effect, and whether it is told apart from 0 (beyond 2 standard errors)
local function isClear(e)
    return e[2] > 0 and math.abs(e[1]) > 2 * e[2]
end

local SessionTypo = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
    var = nil, -- an entry of TYPO_VARS
}

function SessionTypo:init()
    local p, var = self.parent, self.var
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    self.pad = Size.padding.large

    -- The sessions with a value and a speed
    local pts = {}
    local total = math.max(1, p.ref_total or 1)
    for _, s in ipairs(p.data.sessions) do
        local wpm, w
        if s.words and s.read_secs and s.read_secs > 0 then
            wpm, w = s.words * 60 / s.read_secs, s.read_secs
        elseif s.wpm and s.wpm > 0 then
            wpm, w = s.wpm, s.duration
        end
        local v = s[var.key]
        if var.categorical then
            if v == nil or v == "" then v = nil else v = tostring(v) end
        else
            v = tonumber(v)
            if v and v <= 0 then v = nil end
        end
        if v and wpm and wpm > 0 and w and w > 0 then
            table.insert(pts, {
                v = v,
                wpm = wpm,
                w = w,
                pos = 100 * ((s.first_page or 1) - 1) / total, -- % of the book where it started
                s = s,
            })
        end
    end
    self.pts = pts
    self.n = #pts

    -- Groups: one per value (numbers put in bins of var.bin)
    local by_key, groups = {}, {}
    for _, pt in ipairs(pts) do
        local key, gv
        if var.categorical then
            key, gv = pt.v, pt.v
        else
            gv = math.floor(pt.v / var.bin + 0.5) * var.bin
            key = string.format("%.6f", gv)
        end
        local g = by_key[key]
        if not g then
            g = newAcc()
            g.v = gv
            g.pos_w, g.wpm_w, g.weight = 0, 0, 0
            g.pts = {}
            by_key[key] = g
            table.insert(groups, g)
        end
        accAdd(g, pt.s)
        g.sessions = g.sessions + 1
        g.pos_w = g.pos_w + pt.pos * pt.w
        g.wpm_w = g.wpm_w + pt.wpm * pt.w
        g.weight = g.weight + pt.w
        table.insert(g.pts, pt)
    end
    for _, g in ipairs(groups) do
        g.wpm = accWpm(g)
        g.pos = g.pos_w / g.weight
        g.mean = g.wpm_w / g.weight -- weighted mean of the session speeds (for the font fit)
    end
    if var.categorical then
        self:fitCategories(groups)
        table.sort(groups, function(a, b) return (a.adj or a.wpm) > (b.adj or b.wpm) end)
    else
        table.sort(groups, function(a, b) return a.v < b.v end)
        self.min_v, self.max_v, self.max_wpm = math.huge, -math.huge, 1
        for _, pt in ipairs(pts) do
            self.min_v = math.min(self.min_v, pt.v)
            self.max_v = math.max(self.max_v, pt.v)
            self.max_wpm = math.max(self.max_wpm, pt.wpm)
        end
        self:fit()
    end
    self.groups = groups
end

-- Weighted least squares of wpm on the value and the position. The weights are scaled to add up to the number
-- of sessions, so the standard errors are those of n sessions (not of the seconds read)
function SessionTypo:fit()
    local pts = self.pts
    local n = #pts
    if n < 4 then return end
    local values = {}
    for _, pt in ipairs(pts) do values[string.format("%.6f", pt.v)] = true end
    local nb_values = 0
    for _ in pairs(values) do nb_values = nb_values + 1 end
    if nb_values < 2 then return end
    local sw = 0
    for _, pt in ipairs(pts) do sw = sw + pt.w end
    local XtX = { { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }
    local Xty = { 0, 0, 0 }
    for _, pt in ipairs(pts) do
        local w = pt.w * n / sw
        local row = { 1, pt.v, pt.pos }
        for i = 1, 3 do
            Xty[i] = Xty[i] + w * row[i] * pt.wpm
            for j = 1, 3 do XtX[i][j] = XtX[i][j] + w * row[i] * row[j] end
        end
    end
    local beta = solve3(XtX, Xty)
    local inv = beta and inverse3(XtX)
    if not inv then return end
    local rss = 0
    for _, pt in ipairs(pts) do
        local w = pt.w * n / sw
        local r = pt.wpm - (beta[1] + beta[2] * pt.v + beta[3] * pt.pos)
        rss = rss + w * r * r
    end
    local s2 = rss / (n - 3)
    local scale = self.var.scale or 1
    self.fit_v = { beta[2] * scale, math.sqrt(math.max(0, s2 * inv[2][2])) * scale }
    self.fit_pos = { beta[3], math.sqrt(math.max(0, s2 * inv[3][3])) }
end

-- Fonts: the change of speed along the book within each font (c), then each font put at the average place
function SessionTypo:fitCategories(groups)
    local n = #self.pts
    if n < 3 then return end
    local sw, pos_all = 0, 0
    for _, pt in ipairs(self.pts) do
        sw = sw + pt.w
        pos_all = pos_all + pt.pos * pt.w
    end
    pos_all = pos_all / sw
    local sxy, sxx = 0, 0
    for _, g in ipairs(groups) do
        for _, pt in ipairs(g.pts) do
            local w = pt.w * n / sw
            sxy = sxy + w * (pt.pos - g.pos) * (pt.wpm - g.mean)
            sxx = sxx + w * (pt.pos - g.pos) ^ 2
        end
    end
    local c = sxx > 0 and sxy / sxx or 0
    local rss = 0
    for _, g in ipairs(groups) do
        for _, pt in ipairs(g.pts) do
            local w = pt.w * n / sw
            local r = pt.wpm - g.mean - c * (pt.pos - g.pos)
            rss = rss + w * r * r
        end
    end
    local dof = n - #groups - (sxx > 0 and 1 or 0)
    local s2 = dof > 0 and rss / dof or nil
    for _, g in ipairs(groups) do
        g.adj = g.mean - c * (g.pos - pos_all)
        local wn = g.weight * n / sw
        if s2 and wn > 0 then
            -- the uncertainty of the mean of the font and of moving it along the book
            local var_adj = s2 / wn + (sxx > 0 and (g.pos - pos_all) ^ 2 * s2 / sxx or 0)
            g.adj_se = math.sqrt(var_adj)
        end
    end
    if sxx > 0 and s2 then
        self.fit_pos = { c, math.sqrt(s2 / sxx) }
    end
    self.pos_all = pos_all
end

-- Weighted correlation of the value and the place in the book (do they move together?)
function SessionTypo:valuePlaceCorrelation()
    local sw, sv, sp = 0, 0, 0
    for _, pt in ipairs(self.pts) do sw = sw + pt.w; sv = sv + pt.v * pt.w; sp = sp + pt.pos * pt.w end
    if sw <= 0 then return nil end
    local mv, mp = sv / sw, sp / sw
    local cvv, cpp, cvp = 0, 0, 0
    for _, pt in ipairs(self.pts) do
        cvv = cvv + pt.w * (pt.v - mv) ^ 2
        cpp = cpp + pt.w * (pt.pos - mp) ^ 2
        cvp = cvp + pt.w * (pt.v - mv) * (pt.pos - mp)
    end
    if cvv <= 0 or cpp <= 0 then return nil end
    return cvp / math.sqrt(cvv * cpp)
end

local function placeNote(fit_pos)
    if not fit_pos then return nil end
    if isClear(fit_pos) then
        return string.format("Along the book you get %s: %+.1f ± %.1f wpm for every 1%% read. That is taken out of the comparison, so a setting used later in the book is not credited with it.",
            fit_pos[1] > 0 and "faster" or "slower", fit_pos[1], fit_pos[2])
    end
    return string.format("Your speed does not change clearly along the book (%+.1f ± %.1f wpm per 1%%), so the place in the book hardly bends the comparison.",
        fit_pos[1], fit_pos[2])
end

-- The text under a number (x-height, line length...)
function SessionTypo:getNotes()
    local var = self.var
    local notes = {}
    local secs = 0
    for _, pt in ipairs(self.pts) do secs = secs + (pt.s.duration or 0) end
    if not self.fit_v then
        table.insert(notes, { "head", "Not enough to tell its effect yet" })
        table.insert(notes, { "line", string.format("It needs 4 or more sessions with 2 or more different values; this book has %d %s and %d %s.",
            self.n, self.n == 1 and "session" or "sessions", #self.groups, #self.groups == 1 and "value" or "values") })
    else
        local e = self.fit_v
        local name = var.title:lower()
        if isClear(e) then
            table.insert(notes, { "head", string.format("More %s, %s: " .. var.effect:gsub("^[^:]*: ", ""),
                name, e[1] > 0 and "faster" or "slower", e[1], e[2]) })
        else
            table.insert(notes, { "head", string.format("No clear effect of the %s on your speed (" ..
                var.effect:gsub("^[^:]*: ", "") .. ")", name, e[1], e[2]) })
        end
        -- What it means between the smallest and the biggest value you used
        local span = self.max_v - self.min_v
        if span > 0 then
            local d, dse = e[1] / (var.scale or 1) * span, e[2] / (var.scale or 1) * span
            if math.abs(d) < 0.5 then d = 0 end
            table.insert(notes, { "line", string.format("From the lowest (%s) to the highest (%s) you used, that would be %+.0f ± %.0f wpm%s.",
                string.format(var.label, self.min_v), string.format(var.label, self.max_v), d, dse,
                isClear(e) and "" or ", which could be nothing") })
        end
        local pl = placeNote(self.fit_pos)
        if pl then table.insert(notes, { "line", pl }) end
        -- Do the value and the place in the book move together?
        local r = self:valuePlaceCorrelation()
        if r and math.abs(r) >= 0.5 then
            table.insert(notes, { "line", string.format("Careful: you changed it as the book went on (correlation %.2f with the place in the book), so the two are hard to tell apart and the ± is wide. The raw rows above mostly show the book, not the %s.",
                r, name) })
        elseif r and math.abs(r) >= 0.3 then
            table.insert(notes, { "line", string.format("The values are partly tied to the place in the book (correlation %.2f): the fit takes it out, at the cost of a wider ±.", r) })
        elseif r then
            table.insert(notes, { "line", string.format("The values are spread over the book (correlation %.2f with the place in it), so the comparison is a fair one.", r) })
        end
        if not isClear(e) then
            table.insert(notes, { "line", "To find out: change only this, alternating two values session by session, with sessions of 10 minutes or more." ..
                ((var.key == "xh_mm" or var.key == "cpl") and " The font size moves the x-height and the line length together: to change only the line length, change the margins." or "") })
        end
        table.insert(notes, { "line", string.format("%d sessions, %s, %d %s. Each one weighs its reading time; ± is 1 standard error, and an effect is clear beyond 2 of them.",
            self.n, shortDuration(secs), #self.groups, #self.groups == 1 and "value" or "values") })
    end
    table.insert(notes, { "muted", "Dots: one per session (bigger = longer; " .. (Common.dk() == "dark" and "light" or "dark") .. " = early in the book, " .. (Common.dk() == "dark" and "black" or "white") .. " = late). Black line: the wpm of each value. @ = average place in the book of its sessions." })
    return notes
end

-- The text under the fonts
function SessionTypo:getCategoryNotes()
    local notes = {}
    local groups = self.groups
    local secs = 0
    for _, pt in ipairs(self.pts) do secs = secs + (pt.s.duration or 0) end
    local a, b = groups[1], groups[2] -- sorted by wpm at the average place
    if not b then
        table.insert(notes, { "head", string.format("All in %s: nothing to compare", a.v) })
        table.insert(notes, { "line", "Read some sessions in another font, ideally alternating the two, to see if it changes your speed." })
    elseif a.adj and b.adj and a.adj_se and b.adj_se then
        local diff = a.adj - b.adj
        local se = math.sqrt(a.adj_se ^ 2 + b.adj_se ^ 2)
        if diff > 2 * se then
            table.insert(notes, { "head", string.format("%s is faster than %s: %+.0f ± %.0f wpm at the same place in the book",
                a.v, b.v, diff, se) })
        else
            table.insert(notes, { "head", string.format("No clear difference between %s and %s (%+.0f ± %.0f wpm)",
                a.v, b.v, diff, se) })
        end
    else
        table.insert(notes, { "head", "Not enough sessions to compare the fonts yet" })
    end
    -- The biggest change from the raw speed to the speed at the average place
    local moved
    for _, g in ipairs(groups) do
        if g.adj and (not moved or math.abs(g.adj - g.mean) > math.abs(moved.adj - moved.mean)) then moved = g end
    end
    if moved and math.abs(moved.adj - moved.mean) >= 5 and self.pos_all then
        table.insert(notes, { "line", string.format("%s was read %s in the book (@%d%%, the average is @%d%%): its raw %d wpm becomes %d wpm at the same place as the others.",
            moved.v, moved.pos < self.pos_all and "earlier" or "later", math.floor(moved.pos + 0.5),
            math.floor(self.pos_all + 0.5), math.floor(moved.mean + 0.5), math.floor(moved.adj + 0.5)) })
    end
    local pl = placeNote(self.fit_pos)
    if pl then table.insert(notes, { "line", pl }) end
    local short = {}
    for _, g in ipairs(groups) do if g.secs < 1200 then table.insert(short, g.v) end end
    if #short > 0 then
        table.insert(notes, { "line", string.format("Less than 20 minutes in %s: its ± is wide, too little to say much.",
            table.concat(short, ", ")) })
    end
    table.insert(notes, { "line", string.format("%d sessions, %s, %d %s. Each one weighs its reading time; ± is 1 standard error. Two fonts differ when their ± lines do not overlap.",
        self.n, shortDuration(secs), #groups, #groups == 1 and "font" or "fonts") })
    table.insert(notes, { "muted", "Bar: the wpm of the font at the average place in the book, with its ± as a thin line. Under it: time, sessions, the speed it was really read at, and @ = the average place of its sessions." })
    return notes
end

function SessionTypo:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local W = self.width - 2 * self.pad
    local left = x + self.pad
    if #self.pts == 0 then
        paintText(bb, string.format("No session of this book has its %s saved.", self.var.title:lower()),
                  self.small_face, left, y + self.text_h, W)
        return
    end
    if self.var.categorical then
        return self:paintCategories(bb, x, y)
    end
    local var = self.var
    local face, small, th, sh = self.face, self.small_face, self.text_h, self.small_h

    local notes = buildNotes(self:getNotes(), W)
    -- Space: the plot on top, the groups and the notes under it
    local nb_groups = #self.groups
    local row_h = th + Size.padding.small
    local below_h = row_h * nb_groups + notes.h + Size.padding.default
    local plot_h = math.max(math.floor(self.height * 0.35), self.height - below_h - Size.padding.default)
    plot_h = math.min(plot_h, math.floor(self.height * 0.55))

    -- ===== Plot =====
    local axis_w = textWidth("000", small) + Size.padding.small
    local px, py = left + axis_w, y + Size.padding.default
    local pw, ph = W - axis_w, plot_h - sh - 2 * Size.padding.small
    local x_lo, x_hi = self.min_v, self.max_v
    local min_span = var.bin * 20
    if x_hi - x_lo < min_span then
        local mid = (x_lo + x_hi) / 2
        x_lo, x_hi = mid - min_span / 2, mid + min_span / 2
    end
    local margin = (x_hi - x_lo) * 0.06
    x_lo, x_hi = x_lo - margin, x_hi + margin
    local y_hi = math.ceil(self.max_wpm * 1.08 / 50) * 50
    local function sx(v) return px + math.floor((v - x_lo) / (x_hi - x_lo) * pw) end
    local function sy(v) return py + ph - math.floor(v / y_hi * ph) end

    -- Grid and axis labels
    local step = y_hi > 300 and 100 or 50
    for v = 0, y_hi, step do
        local gy = sy(v)
        Common.rect(bb, px, gy, pw, 1, v == 0 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY)
        local label = tostring(v)
        paintText(bb, label, small, px - Size.padding.small - textWidth(label, small), gy - math.floor(sh / 2))
    end
    local xstep = niceStep(x_lo, x_hi, 6)
    local t = math.ceil(x_lo / xstep) * xstep
    local unit_w = var.unit ~= "" and textWidth(var.unit, small) + Size.padding.default or 0
    while t <= x_hi + 1e-9 do
        local gx = sx(t)
        Common.rect(bb, gx, py, 1, ph, Blitbuffer.COLOR_LIGHT_GRAY)
        local label = tickLabel(t, xstep)
        local lw = textWidth(label, small)
        if gx + math.floor(lw / 2) < px + pw - unit_w then
            paintText(bb, label, small, gx - math.floor(lw / 2), py + ph + Size.padding.small)
        end
        t = t + xstep
    end
    if var.unit ~= "" then
        paintText(bb, var.unit, small, px + pw - textWidth(var.unit, small), py + ph + Size.padding.small)
    end

    -- Dots: the longest sessions are the biggest; light gray at the start of the book, black at the end
    local max_w = 1
    for _, pt in ipairs(self.pts) do max_w = math.max(max_w, pt.w) end
    local min_r, max_r = Screen:scaleBySize(2), Screen:scaleBySize(7)
    local shades = { Common.ink("light"), Common.ink("gray"), Common.ink("dark"), Common.ink("black") }
    -- The short sessions on top, so a long one does not hide them
    local order = {}
    for i, pt in ipairs(self.pts) do order[i] = pt end
    table.sort(order, function(a, b) return a.w > b.w end)
    for _, pt in ipairs(order) do
        local r = math.floor(min_r + (max_r - min_r) * math.sqrt(pt.w / max_w))
        local shade = shades[math.min(#shades, math.floor(pt.pos / 100 * #shades) + 1)]
        local cx, cy = sx(pt.v), sy(math.min(pt.wpm, y_hi))
        Common.rect(bb, cx - r, cy - r, 2 * r + 1, 2 * r + 1, shade)
        bb:paintBorder(cx - r, cy - r, 2 * r + 1, 2 * r + 1, 1, Blitbuffer.COLOR_BLACK)
    end
    -- The speed of each group: a short black line across its dots
    local tick = Screen:scaleBySize(10)
    for _, g in ipairs(self.groups) do
        if g.wpm > 0 then
            Common.rect(bb, sx(g.v) - tick, sy(math.min(g.wpm, y_hi)) - 1, 2 * tick + 1, 3, Blitbuffer.COLOR_BLACK)
        end
    end

    -- ===== Groups =====
    local ty = y + plot_h + Size.padding.default
    local max_label = ""
    for _, g in ipairs(self.groups) do
        local l = string.format(var.label, g.v)
        if #l > #max_label then max_label = l end
    end
    local c1 = textWidth(max_label, face) + Size.padding.default
    local c2 = textWidth("00 ses", face) + Size.padding.default
    local c3 = textWidth("00h00", face) + Size.padding.default
    local c5 = textWidth("000 wpm", face)
    local c6 = textWidth("@100%", small) + Size.padding.default
    local bar_w = W - c1 - c2 - c3 - c5 - c6 - Size.padding.default
    local max_g = 1
    for _, g in ipairs(self.groups) do max_g = math.max(max_g, g.wpm) end
    local bar_h = math.floor(th * 0.6)
    -- Room for the rows: what is left over the note and the fit lines
    local rows_bottom = y + self.height - notes.h
    local shown = 0
    for _, g in ipairs(self.groups) do
        if ty + row_h > rows_bottom then
            paintText(bb, string.format("+ %d more", nb_groups - shown), small, left, ty, W)
            ty = ty + row_h
            break
        end
        shown = shown + 1
        local cx = left
        paintText(bb, string.format(var.label, g.v), face, cx, ty)
        cx = cx + c1
        paintText(bb, string.format("%d ses", g.sessions), face, cx, ty)
        cx = cx + c2
        paintText(bb, shortDuration(g.secs), face, cx, ty)
        cx = cx + c3
        if bar_w > 0 then
            local by = ty + math.floor((th - bar_h) / 2)
            bb:paintBorder(cx, by, bar_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
            local ww = math.floor(g.wpm * bar_w / max_g)
            if ww > 0 then Common.rect(bb, cx, by, ww, bar_h, Common.ink("dark")) end
            cx = cx + bar_w + Size.padding.default
        end
        paintText(bb, string.format("%d wpm", g.wpm), face, cx, ty)
        cx = cx + c5 + Size.padding.default
        paintText(bb, string.format("@%d%%", math.floor(g.pos + 0.5)), small, cx, ty + th - sh)
        ty = ty + row_h
    end
    paintNotes(bb, notes, left, ty, W)
end

-- Fonts: one row per font (two lines), the fastest at the average place in the book first
function SessionTypo:paintCategories(bb, x, y)
    local face, small, th, sh = self.face, self.small_face, self.text_h, self.small_h
    local W = self.width - 2 * self.pad
    local left = x + self.pad
    local name_w = math.floor(W * 0.32)
    local num_w = textWidth("000 ± 00 wpm", face)
    local bar_w = W - name_w - num_w - 2 * Size.padding.default
    local bar_h = math.floor(th * 0.7)
    local row_h = math.floor(th * 2.6)
    local max_wpm = 1
    for _, g in ipairs(self.groups) do max_wpm = math.max(max_wpm, (g.adj or g.wpm) + (g.adj_se or 0)) end
    local notes = buildNotes(self:getCategoryNotes(), W)
    local rows_bottom = y + self.height - notes.h
    local ty = y + Size.padding.small
    local shown = 0
    for i, g in ipairs(self.groups) do
        if ty + row_h > rows_bottom then
            paintText(bb, string.format("+ %d more", #self.groups - shown), small, left, ty, W)
            ty = ty + sh + Size.padding.default
            break
        end
        shown = shown + 1
        local value = g.adj or g.wpm
        local cx = left
        paintText(bb, g.v, face, cx, ty, name_w - Size.padding.small)
        cx = cx + name_w
        local by = ty + math.floor((th - bar_h) / 2)
        bb:paintBorder(cx, by, bar_w, bar_h, Size.border.thin, Blitbuffer.COLOR_GRAY)
        local ww = math.floor(math.max(0, value) * bar_w / max_wpm)
        if ww > 0 then
            Common.rect(bb, cx, by, ww, bar_h, i == 1 and Common.ink("black") or Common.ink("dark"))
        end
        if g.adj_se then
            -- the ± as a thin line across the end of the bar
            local x1 = cx + math.floor(math.max(0, value - g.adj_se) * bar_w / max_wpm)
            local x2 = cx + math.min(bar_w, math.floor((value + g.adj_se) * bar_w / max_wpm))
            Common.rect(bb, x1, by + math.floor(bar_h / 2) - 1, math.max(1, x2 - x1), 3, Blitbuffer.COLOR_BLACK)
        end
        cx = cx + bar_w + Size.padding.default
        local num = g.adj_se and string.format("%d ± %d wpm", math.floor(value + 0.5), math.floor(g.adj_se + 0.5))
                    or string.format("%d wpm", math.floor(value + 0.5))
        paintText(bb, num, face, cx, ty)
        local details = string.format("%s · %d %s · read at %d wpm · @%d%%", shortDuration(g.secs), g.sessions,
            g.sessions == 1 and "session" or "sessions", g.wpm, math.floor(g.pos + 0.5))
        paintText(bb, details, small, left + name_w, ty + th + Size.padding.small, bar_w + num_w)
        ty = ty + row_h
        if i < #self.groups then
            Common.rect(bb, left, ty - Size.padding.small, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    paintNotes(bb, notes, left, ty, W)
end

-- ===== Header: the totals of the book as a row of tiles =====

local SessionHeader = Widget:extend{
    width = nil,
    tiles = nil, -- { { value, label }, ... }
}

function SessionHeader:init()
    self.pad = Size.padding.large
    self.value_face = Font:getFace("smallinfofont", 20)
    self.label_face = Font:getFace("smallinfofont", 12)
    self.value_h = TextWidget.getTextHeight("0", self.value_face)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    self.height = Size.padding.default + self.value_h + Size.padding.small + self.label_h
                  + Size.padding.default + Size.line.medium + Size.padding.small
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function SessionHeader:getSize()
    return { w = self.width, h = self.height }
end

SessionHeader.paintTo = Common.paintHeader

-- ===== Widget =====

local SessionBookMap = InputContainer:extend{
    ui = nil,
    data = nil,
    session_wpm = nil, -- wpm of the session in progress (optional)
}

function SessionBookMap:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.covers_fullscreen = true

    if Device:isTouchDevice() then
        local range = self.dimen
        self.ges_events = {
            Tap = { GestureRange:new{ ges = "tap", range = range } },
            Swipe = { GestureRange:new{ ges = "swipe", range = range } },
            MultiSwipe = { GestureRange:new{ ges = "multiswipe", range = range } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = range } },
            Pinch = { GestureRange:new{ ges = "pinch", range = range } },
            Spread = { GestureRange:new{ ges = "spread", range = range } },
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

    -- It always opens on the reading history table, which needs nothing of the other views. Those (the TOC of the
    -- book, the sessions on the reference pages, the header, the title bar...) are made by ensureMapReady() the
    -- first time another view is shown, so the first screen does not wait for them.
    -- Before, all of it was made here, before the table: fillToc() alone is slow the first time on an EPUB
    -- initial_view: open on another view (e.g. "progress"); the table is built only if it is shown
    self.view_mode = self.initial_view or "table"
    self:refreshView()
end

-- Everything the views other than the table need. Made once, the first time one of them is shown
-- (or the views list is needed to swipe to one). Returns false when it could not be made: the error is
-- shown on the screen (as SessionBookMap.show does) and the map stays on the table
function SessionBookMap:ensureMapReady()
    if self.map_ready then return true end
    local ok, err = xpcall(function() self:buildMapViews() end, debug and debug.traceback or tostring)
    if not ok then
        logger.warn("SessionBookMap error:", err)
        UIManager:show(InfoMessage:new{ text = "Session map error:\n" .. tostring(err):sub(1, 600) })
        return false
    end
    self.map_ready = true
    return true
end

function SessionBookMap:buildMapViews()
    local t = debugTimer()

    self:prepareData()
    t("prepareData (sessions, TOC)")

    self.scrollbar_width = ScrollableContainer:getScrollbarWidth()
    self.row_width = self.dimen.w - self.scrollbar_width
    self.row_left_spacing = self.scrollbar_width

    self.title_bar = TitleBar:new{
        fullscreen = true,
        title = "Session map",
        subtitle = self.book_title,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:toggleView() end,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }

    local summary_frame = SessionHeader:new{ width = self.dimen.w, tiles = self:getSummaryTiles() }

    self.toc_span_face = Font:getFace("infofont", 14)
    self.span_height = TextWidget.getTextHeight("z", self.toc_span_face) + BookMapRow.toc_span_border
    self.crop_height = self.dimen.h - self.title_bar:getHeight() - summary_frame:getSize().h - Size.margin.small
    self.crop_top = self.title_bar:getHeight() + summary_frame:getSize().h

    self.vgroup = VerticalGroup:new{ align = "left" }
    self.vgroup.propagateEvent = function() return false end
    self.cropping_widget = ScrollableContainer:new{
        dimen = Geom:new{ w = self.dimen.w, h = self.crop_height },
        show_parent = self,
        ignore_events = { "swipe" },
        self.vgroup,
    }

    self.summary_frame = summary_frame

    if self.ui.toc then
        self.max_toc_depth = self.ui.toc.toc_depth or 0
    else
        -- Not open: the deepest level of the saved chapters
        self.max_toc_depth = 0
        for _, item in ipairs(self.toc or {}) do
            if item.depth > self.max_toc_depth then self.max_toc_depth = item.depth end
        end
    end
    -- A book that is not open (from the library map): no book map view, it needs the document
    self.views_list = self:getViewsList()
    self.toc_depth = math.min(self.max_toc_depth, 2)
    self.pages_per_row = nil -- fit to the screen on first update()
    t("other views ready (prepareData, header, title bar)")

    -- Keep the chapters for when the map is opened from the file manager (written only when they changed).
    -- Before it was scheduled when the map was shown, so it built the TOC 1 s after the table appeared;
    -- now the TOC is already built here. Closing the book saves them too (saveSessionMapToc)
    if self.ui.document then
        UIManager:scheduleIn(1, function() TocCache.save(self.ui, nil, true) end)
    end
end

function SessionBookMap:buildFrame(content)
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
            content,
        },
    }
end

-- Views, in the order the menu icon goes through them
local VIEWS = { "table", "grid", "chapters", "list", "speed", "progress", "hours", "fonts", "map" }
local VIEWS_NO_DOC = { "table", "grid", "chapters", "list", "speed", "progress", "hours", "fonts" }

-- The views of this map: all of them, or all but the book map when the book is not open
function SessionBookMap:getViewsList()
    -- The book map view only needs the chapters: without the document, it is shown when they were saved
    if self.ui.document or #(self.toc or {}) > 0 then return VIEWS end
    return VIEWS_NO_DOC
end
local VIEW_TITLES = {
    table = "Reading history",
    grid = "Session map",
    chapters = "Chapters",
    list = "Sessions",
    speed = "Speed",
    progress = "Progress",
    hours = "Time of day",
    fonts = "Fonts",
    map = "Book map",
}
local VIEW_CLASSES = {
    grid = SessionGrid,
    chapters = SessionChapters,
    list = SessionList,
    speed = SessionSpeed,
    progress = SessionProgress,
    hours = SessionHours,
    fonts = SessionFonts,
}

-- ===== Typography window: speed against the x-height, the line length, the font... of the book =====
-- Opened with a long press on the table, full screen over it. Two fingers left / right: next / previous
-- variable (TYPO_VARS). Any tap, swipe or key closes it.

local _typo_index = 1 -- the variable shown, kept while KOReader runs

local TypoWindow = InputContainer:extend{
    map = nil, -- the SessionBookMap (its data must be ready: ensureMapReady)
}

function TypoWindow:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.covers_fullscreen = true
    if Device:isTouchDevice() then
        local range = self.dimen
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = range } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = range } },
            HoldClose = { GestureRange:new{ ges = "hold", range = range } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = range } },
        }
    end
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            NextVar = { { Device.input.group.PgFwd } },
            PrevVar = { { Device.input.group.PgBack } },
        }
    end
    self:build()
end

function TypoWindow:build()
    local map = self.map
    local var = TYPO_VARS[_typo_index]
    local title_bar = TitleBar:new{
        fullscreen = true,
        title = string.format("%s  (%d/%d)", var.title, _typo_index, #TYPO_VARS),
        subtitle = map.book_title,
        close_callback = function() self:onClose() end,
        show_parent = self,
    }
    local view = SessionTypo:new{
        width = self.dimen.w,
        height = self.dimen.h - title_bar:getHeight() - Size.padding.large - Size.margin.small,
        parent = map,
        var = var,
    }
    self[1] = FrameContainer:new{
        width = self.dimen.w,
        height = self.dimen.h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            title_bar,
            VerticalSpan:new{ width = Size.padding.large },
            view,
        },
    }
end

function TypoWindow:switch(dir)
    _typo_index = (_typo_index - 1 + dir) % #TYPO_VARS + 1
    self:build()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function TypoWindow:onNextVar() return self:switch(1) end
function TypoWindow:onPrevVar() return self:switch(-1) end

-- Two fingers left: next variable; right: previous one (a slanted swipe counts too). Up / down: nothing
function TypoWindow:onTwoFingerSwipe(_, ges)
    local d = ges and ges.direction or ""
    if d:find("west") then return self:switch(1) end
    if d:find("east") then return self:switch(-1) end
    return true
end

function TypoWindow:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function TypoWindow:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
TypoWindow.onTapClose = TypoWindow.onClose
-- A swipe left / right at the bottom: next / previous variable; any other swipe closes
function TypoWindow:onSwipeClose(_, ges)
    local dir = bottomSwipeDir(ges)
    if dir then return self:switch(dir) end
    return self:onClose()
end
TypoWindow.onHoldClose = TypoWindow.onClose

-- ===== Reading History Popup Table Plus (embedded) =====
-- The code of reading_history_popup_table_plus.lua (version 2.13.0), inside this file so nothing has
-- to be loaded: it is the first view of the session map. Its own Dispatcher action and ReaderUI
-- event handler are left out (the session map shows it). It is wrapped in a function so its
-- local variables do not mix with the ones of this file.
local ReadingStatsTable = (function()
    local Blitbuffer = require("ffi/blitbuffer")
    local DataStorage = require("datastorage")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local RightContainer = require("ui/widget/container/rightcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local SQ3 = require("lua-ljsqlite3/init")
    local Size = require("ui/size")
    local TextWidget = require("ui/widget/textwidget")
    local UIManager = require("ui/uimanager")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local Screen = Device.screen
    local gettext = require("gettext")

    local PATCH_L10N = {
        en = {
            ["DATE"] = "DATE",
            ["START"] = "START",
            ["Now"] = "Now",
            ["session"] = "session",
            ["sessions"] = "sessions",
            ["TIME"] = "TIME",
            ["PAGES"] = "PAGES",
            ["SPEED"] = "SPEED",
            ["DELTA"] = "ΔPROG",
            ["TOTAL"] = "TOTAL",
            ["RANGE"] = "RANGE",
            ["Days Read"] = "Days read",
            ["reading in this session"] = "reading in this session",
            ["Total session time"] = "Total session time",
            ["Actual reading total"] = "Actual reading",
            ["Pages read"] = "Pages read",
            ["Visible period"] = "Visible period",
            ["Visible sessions"] = "Visible sessions",
            ["Daily avg"] = "Daily avg",
            ["Avg session"] = "Avg session",
            ["Med session"] = "Med session",
            ["Max session"] = "Max session",
            ["Summary"] = "Summary",
            ["PAGES and SPEED count stable pages"] = "PAGES and SPEED count stable pages",
            ["x-height"] = "x-height",
            ["Pages per hour"] = "Stable pages / hour",
            ["Pages per session"] = "Stable pages / session",
            ["Progress per hour"] = "Progress / hour",
            ["total"] = "total",
            ["gain"] = "gain",
            ["days"] = "days",
            ["No data"] = "No data",
            ["avg"] = "avg",
            ["min"] = "min",
            ["max"] = "max",
            ["early"] = "early",
            ["late"] = "late",
        }
    }

    local function l10nLookup(msg)
        local lang = "en"
        if G_reader_settings and G_reader_settings.readSetting then
            lang = G_reader_settings:readSetting("language") or "en"
        end
        local lang_base = lang:match("^([a-z]+)") or lang
        local map = PATCH_L10N[lang] or PATCH_L10N[lang_base] or PATCH_L10N.en or {}
        return map[msg]
    end

    local function _(msg)
        return l10nLookup(msg) or gettext(msg)
    end

    local stats_db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local ROWS_PER_PAGE = 7
    local _current_page = 1
    -- Order of the days in the table and of the sessions in the window of a day: false = newest first, true =
    -- oldest first. Shared by both and kept while KOReader runs; two fingers up or down toggle it
    local _oldest_first = false

    -- A list that is newest first, in the order in use (a copy when it has to be reversed)
    local function inOrder(list)
        if not _oldest_first then return list end
        local out = {}
        for i = #list, 1, -1 do out[#out + 1] = list[i] end
        return out
    end

    -- Colours: black for what matters, grey for labels and secondary text
    local COLOR_TEXT  = Blitbuffer.COLOR_BLACK
    local COLOR_MUTED = Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK
    local COLOR_RULE  = Blitbuffer.COLOR_LIGHT_GRAY

    local function truncateTitle(title, max_chars)
        if not title then return "" end
        if #title > max_chars then
            return title:sub(1, max_chars - 3) .. "..."
        end
        return title
    end


    local function wrapTitle(title, max_chars_per_line, max_lines)
        if not title then return "" end
        max_chars_per_line = max_chars_per_line or 28
        max_lines = max_lines or 2

        local words = {}
        for w in tostring(title):gmatch("%S+") do
            table.insert(words, w)
        end
        if #words == 0 then return "" end

        local lines = {}
        local current = ""
        for _, w in ipairs(words) do
            local candidate = (current == "") and w or (current .. " " .. w)
            if #candidate <= max_chars_per_line then
                current = candidate
            else
                if current ~= "" then
                    table.insert(lines, current)
                end
                current = w
                if #lines >= max_lines - 1 then
                    break
                end
            end
        end
        if current ~= "" and #lines < max_lines then
            table.insert(lines, current)
        end

        local used_words = 0
        for _, line in ipairs(lines) do
            for _ in line:gmatch("%S+") do
                used_words = used_words + 1
            end
        end
        if used_words < #words and #lines > 0 then
            lines[#lines] = lines[#lines] .. "..."
        end

        return table.concat(lines, "\n")
    end

    local function formatDate(iso_date)
        local year, month, day = iso_date:match("(%d+)-(%d+)-(%d+)")
        if year then
            local yy = year:sub(-2)
            return string.format("%s/%s/%s", day, month, yy)
        end
        return iso_date
    end

    local function formatSeconds(seconds)
        if not seconds or seconds <= 0 then
            return "0m 0s"
        end
        local hours = math.floor(seconds / 3600)
        local minutes = math.floor((seconds % 3600) / 60)
        local secs = math.floor(seconds % 60)
        if hours > 0 then
            return string.format("%dh %dm %ds", hours, minutes, secs)
        else
            return string.format("%dm %ds", minutes, secs)
        end
    end

    local function formatDurationCompact(seconds)
        if not seconds or seconds <= 0 then
            return "0m"
        end
        -- under a minute: seconds, not "0m" (the session in progress is often that short)
        if seconds < 60 then
            return string.format("%ds", math.floor(seconds))
        end
        local hours = math.floor(seconds / 3600)
        local minutes = math.floor((seconds % 3600) / 60)
        if hours > 0 then
            return string.format("%dh %dm", hours, minutes)
        else
            return string.format("%dm", minutes)
        end
    end

    local function formatHoursMinutes(seconds)
        if not seconds or seconds <= 0 then
            return "0 hr 0 min"
        end
        local hours = math.floor(seconds / 3600)
        local minutes = math.floor((seconds % 3600) / 60)
        return string.format("%d hr %d min", hours, minutes)
    end

    local function formatMinutesSeconds(seconds)
        if not seconds or seconds <= 0 then
            return "0m"
        end
        local minutes = math.floor(seconds / 60)
        local secs = math.floor(seconds % 60)
        return string.format("%dm %ds", minutes, secs)
    end

    local function formatProgressDelta(delta)
        local value = tonumber(delta)
        if not value then return "-" end
        return string.format("%+.1f%%", value * 100)
    end

    local function formatProgressTotal(progress)
        local value = tonumber(progress)
        if not value then return "-" end
        return string.format("%.1f%%", value * 100)
    end

    -- Stable pages per hour. No minimum of pages or time here: the statistics plugin only saves valid sessions
    -- (MIN_TIME_VALID_SESSION and MIN_PAGES_VALID_SESSION, counted in screens), so every row already passed it.
    -- Before, a second minimum of 3 STABLE pages and 120 s hid the speed of valid sessions of 1 or 2 stable pages
    local function formatSpeed(pages, seconds)
        if not pages or pages <= 0 or not seconds or seconds <= 0 then
            return "-"
        end
        local pph = (pages * 3600) / seconds
        return string.format("%.0fpg/h", pph)
    end

    local function formatPages(pages)
        if pages == nil then return "-" end
        return string.format("%d", math.floor(pages + 0.5))
    end

    local function formatRange(first_page, last_page, max_page)
        if first_page == nil and last_page == nil then
            return "-"
        end
        first_page = tonumber(first_page)
        last_page = tonumber(last_page)
        max_page = tonumber(max_page)
        if max_page and max_page > 0 then
            if first_page then first_page = math.min(first_page, max_page) end
            if last_page then last_page = math.min(last_page, max_page) end
        end
        if first_page and last_page then
            if first_page == last_page then
                return tostring(first_page)
            end
            return string.format("%d-%d", first_page, last_page)
        elseif first_page then
            return tostring(first_page)
        elseif last_page then
            return tostring(last_page)
        end
        return "-"
    end

    local function getDB()
        return SQ3.open(stats_db_path)
    end

    -- ---------------------------------------------------------------------------
    -- Data layer: everything comes from the table wpm_stat_data (one row per stored
    -- reading session). Nothing is guessed from page_stat_data anymore.
    --   duration   = wall-clock time of the session
    --   read_secs  = counted reading time of the session
    --   ref_pages  = stable (reference) pages read in the session  (NULL if none)
    --   ref_start / ref_end = reference page at the start / end of the session
    --   pct_start / pct_end = book progress in % at the start / end of the session
    -- Sessions stored before those columns existed have NULLs: they show "-".
    -- ---------------------------------------------------------------------------
    local function getTableColumns(conn, table_name)
        local cols = {}
        local res = conn:exec("PRAGMA table_info(" .. table_name .. ");")
        if res and res.name then
            for i = 1, #res.name do
                cols[res.name[i]] = true
            end
        end
        return cols
    end

    -- Stored sessions of the book, oldest first.
    -- shared: an open connection to use (loadData opens one for all the queries of the table); without it
    -- each function opens and closes its own, as before
    local function loadSessions(book_id, days, shared)
        if not book_id or not days or days <= 0 then return {} end
        local conn = shared
        if not conn then
            local ok_open
            ok_open, conn = pcall(getDB)
            if not ok_open or not conn then return {} end
        end

        local sessions = {}
        local ok = pcall(function()
            local cols = getTableColumns(conn, "wpm_stat_data")
            if not cols.start_time then return end

            local select_list = { "start_time", "date(start_time, 'unixepoch', 'localtime') AS dates" }
            local optional = { "duration", "read_secs", "total_pages", "ref_pages", "ref_start", "ref_end", "ref_total", "pct_start", "pct_end" }
            local present = {}
            for _i, col in ipairs(optional) do
                if cols[col] then
                    table.insert(select_list, col)
                    table.insert(present, col)
                end
            end

            local sql = string.format([[
                SELECT %s
                FROM wpm_stat_data
                WHERE id_book = %d
                  AND date(start_time, 'unixepoch', 'localtime') >= date('now', '-' || %d || ' days')
                ORDER BY start_time ASC;
            ]], table.concat(select_list, ", "), book_id, days)

            local results = conn:exec(sql)
            if not results or not results.start_time then return end

            local function num(col, i)
                local values = results[col]
                if not values then return nil end
                return tonumber(values[i])
            end

            for i = 1, #results.start_time do
                local pct_start = num("pct_start", i)
                local pct_end = num("pct_end", i)
                local r_start, r_end, r_total = num("ref_start", i), num("ref_end", i), num("ref_total", i)
                -- TOTAL and ΔPROG in stable pages when the session has them (pct_* are screen
                -- percentages of KOReader); without them, pct_* as before. Each session uses one
                -- scale for its start and its end, so ΔPROG never mixes the two
                local progress, delta
                if r_start and r_end and r_total and r_total > 0 then
                    progress = r_end / r_total
                    delta = (r_end - r_start) / r_total
                else
                    progress = pct_end and (pct_end / 100) or nil
                    if pct_start and pct_end then
                        delta = (pct_end - pct_start) / 100
                    end
                end
                table.insert(sessions, {
                    start_time = tonumber(results.start_time[i]) or 0,
                    date = results.dates[i],
                    -- time really read (read_secs) when saved, else the wall-clock duration of the old rows
                    duration = (num("read_secs", i) and num("read_secs", i) > 0) and num("read_secs", i)
                        or num("duration", i) or 0,
                    read_secs = num("read_secs", i),
                    -- wall-clock time of the session (what the Book total adds up)
                    wall_duration = num("duration", i),
                    screens = num("total_pages", i),
                    pages = num("ref_pages", i),
                    first_page = num("ref_start", i),
                    last_page = num("ref_end", i),
                    ref_total = r_total,
                    progress = progress,
                    delta_progress = delta,
                })
            end
        end)
        if not shared then conn:close() end
        if not ok then return {} end
        return sessions
    end

    -- Sessions grouped by day, newest day first.
    local function buildDailyStats(sessions)
        local by_date, order = {}, {}
        for _i, s in ipairs(sessions or {}) do
            local day = by_date[s.date]
            if not day then
                day = {
                    date = s.date,
                    duration = 0,
                    wall_duration = 0,
                    read_secs = 0,
                    pages = nil,
                    first_page = nil,
                    last_page = nil,
                    progress = nil,
                    delta_progress = nil,
                    delta_duration = 0,
                    speed_pages = 0,
                    speed_secs = 0,
                    sessions = 0,
                }
                by_date[s.date] = day
                table.insert(order, day)
            end
            day.sessions = day.sessions + 1
            day.duration = day.duration + (s.duration or 0)
            day.wall_duration = day.wall_duration + (s.wall_duration or s.duration or 0)
            day.read_secs = day.read_secs + (s.read_secs or 0)
            if s.pages then
                day.pages = (day.pages or 0) + s.pages
                if s.read_secs and s.read_secs > 0 then
                    day.speed_pages = day.speed_pages + s.pages
                    day.speed_secs = day.speed_secs + s.read_secs
                end
            end
            if day.first_page == nil then day.first_page = s.first_page end
            if s.last_page ~= nil then day.last_page = s.last_page end
            if s.ref_total and s.ref_total > 0 then day.ref_total = s.ref_total end
            if s.progress ~= nil then day.progress = s.progress end
            if s.delta_progress ~= nil then
                day.delta_progress = (day.delta_progress or 0) + s.delta_progress
                day.delta_duration = day.delta_duration + (s.duration or 0)
            end
        end

        local out = {}
        for i = #order, 1, -1 do
            table.insert(out, order[i])
        end
        return out
    end

    local function getTotalDaysRead(book_id, shared)
        if not book_id then return 0 end
        local conn = shared
        if not conn then
            local ok_open
            ok_open, conn = pcall(getDB)
            if not ok_open or not conn then return 0 end
        end
        local value = 0
        pcall(function()
            local result = conn:rowexec(string.format([[
                SELECT count(DISTINCT date(start_time, 'unixepoch', 'localtime'))
                FROM wpm_stat_data
                WHERE id_book = %d;
            ]], book_id))
            value = tonumber(result) or 0
        end)
        if not shared then conn:close() end
        return value
    end

    -- Sum of the counted reading time (read_secs) of every stored session of the book.
    local function getActualReadingTotal(book_id, shared)
        if not book_id then return 0 end
        local conn = shared
        if not conn then
            local ok_open
            ok_open, conn = pcall(getDB)
            if not ok_open or not conn then return 0 end
        end
        local value = 0
        pcall(function()
            local cols = getTableColumns(conn, "wpm_stat_data")
            if not cols.read_secs then return end
            local result = conn:rowexec(string.format([[
                SELECT COALESCE(sum(read_secs), 0)
                FROM wpm_stat_data
                WHERE id_book = %d;
            ]], book_id))
            value = tonumber(result) or 0
        end)
        if not shared then conn:close() end
        return value
    end

    -- Time of the session in progress already flushed to the database. Read from page_stat_data
    -- (this book only): the page_stat view expands every row of every book, which is slow.
    local function getCurrentSessionDuration(book_id, start_current_period, shared)
        if not book_id or not start_current_period then return 0 end
        local conn = shared
        if not conn then
            local ok_open
            ok_open, conn = pcall(getDB)
            if not ok_open or not conn then return 0 end
        end

        local current_duration
        pcall(function()
            current_duration = conn:rowexec(string.format([[
                SELECT sum(duration)
                FROM page_stat_data
                WHERE id_book = %d AND start_time >= %d;
            ]], book_id, start_current_period))
        end)
        if not shared then conn:close() end

        if current_duration == nil then
            current_duration = 0
        end
        return tonumber(current_duration) or 0
    end

    local function getBookTitle(ui)
        if not ui then return "" end
        local book_title = ui.doc_props and ui.doc_props.display_title or ""
        local colon_pos = book_title:find(":")
        if colon_pos then
            book_title = book_title:sub(1, colon_pos - 1)
        end
        return book_title
    end

    local function getBookAuthor(ui)
        if not ui or not ui.doc_props then return "" end
        local author = ui.doc_props.display_author or ui.doc_props.authors or ui.doc_props.author or ""
        if type(author) == "table" then
            author = table.concat(author, ", ")
        end
        return tostring(author)
    end

    local function getEffectiveTotalPages(ui)
        if not ui or not ui.document then
            return nil
        end
        local doc = ui.document

        if doc.hasHiddenFlows and doc:hasHiddenFlows()
            and ui.getCurrentPage and doc.getPageFlow and doc.getTotalPagesInFlow then
            local current_page = ui:getCurrentPage()
            if current_page then
                local flow = doc:getPageFlow(current_page)
                local flow_total = flow and doc:getTotalPagesInFlow(flow) or nil
                if flow_total and flow_total > 0 then
                    return flow_total
                end
            end
        end
        if doc.getPageCount then
            return doc:getPageCount()
        end
        return nil
    end

    local function sumDuration(stats)
        local total = 0
        for _, row in ipairs(stats or {}) do
            total = total + (tonumber(row.duration) or 0)
        end
        return total
    end

    -- Wall-clock time (what the session lasted, skipped pages included); old rows without it count their duration
    local function sumWallDuration(stats)
        local total = 0
        for _, row in ipairs(stats or {}) do
            total = total + (tonumber(row.wall_duration) or tonumber(row.duration) or 0)
        end
        return total
    end

    local function getDailyAverageSeconds(stats)
        local total_time = sumDuration(stats)
        local total_days = #(stats or {})
        if total_days == 0 then
            return 0
        end
        return total_time / total_days
    end

    local function getFilteredSessionStatsByDates(session_stats, daily_rows)
        local allowed_dates = {}
        for _, row in ipairs(daily_rows or {}) do
            if row and row.date then
                allowed_dates[row.date] = true
            end
        end

        local filtered = {}
        for _, session in ipairs(session_stats or {}) do
            if session and session.date and allowed_dates[session.date] then
                table.insert(filtered, session)
            end
        end
        return filtered
    end

    -- Stored sessions are already valid ones (>= 3 minutes and >= 3 counted pages),
    -- so only the duration is checked here.
    local function getSessionDurations(stats)
        local durations = {}
        for _, row in ipairs(stats or {}) do
            local duration = tonumber(row.duration) or 0
            if duration >= 60 then
                table.insert(durations, duration)
            end
        end
        return durations
    end

    local function formatAvgSessionLength(stats)
        local durations = getSessionDurations(stats)
        if #durations == 0 then
            return "-"
        end
        local total = 0
        for _, d in ipairs(durations) do total = total + d end
        return formatMinutesSeconds(total / #durations)
    end

    local function getMedianSessionLength(stats)
        local durations = getSessionDurations(stats)
        if #durations == 0 then
            return "-"
        end
        table.sort(durations)
        local n = #durations
        local median
        if n % 2 == 1 then
            median = durations[(n + 1) / 2]
        else
            median = (durations[n / 2] + durations[n / 2 + 1]) / 2
        end
        return formatMinutesSeconds(median)
    end

    local function getMaxSessionLength(stats)
        local durations = getSessionDurations(stats)
        if #durations == 0 then
            return "-"
        end
        local longest = 0
        for _, d in ipairs(durations) do
            if d > longest then longest = d end
        end
        return formatDurationCompact(longest)
    end

    -- Average stable pages per session (only sessions that have stored reference pages).
    local function getPagesPerSession(stats)
        local count, total = 0, 0
        for _, row in ipairs(stats or {}) do
            if row.pages and (tonumber(row.duration) or 0) >= 60 then
                count = count + 1
                total = total + row.pages
            end
        end
        if count == 0 then
            return "-"
        end
        return string.format("%.1f", total / count)
    end

    -- Stable pages per hour of counted reading time (read_secs), over the sessions that have both.
    local function getOverallSpeed(stats)
        local pages, secs = 0, 0
        for _, row in ipairs(stats or {}) do
            if row.pages and row.read_secs and row.read_secs > 0 then
                pages = pages + row.pages
                secs = secs + row.read_secs
            end
        end
        if pages <= 0 or secs <= 0 then
            return nil
        end
        return (pages * 3600) / secs
    end

    -- Book progress gained per hour (wall-clock time of the days that have stored progress).
    local function getProgressEfficiency(days)
        local total_delta, total_seconds = 0, 0
        for _, day in ipairs(days or {}) do
            if day.delta_progress ~= nil then
                total_delta = total_delta + day.delta_progress
                total_seconds = total_seconds + (day.delta_duration or 0)
            end
        end
        if total_seconds <= 0 then
            return "-"
        end
        return string.format("%.2f", (total_delta * 100) / (total_seconds / 3600))
    end

    -- Optional pixel skin (the dashboard of the corner tap). Without fonts.pixel_font the table
    -- draws native text, as always. All in one table: fewer upvalues in the functions that use it.
    local Skin = {}
    -- On a color screen the dashboard uses the tone of the other reading views (top reading sessions...),
    -- chosen in the menu; on black and white it stays black and gray. Colors need Common.rect() to be painted
    -- "In color" of the menu "Pixel dashboard"
    function Skin.colorOn()
        return Common.colorOn() and G_reader_settings:nilOrTrue("pagetextinfo_pixel_color")
    end
    function Skin.ink(name)
        -- the same two colors as top reading sessions: "accent" (highlights) and "bar" (regular bars)
        if Skin.colorOn() then return Common.uiColor(name == "light" and "bar" or "accent") end
        return name == "light" and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_BLACK
    end
    function Skin.canvas(bb)
        if Skin.colorOn() then return colorProxy(bb) end
        return bb
    end
    -- A FrameContainer whose background and border keep their color
    function Skin.frame(spec)
        local frame = FrameContainer:new(spec)
        if not Skin.colorOn() then return frame end
        frame.paintTo = function(self, bb, x, y)
            local size = self:getSize()
            local border = self.bordersize or 0
            self.dimen = Geom:new{ x = x, y = y, w = size.w, h = size.h }
            if self.background then Common.rect(bb, x, y, size.w, size.h, self.background) end
            if border > 0 then
                local color = self.color or Skin.ink()
                Common.rect(bb, x, y, size.w, border, color)
                Common.rect(bb, x, y + size.h - border, size.w, border, color)
                Common.rect(bb, x, y, border, size.h, color)
                Common.rect(bb, x + size.w - border, y, border, size.h, color)
            end
            self[1]:paintTo(bb, x + border + (self.padding_left or self.padding or 0),
                y + border + (self.padding_top or self.padding or 0))
        end
        return frame
    end
    local PixelCell = Widget:extend{}
    function PixelCell:getSize() return self.dimen end
    function PixelCell:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        local px, color = self.px, self.color
        bb = Skin.canvas(bb)
        for i = 1, #self.glyphs do
            for row, bits in ipairs(self.glyphs[i]) do
                for col = 1, #bits do
                    if bits:sub(col, col) == "#" then
                        bb:paintRect(x + ((i - 1) * 6 + col - 1) * px, y + (row - 1) * px, px, px, color)
                    end
                end
            end
        end
    end
    local extraGlyphs = {
        C = { ".####", "#....", "#....", "#....", "#....", "#....", ".####" },
        K = { "#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#" },
        V = { "#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.." },
        X = { "#...#", "#...#", ".#.#.", "..#..", ".#.#.", "#...#", "#...#" },
        Q = { ".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#" },
        Z = { "#####", "....#", "...#.", "..#..", ".#...", "#....", "#####" },
        ["."] = { ".....", ".....", ".....", ".....", ".....", "..#..", "..#.." },
        ["%"] = { "##..#", "##.#.", "...#.", "..#..", ".#...", ".#.##", "#..##" },
        [" "] = {},
        ["?"] = { ".###.", "#...#", "....#", "...#.", "..#..", ".....", "..#.." },
        ["|"] = { "..#..", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.." },
        [","] = { ".....", ".....", ".....", ".....", "..#..", "..#..", ".#..." },
        ["("] = { "...#.", "..#..", ".#...", ".#...", ".#...", "..#..", "...#." },
        [")"] = { ".#...", "..#..", "...#.", "...#.", "...#.", "..#..", ".#..." },
        ["<"] = { "...#.", "..#..", ".#...", "#....", ".#...", "..#..", "...#." },
        [">"] = { ".#...", "..#..", "...#.", "....#", "...#.", "..#..", ".#..." },
    }

    -- Side of one dot for a size in "points" (same on every screen density)
    function Skin.dot(size)
        return math.max(2, math.floor(Screen:scaleBySize(100) * size / 100 + 0.5))
    end

    -- A pixel text of at most max_w: smaller dots first (down to 2), then cut with "..".
    -- nil when a character has no glyph (accents, other alphabets): use native text then
    function Skin.pixel(fonts, value, size, max_w, color)
        local text = tostring(value or ""):gsub("·", "|"):gsub("–", "-"):gsub("—", "-")
            :gsub("«", "<<"):gsub("»", ">>"):gsub("‹", "<"):gsub("›", ">")
        if text:find("[\128-\255]") then return nil end
        text = text:upper()
        local px = Skin.dot(size)
        if max_w then
            local min_px = math.min(px, 2)
            while px > min_px and (#text * 6 - 1) * px > max_w do px = px - 1 end
            if (#text * 6 - 1) * px > max_w then
                text = text:sub(1, math.max(1, math.floor((max_w / px + 1) / 6) - 2)) .. ".."
            end
        end
        local glyphs = {}
        for i = 1, #text do
            local c = text:sub(i, i)
            glyphs[i] = fonts.pixel_font[c] or extraGlyphs[c] or extraGlyphs["?"]
        end
        return PixelCell:new{ glyphs = glyphs, px = px, color = color or Skin.ink(),
            dimen = Geom:new{ w = math.max(1, #text * 6 - 1) * px, h = 7 * px } }
    end

    local function tableText(fonts, spec, width, large)
        if fonts.pixel_font then
            local widget = Skin.pixel(fonts, spec.text, large and 2.2 or 1.7, width)
            if widget then return widget end
            spec.max_width = width
        end
        return TextWidget:new(spec)
    end

    local function fixedCol(widget, width)
        return LeftContainer:new{
            dimen = Geom:new{ w = width, h = widget:getSize().h },
            widget,
        }
    end

    local function buildRowSeparator(width)
        return LineWidget:new{
            dimen = Geom:new{ w = width, h = Size.line.thin },
            background = COLOR_RULE,
        }
    end

    local function buildLayout(screen_w, padding_h, column_gap)
        local col_count = 7
        local col_width = math.floor((screen_w - 2 * padding_h - (col_count - 1) * 2 * column_gap) / col_count)
        return {
            full_width = screen_w,
            padding_h = padding_h,
            column_gap = column_gap,
            col_width = col_width,
        }
    end

    local function buildTableHeader(fonts, layout, headers)
        headers = headers or { _("DATE"), _("TIME"), _("PAGES"), _("SPEED"), _("DELTA"), _("TOTAL"), _("RANGE") }
        local header_row = HorizontalGroup:new{ align = "center" }
        for i, header_text in ipairs(headers) do
            local header_widget = tableText(fonts, { text = header_text, face = fonts.header, fgcolor = COLOR_MUTED }, layout.col_width)
            table.insert(header_row, fixedCol(header_widget, layout.col_width))
            if i < #headers then
                table.insert(header_row, HorizontalSpan:new{ width = 2 * layout.column_gap })
            end
        end
        return VerticalGroup:new{
            align = "left",
            FrameContainer:new{
                background = Blitbuffer.COLOR_WHITE,
                bordersize = 0,
                padding_top = Size.padding.small,
                padding_bottom = Size.padding.small,
                padding_left = layout.padding_h,
                padding_right = layout.padding_h,
                header_row,
            },
            LineWidget:new{
                dimen = Geom:new{ w = layout.full_width, h = Size.line.medium },
                background = COLOR_TEXT,
            },
        }
    end

    -- Pixel history: one card per day (or per session). The strip is the whole book, in black
    -- the pages read that day, always on the same scale
    local RetroTrack = Widget:extend{}
    function RetroTrack:getSize() return self.dimen end
    function RetroTrack:paintTo(bb, x, y)
        local w, h = self.dimen.w, self.dimen.h
        local ink, white = Skin.ink(), Blitbuffer.COLOR_WHITE
        bb = Skin.canvas(bb)
        -- a row of small squares, like the graphs: solid = read now, hollow = before it, a dot = still ahead
        local side = h
        local gap = math.max(1, math.floor(side / 5))
        local count = math.max(1, math.floor((w + gap) / (side + gap)))
        local x0 = x + math.floor((w - (count * (side + gap) - gap)) / 2)
        local border = math.max(1, math.floor(side / 6))
        local dot = math.max(2, math.floor(side / 4))
        local from, to = count + 1, 0
        if self.first and self.last then
            local a = math.max(0, math.min(1, math.min(self.first, self.last)))
            local b = math.max(0, math.min(1, math.max(self.first, self.last)))
            from = math.min(count, math.floor(a * count) + 1)
            to = math.max(from, math.min(count, math.ceil(b * count))) -- at least one square
        end
        for i = 1, count do
            local xx = x0 + (i - 1) * (side + gap)
            if i <= to then
                bb:paintRect(xx, y, side, side, ink)
                if i < from then
                    bb:paintRect(xx + border, y + border, side - 2 * border, side - 2 * border, white)
                end
            else
                bb:paintRect(xx + math.floor((side - dot) / 2), y + math.floor((side - dot) / 2), dot, dot, ink)
            end
        end
    end

    -- A framed card of outer width w: black title bar, four numbers, position in the book
    function Skin.card(item, fonts, w, is_session)
        local border = Skin.dot(1.2)
        local pad = Screen:scaleBySize(7)
        local inner = w - 2 * border
        local body_w = inner - 2 * pad
        local function text(value, size, width, color)
            return Skin.pixel(fonts, value, size, width, color)
        end
        local date
        if is_session then
            date = item.current and "NOW" or os.date("%H:%M", item.start_time)
        else
            date = item.date == os.date("%Y-%m-%d") and "TODAY" or formatDate(item.date)
        end
        local speed
        if is_session then
            speed = formatSpeed(item.pages, item.read_secs or item.duration)
        else
            speed = formatSpeed(item.speed_pages, item.speed_secs)
        end
        local half = math.floor(body_w / 2)
        local left, right = text(date, 2.2, half, Blitbuffer.COLOR_WHITE),
            text(formatDurationCompact(item.duration), 2.2, half, Blitbuffer.COLOR_WHITE)
        local bar = Skin.frame{
            background = Skin.ink(), bordersize = 0,
            padding = 0, padding_left = pad, padding_right = pad,
            padding_top = math.floor(pad * 0.7), padding_bottom = math.floor(pad * 0.7),
            HorizontalGroup:new{ align = "center",
                left, HorizontalSpan:new{ width = body_w - left:getSize().w - right:getSize().w }, right },
        }
        local metrics = HorizontalGroup:new{ align = "top" }
        local col_w = math.floor(body_w / 4)
        for _i, m in ipairs({ { "PAGES", formatPages(item.pages) }, { "PG/H", (speed:gsub("pg/h", "")) },
                { "GAIN", formatProgressDelta(item.delta_progress) },
                { "TOTAL", formatProgressTotal(item.progress) } }) do
            metrics[#metrics + 1] = fixedCol(VerticalGroup:new{ align = "left",
                text(m[1], 1.4, col_w - pad), VerticalSpan:new{ width = Screen:scaleBySize(6) },
                text(m[2], 2.2, col_w - pad) }, col_w)
        end
        local first, last
        if item.ref_total and item.ref_total > 0 and item.first_page and item.last_page then
            first, last = item.first_page / item.ref_total, item.last_page / item.ref_total
        end
        local range = text("P. " .. formatRange(item.first_page, item.last_page, nil), 1.4, half)
        local body = VerticalGroup:new{ align = "left",
            metrics,
            VerticalSpan:new{ width = pad },
            RetroTrack:new{ first = first, last = last,
                dimen = Geom:new{ w = body_w, h = Screen:scaleBySize(9) } },
            VerticalSpan:new{ width = Screen:scaleBySize(3) },
            CenterContainer:new{ dimen = Geom:new{ w = body_w, h = range:getSize().h }, range },
        }
        return Skin.frame{ bordersize = border, padding = 0, color = Skin.ink(),
            VerticalGroup:new{ align = "left",
                bar,
                FrameContainer:new{ bordersize = 0, padding = pad, body },
            },
        }
    end

    -- Cards one under another, starting at y = 0; hits: the y range of each one
    local function retroRows(items, fonts, width, is_session)
        local rows, hits, y = VerticalGroup:new{ align = "left" }, {}, 0
        local gap = Screen:scaleBySize(7)
        for idx, item in ipairs(items) do
            if idx > 1 then
                rows[#rows + 1] = VerticalSpan:new{ width = gap }
                y = y + gap
            end
            local card = Skin.card(item, fonts, width, is_session)
            local h = card:getSize().h
            rows[#rows + 1] = card
            hits[#hits + 1] = { y_min = y, y_max = y + h, date = item.date }
            y = y + h
        end
        return rows, hits
    end

    -- How many cards fit in a height
    function Skin.cardsThatFit(item, fonts, width, height, is_session)
        local gap = Screen:scaleBySize(7)
        local h = Skin.card(item, fonts, width, is_session):getSize().h
        return math.max(1, math.floor((height + gap) / (h + gap)))
    end

    local function buildTableRows(stats_data, fonts, layout)
        local rows = VerticalGroup:new{ align = "left" }
        local today_iso = os.date("%Y-%m-%d")
        local gap = HorizontalSpan:new{ width = 2 * layout.column_gap }
        local pad = Size.padding.small or 4
        -- Where each row is, from the top of the rows (y_min .. y_max), so a tap can find its day
        local hits, y = {}, 0
        for idx, item in ipairs(stats_data) do
            -- today in bold, wherever it is (first or last row, by the order in use)
            local is_today = item.date == today_iso
            local value_face = (is_today and (fonts.cell_bold or fonts.cell)) or fonts.cell
            local function cell(text, face, color)
                return fixedCol(tableText(fonts, { text = text, face = face, fgcolor = color or COLOR_TEXT }, layout.col_width), layout.col_width)
            end

            local row = HorizontalGroup:new{
                align = "center",
                cell(formatDate(item.date), fonts.cell, COLOR_MUTED), gap,
                cell(formatDurationCompact(item.duration), value_face), gap,
                cell(item.pages and (formatPages(item.pages) .. "pg") or "-", value_face), gap,
                cell(formatSpeed(item.speed_pages, item.speed_secs), value_face), gap,
                cell(formatProgressDelta(item.delta_progress), value_face), gap,
                cell(formatProgressTotal(item.progress), fonts.cell, COLOR_MUTED), gap,
                cell(formatRange(item.first_page, item.last_page, nil), fonts.cell, COLOR_MUTED),
            }

            table.insert(rows, VerticalSpan:new{ height = pad })
            table.insert(rows, row)
            table.insert(rows, VerticalSpan:new{ height = pad })
            local row_h = 2 * pad + row:getSize().h
            table.insert(hits, { y_min = y, y_max = y + row_h, date = item.date })
            y = y + row_h
            if idx < #stats_data then
                local sep = buildRowSeparator(layout.full_width - 2 * layout.padding_h)
                table.insert(rows, sep)
                y = y + sep:getSize().h
            end
        end
        return rows, hits
    end

    -- Rows of the sessions of one day: the same columns as the days, with the start time instead of the date
    local function buildSessionRows(sessions, fonts, layout)
        local rows = VerticalGroup:new{ align = "left" }
        local gap = HorizontalSpan:new{ width = 2 * layout.column_gap }
        local pad = Size.padding.small or 4
        for idx, s in ipairs(sessions) do
            local face = s.current and (fonts.cell_bold or fonts.cell) or fonts.cell
            local function cell(text, color)
                return fixedCol(tableText(fonts, { text = text, face = face, fgcolor = color or COLOR_TEXT }, layout.col_width), layout.col_width)
            end
            local row = HorizontalGroup:new{
                align = "center",
                cell(s.current and _("Now") or os.date("%H:%M", s.start_time), COLOR_MUTED), gap,
                cell(formatDurationCompact(s.duration)), gap,
                cell(s.pages and (formatPages(s.pages) .. "pg") or "-"), gap,
                cell(formatSpeed(s.pages, s.read_secs or s.duration)), gap,
                cell(formatProgressDelta(s.delta_progress)), gap,
                cell(formatProgressTotal(s.progress), COLOR_MUTED), gap,
                cell(formatRange(s.first_page, s.last_page, nil), COLOR_MUTED),
            }
            table.insert(rows, VerticalSpan:new{ height = pad })
            table.insert(rows, row)
            table.insert(rows, VerticalSpan:new{ height = pad })
            if idx < #sessions then
                table.insert(rows, buildRowSeparator(layout.full_width - 2 * layout.padding_h))
            end
        end
        return rows
    end

    local function buildPaginationBar(fonts, layout, current_page, total_pages)
        local bar_h  = Screen:scaleBySize(44)
        local full_w = layout.full_width
        local can_prev = current_page > 1
        local can_next = current_page < total_pages
        local zone_w = math.floor(full_w / 5)
        local lbl_w  = full_w - zone_w * 4

        local function makeZone(label, enabled, w)
            return CenterContainer:new{
                dimen = Geom:new{ w = w, h = bar_h },
                tableText(fonts, {
                    text = label,
                    face = enabled and fonts.cell or fonts.header,
                }, w),
            }
        end

        local function makeSep()
            return LineWidget:new{
                dimen = Geom:new{ w = Size.line.thin, h = Screen:scaleBySize(24) },
                background = Blitbuffer.COLOR_LIGHT_GRAY,
            }
        end

        local page_lbl = tableText(fonts, {
            text = string.format("%d / %d", current_page, total_pages),
            face = fonts.cell,
        }, lbl_w)
        local lbl_zone = CenterContainer:new{
            dimen = Geom:new{ w = lbl_w, h = bar_h },
            page_lbl,
        }

        local bar = HorizontalGroup:new{ align = "center",
            makeZone("«", can_prev, zone_w), makeSep(),
            makeZone("‹", can_prev, zone_w), makeSep(),
            lbl_zone, makeSep(),
            makeZone("›", can_next, zone_w), makeSep(),
            makeZone("»", can_next, zone_w),
        }

        local frame = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE,
            bordersize = 0,
            padding = 0,
            bar,
        }

        local x0 = 0
        local x1 = zone_w
        local x2 = zone_w * 2
        local x3 = zone_w * 2 + lbl_w
        local x4 = x3 + zone_w

        local hits = {
            { enabled = can_prev, target = 1,                x_min = x0, x_max = x1 },
            { enabled = can_prev, target = current_page - 1, x_min = x1, x_max = x2 },
            { enabled = can_next, target = current_page + 1, x_min = x3, x_max = x4 },
            { enabled = can_next, target = total_pages,      x_min = x4, x_max = full_w },
        }
        return frame, hits
    end

    -- The sessions of one day, in a window over the table (a tap on a day of the table opens it).
    -- Any tap, swipe or key closes it
    local DaySessions = InputContainer:extend{
        modal = true,
        date = nil,     -- "YYYY-MM-DD"
        sessions = nil, -- the sessions of that day, newest first (shown in the order in use)
        fonts = nil,
        close_callback = nil, -- called after it is closed
    }

    function DaySessions:init()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self:build()
        if Device:isTouchDevice() then
            self.ges_events = {
                TapClose = { GestureRange:new{ ges = "tap", range = self.dimen } },
                SwipeClose = { GestureRange:new{ ges = "swipe", range = self.dimen } },
                TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = self.dimen } },
            }
        end
        if Device:hasKeys() then
            self.key_events = { AnyKeyPressed = { { Device.input.group.Any } } }
        end
    end

    -- Pixel skin: the sessions as cards, with pages when they do not fit
    function DaySessions:buildPixel()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local fonts = self.fonts
        local border = Size.border.window
        local pad = Screen:scaleBySize(8)
        local layout = buildLayout(sw - 2 * Size.margin.default - 2 * border, pad, 0)
        local width = layout.full_width - 2 * pad
        local list = inOrder(self.sessions)
        local n = #list
        local dur = 0
        for _i, s in ipairs(list) do dur = dur + (s.duration or 0) end
        local header = FrameContainer:new{ bordersize = 0, padding = pad,
            VerticalGroup:new{ align = "left",
                Skin.pixel(fonts, formatDate(self.date), 3, width),
                VerticalSpan:new{ width = Screen:scaleBySize(5) },
                Skin.pixel(fonts, string.format("%d %s | %s", n, n == 1 and "SESSION" or "SESSIONS",
                    formatDurationCompact(dur)), 1.7, width),
            },
        }
        local bar_h = Screen:scaleBySize(44)
        local avail = sh - 2 * Size.margin.default - 2 * border - header:getSize().h - bar_h - 2 * pad
        local per_page = Skin.cardsThatFit(list[1], fonts, width, avail, true)
        local total_pages = math.max(1, math.ceil(n / per_page))
        self.page = math.max(1, math.min(self.page or 1, total_pages))
        self.total_pages = total_pages
        local shown = {}
        for i = (self.page - 1) * per_page + 1, math.min(n, self.page * per_page) do shown[#shown + 1] = list[i] end
        local content = VerticalGroup:new{ align = "left",
            header,
            FrameContainer:new{ bordersize = 0, padding = 0, padding_left = pad, padding_right = pad,
                padding_bottom = pad, (retroRows(shown, fonts, width, true)) },
        }
        self.bar_hits, self.bar_frame = nil, nil
        if total_pages > 1 then
            self.bar_frame, self.bar_hits = buildPaginationBar(fonts, layout, self.page, total_pages)
            content[#content + 1] = self.bar_frame
        end
        self.frame = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE, bordersize = border, padding = 0, content,
        }
        self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, self.frame }
    end

    function DaySessions:turnTo(page)
        if page < 1 or page > (self.total_pages or 1) then return end
        local old = self.frame.dimen
        self.page = page
        self:build()
        UIManager:setDirty("all", "ui", old)
    end

    function DaySessions:build()
        if self.fonts.pixel_font then return self:buildPixel() end
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local border = Size.border.window
        local layout = buildLayout(sw - 2 * Size.margin.default - 2 * border, Size.padding.default, Screen:scaleBySize(4))
        local fonts = self.fonts
        local n = #self.sessions
        -- Totals of the day
        local dur, pages, delta = 0, nil, nil
        for _i, s in ipairs(self.sessions) do
            dur = dur + (s.duration or 0)
            if s.pages then pages = (pages or 0) + s.pages end
            if s.delta_progress then delta = (delta or 0) + s.delta_progress end
        end
        local totals = formatDurationCompact(dur)
        if pages then totals = totals .. " · " .. formatPages(pages) .. "pg" end
        if delta then totals = totals .. " · " .. formatProgressDelta(delta) end
        local headers = { _("START"), _("TIME"), _("PAGES"), _("SPEED"), _("DELTA"), _("TOTAL"), _("RANGE") }
        local content = VerticalGroup:new{
            align = "left",
            FrameContainer:new{
                bordersize = 0,
                padding_top = Size.padding.default,
                padding_bottom = Size.padding.default,
                padding_left = layout.padding_h,
                padding_right = layout.padding_h,
                VerticalGroup:new{
                    align = "left",
                    tableText(fonts, {
                        text = string.format("%s · %d %s", formatDate(self.date), n, n == 1 and _("session") or _("sessions")),
                        face = fonts.title_main, fgcolor = COLOR_TEXT,
                    }, layout.full_width - 2 * layout.padding_h, true),
                    VerticalSpan:new{ height = Size.padding.tiny or 2 },
                    tableText(fonts, { text = totals, face = fonts.title_author, fgcolor = COLOR_MUTED }, layout.full_width - 2 * layout.padding_h),
                },
            },
            buildTableHeader(fonts, layout, headers),
            FrameContainer:new{
                bordersize = 0,
                padding_top = Size.padding.small,
                padding_bottom = Size.padding.small,
                padding_left = layout.padding_h,
                padding_right = layout.padding_h,
                buildSessionRows(inOrder(self.sessions), fonts, layout),
            },
        }
        self.frame = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE,
            bordersize = border,
            padding = 0,
            content,
        }
        self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, self.frame }
    end

    -- Two fingers up or down: newest first <-> oldest first (here and in the table). Left / right: nothing
    function DaySessions:onTwoFingerSwipe(_, ges)
        if ges.direction == "north" or ges.direction == "south" then
            _oldest_first = not _oldest_first
            local old = self.frame.dimen
            self:build()
            -- the old frame area too: the new one has the same size, but it is cheap and safe
            UIManager:setDirty("all", "ui", old)
        end
        return true
    end

    function DaySessions:onShow()
        UIManager:setDirty(self, function()
            return "ui", self.frame.dimen or self.dimen
        end)
        return true
    end

    function DaySessions:onTapClose(_, ges)
        -- a tap on the page bar turns the page; anywhere else closes
        local bar = self.bar_frame and self.bar_frame.dimen
        if bar and ges and ges.pos and ges.pos.y >= bar.y and ges.pos.y < bar.y + bar.h
                and ges.pos.x >= bar.x and ges.pos.x < bar.x + bar.w then
            for _i, hit in ipairs(self.bar_hits) do
                local x = ges.pos.x - bar.x
                if hit.enabled and x >= hit.x_min and x <= hit.x_max then
                    self:turnTo(hit.target)
                    break
                end
            end
            return true
        end
        UIManager:close(self, "ui", self.frame.dimen or self.dimen)
        if self.close_callback then self.close_callback() end
        return true
    end
    -- Left / right: turn the pages when there are several; any other swipe closes
    function DaySessions:onSwipeClose(_, ges)
        local d = ges and ges.direction
        if (self.total_pages or 1) > 1 and (d == "west" or d == "east" or d == "north") then
            self:turnTo(self.page + (d == "east" and -1 or 1))
            return true
        end
        return self:onTapClose()
    end
    function DaySessions:onAnyKeyPressed() return self:onTapClose() end

    local ReadingStatsTable = InputContainer:extend{
        modal = true,
        ui = nil,
    }

    function ReadingStatsTable:init()
        local screen_w = Screen:getWidth()
        local screen_h = Screen:getHeight()
        self.screen_w = screen_w
        self.screen_h = screen_h

        self.fonts = {
            header  = Font:getFace("NotoSans-Regular.ttf", 14),
            cell    = Font:getFace("NotoSans-Regular.ttf", 15),
            cell_bold = Font:getFace("NotoSans-Bold.ttf", 15),
            title   = Font:getFace("NotoSans-Regular.ttf", 18),
            title_main = Font:getFace("NotoSans-Bold.ttf", 20),
            stat_value = Font:getFace("NotoSans-Bold.ttf", 17),
            stat_label = Font:getFace("NotoSans-Regular.ttf", 12),
            title_author = Font:getFace("NotoSans-Regular.ttf", 13),
            title_meta = Font:getFace("NotoSans-Regular.ttf", 14),
            meta    = Font:getFace("NotoSans-Regular.ttf", 15),
            session = Font:getFace("NotoSans-Regular.ttf", 16),
            session_bold = Font:getFace("NotoSans-Bold.ttf", 16),
            summary = Font:getFace("NotoSans-Regular.ttf", 15),
        }

        self.fonts.pixel_font = self.pixel_font
        self.layout = buildLayout(screen_w, self.pixel_font and Screen:scaleBySize(10) or Size.padding.default, Screen:scaleBySize(4))
        self.dimen = Geom:new{ w = screen_w, h = screen_h }
        self.stats_plugin = self.ui and self.ui.statistics
        if self.start_page then _current_page = self.start_page end
        self:buildContent()

        if Device:isTouchDevice() then
            self.ges_events.TapClose = {
                GestureRange:new{
                    ges = "tap",
                    range = self.dimen,
                }
            }
        end
        if Device:hasKeys() then
            self.key_events.AnyKeyPressed = { { Device.input.group.Any } }
        end
    end

    -- Everything the table shows from the database, read once per table: turning the pages of the
    -- table or rebuilding it to fit the screen only lays it out again
    function ReadingStatsTable:loadData()
        local t = debugTimer()
        -- The session in progress: snapshot taken by SessionBookMap.show() BEFORE insertDB() (insertDB()
        -- puts start_current_period back to "now", so read after it the session had no time and no pages).
        -- Without a snapshot (table used on its own), the old way: save it now and read the plugin
        local session = self.session
        local period_start, live_seconds
        if session then
            period_start = session.start
        else
            period_start = self.stats_plugin and self.stats_plugin.start_current_period
            if self.stats_plugin and self.stats_plugin.page_start_time then
                live_seconds = math.max(0, os.time() - self.stats_plugin.page_start_time)
            end
            if self.stats_plugin then
                self.stats_plugin:insertDB()
            end
            t("table: insertDB (save the session in progress)")
        end

        -- One connection for every query of the table (before: one per query, 4 opens and closes)
        local ok_open, conn = pcall(getDB)
        if not ok_open then conn = nil end -- then each query opens its own, as before

        local book_id = self.stats_plugin and self.stats_plugin.id_curr_book
        local session_stats = loadSessions(book_id, 365, conn)
        -- Every saved session on the stable scale in use now (e.g. saved with 1014 pages, read now with
        -- another number of characters per page): PAGES, SPEED and RANGE in pages of the same size.
        -- TOTAL and ΔPROG are shares of the book, they need no conversion
        local target_total = session and (session.now_ref_total or session.ref_total)
        if not (target_total and target_total > 0) then
            for i = #session_stats, 1, -1 do
                local rt = session_stats[i].ref_total
                if rt and rt > 0 then target_total = rt break end
            end
        end
        if target_total and target_total > 0 then
            for _i, s in ipairs(session_stats) do
                local rt = s.ref_total
                if rt and rt > 0 and rt ~= target_total then
                    local f = target_total / rt
                    local function conv(p)
                        if not p then return nil end
                        return math.max(1, math.min(target_total, math.floor(p * f + 0.5)))
                    end
                    if s.pages then s.pages = s.pages * f end
                    s.first_page = conv(s.first_page)
                    s.last_page = conv(s.last_page)
                    s.ref_total = target_total
                end
            end
        end
        local daily_stats = buildDailyStats(session_stats)

        -- the session in progress is not stored in wpm_stat_data yet: add it to today and the book totals
        -- (unless a row for it is already there, so it is never counted twice)
        local session_duration
        if session and session.duration then
            session_duration = session.duration
        else
            session_duration = getCurrentSessionDuration(book_id, period_start, conn) + (live_seconds or 0)
        end
        -- wall-clock time of the session in progress (never less than the time counted)
        local session_wall = session_duration
        if period_start then session_wall = math.max(session_duration, os.time() - period_start) end
        local session_stored = false
        if period_start then
            for _i, s in ipairs(session_stats) do
                if s.start_time >= period_start then session_stored = true break end
            end
        end
        -- Stable pages of the session in progress (the same range the map hatches)
        -- (on the scale of the saved sessions: stable_start / stable_cur, not screen pages)
        local cur_first, cur_last, cur_pages
        local s_start = session and (session.stable_start or session.start_ref)
        local s_cur = session and (session.stable_cur or session.cur_ref)
        if session and session.read_any and s_cur and s_start then
            cur_first = math.min(s_start, s_cur)
            cur_last = math.max(s_start, s_cur)
            -- as the plugin saves ref_pages: ref_end - ref_start (no +1)
            cur_pages = cur_last - cur_first
        end
        -- (stats._total_pages is NOT used here: it counts screen pages, it is what is saved as
        -- total_pages, the "screens" column; PAGES and SPEED count stable pages)
        local add_session = not session_stored and (session_duration > 0 or (cur_pages or 0) > 0)
        local new_day = false
        if add_session then
            -- into today's row (a new one if nothing is stored for today yet)
            local today = os.date("%Y-%m-%d")
            local first = daily_stats[1]
            if not (first and first.date == today) then
                new_day = true
                first = {
                    date = today,
                    duration = 0,
                    wall_duration = 0,
                    read_secs = 0,
                    progress = first and first.progress, -- last stored progress
                    delta_duration = 0,
                    speed_pages = 0,
                    speed_secs = 0,
                    sessions = 0,
                }
                table.insert(daily_stats, 1, first)
            end
            first.duration = first.duration + session_duration
            first.wall_duration = (first.wall_duration or first.duration - session_duration) + session_wall
            first.read_secs = first.read_secs + session_duration
            first.sessions = first.sessions + 1
            if cur_pages then
                first.pages = (first.pages or 0) + cur_pages
                first.speed_pages = first.speed_pages + cur_pages
                first.speed_secs = first.speed_secs + session_duration
                if cur_first and (first.first_page == nil or new_day) then first.first_page = cur_first end
                if cur_last then first.last_page = cur_last end
                first.ref_total = target_total or first.ref_total
            end
            -- Progress now: TOTAL, and its gain added to ΔPROG of today
            local progress_now = session and session.progress
            if progress_now then
                -- ΔPROG of the session in its own scale (start and end in stable pages); only without
                -- stable pages: progress now minus the last TOTAL
                local before = first.progress
                local gain = session.delta
                if gain == nil and before then gain = progress_now - before end
                if gain then
                    first.delta_progress = (first.delta_progress or 0) + gain
                    first.delta_duration = (first.delta_duration or 0) + session_duration
                end
                first.progress = progress_now
            end
            -- also in the session list (pages per session, avg / median session, pages per hour)
            -- (current, progress and delta_progress: for its row in the sessions of the day)
            table.insert(session_stats, {
                current = true,
                start_time = period_start or os.time(),
                date = today,
                duration = session_duration,
                wall_duration = session_wall,
                read_secs = session_duration,
                pages = cur_pages,
                first_page = cur_first,
                last_page = cur_last,
                ref_total = target_total,
                progress = session and session.progress,
                delta_progress = session and session.delta,
            })
        end

        local actual_book_time = getActualReadingTotal(book_id, conn)
        if add_session then
            actual_book_time = actual_book_time + session_duration
        end
        local days_read = getTotalDaysRead(book_id, conn)
        if new_day then days_read = days_read + 1 end
        if conn then pcall(conn.close, conn) end
        t("table: queries")

        self._data = {
            session_stats = session_stats,
            daily_stats = daily_stats,
            session_duration = session_duration,
            session_pages = cur_pages, -- stable pages of the session in progress (nil without stable pages)
            actual_book_time = actual_book_time,
            days_read = days_read,
            book_title = getBookTitle(self.ui),
            book_author = getBookAuthor(self.ui),
        }
    end

    -- Book progress by reading day, drawn like the graph of the year: stacks of blocks. Hollow blocks:
    -- already read before that day; solid: added that day. Dashed line: where the book is now
    local ProgressChart = Widget:extend{}
    function ProgressChart:getSize() return self.dimen end
    function ProgressChart:paintTo(bb, x, y)
        local w, h = self.dimen.w, self.dimen.h
        local ink, white = Skin.ink(), Blitbuffer.COLOR_WHITE
        bb = Skin.canvas(bb)
        local dot = Skin.dot(1.4) -- the dot of the small letters
        local count = #self.days
        if count == 0 then return end
        local label_h = self.days[1].label:getSize().h
        local mark_h = Screen:scaleBySize(4)
        local base = y + h - label_h - mark_h - 2
        -- no scale: each stack carries its percentage, so room for it is kept above the plot
        local plot_h = base - y - label_h - 2 * dot

        -- the blocks: one wide rectangle per row, 20 rows for the whole book (10 on a low graph)
        local slot = math.floor(w / self.slots)
        local rows = plot_h >= 20 * 6 and 20 or 10
        local pitch = math.max(3, math.floor(plot_h / rows))
        local side = pitch - math.max(1, math.floor(pitch / 5)) -- height of a block
        local bw = math.max(3, math.floor(slot * 0.7))
        local border = math.max(1, math.floor(side / 6))

        local function rows_of(value)
            return math.floor(math.max(0, math.min(1, value)) * rows + 0.5)
        end
        -- with many days: the percentages lose the "%" and, when still too tight, get smaller dots; the day
        -- numbers are written every other day
        local full_fits, short_fits, day_fits = true, true, true
        for _, day in ipairs(self.days) do
            if day.value:getSize().w > slot - 3 * dot then full_fits = false end
            if day.short:getSize().w > slot - 3 * dot then short_fits = false end
            if day.label:getSize().w > slot - dot then day_fits = false end
        end
        local tops = {}
        for i, day in ipairs(self.days) do
            local left = x + (i - 1) * slot
            local stack_x = left + math.floor((slot - bw) / 2)
            local now, before = rows_of(day.progress), rows_of(day.previous)
            -- a day with something read always shows one solid square
            if day.progress > day.previous then
                now = math.max(now, 1)
                before = math.min(before, now - 1)
            end
            for r = 1, now do
                local yy = base - r * pitch
                bb:paintRect(stack_x, yy, bw, side, ink)
                if r <= before and side > 2 * border then
                    bb:paintRect(stack_x + border, yy + border, bw - 2 * border, side - 2 * border, white)
                end
            end
            tops[i] = base - now * pitch
            -- axis mark at the start of each day, and its number (counting back from the last one)
            bb:paintRect(left, base, 2, mark_h, ink)
            if day_fits or (count - i) % 2 == 0 then
                local lw = day.label:getSize().w
                day.label:paintTo(bb, left + math.floor((slot - lw) / 2), base + mark_h + 2)
            end
        end
        bb:paintRect(x, base, w, 2, ink)

        -- the percentages, from the last day backwards: one that would run into the next one is left out
        local free_until = x + w
        for i = count, 1, -1 do
            local day = self.days[i]
            local label = full_fits and day.value or short_fits and day.short or day.tiny
            local size = label:getSize()
            local xx = x + (i - 1) * slot + math.floor((slot - size.w) / 2)
            xx = math.max(x, math.min(xx, x + w - size.w))
            if xx + size.w <= free_until then
                label:paintTo(bb, xx, tops[i] - size.h - dot)
                free_until = xx - dot
            end
        end
    end

    -- Twenty blocks: the whole book
    local Blocks = Widget:extend{}
    function Blocks:getSize() return self.dimen end
    function Blocks:paintTo(bb, x, y)
        bb = Skin.canvas(bb)
        local count, gap = 20, Screen:scaleBySize(3)
        local bw = math.floor((self.dimen.w - (count - 1) * gap) / count)
        local full = math.floor(math.max(0, math.min(1, self.progress)) * count + 0.001)
        for i = 1, count do
            local xx = x + (i - 1) * (bw + gap)
            bb:paintRect(xx, y, bw, self.dimen.h, Skin.ink())
            if i > full then
                bb:paintRect(xx + 2, y + 2, bw - 4, self.dimen.h - 4, Blitbuffer.COLOR_WHITE)
            end
        end
    end

    -- Page 1 of the pixel skin: the book at a glance. It fills exactly `height`; the graph
    -- takes what the rest leaves free (and is left out when there is no room for it)
    function ReadingStatsTable:buildSummaryPage(width, height)
        local d, fonts = self._data, self.fonts
        local days = d.daily_stats
        local gap = Screen:scaleBySize(10)
        local small = Screen:scaleBySize(4)
        local function text(value, size, w, color)
            return Skin.pixel(fonts, value, size, w, color)
        end
        local function space(h) return VerticalSpan:new{ width = h } end

        local progress = tonumber(days[1] and days[1].progress) or 0
        local speed = getOverallSpeed(d.session_stats)
        local recent = getFilteredSessionStatsByDates(d.session_stats, days)
        local pages_read = 0
        for _i, row in ipairs(d.session_stats) do pages_read = pages_read + (row.pages or 0) end

        local big = text(formatProgressTotal(progress), 5, math.floor(width * 0.62))
        local side_w = width - big:getSize().w - gap
        local now = VerticalGroup:new{ align = "right",
            text("THIS SESSION", 1.4, side_w), space(small),
            text(formatDurationCompact(d.session_duration), 2.8, side_w), space(small),
            text(d.session_pages and (formatPages(d.session_pages) .. " PAGES") or "-", 1.7, side_w),
        }
        local hero = HorizontalGroup:new{ align = "center",
            big, HorizontalSpan:new{ width = width - big:getSize().w - now:getSize().w }, now }

        -- rows of three framed numbers
        local function tiles(items, vpad)
            local border = Skin.dot(1.2)
            local tile_w = math.floor((width - 2 * small) / 3)
            local content_w = tile_w - 2 * border - 2 * small
            local row = HorizontalGroup:new{ align = "top" }
            for i, item in ipairs(items) do
                if i > 1 then row[#row + 1] = HorizontalSpan:new{ width = small } end
                local value = text(item[2], 2.6, content_w)
                local name = text(item[1], 1.4, content_w)
                row[#row + 1] = Skin.frame{ bordersize = border, padding = small, color = Skin.ink(),
                    padding_top = vpad, padding_bottom = vpad,
                    VerticalGroup:new{ align = "left",
                        fixedCol(name, content_w), space(Screen:scaleBySize(8)), fixedCol(value, content_w) } }
            end
            return row
        end

        local function numberRows(vpad)
        return VerticalGroup:new{ align = "left",
            tiles({ { "PAGES READ", formatPages(pages_read) }, { "PAGES / HOUR", speed and string.format("%.0f", speed) or "-" },
                { "DAYS READ", tostring(d.days_read) } }, vpad), space(small),
            tiles({ { "READING TIME", formatDurationCompact(d.actual_book_time) },
                { "SESSION TIME", formatDurationCompact(sumWallDuration(days)) },
                { "DAILY AVG", formatDurationCompact(getDailyAverageSeconds(days)) } }, vpad), space(small),
            tiles({ { "AVG SESSION", formatAvgSessionLength(recent) }, { "MEDIAN", getMedianSessionLength(recent) },
                { "LONGEST", getMaxSessionLength(recent) } }, vpad), space(small),
            tiles({ { "PAGES / SESSION", getPagesPerSession(recent) },
                { "PROGRESS / HOUR", (function()
                    local v = getProgressEfficiency(days)
                    return v == "-" and v or (v .. "%")
                end)() },
                { "LAST DAY GAIN", formatProgressDelta(days[1] and days[1].delta_progress) } }, vpad),
        }
        end
        local numbers = numberRows(small)

        local top = VerticalGroup:new{ align = "left",
            hero, space(gap),
            Blocks:new{ progress = progress, dimen = Geom:new{ w = width, h = Screen:scaleBySize(16) } },
            space(gap),
        }

        -- today's card (the last day read when there is nothing today), under the progress bar.
        -- Left out on a screen too low for it
        self._summary_hit = nil
        if days[1] then
            local card = Skin.card(days[1], fonts, width, false)
            local card_h = card:getSize().h
            local y = top[1]:getSize().h + gap + Screen:scaleBySize(16) + gap
            if y + card_h + gap + numbers:getSize().h <= height then
                top[#top + 1] = card
                top[#top + 1] = space(gap)
                top:resetLayout()
                self._summary_hit = { y_min = y, y_max = y + card_h, date = days[1].date }
            end
        end

        local chart_title = text("PROGRESS BY READING DAY", 1.4, width)
        local chart_h = height - top:getSize().h - numbers:getSize().h
            - chart_title:getSize().h - small - 2 * gap
        if chart_h >= Screen:scaleBySize(60) then
            -- a graph of moderate height; on tall screens the room left over goes to the
            -- framed numbers (more air inside) and to the space around the graph
            local max_h = math.floor(self.screen_h * 0.22)
            local around = 0
            if chart_h > max_h then
                local extra = chart_h - max_h
                chart_h = max_h
                local more = math.floor(extra * 0.6 / 8) -- 4 rows, top and bottom
                numbers = numberRows(small + more)
                around = math.floor((extra - 8 * more) / 2)
                top[#top + 1] = space(around)
            end
            local max_days = 30
            local bars = {}
            for i = math.min(#days, max_days), 1, -1 do
                local day, previous = days[i], days[i + 1]
                if day.progress then
                    bars[#bars + 1] = {
                        progress = day.progress,
                        previous = previous and previous.progress or (day.progress - (day.delta_progress or 0)),
                        label = text(day.date:sub(-2), 1.4),
                        value = text(string.format("%.0f%%", day.progress * 100), 1.4),
                        short = text(string.format("%.0f", day.progress * 100), 1.4),
                        tiny = text(string.format("%.0f", day.progress * 100), 1),
                    }
                end
            end
            top[#top + 1] = chart_title
            top[#top + 1] = space(small)
            top[#top + 1] = ProgressChart:new{ days = bars, slots = math.max(14, #bars),
                dimen = Geom:new{ w = width, h = chart_h } }
            top[#top + 1] = space(2 * gap + around)
        end
        top[#top + 1] = numbers
        -- top was measured above, before the last widgets were added: KOReader keeps that
        -- size and the offsets of its children, so they have to be computed again
        top:resetLayout()
        return top
    end

    -- The pixel skin, in pages: 1 = summary, 2.. = the reading days as cards. The page bar
    -- is always at the bottom of the screen, in the same place
    function ReadingStatsTable:buildDashboard()
        local d, fonts = self._data, self.fonts
        local pad = self.layout.padding_h
        local width = self.layout.full_width - 2 * pad
        local list = inOrder(d.daily_stats)
        self._built_oldest_first = _oldest_first

        -- black band with the title (native text when it has accents: the pixel letters have none)
        local function band(subtitle)
            local white = Blitbuffer.COLOR_WHITE
            local title = Skin.pixel(fonts, d.book_title, 2.6, width, white)
            if not title then
                title = TextWidget:new{ text = d.book_title, face = fonts.title_main, max_width = width,
                    fgcolor = white }
            end
            return Skin.frame{ background = Skin.ink(), bordersize = 0,
                padding = 0, padding_left = pad, padding_right = pad, padding_top = pad, padding_bottom = pad,
                VerticalGroup:new{ align = "left",
                    LeftContainer:new{ dimen = Geom:new{ w = width, h = title:getSize().h }, title },
                    VerticalSpan:new{ width = Screen:scaleBySize(5) },
                    (function()
                        local hint = Skin.pixel(fonts, "CLASSIC >", 1.4, nil, white)
                        local left = Skin.pixel(fonts, subtitle, 1.4, width - hint:getSize().w - pad, white)
                        return HorizontalGroup:new{ align = "center", left,
                            HorizontalSpan:new{ width = width - left:getSize().w - hint:getSize().w }, hint }
                    end)(),
                },
            }
        end

        local bar_h = Screen:scaleBySize(44)
        local band_h = band("A"):getSize().h
        local body_h = self.screen_h - band_h - bar_h - 2 * pad - Size.line.medium
        local per_page = list[1] and Skin.cardsThatFit(list[1], fonts, width, body_h, false) or 1
        local total_pages = 1 + math.ceil(#list / per_page)
        _current_page = math.max(1, math.min(_current_page, total_pages))

        local subtitle, body, hits
        if _current_page == 1 then
            local author = d.book_author or ""
            subtitle = (author ~= "" and not author:find("[\128-\255]")) and author or "READING SUMMARY"
            body = self:buildSummaryPage(width, body_h)
            hits = { self._summary_hit }
        else
            local shown = {}
            local first = (_current_page - 2) * per_page + 1
            for i = first, math.min(#list, first + per_page - 1) do shown[#shown + 1] = list[i] end
            subtitle = string.format("DAILY LOG | %s | TAP A DAY", _oldest_first and "OLDEST FIRST" or "NEWEST FIRST")
            body, hits = retroRows(shown, fonts, width, false)
        end

        local header = band(subtitle)
        -- top right corner of the band: to the original table (see SessionBookMap:onTap)
        self._switch_hit = { x_min = math.floor(self.screen_w * 0.75), y_max = header:getSize().h }
        local rows_top = header:getSize().h + pad
        self._row_hits = {}
        for _i, hit in ipairs(hits) do
            table.insert(self._row_hits, { y_min = rows_top + hit.y_min, y_max = rows_top + hit.y_max, date = hit.date })
        end

        local content = VerticalGroup:new{ align = "left",
            header,
            FrameContainer:new{ bordersize = 0, padding = 0, padding_left = pad, padding_right = pad,
                padding_top = pad,
                LeftContainer:new{ dimen = Geom:new{ w = width, h = body:getSize().h }, body } },
        }
        local used = header:getSize().h + pad + body:getSize().h
        local free = self.screen_h - used - bar_h - Size.line.medium
        if free > 0 then content[#content + 1] = VerticalSpan:new{ width = free } end
        self._pagination_bar_y = used + math.max(0, free)
        local bar, bar_hits = buildPaginationBar(fonts, self.layout, _current_page, total_pages)
        content[#content + 1] = bar
        content[#content + 1] = LineWidget:new{
            dimen = Geom:new{ w = self.layout.full_width, h = Size.line.medium },
            background = Blitbuffer.COLOR_BLACK,
        }
        self._pagination_hits = total_pages > 1 and bar_hits or nil
        self._popup_bottom_y = self._pagination_bar_y + bar:getSize().h + Size.line.medium
        self._chart_hit, self._xh_hit = nil, nil

        self.popup_frame = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE, bordersize = 0, radius = 0, padding = 0,
            width = self.screen_w, content,
        }
        self[1] = self.popup_frame
    end

    -- Page to go to when the order changes: the first one with days
    function ReadingStatsTable:firstPage()
        return (self.pixel_font and _current_page > 1) and 2 or 1
    end

    function ReadingStatsTable:buildContent()
        if not self._data then self:loadData() end
        if self.fonts.pixel_font then return self:buildDashboard() end
        local t = debugTimer()
        local d = self._data
        local session_stats = d.session_stats
        local daily_stats = d.daily_stats
        local session_duration = d.session_duration
        local actual_book_time = d.actual_book_time
        local days_read = d.days_read
        local book_title = d.book_title
        local book_author = d.book_author

        local all_stats = daily_stats

        -- the rows in the order in use (all_stats stays newest first: the summary reads its first day)
        local display_stats = inOrder(all_stats)
        self._built_oldest_first = _oldest_first

        local total_rows = #display_stats
        -- rows per page: at most ROWS_PER_PAGE, fewer when they do not fit on the screen (see below)
        local rows_per_page = self.rows_per_page or ROWS_PER_PAGE
        local total_pages = math.max(1, math.ceil(total_rows / rows_per_page))
        local has_pagination = total_rows > rows_per_page

        if _current_page > total_pages then _current_page = total_pages end
        if _current_page < 1 then _current_page = 1 end

        local page_start = (_current_page - 1) * rows_per_page + 1
        local page_end   = math.min(page_start + rows_per_page - 1, total_rows)
        local stats_data = {}
        for i = page_start, page_end do
            table.insert(stats_data, display_stats[i])
        end

        local inner_w = self.layout.full_width - 2 * self.layout.padding_h
        local fonts = self.fonts

        -- small grey label over the value, in a column of the given width
        local function statBlock(value, label, width)
            return LeftContainer:new{
                dimen = Geom:new{ w = width, h = 0 },
                VerticalGroup:new{
                    align = "left",
                    tableText(fonts, { text = label, face = fonts.stat_label, fgcolor = COLOR_MUTED }, width),
                    tableText(fonts, { text = value, face = fonts.stat_value, fgcolor = COLOR_TEXT }, width, true),
                },
            }
        end
        local function statRow(blocks)
            local col_w = math.floor(inner_w / #blocks)
            local row = HorizontalGroup:new{ align = "top" }
            local h = 0
            for _i, b in ipairs(blocks) do
                local w = statBlock(b[1], b[2], col_w)
                h = math.max(h, w[1]:getSize().h)
                row[#row + 1] = w
            end
            for _i, w in ipairs(row) do w.dimen.h = h end
            return row
        end

        local total_book_time = sumWallDuration(daily_stats)

        -- title and author
        local title = VerticalGroup:new{
            align = "left",
            TextWidget:new{
                text = wrapTitle(book_title, 28, 2),
                face = fonts.title_main, fgcolor = COLOR_TEXT,
            },
            VerticalSpan:new{ height = Size.padding.tiny or 2 },
            TextWidget:new{
                text = book_author or "",
                face = fonts.title_author, fgcolor = COLOR_MUTED,
            },
        }

        -- the book in three numbers
        -- stable pages read in all the sessions (ref_pages of each one, the session in progress included; the old sessions
        -- that saved none are not counted)
        local total_pages_read = 0
        for _i, row in ipairs(session_stats) do
            total_pages_read = total_pages_read + (row.pages or 0)
        end
        local book_row = statRow{
            { string.format("%dd", days_read), _("Days Read") },
            { formatDurationCompact(total_book_time), _("Total session time") },
            { formatDurationCompact(actual_book_time), _("Actual reading total") },
            { formatPages(total_pages_read), _("Pages read") },
        }

        local all_time = sumDuration(all_stats)
        local visible_speed = "-"
        local overall_pph = getOverallSpeed(session_stats)
        if overall_pph then
            visible_speed = string.format("%.0fpg/h", overall_pph)
        end
        local daily_avg_seconds = getDailyAverageSeconds(all_stats)
        local visible_sessions = getFilteredSessionStatsByDates(session_stats, all_stats)
        local avg_session_minutes = formatAvgSessionLength(visible_sessions)
        local med_session_minutes = getMedianSessionLength(visible_sessions)
        local max_session_minutes = getMaxSessionLength(visible_sessions)
        local pages_per_session = getPagesPerSession(visible_sessions)
        local progress_efficiency = getProgressEfficiency(all_stats)

        -- habits: time per day and per session, then speed
        local habits_row = statRow{
            { formatDurationCompact(daily_avg_seconds), _("Daily avg") },
            { max_session_minutes, _("Max session") },
            { avg_session_minutes, _("Avg session") },
            { med_session_minutes, _("Med session") },
        }
        local speed_row = statRow{
            { visible_speed, _("Pages per hour") },
            { pages_per_session == "-" and "-" or (pages_per_session .. "pg"), _("Pages per session") },
            { progress_efficiency == "-" and "-" or (progress_efficiency .. "%/h"), _("Progress per hour") },
        }

        local stats_widget = VerticalGroup:new{
            align = "left",
            book_row,
            VerticalSpan:new{ height = Size.padding.default },
            habits_row,
            VerticalSpan:new{ height = Size.padding.default },
            speed_row,
        }

        local session_text = formatSeconds(session_duration)
        if d.session_pages then session_text = session_text .. "  ·  " .. formatPages(d.session_pages) .. "pg" end
        local session_widget = HorizontalGroup:new{
            align = "center",
            tableText(fonts, { text = _("This session") .. "  ", face = fonts.session, fgcolor = COLOR_MUTED }, math.floor(inner_w * 0.4)),
            tableText(fonts, { text = session_text, face = fonts.session_bold, fgcolor = COLOR_TEXT }, math.floor(inner_w * 0.6), true),
        }

        local note_widget = tableText(fonts, {
            text = _("PAGES and SPEED count stable pages"),
            face = fonts.stat_label, fgcolor = COLOR_MUTED,
        }, inner_w)

        local summary_widget = tableText(fonts, {
            text = string.format("%s: %s · %s %s · %s %s",
                _("Summary"),
                formatDurationCompact(all_time),
                formatProgressTotal((all_stats[1] and all_stats[1].progress) or 0), _("total"),
                formatProgressDelta((all_stats[1] and all_stats[1].delta_progress) or 0), _("gain")),
            face = fonts.summary, fgcolor = COLOR_MUTED,
        }, inner_w)

        local summary_block = VerticalGroup:new{
            align = "left",
            summary_widget,
            VerticalSpan:new{ height = Size.padding.tiny or 2 },
            note_widget,
        }
        local xh_button_w -- no x-height button (the window opens with a long press on the table)

        local header = buildTableHeader(self.fonts, self.layout)
        local rows, row_hits = buildTableRows(stats_data, self.fonts, self.layout)

        local table_content = VerticalGroup:new{ align = "left" }

        local function makeFrame(widget, pt, pb)
            return FrameContainer:new{
                background = Blitbuffer.COLOR_WHITE,
                bordersize = 0,
                padding_top = pt,
                padding_bottom = pb,
                padding_left = self.layout.padding_h,
                padding_right = self.layout.padding_h,
                widget,
            }
        end

        local title_frame = makeFrame(title, Size.padding.large or Size.padding.default, Size.padding.default)
        local stats_frame = makeFrame(stats_widget, 0, Size.padding.default)
        local session_frame = makeFrame(session_widget, Size.padding.small, Size.padding.default)
        local rows_frame = makeFrame(rows, Size.padding.small, Size.padding.small)
        local summary_frame = makeFrame(summary_block, Size.padding.default, Size.padding.default)

        table.insert(table_content, title_frame)
        table.insert(table_content, stats_frame)
        table.insert(table_content, session_frame)
        table.insert(table_content, header)
        table.insert(table_content, rows_frame)
        table.insert(table_content, summary_frame)

        local current_y = title_frame:getSize().h + stats_frame:getSize().h
            + session_frame:getSize().h + header:getSize().h + rows_frame:getSize().h + summary_frame:getSize().h

        -- The day rows on the screen (the table is drawn from the top of the screen), for a tap on a day
        local rows_top = title_frame:getSize().h + stats_frame:getSize().h + session_frame:getSize().h
            + header:getSize().h + Size.padding.small -- the padding_top of rows_frame
        self._row_hits = {}
        for _i, hit in ipairs(row_hits) do
            table.insert(self._row_hits, { y_min = rows_top + hit.y_min, y_max = rows_top + hit.y_max, date = hit.date })
        end

        self._chart_hit = nil

        -- The x-height button: the right end of the summary row
        if xh_button_w then
            local summary_top = rows_top - Size.padding.small + rows_frame:getSize().h
            self._xh_hit = {
                x_min = self.layout.full_width - self.layout.padding_h - xh_button_w - Size.padding.default,
                y_min = summary_top,
                y_max = summary_top + summary_frame:getSize().h,
            }
        else
            self._xh_hit = nil
        end

        if has_pagination then
            local sep_line = LineWidget:new{
                dimen = Geom:new{ w = self.layout.full_width, h = Size.line.thin },
                background = Blitbuffer.COLOR_LIGHT_GRAY,
            }
            local pagination_frame, hits = buildPaginationBar(self.fonts, self.layout, _current_page, total_pages)

            self._pagination_hits = hits
            self._pagination_bar_y = current_y + sep_line:getSize().h

            table.insert(table_content, sep_line)
            table.insert(table_content, pagination_frame)

            current_y = self._pagination_bar_y + pagination_frame:getSize().h
        else
            self._pagination_hits = nil
            self._pagination_bar_y = nil
        end

        local bottom_line = LineWidget:new{
            dimen = Geom:new{ w = self.layout.full_width, h = Size.line.medium },
            background = Blitbuffer.COLOR_BLACK,
        }
        table.insert(table_content, bottom_line)

        self._popup_bottom_y = current_y + bottom_line:getSize().h

        -- Taller than the screen: the summary and the page bar would be cut off at the bottom. Fewer
        -- rows per page, so everything fits (the pages are then turned with the page bar or with
        -- two fingers left / right), and build again.
        local excess = self._popup_bottom_y - self.screen_h
        if excess > 0 and rows_per_page > 1 and #stats_data > 0 then
            local row_h = math.max(1, rows_frame:getSize().h / #stats_data)
            local fewer = math.max(1, math.ceil(excess / row_h))
            -- the first row shown stays on the new page
            local first_row = page_start
            self.rows_per_page = math.max(1, rows_per_page - fewer)
            _current_page = math.floor((first_row - 1) / self.rows_per_page) + 1
            t("table: layout too tall, built again with " .. self.rows_per_page .. " rows")
            return self:buildContent()
        end

        self.popup_frame = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE,
            bordersize = 0,
            radius = 0,
            padding = 0,
            width = self.screen_w,
            table_content,
        }

        self[1] = self.popup_frame
        t("table: layout")
    end

    function ReadingStatsTable:onShow()
        -- "ui" repaints only what changed, without the black flash of a full refresh
        UIManager:setDirty(self, function()
            return "ui", self.dimen
        end)
        return true
    end

    -- Changes the page of the table in place (no close and reopen, so one single refresh)
    function ReadingStatsTable:goToPage(target)
        _current_page = target
        self:buildContent()
        UIManager:setDirty(self, function()
            return "ui", self.dimen
        end)
    end

    -- true when (x, y) is on the x-height button
    function ReadingStatsTable:isXHeightButtonAt(x, y)
        local h = self._xh_hit
        return h and x >= h.x_min and y >= h.y_min and y < h.y_max or false
    end

    -- Day ("YYYY-MM-DD") of the table row at screen y, or nil
    function ReadingStatsTable:getDayAt(y)
        for _i, hit in ipairs(self._row_hits or {}) do
            if y >= hit.y_min and y < hit.y_max then return hit.date end
        end
    end

    -- Shows the sessions of a day over the table, newest first (the session in progress included).
    -- false when the day has none
    -- close_callback (optional): called after the window is closed (the table can then follow a change of order
    -- made in it, see orderChanged)
    function ReadingStatsTable:showDaySessions(date, close_callback)
        local list = {}
        for _i, s in ipairs(self._data and self._data.session_stats or {}) do
            if s.date == date then table.insert(list, 1, s) end
        end
        if #list == 0 then return false end
        UIManager:show(DaySessions:new{ date = date, sessions = list, fonts = self.fonts, close_callback = close_callback })
        return true
    end

    -- Newest first <-> oldest first; the table is built again from its first page
    function ReadingStatsTable:toggleOrder()
        _oldest_first = not _oldest_first
        self:goToPage(self:firstPage())
    end

    -- true when the order was changed (in the window of a day) after the table was built
    function ReadingStatsTable:orderChanged()
        return self._built_oldest_first ~= _oldest_first
    end

    function ReadingStatsTable:onTapClose(arg, ges_ev)
        if ges_ev and ges_ev.pos then
            local tx = ges_ev.pos.x
            local ty = ges_ev.pos.y

            local bar_y = self._pagination_bar_y or 0
            local popup_bot = self._popup_bottom_y or 0

            local day = self:getDayAt(ty)
            if day then
                self:showDaySessions(day, function()
                    if self:orderChanged() then self:goToPage(self:firstPage()) end
                end)
                return true
            end

            if ty <= popup_bot then
                if ty >= bar_y and self._pagination_hits then
                    for _, hit in ipairs(self._pagination_hits) do
                        if hit.enabled and tx >= hit.x_min and tx <= hit.x_max then
                            self:goToPage(hit.target)
                            return true
                        end
                    end
                    return true
                end
                return true
            end
        end

        UIManager:close(self)
        return true
    end

    function ReadingStatsTable:onAnyKeyPressed()
        UIManager:close(self)
        return true
    end

    function ReadingStatsTable:onCloseWidget()
        UIManager:setDirty(nil, "ui")
    end

    return ReadingStatsTable
end)()

-- Reading history table (embedded above), shown full screen as the first view.
-- Its own popup is not shown: only its content is put here, and its page bar is handled by us.
function SessionBookMap:showTable(target_page)
    if not self.history_table then
        -- Always start on the first page of the table (it remembers the last page used otherwise)
        local ok2, tbl = xpcall(function() return ReadingStatsTable:new{ ui = self.ui, start_page = 1, session = self.session, pixel_font = self.pixel_font,
                                                      on_xheight = function() self:showXHeight() end } end,
            debug and debug.traceback or tostring)
        if not ok2 or not tbl then
            error(tbl or "ReadingStatsTable:new returned nothing", 0)
        end
        self.history_table = tbl
    elseif target_page then
        -- goToPage() rebuilds its content (its own refresh is ignored: it is not shown by itself)
        self.history_table:goToPage(target_page)
    end
    self.view_widget = nil
    -- Only as tall as its content, at the top: the page of the book (or the file manager) stays
    -- visible below it, so this map does not cover the whole screen while the table is shown
    self.covers_fullscreen = false
    self[1] = self.history_table.popup_frame
    -- "all": what is below is repainted too (the page changes the height of the table)
    UIManager:setDirty("all", "ui", self.dimen)
    return true
end

-- Top right corner of the table, when the map was opened with the pixel dashboard: dashboard <-> original
-- table. false when the tap is somewhere else
function SessionBookMap:switchTableSkin(x, y)
    local t = self.history_table
    if not (self.pixel_skin and t) then return false end
    local zone
    if self.pixel_font then
        zone = t._switch_hit
    else
        zone = { x_min = math.floor(Screen:getWidth() * 0.75), y_max = Screen:scaleBySize(60) }
    end
    if not (zone and x >= zone.x_min and y < zone.y_max) then return false end
    if self.pixel_font then self.pixel_font = nil else self.pixel_font = self.pixel_skin end
    self.history_table = nil -- built again with the other look, from its first page
    self:showTable()
    return true
end

-- Table page bar: page to go to for a tap at (x, y), or nil (and whether the tap was on the bar)
function SessionBookMap:getTablePageAt(x, y)
    local t = self.history_table
    if not (t and t._pagination_hits and t._pagination_bar_y) then return nil, false end
    if y < t._pagination_bar_y or y > (t._popup_bottom_y or 0) then return nil, false end
    for _, hit in ipairs(t._pagination_hits) do
        if hit.enabled and x >= hit.x_min and x <= hit.x_max then
            return hit.target, true
        end
    end
    return nil, true
end

-- Next table page (after the last one, the first one), or the previous one
function SessionBookMap:scrollTable(dir)
    local hits = self.history_table and self.history_table._pagination_hits
    if not hits then return end
    local target
    if dir > 0 then
        if hits[3].enabled then target = hits[3].target elseif hits[1].enabled then target = 1 end
    else
        if hits[2].enabled then target = hits[2].target end
    end
    if target then self:showTable(target) end
end

function SessionBookMap:refreshView()
    if not VIEW_TITLES[self.view_mode] then self.view_mode = "table" end
    if self.view_mode == "table" then
        local ok, shown = pcall(self.showTable, self)
        if ok and shown then return end
        logger.warn("SessionBookMap: reading history table error:", shown)
        UIManager:show(InfoMessage:new{
            text = "Reading history table error:\n" .. tostring(shown or "it could not be built"):sub(1, 600),
        })
        self.view_mode = "grid" -- table not available: go on with the grid
    end
    -- The other views: made the first time one is shown
    if not self:ensureMapReady() then
        if self.view_mode ~= "table" and self.history_table then
            self.view_mode = "table"
            return self:showTable()
        end
        -- neither the table nor the other views: only when opening (the table failed in init()), and the
        -- xpcall of onShowSessionBookMap shows it
        error("the session map could not be built", 0)
    end
    local t = debugTimer()
    -- The other views cover the whole screen
    self.covers_fullscreen = true
    self.title_bar:setTitle(VIEW_TITLES[self.view_mode], true)
    local class = VIEW_CLASSES[self.view_mode]
    if class then
        self.view_widget = class:new{
            width = self.dimen.w,
            height = self.crop_height,
            parent = self,
        }
        self:buildFrame(self.view_widget)
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    else
        self.view_widget = nil
        self:buildFrame(self.cropping_widget)
        self:update()
    end
    t("view " .. self.view_mode .. " built")
end

-- Debug timing: the paint of the map. The first one also prints the time from the start of show() until
-- the paint is over, so what happens between show() and the screen (UIManager, the repaint of what is below
-- with "all") is measured too
function SessionBookMap:paintTo(bb, x, y)
    if not DEBUG_TIMES then return InputContainer.paintTo(self, bb, x, y) end
    local start = UITime.now()
    InputContainer.paintTo(self, bb, x, y)
    logger.dbg(string.format("SessionBookMap: paint (%s) %.1f ms", self.view_mode,
        UITime.to_ms(UITime.since(start))))
    if self._show_start then
        logger.dbg(string.format("SessionBookMap: from show() to the end of the first paint %.1f ms",
            UITime.to_ms(UITime.since(self._show_start))))
        self._show_start = nil
    end
end

function SessionBookMap:setView(mode)
    self.view_mode = mode
    self:refreshView()
end

local nextIn = Common.nextIn

local prevIn = Common.prevIn

-- Menu icon: next view (grid -> chapters -> list -> speed -> progress -> hours -> fonts -> map -> grid)
function SessionBookMap:toggleView()
    if not self:ensureMapReady() then return end -- views_list
    self:setView(nextIn(self.views_list, self.view_mode))
end

function SessionBookMap:prepareData()
    local data = self.data
    local ref_total = data.ref_total
    self.ref_total = ref_total
    local props = self.ui.doc_props or {}
    self.book_title = props.display_title or props.title or ""

    -- Saved sessions
    local max_wpm, min_wpm = 0, nil
    for _, s in ipairs(data.sessions) do
        if s.wpm > max_wpm then max_wpm = s.wpm end
        if s.wpm > 0 and (not min_wpm or s.wpm < min_wpm) then min_wpm = s.wpm end
    end
    self.max_wpm = max_wpm
    self.min_wpm = min_wpm or 0
    self.session_by_page = {}
    self.read_pages = {}
    local total_secs, total_words, total_read_secs, wpm_sum, wpm_n = 0, 0, 0, 0, 0
    for i, s in ipairs(data.sessions) do
        s.idx = i
        s.first_page, s.last_page = sessionRange(s, ref_total)
        local ratio = max_wpm > 0 and s.wpm / max_wpm or 1
        ratio = math.max(ratio, 0.15)
        for p = s.first_page, s.last_page do
            -- The latest session that read the page gives its color
            self.session_by_page[p] = { idx = i, first_page = s.first_page, wpm = s.wpm }
            self.read_pages[p] = { ratio, 0 }
        end
        total_secs = total_secs + s.duration
        if s.words and s.read_secs and s.read_secs > 0 then
            total_words = total_words + s.words
            total_read_secs = total_read_secs + s.read_secs
        end
        if s.wpm > 0 then
            wpm_sum = wpm_sum + s.wpm
            wpm_n = wpm_n + 1
        end
    end
    self.total_secs = total_secs
    self.total_words, self.total_read_secs = total_words, total_read_secs
    if total_read_secs > 0 and total_words > 0 then
        self.avg_wpm = math.floor(total_words / (total_read_secs / 60))
    elseif wpm_n > 0 then
        self.avg_wpm = math.floor(wpm_sum / wpm_n)
    else
        self.avg_wpm = 0
    end
    self.nb_read = util.tableSize(self.read_pages)

    if not self.ui.document then
        -- A book that is not open (from the library map): no session in progress, no TOC, and the
        -- position is where the last session ended
        self.nb_pages = ref_total
        self.current_pages = {}
        self.nb_current = 0
        local last = data.sessions[#data.sessions]
        self.cur_ref_page = last and last.last_page or 1
        -- Chapters: the ones the reader saved for this book (nothing if it was never opened since)
        self.toc = {}
        local seq = {}
        local cache_total = self.cached_toc and tonumber(self.cached_toc.ref_total)
        for _, item in ipairs(self.cached_toc and self.cached_toc.items or {}) do
            local pos = tonumber(item.pos)
            if pos and item.depth then
                seq[item.depth] = (seq[item.depth] or 0) + 1
                -- the stable page saved by the reader; the share of the book only for old entries
                local page
                local ref = tonumber(item.ref)
                if ref and cache_total and cache_total > 0 then
                    page = ref
                    if cache_total ~= ref_total then
                        page = math.floor((ref - 1) * ref_total / cache_total) + 1
                    end
                else
                    page = math.floor(pos * ref_total) + 1
                end
                table.insert(self.toc, {
                    title = item.title or "",
                    page = math.max(1, math.min(ref_total, page)),
                    depth = item.depth,
                    seq_in_level = seq[item.depth],
                })
            end
        end
        makeMonotonic(self.toc)
        return
    end

    -- Session in progress
    local nb_pages = self.ui.document:getPageCount()
    self.nb_pages = nb_pages
    self.current_pages = {}
    local stats = self.ui.statistics

    -- Stable (reference) pages of the reader now, the same ones the saved sessions use (ref_start, ref_end), put on
    -- the reference total in use if the reader has another one now; nil when the session has no reference pages
    local function stableRef(ref)
        ref = tonumber(ref)
        if not ref then return nil end
        local now_total
        pcall(function() now_total = tonumber((self.ui.pagemap:getLastPageLabel(true))) end)
        if now_total and now_total > 0 and now_total ~= ref_total then
            ref = math.floor((ref - 1) * ref_total / now_total) + 1
        end
        return math.max(1, math.min(ref_total, math.floor(ref)))
    end
    -- Everything about the session in progress comes from the snapshot taken in show() before insertDB():
    -- read now (after it) the plugin has an empty page_stat and a new start_current_period
    local sess = self.session or {}
    -- Already saved as a row of wpm_stat_data: it is in data.sessions, it must not be hatched again
    local skip_current = sess.stored
    local cur_stable = stableRef(sess.cur_ref)

    if cur_stable then
        -- From the stable page where the session started (the same start insertDBSessionStats saves as ref_start)
        -- to the one now, and only once a page has really been read in the session: just opened, nothing
        local read_any = sess.read_any
        local start = stableRef(sess.start_ref)
        if read_any and start and not skip_current then
            local first, last = math.min(start, cur_stable), math.max(start, cur_stable)
            for p = first, last do self.current_pages[p] = true end
        end
        self.cur_ref_page = cur_stable
    else
        -- No reference pages: screen pages put on the reference scale (approximate), only the ones really read
        -- (with time); the pages passed while the book opens have none
        local function addLayoutPage(page, total)
            if page and total and total > 0 then
                local first, last = layoutToRef(page, total, ref_total)
                for p = first, last do self.current_pages[p] = true end
            end
        end
        if not skip_current then
            -- flushed by insertDB() (queried with the start of the session taken before it)...
            for _, item in ipairs(data.current_db_pages or {}) do
                addLayoutPage(item[1], item[2])
            end
            -- ...and the ones that were still in memory when the map was opened
            for _, page in ipairs(sess.mem_pages or {}) do
                addLayoutPage(page, sess.nb_pages or nb_pages)
            end
        end
        local cur_page = self.ui:getCurrentPage()
        self.cur_ref_page = (layoutToRef(cur_page, nb_pages, ref_total))
    end
    self.nb_current = util.tableSize(self.current_pages)

    -- TOC, in reference pages
    self.ui.toc:fillToc()
    self.toc = {}
    local seq = {}
    local offset = refLabelOffset(self.ui)
    if DEBUG_TOC then
        local cur_label
        pcall(function() cur_label = self.ui.pagemap:getCurrentPageLabel(true) end)
        logger.dbg(string.format("SessionBookMap: [SBM-TOC] ref_total %s, plugin page %s, page map label %s, offset %d, layout page %s/%s",
            tostring(ref_total), tostring(sess.cur_ref), tostring(cur_label), offset,
            tostring(self.ui:getCurrentPage()), tostring(nb_pages)))
    end
    for _, item in ipairs(self.ui.toc.toc or {}) do
        if item.page and item.depth then
            -- the stable page where the chapter really starts (page map), the proportion only without it
            local label = tocItemStableLabel(self.ui, item, offset)
            local ref = stableRef(label) or (layoutToRef(item.page, nb_pages, ref_total))
            if DEBUG_TOC then
                logger.dbg(string.format("SessionBookMap: [SBM-TOC] d%d layout %d label %s -> ref %d  %s", item.depth, item.page,
                    tostring(label), ref, tostring(item.title)))
            end
            seq[item.depth] = (seq[item.depth] or 0) + 1
            table.insert(self.toc, {
                title = self.ui.toc:cleanUpTocTitle(item.title, true),
                page = ref,
                depth = item.depth,
                seq_in_level = seq[item.depth],
                layout_page = item.page, -- to go to the start of the chapter exactly
            })
        end
    end
    makeMonotonic(self.toc)
end

-- The session in progress as a row like the saved ones (time = what the plugin will save as read_secs), or nil when
-- there is none. The views that add up the sessions (hours, fonts) use it so they count it as the others do
function SessionBookMap:getCurrentSessionRow()
    local sess = self.session
    if not (sess and (self.nb_current or 0) > 0) then return nil end
    local secs = sess.duration or 0
    if secs <= 0 then return nil end
    local first, last
    for page in pairs(self.current_pages) do
        if not first or page < first then first = page end
        if not last or page > last then last = page end
    end
    local now = os.time()
    local start = sess.start or now
    local wpm = self.session_wpm or 0
    return {
        current = true,
        start_time = start,
        duration = secs,
        wall_duration = math.max(secs, now - start),
        wpm = wpm,
        words = wpm > 0 and wpm * secs / 60 or nil,
        read_secs = secs,
        font_name = sess.font_name,
        first_page = first,
        last_page = last,
        ref_total = self.ref_total,
        -- as the plugin saves ref_pages: ref_end - ref_start (no +1)
        ref_pages = (first and last) and (last - first) or 0,
    }
end

-- The saved sessions plus the one in progress
function SessionBookMap:sessionsWithCurrent()
    local list = {}
    for i, s in ipairs(self.data.sessions) do list[i] = s end
    local cur = self:getCurrentSessionRow()
    if cur then list[#list + 1] = cur end
    return list
end

-- The tiles of the header: sessions, time, wpm, how much of the book is read, and the session in
-- progress (or the pages left when there is none)
function SessionBookMap:getSummaryTiles()
    -- the session in progress counts too
    local count, secs, wpm, nb_read = #self.data.sessions, self.total_secs, self.avg_wpm, self.nb_read
    if self.nb_current > 0 then
        local now_secs = self.session and self.session.duration or 0
        local now_wpm = self.session_wpm or 0
        count, secs = count + 1, secs + now_secs
        if now_wpm > 0 and self.total_read_secs + now_secs > 0 and (self.total_read_secs > 0 or wpm == 0) then
            wpm = math.floor((self.total_words + now_wpm * now_secs / 60) * 60 / (self.total_read_secs + now_secs))
        end
        for page in pairs(self.current_pages) do
            if not self.read_pages[page] then nb_read = nb_read + 1 end
        end
    end
    local guess = Predict.of(self)
    local pct = math.floor(nb_read * 100 / self.ref_total + 0.5)
    local tiles = {
        { tostring(count), count == 1 and "session" or "sessions" },
        { shortDuration(secs), "read" },
        { wpm > 0 and tostring(wpm) or "–",
          guess and string.format("wpm · ≈%d", math.floor(guess.wpm + 0.5)) or "wpm" },
        { string.format("%d%%", pct), string.format("of %d pages", self.ref_total) },
    }
    if self.nb_current > 0 then
        local label = "this session"
        if self.session_wpm and self.session_wpm > 0 then
            label = string.format("now · %d wpm", self.session_wpm)
        end
        -- pages as the table counts them (ref_end - ref_start): the squares of the session are one more than that,
        -- the start page and the page where you are both count as squares
        table.insert(tiles, { string.format("%d p", math.max(0, self.nb_current - 1)), label })
    else
        table.insert(tiles, { tostring(math.max(0, self.ref_total - self.cur_ref_page)), "pages left" })
    end
    return tiles
end

function SessionBookMap:update()
    local nb_toc_spans = self.toc_depth
    self.row_height = math.ceil((nb_toc_spans + 2) * self.span_height + 2 * BookMapRow.pages_frame_border)
    self.max_pages_per_row = math.floor(self.row_width - self.row_left_spacing - 2 * Size.border.default)
    self.max_pages_per_row_with_sep = math.floor(self.max_pages_per_row / 4)
    self.min_pages_per_row = 10
    if not self.pages_per_row then
        local fit_nb_rows = math.max(1, math.floor(self.crop_height / self.row_height))
        self.pages_per_row = math.ceil(self.ref_total / fit_nb_rows)
    end
    self.pages_per_row = math.max(self.min_pages_per_row, math.min(self.pages_per_row, self.max_pages_per_row))

    self.vgroup:clear()
    self.cropping_widget:reset()

    local alt_theme = G_reader_settings:isTrue("book_map_alt_theme")
    local toc = self.toc
    local toc_idx = 1
    local cur_toc_items = {}
    local p_start = 1
    local total = self.ref_total
    while true do
        local p_max = p_start + self.pages_per_row - 1
        local p_end = math.min(p_max, total)
        -- Same TOC spans logic as BookMapWidget (grid mode)
        local row_toc_items = {}
        while toc_idx <= #toc do
            local item = toc[toc_idx]
            if item.page > p_max then break end
            if item.depth <= self.toc_depth then
                for lvl = item.depth, self.toc_depth do
                    local done_item = cur_toc_items[lvl]
                    cur_toc_items[lvl] = nil
                    if done_item then
                        done_item.p_end = math.max(item.page - 1, done_item.p_start)
                        if done_item.p_end >= p_start then
                            if done_item.p_start < p_start then
                                done_item.p_start = p_start
                                done_item.started_before = true
                            end
                            row_toc_items[lvl] = row_toc_items[lvl] or {}
                            table.insert(row_toc_items[lvl], done_item)
                        end
                    end
                end
                cur_toc_items[item.depth] = {
                    title = item.title,
                    p_start = item.page,
                    seq_in_level = item.seq_in_level,
                }
            end
            toc_idx = toc_idx + 1
        end
        local is_last_row = p_end == total
        for lvl = 1, nb_toc_spans do
            local active = cur_toc_items[lvl]
            if active then
                local copy = {}
                for k, v in pairs(active) do copy[k] = v end
                if copy.p_start < p_start then
                    copy.p_start = p_start
                    copy.started_before = true
                end
                copy.p_end = p_end
                copy.continues_after = not is_last_row
                local coming = toc[toc_idx]
                if coming and coming.page == p_max + 1 and coming.depth <= lvl then
                    copy.continues_after = false
                end
                row_toc_items[lvl] = row_toc_items[lvl] or {}
                table.insert(row_toc_items[lvl], copy)
            end
        end

        local row = SessionRow:new{
            height = self.row_height,
            width = self.row_width,
            show_parent = self,
            left_spacing = self.row_left_spacing,
            nb_toc_spans = nb_toc_spans,
            span_height = self.span_height,
            font_face = self.toc_span_face,
            alt_theme = alt_theme,
            start_page_text = table.concat(util.splitToChars(tostring(p_start)), "\n"),
            start_page = p_start,
            end_page = p_end,
            pages_per_row = self.pages_per_row,
            cur_page = self.cur_ref_page,
            with_page_sep = self.pages_per_row < self.max_pages_per_row_with_sep,
            toc_items = row_toc_items,
            bookmarked_pages = {},
            previous_locations = {},
            next_locations = {},
            read_pages = self.read_pages,
            session_by_page = self.session_by_page,
            current_pages = self.current_pages,
            enable_focus_navigation = false,
        }
        table.insert(self.vgroup, row)
        if is_last_row then break end
        p_start = p_max + 1
    end

    self.vgroup:getSize()
    -- Scroll so the row with the current position is in the middle of the screen
    local _, _, row_y, row_h = self:getMatchingVGroupRow(function(r)
        return r.start_page and self.cur_ref_page >= r.start_page and self.cur_ref_page <= r.end_page
    end)
    if row_y then
        local top_y = row_y + row_h / 2 - self.crop_height / 2
        local _, _, ry, rh = self:getMatchingVGroupRow(function(r, r_y, r_h)
            return r_y < top_y and r_y + r_h > top_y
        end)
        if ry then
            top_y = (top_y - ry > ry + rh - top_y) and ry + rh or ry
        end
        if top_y > 0 then
            self.cropping_widget:initState()
            if self.cropping_widget._is_scrollable then
                self.cropping_widget:_scrollBy(0, top_y)
            end
        end
    end
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function SessionBookMap:getMatchingVGroupRow(check_func)
    for i = 1, #self.vgroup do
        local row = self.vgroup[i]
        local y = self.vgroup._offsets[i].y
        local h = (i < #self.vgroup and self.vgroup._offsets[i + 1].y or self.vgroup._size.h) - y
        if check_func(row, y, h) then
            return row, i, y, h
        end
    end
end

function SessionBookMap:getRowAtScreenY(y)
    y = y - self.crop_top + self.cropping_widget._scroll_offset_y
    return self:getMatchingVGroupRow(function(r, r_y, r_h)
        return y >= r_y and y < r_y + r_h
    end)
end

-- ===== Page details =====
-- A card over the map: the page and where it is in the book (the whole book as a bar, the chapter shaded, the
-- page as a mark), the chapters it belongs to (part › chapter › section), how far into its chapter it is, the
-- sessions that read it (newest first, with a wpm bar), and buttons to go to the page or to the start of its
-- chapter in the book.

local MAX_DETAIL_SESSIONS = 5

-- Thin bar of the whole book: the chapter shaded, the read pages dark, the page as a tall mark
local PositionBar = Widget:extend{
    width = 0,
    height = 0,
    total = 1,
    page = 1,
    span_first = nil, -- chapter of the page (shaded)
    span_last = nil,
}

function PositionBar:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function PositionBar:getSize()
    return self.dimen
end

function PositionBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local track_h = math.max(4, math.floor(self.height / 2))
    local ty = y + math.floor((self.height - track_h) / 2)
    local function xOf(p) return x + math.floor((p - 1) * self.width / self.total) end
    Common.roundedRect(bb, x, ty, self.width, track_h, Blitbuffer.Color8(0xE6), math.floor(track_h / 2))
    if self.span_first and self.span_last then
        local sx = xOf(self.span_first)
        local sw = math.max(2, xOf(self.span_last + 1) - sx)
        Common.rect(bb, sx, ty, sw, track_h, Blitbuffer.Color8(0x99))
    end
    local mw = math.max(3, Screen:scaleBySize(3))
    local mx = math.max(x, math.min(x + self.width - mw, xOf(self.page) - math.floor(mw / 2)))
    Common.rect(bb, mx, y, mw, self.height, Blitbuffer.COLOR_BLACK)
end

-- wpm bar of a session: the fastest session of the book = the whole width
local WpmBar = Widget:extend{
    width = 0,
    height = 0,
    ratio = 0,
    hatched = false,
}

function WpmBar:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function WpmBar:getSize()
    return self.dimen
end

function WpmBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local r = math.floor(self.height / 2)
    Common.roundedRect(bb, x, y, self.width, self.height, Blitbuffer.Color8(0xE6), r)
    local w = math.floor(self.width * math.max(0, math.min(1, self.ratio)))
    if w > 0 then
        w = math.max(w, self.height)
        if self.hatched then
            bb:hatchRect(x, y, w, self.height, math.max(1, math.floor(self.height / 3)), Blitbuffer.COLOR_BLACK)
        else
            Common.roundedRect(bb, x, y, w, self.height, Blitbuffer.COLOR_DARK_GRAY, r)
        end
    end
end

-- The chapters a page belongs to, from the top level down: { item, ... } (each item of self.toc), and for the
-- innermost one, the page where it ends (the page before the next item of its level or a higher one)
function SessionBookMap:getPageChapters(page)
    local crumbs, deepest = {}, 0
    local last_idx
    for i, item in ipairs(self.toc or {}) do
        if item.page > page then break end
        crumbs[item.depth] = item
        for d = item.depth + 1, deepest do crumbs[d] = nil end
        deepest = item.depth
        last_idx = i
    end
    local list = {}
    for d = 1, deepest do
        if crumbs[d] then table.insert(list, crumbs[d]) end
    end
    local inner = list[#list]
    local inner_end = self.ref_total
    if inner and last_idx then
        for i = last_idx + 1, #self.toc do
            local item = self.toc[i]
            if item.depth <= inner.depth and item.page > inner.page then
                inner_end = math.max(inner.page, item.page - 1)
                break
            end
        end
    end
    return list, inner, inner_end
end

-- Goes to a stable page (on the scale of the map) in the book: closes the map first. The reader's page map gives
-- the layout page of the label; without it, the same proportion as the map uses
function SessionBookMap:goToRefPage(ref)
    local ui = self.ui
    if not (ui and ui.document) then return end
    local now_total
    pcall(function() now_total = tonumber((ui.pagemap:getLastPageLabel(true))) end)
    local label = ref
    if now_total and now_total > 0 and now_total ~= self.ref_total then
        label = math.floor((ref - 1) * now_total / self.ref_total) + 1
    end
    -- The screen where that stable page starts (KOReader's page map: label -> rendered page)
    local number
    if ui.pagemap and ui.pagemap.getPageLabelProps then
        pcall(function()
            local _idx, rendered = ui.pagemap:getPageLabelProps(tostring(label))
            number = tonumber(rendered)
        end)
    end
    if not number then
        local nb = ui.document:getPageCount()
        number = math.max(1, math.min(nb, math.floor((ref - 1) * nb / self.ref_total) + 1))
    end
    self:goToLayoutPage(number)
end

function SessionBookMap:goToLayoutPage(number)
    local ui = self.ui
    self:onClose()
    -- so the Back of the reader comes back here
    pcall(function() ui.link:addCurrentLocationToStack() end)
    ui:handleEvent(Event:new("GotoPage", number))
end

local PageDetailsDialog = InputContainer:extend{
    modal = true,
    map = nil,  -- the SessionBookMap
    page = nil, -- stable page, on the scale of the map
}

function PageDetailsDialog:init()
    local map, page = self.map, self.page
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local w = math.floor(math.min(sw, sh) * 0.9)
    local pad = Size.padding.large
    local border = Size.border.window
    local inner = w - 2 * (pad + border)

    local f_title = Font:getFace("cfont", 26)
    local f_sub = Font:getFace("cfont", 16)
    local f_head = Font:getFace("cfont", 17)
    local f_text = Font:getFace("smallinfofont", 16)
    local f_small = Font:getFace("smallinfofont", 14)
    local MUTED = Blitbuffer.COLOR_DARK_GRAY

    local vg = VerticalGroup:new{ align = "left" }
    local function add(widget) vg[#vg + 1] = widget end
    local function space(h) add(VerticalSpan:new{ width = h }) end
    local function rule(color, h)
        add(LineWidget:new{ background = color or Blitbuffer.COLOR_LIGHT_GRAY,
                            dimen = Geom:new{ w = inner, h = h or Size.line.thin } })
    end
    -- a line with something on the left and something on the right
    local function sides(left, right)
        local rw = right and right:getSize().w or 0
        local h = math.max(left:getSize().h, right and right:getSize().h or 0)
        local hg = HorizontalGroup:new{ align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = inner - rw, h = h }, left } }
        if right then hg[2] = RightContainer:new{ dimen = Geom:new{ w = rw, h = h }, right } end
        return hg
    end

    -- Header: "Page 123" and "of 456 · 27%"
    local pct = math.floor(page * 100 / map.ref_total + 0.5)
    add(sides(
        TextWidget:new{ text = string.format("Page %d", page), face = f_title, bold = true },
        TextWidget:new{ text = string.format("of %d  ·  %d%%", map.ref_total, pct), face = f_sub, fgcolor = MUTED }))
    space(Size.padding.default)

    -- Chapters
    local chapters, inner_ch, inner_end = map:getPageChapters(page)
    add(PositionBar:new{
        width = inner, height = Screen:scaleBySize(12), total = map.ref_total, page = page,
        span_first = inner_ch and inner_ch.page, span_last = inner_ch and inner_end,
    })
    space(Size.padding.large)
    if #chapters > 0 then
        local indent = Screen:scaleBySize(14)
        for i, item in ipairs(chapters) do
            local is_inner = (i == #chapters)
            local text = (item.title ~= "" and item.title) or "–"
            local lead = (i - 1) * indent
            add(HorizontalGroup:new{
                HorizontalSpan:new{ width = lead },
                TextBoxWidget:new{
                    text = (i > 1 and "\xE2\x80\xBA " or "") .. text,
                    face = is_inner and f_head or f_text,
                    bold = is_inner,
                    fgcolor = is_inner and Blitbuffer.COLOR_BLACK or MUTED,
                    width = inner - lead,
                },
            })
            if i < #chapters then space(Size.padding.small) end
        end
        if inner_ch then
            local len = inner_end - inner_ch.page + 1
            local at = page - inner_ch.page + 1
            space(Size.padding.small)
            add(TextWidget:new{
                text = string.format("Page %d of %d of this chapter  ·  pages %d–%d", at, len, inner_ch.page, inner_end),
                face = f_small, fgcolor = MUTED, max_width = inner,
            })
        end
        space(Size.padding.large)
    end

    -- Sessions that read the page, newest first
    local sessions = {}
    for i = #map.data.sessions, 1, -1 do
        local s = map.data.sessions[i]
        if page >= s.first_page and page <= s.last_page then table.insert(sessions, s) end
    end
    local current = map.current_pages[page]
    local nb = #sessions + (current and 1 or 0)
    rule(Blitbuffer.COLOR_BLACK, Size.line.medium)
    space(Size.padding.default)
    add(TextWidget:new{
        text = nb == 0 and "Not read yet" or (nb == 1 and "Read in 1 session" or string.format("Read in %d sessions", nb)),
        face = f_head, bold = true, fgcolor = nb == 0 and MUTED or Blitbuffer.COLOR_BLACK, max_width = inner,
    })

    local max_wpm = math.max(map.max_wpm or 0, map.session_wpm or 0, 1)
    local bar_h = Screen:scaleBySize(6)
    local function sessionBlock(title, wpm, details, hatched)
        space(Size.padding.default)
        rule()
        space(Size.padding.default)
        add(sides(
            TextWidget:new{ text = title, face = f_text, bold = true, max_width = math.floor(inner * 0.7) },
            TextWidget:new{ text = (wpm and wpm > 0) and string.format("%d wpm", wpm) or "– wpm", face = f_text, bold = true }))
        space(Size.padding.small)
        add(TextBoxWidget:new{ text = details, face = f_small, fgcolor = MUTED, width = inner })
        space(Size.padding.small)
        add(WpmBar:new{ width = inner, height = bar_h, ratio = (wpm or 0) / max_wpm, hatched = hatched })
    end
    if current then
        local d = { "In progress" }
        local sess = map.session
        if sess and sess.duration and sess.duration > 0 then table.insert(d, formatDuration(sess.duration)) end
        if map.nb_current > 0 then table.insert(d, string.format("%d pages so far", math.max(0, map.nb_current - 1))) end
        sessionBlock("Now · this session", map.session_wpm, table.concat(d, "  ·  "), true)
    end
    for i, s in ipairs(sessions) do
        if i > MAX_DETAIL_SESSIONS then break end
        local d = {
            s.first_page == s.last_page and string.format("page %d", s.first_page)
                or string.format("pages %d–%d (%d)", s.first_page, s.last_page, s.last_page - s.first_page + 1),
            formatDuration(s.duration),
        }
        if s.font_name and s.font_name ~= "" then table.insert(d, s.font_name) end
        if s.legibility then table.insert(d, "legibility " .. s.legibility) end
        sessionBlock(os.date("%a %d %b %Y  ·  %H:%M", s.start_time), s.wpm, table.concat(d, "  ·  "), false)
    end
    if #sessions > MAX_DETAIL_SESSIONS then
        space(Size.padding.default)
        add(TextWidget:new{
            text = string.format("+ %d earlier sessions", #sessions - MAX_DETAIL_SESSIONS),
            face = f_small, fgcolor = MUTED, max_width = inner,
        })
    end

    -- Buttons: close, start of the chapter, go to the page (only with the book open)
    local row = { { text = "Close", callback = function() self:onClose() end } }
    if map.ui.document then
        if inner_ch and inner_ch.layout_page and inner_ch.page < page then
            table.insert(row, {
                text = "Chapter start",
                callback = function()
                    self:onClose()
                    map:goToLayoutPage(inner_ch.layout_page)
                end,
            })
        end
        table.insert(row, {
            text = string.format("Go to page %d", page),
            is_enter_default = true,
            callback = function()
                self:onClose()
                map:goToRefPage(page)
            end,
        })
    end
    local buttons = ButtonTable:new{ width = inner, buttons = { row }, zero_sep = true, show_parent = self }

    -- The content scrolls when it does not fit (the buttons always stay)
    local max_h = math.floor(sh * 0.85) - 2 * (pad + border) - buttons:getSize().h - Size.padding.large
    local body = vg
    if vg:getSize().h > max_h then
        body = ScrollableContainer:new{
            dimen = Geom:new{ w = inner, h = max_h },
            show_parent = self,
            vg,
        }
    end
    self.frame = FrameContainer:new{
        radius = Size.radius.window,
        bordersize = border,
        padding = pad,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            body,
            VerticalSpan:new{ width = Size.padding.large },
            buttons,
        },
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self[1] = CenterContainer:new{ dimen = self.dimen, self.frame }
    if Device:isTouchDevice() then
        self.ges_events.TapClose = { GestureRange:new{ ges = "tap", range = self.dimen } }
    end
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
end

function PageDetailsDialog:onShow()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
    return true
end

-- A tap outside the card closes it (the buttons get their taps first)
function PageDetailsDialog:onTapClose(_, ges)
    if ges.pos:notIntersectWith(self.frame.dimen) then
        self:onClose()
    end
    return true
end

function PageDetailsDialog:onClose()
    UIManager:close(self, "ui", self.frame.dimen)
    return true
end

-- The typography window of this book (its sessions need the data of the other views)
function SessionBookMap:showXHeight()
    if not self:ensureMapReady() then return end
    UIManager:show(TypoWindow:new{ map = self })
end

function SessionBookMap:showPageDetails(page)
    UIManager:show(PageDetailsDialog:new{ map = self, page = page })
end

-- ===== Gestures =====

function SessionBookMap:onTap(_, ges)
    if self.view_mode == "table" then
        if self:switchTableSkin(ges.pos.x, ges.pos.y) then return true end
        local target = self:getTablePageAt(ges.pos.x, ges.pos.y)
        if target then
            self:showTable(target)
            return true
        end
        local tbl = self.history_table
        -- The x-height button, under the table
        if tbl and tbl:isXHeightButtonAt(ges.pos.x, ges.pos.y) then
            self:showXHeight()
            return true
        end
        -- Tap on a day: its sessions, in a window over the table
        local day = tbl and tbl:getDayAt(ges.pos.y)
        if day then
            tbl:showDaySessions(day, function()
                -- order changed in the window: the table follows it, from its first page
                if tbl:orderChanged() then
                    tbl:goToPage(tbl:firstPage())
                    self:showTable()
                end
            end)
            return true
        end
        -- Tap outside the table (below its bottom line): close
        local bottom = self.history_table and self.history_table._popup_bottom_y
        if bottom and ges.pos.y > bottom then
            self:onClose()
        end
        return true
    end
    if self.view_widget then
        if self.view_mode ~= "grid" and self.view_mode ~= "chapters" then
            return true -- taps do not change the view (swipe left / right does)
        end
        local page = self.view_widget.getPageAt and self.view_widget:getPageAt(ges.pos.x, ges.pos.y)
        if page then
            self:showPageDetails(page)
        end
        return true
    end
    if ges.pos:notIntersectWith(self.cropping_widget.dimen) then
        return true
    end
    local row = self:getRowAtScreenY(ges.pos.y)
    if row and row.start_page then
        local page = row:getPageAtX(ges.pos.x, true)
        if page then
            self:showPageDetails(page)
        end
    end
    return true
end

-- True when the view on the screen has more than one screen, that is, when two fingers left / right do something
function SessionBookMap:canTurnScreens()
    if self.view_mode == "table" then
        return self.history_table ~= nil and self.history_table._pagination_hits ~= nil
    end
    if self.view_widget then
        return self.view_widget.hasScreens ~= nil and self.view_widget:hasScreens()
    end
    -- the book map: only when it does not fit
    return self.cropping_widget ~= nil and self.cropping_widget._is_scrollable == true
end

function SessionBookMap:onSwipe(_, ges)
    local direction = ges.direction
    -- One finger: left / right = next / previous view, up = next screen (next table page, next
    -- part of the map...), down = close. Two fingers left / right turn the screens, and so does one finger
    -- left / right at the very bottom (BOTTOM_SWIPE_RATIO). When the view has a single screen
    -- (speed, progress, a book that fits...) the bottom changes the view like the rest.
    local turn = bottomSwipeDir(ges)
    if turn and self:canTurnScreens() then
        if turn > 0 then return self:onScrollPageDown() end
        return self:onScrollPageUp()
    end
    if direction == "west" then
        if not self:ensureMapReady() then return true end -- views_list
        self:setView(nextIn(self.views_list, self.view_mode))
    elseif direction == "east" then
        if not self:ensureMapReady() then return true end -- views_list
        self:setView(prevIn(self.views_list, self.view_mode))
    elseif direction == "north" then
        return self:onScrollPageDown()
    elseif direction == "south" then
        return self:onClose()
    end
    return true
end

-- Two fingers: left / right = next / previous screen (next table page, next part of the map...),
-- in every view. In the book map, up / down = smaller / bigger page slots. Nothing below gets them.
function SessionBookMap:onTwoFingerSwipe(_, ges)
    local direction = ges.direction
    -- A slightly slanted swipe ("northwest", "southeast"...) counts as left / right
    if direction == "northwest" or direction == "southwest" then direction = "west" end
    if direction == "northeast" or direction == "southeast" then direction = "east" end
    if direction == "west" then
        return self:onScrollPageDown()
    elseif direction == "east" then
        return self:onScrollPageUp()
    elseif (direction == "north" or direction == "south") and self.view_mode == "table" then
        -- Newest day first <-> oldest day first (the window of a day uses the same order)
        if self.history_table then
            self.history_table:toggleOrder()
            self:showTable()
        end
    elseif (direction == "north" or direction == "south") and self.view_mode == "chapters" and self.view_widget then
        -- Up: smaller (more chapters on the screen), down: bigger, as in the book map
        if self.view_widget:zoom(direction == "north" and 1 or -1) then
            UIManager:setDirty(self, function() return "ui", self.dimen end)
        end
    elseif (direction == "north" or direction == "south") and self.view_mode == "map" and not self.view_widget then
        local new = direction == "north" and math.ceil(self.pages_per_row * 1.5)
                                          or math.floor(self.pages_per_row / 1.5)
        new = math.max(self.min_pages_per_row, math.min(new, self.max_pages_per_row))
        if new ~= self.pages_per_row then
            self.pages_per_row = new
            self:update()
        end
    end
    return true
end

-- Pinch in / spread out: smaller / bigger rows of the chapters, the same as two fingers up / down
function SessionBookMap:onPinch()
    if self.view_mode == "chapters" and self.view_widget and self.view_widget.zoom then
        if self.view_widget:zoom(1) then
            UIManager:setDirty(self, function() return "ui", self.dimen end)
        end
    end
    return true
end

function SessionBookMap:onSpread()
    if self.view_mode == "chapters" and self.view_widget and self.view_widget.zoom then
        if self.view_widget:zoom(-1) then
            UIManager:setDirty(self, function() return "ui", self.dimen end)
        end
    end
    return true
end

-- Long press in the table: the typography window. In the book map: one more chapter level (after the deepest, none)
function SessionBookMap:onHold()
    if self.view_mode == "table" then
        self:showXHeight()
        return true
    end
    if self.view_mode == "map" and not self.view_widget then
        local depth = self.toc_depth + 1
        if depth > self.max_toc_depth then depth = 0 end
        if depth ~= self.toc_depth then
            self.toc_depth = depth
            self.pages_per_row = nil
            self:update()
        end
    end
    return true
end

function SessionBookMap:onScrollPageUp()
    if self.view_mode == "table" then
        self:scrollTable(-1)
        return true
    end
    if self.view_widget then
        if self.view_widget.scrollScreen then self.view_widget:scrollScreen(-1) end
        UIManager:setDirty(self, function() return "ui", self.dimen end)
        return true
    end
    self.cropping_widget:_scrollBy(0, -self.crop_height)
    return true
end

function SessionBookMap:onScrollPageDown()
    if self.view_mode == "table" then
        self:scrollTable(1)
        return true
    end
    if self.view_widget then
        if self.view_widget.scrollScreen then self.view_widget:scrollScreen(1) end
        UIManager:setDirty(self, function() return "ui", self.dimen end)
        return true
    end
    local before = self.cropping_widget._scroll_offset_y
    self.cropping_widget:_scrollBy(0, self.crop_height)
    if self.cropping_widget._scroll_offset_y == before and before > 0 then
        -- Already at the bottom: back to the top
        self.cropping_widget:_scrollBy(0, -before)
    end
    return true
end

function SessionBookMap:onMultiSwipe()
    self:onClose()
    return true
end

-- Closes with a plain "ui" refresh (no black flash), as it was before the table was embedded
function SessionBookMap:onClose()
    UIManager:close(self, "ui", self.dimen)
    return true
end

-- ===== Entry point =====

-- The session in progress, read from the statistics plugin BEFORE insertDB(), and then insertDB() once.
-- insertDB() flushes page_stat to page_stat_data and resets the volatile stats (start_current_period = now,
-- page_stat = {}). Before, the table called it in the middle of opening the map, and everything read
-- after it (time and pages of the session, in the table and in the map) came out empty or short.
local function snapshotSession(ui)
    local stats = ui.statistics
    if not (ui.document and stats) then return nil end
    local s = {
        start = tonumber(stats.start_current_period),
        read_any = (tonumber(stats._total_pages) or 0) > 0,
        start_ref = tonumber(stats._session_start_ref or stats._pending_start_ref),
        mem_pages = {},
    }
    local now = os.time()
    -- (stats._total_pages counts screen pages, saved as total_pages: only used above as "a page was read")
    if stats.getCurrentRefPage then
        local ok, r = pcall(stats.getCurrentRefPage, stats)
        if ok then s.cur_ref = tonumber(r) end
    end
    pcall(function() s.nb_pages = ui.document:getPageCount() end)
    -- Reference total of the reader now (it can differ from the one the saved sessions use)
    pcall(function() s.now_ref_total = tonumber((ui.pagemap:getLastPageLabel(true))) end)
    -- (the progress of the book, s.progress, is computed below with stable pages, once the reference
    -- total of the saved sessions is known)

    -- Time of the session. Everything is read BEFORE insertDB(), so nothing is counted twice:
    --   1. what was already flushed to page_stat_data since the session started
    --   2. what is still in memory (page_stat: { {ts, duration}, ... } per page)
    --   3. the time on the page shown now (its last tuple has duration 0 until the page is turned)
    local db_secs = 0
    if stats.id_curr_book then
        pcall(function()
            local conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
            -- Start of the session in progress: start_current_period is not enough (it can be older than the
            -- last saved session, e.g. the book stayed open through a suspend). Then the saved sessions were
            -- taken for the one in progress ("already stored") and nothing was added to today. What comes after
            -- the end of the last saved session of the book is the session in progress.
            -- A scalar query: rowexec() returns NO value (not even nil) when the result is NULL, as with max() or sum()
            -- over a book with no rows (a new book): tonumber() with no argument raised an error, the pcall swallowed it
            -- and everything after it was skipped, so db_secs stayed 0 and the time already flushed to page_stat_data
            -- never counted in "This session". Each query has its own pcall and keeps exactly one value.
            local function scalar(sql)
                local ok, v = pcall(function() return (conn:rowexec(sql)) end)
                return ok and tonumber(v) or nil
            end
            local last_end = scalar(string.format(
                "SELECT max(start_time + duration) FROM wpm_stat_data WHERE id_book = %d;",
                stats.id_curr_book))
            if last_end and (not s.start or last_end > s.start) then s.start = last_end end
            -- Reference total of the most recent saved session: the scale of ref_start / ref_end
            s.ref_total = scalar(string.format(
                "SELECT ref_total FROM wpm_stat_data WHERE id_book = %d AND ref_total > 0 ORDER BY start_time DESC LIMIT 1;",
                stats.id_curr_book))
            if s.start then
                db_secs = scalar(string.format(
                    "SELECT sum(duration) FROM page_stat_data WHERE id_book = %d AND start_time >= %d;",
                    stats.id_curr_book, s.start)) or 0
            end
            conn:close()
        end)
    end
    local mem_secs = 0
    local live_secs = 0
    local max_sec = tonumber(stats.settings and stats.settings.max_sec) or 120
    local from = s.start or 0
    if type(stats.page_stat) == "table" then
        for page, list in pairs(stats.page_stat) do
            local read = false
            for _, tuple in ipairs(list) do
                local d = tonumber(tuple[2]) or 0
                -- only what was read after the last saved session
                if d > 0 and (tonumber(tuple[1]) or 0) >= from then
                    mem_secs = mem_secs + d
                    read = true
                end
            end
            -- Layout pages read (with time) that are only in memory
            if read then table.insert(s.mem_pages, tonumber(page)) end
        end
        local cur = stats.curr_page and stats.page_stat[stats.curr_page]
        local last = type(cur) == "table" and cur[#cur]
        if last and (tonumber(last[2]) or 0) == 0 and tonumber(last[1]) then
            live_secs = math.min(max_sec, math.max(0, now - math.max(last[1], from)))
        end
    end
    -- A plugin that keeps its own timer of the page shown now
    if live_secs == 0 and stats.page_start_time then
        live_secs = math.min(max_sec, math.max(0, now - math.max(stats.page_start_time, from)))
    end
    s.live_seconds = live_secs
    -- Font of the session in progress (the one the plugin saves when it has no better one): for the fonts view
    pcall(function()
        local doc = ui.rolling and ui.document and ui.document._document
        local face = doc and doc:getFontFace()
        if face and face ~= "" then s.font_name = tostring(face) end
    end)
    s.duration = db_secs + mem_secs + live_secs
    -- The time the plugin will save as read_secs when this session is saved: its own counter, _total_read_time. It adds
    -- the time of every page turn between min_sec and max_sec (max_sec when longer) but not the page on screen when the
    -- book is opened or resumed (_skip_first_turn) nor the last one when it is closed. The sum above comes from
    -- page_stat_data, which keeps those pages too, so it came out about a page longer than what ends up saved. The counter
    -- is only reset when a session starts, not by insertDB(). Without it (another version of the plugin): the sum above.
    local counted = tonumber(stats._total_read_time)
    if counted then
        s.duration = counted
        -- The counter only moves when a page is turned, so the time on the page shown now was missing and the figures did not
        -- change between page turns. It is added as it will be counted when the page is turned: only if the plugin will count
        -- that turn (not the first one after opening or resuming) and the page has been open for min_sec or more, with max_sec
        -- as the most it counts. (The counter itself, and what is saved, are not changed.)
        local min_sec = tonumber(stats.settings and stats.settings.min_sec) or 5
        if live_secs >= min_sec and not stats._skip_first_turn and not ui.searching then
            s.duration = counted + live_secs
        end
    end

    -- Stable pages of the session in progress, on the scale of the saved sessions (the same scale as
    -- ref_start / ref_end and pct_end = ref_end / ref_total): for the RANGE, TOTAL and ΔPROG of today.
    -- s.cur_ref / s.start_ref are kept as they are (the map puts them on its scale itself).
    -- The scale in use now (the reader's stable pages), the saved sessions are put on it; without it,
    -- the one of the last saved session
    local scale_total = s.now_ref_total or s.ref_total
    local function toStable(ref)
        ref = tonumber(ref)
        if not ref or not scale_total or scale_total <= 0 then return nil end
        if s.now_ref_total and s.now_ref_total > 0 and s.now_ref_total ~= scale_total then
            ref = math.floor((ref - 1) * scale_total / s.now_ref_total) + 1
        end
        return math.max(1, math.min(scale_total, math.floor(ref)))
    end
    s.stable_cur = toStable(s.cur_ref)
    s.stable_start = toStable(s.start_ref)
    -- Progress of the book now (0..1) in stable pages, the same as the saved sessions with stable pages
    -- (TOTAL = ref_end / ref_total), and the gain of the session (ΔPROG = (now - start) / ref_total).
    -- Only without stable pages: screen pages (approximate), and ΔPROG = progress now - last TOTAL
    if s.stable_cur and scale_total and scale_total > 0 then
        s.progress = s.stable_cur / scale_total
        if s.stable_start then
            s.delta = (s.stable_cur - s.stable_start) / scale_total
        end
    else
        pcall(function()
            local page = ui:getCurrentPage()
            if page and s.nb_pages and s.nb_pages > 0 then s.progress = page / s.nb_pages end
        end)
    end

    -- Save the session in progress, so the database has it
    if SAVE_SESSION_ON_OPEN and stats.insertDB then
        local ok, err = pcall(stats.insertDB, stats)
        if not ok then logger.warn("SessionBookMap: insertDB failed:", err) end
    end
    return s
end

function SessionBookMap.show(ui, opts)
    opts = opts or {}
    local t = debugTimer()
    local session = snapshotSession(ui)
    t("snapshot of the session + insertDB")
    local data, err = loadData(ui, session)
    if not data then
        UIManager:show(InfoMessage:new{ text = err, timeout = 3 })
        return
    end
    t("data check (loadData)")
    local cached_toc
    if not ui.document then
        cached_toc = TocCache.get(data.md5, ui.statistics and ui.statistics.id_curr_book)
    end
    -- (with the book open the chapters are saved by ensureMapReady(), once the TOC is built)
    local map = SessionBookMap:new{
        ui = ui,
        data = data,
        session_wpm = opts.session_wpm,
        cached_toc = cached_toc,
        session = session,
        initial_view = opts.view,
        pixel_font = opts.pixel_font,
        pixel_skin = opts.pixel_font, -- kept while the original table is shown, to come back
    }
    t("first screen built")
    if DEBUG_TIMES then map._show_start = UITime.now() end
    UIManager:show(map)
end

-- The session map of a book that is not open (from the library map in the file manager): a small
-- stand-in for the reader UI, with what the session map and the table read from it
function SessionBookMap.showForBook(id_book, title, authors)
    local ui = {
        statistics = { id_curr_book = id_book, insertDB = function() end },
        doc_props = { display_title = title or "", display_author = authors or "" },
    }
    SessionBookMap.show(ui, {})
end

-- ===== Hook into PageTextInfo =====
-- Loaded from main.lua with:  require("session_book_map")(PageTextInfo)
-- It adds PageTextInfo:onShowSessionBookMap(), called from onTwoFingerSwipe in main.lua
-- with the two fingers swipe down.
return function(PageTextInfo)
    -- view: optional view to open on (nil = the table)
    function PageTextInfo:onShowSessionBookMap(view, pixelated)
        if not (self.ui and self.ui.document) then return false end
        local t = debugTimer()
        local session_wpm
        if self.getSessionWpm then
            local ok, wpm = pcall(self.getSessionWpm, self)
            session_wpm = ok and wpm or nil
        end
        t("getSessionWpm (before the map)")
        local ok, err = xpcall(function()
            SessionBookMap.show(self.ui, { session_wpm = session_wpm, view = view,
                pixel_font = pixelated and G_reader_settings:nilOrTrue("pagetextinfo_pixel_dashboard")
                    and self.pixel_font or nil })
        end, debug and debug.traceback or tostring)
        t("onShowSessionBookMap total (until shown, before the paint)")
        if not ok then
            -- Show what went wrong on the screen, so it can be fixed without looking at the log
            logger.warn("SessionBookMap error:", err)
            UIManager:show(InfoMessage:new{ text = "Session map error:\n" .. tostring(err):sub(1, 600) })
        end
        return true
    end

    -- Saves the chapters of the open book for the map of the file manager. Called from onCloseDocument
    -- in main.lua: cheap when the TOC is already built; otherwise it is built only once per book.
    function PageTextInfo:saveSessionMapToc()
        TocCache.save(self.ui, false)
    end

    -- Session map of any book, by its id in the statistics database (the book does not need to be open)
    function PageTextInfo:onShowSessionBookMapForBook(id_book, title, authors)
        local ok, err = xpcall(function()
            SessionBookMap.showForBook(id_book, title, authors)
        end, debug and debug.traceback or tostring)
        if not ok then
            logger.warn("SessionBookMap error:", err)
            UIManager:show(InfoMessage:new{ text = "Session map error:\n" .. tostring(err):sub(1, 600) })
        end
        return true
    end
end

--[[
Session book map
================
A book map like the KOReader one, but built from wpm_stat_data and its stable reference pages
(ref_total, ref_start, ref_end), so it does not get out of place when the font, the margins or
the CSS change the number of pages of the book.

Eight views. Swipe left / right: next / previous view. The menu icon at the top left also goes to the next one:
table -> grid -> list -> speed -> progress -> hours -> fonts -> map.
Taps never change the view; a tap outside the table window closes. It always opens on the table.

Table
- The Reading History Popup Table Plus (its code is inside this file), full screen, as it is.
  Its page bar works with taps; swipe up: next page of the table (after the last, the first).
- Tap on a day: its sessions, one row each (start time instead of the date), in a window over the table.
  Any tap, swipe or key closes it.
- Two fingers up or down, in the table or in the window of a day: newest first <-> oldest first. Both use
  the same order, kept while KOReader runs (it starts newest first).

Grid (calendar-like)
- One square per reference page. Its tone is the wpm of the session that read it:
  light grey = slowest session of the book, black = fastest one. Empty squares: not read.
- Hatched: pages of the session in progress (not saved yet in wpm_stat_data).
- Thick frame: current position. Black bar on the left edge of a square: a part starts on that page (full
  height) or a chapter (half height, at the top).
- Rows of 10 pages when possible. Swipe up: next screen if the book does not fit in one (after the last, the first).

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

Hours
- One bar per hour of the day: time read at that hour (sessions split by the hours they cover),
  tone = wpm at that hour. The most read hour, the fastest and the slowest one.

Fonts
- One row per font, the fastest first: wpm bar, time, pages, sessions and average legibility.

Grid and map: tap on a page to see a card with where it is (part, chapter, section, page of the chapter) and the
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
local Screen = Device.screen

local BookMapRow = BookMapWidget.BookMapRow

-- ===== Debug timing =====
-- true: log (logger.dbg, crash.log with debug logging on) how long each step of opening the map takes:
-- the data check, the table (save of the session, queries, layout) and the other views (TOC, header...)
local DEBUG_TIMES = false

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

local function formatDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%d h %02d min", h, m)
    end
    return string.format("%d min", m)
end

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
            if xp then label = tonumber(ui.pagemap:getXPointerPageLabel(xp, true)) end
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
        local label = tonumber(ui.pagemap:getCurrentPageLabel(true))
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
        pcall(function() ref_total = tonumber(ui.pagemap:getLastPageLabel(true)) end)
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
                   %s, %s, %s, %s
            FROM   wpm_stat_data
            WHERE  id_book = ? AND ref_total > 0 AND ref_start IS NOT NULL AND ref_end IS NOT NULL
            ORDER  BY start_time;
        ]], col("ref_pages"), col("words"), col("read_secs"), col("font_name"), col("legibility")))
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
            })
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
    if #data.sessions == 0 then
        return nil, "This book has no sessions with reference pages in wpm_stat_data yet."
    end
    -- The scale in use: the reader's stable pages now (book open), else the one of the most recent
    -- session. Sessions saved with another total are put on it (sessionRange)
    data.ref_total = data.sessions[#data.sessions].ref_total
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
                marker.color = (info.idx % 2 == 1) and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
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

function SessionRow:paintTo(bb, x, y)
    BookMapRow.paintTo(self, bb, x, y)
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
                bb:paintRect(cx, cy, s, s, self:wpmColor(info.wpm))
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
                bb:paintRect(cx, cy, bw, bh, Blitbuffer.COLOR_BLACK)
                bb:paintRect(cx + bw, cy, math.max(1, math.floor(bw / 2)), bh, Blitbuffer.COLOR_WHITE)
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
        bb:paintRect(lx, ly, sw, sw, self:wpmColor(p.min_wpm + (p.max_wpm - p.min_wpm) * i / 5))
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

local function shortDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%dh%02d", h, m)
    end
    return string.format("%d min", m)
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

function SessionList:scrollScreen(dir)
    local new = self.first + dir * self.rows_per_screen
    if new > #self.items then new = 1 end -- past the last screen: back to the first one
    if new < 1 then return end
    self.first = new
end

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
            bb:paintRect(sx, by, sw, bar_h, Blitbuffer.COLOR_BLACK)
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
                bb:paintRect(cx, by, ww, bar_h, Blitbuffer.COLOR_DARK_GRAY)
            end
        end
        cx = cx + self.bar_w + self.sp
        paintText(bb, tostring(s.wpm or 0), self.face, cx, ty)
        -- Thin line between days
        local nxt = self.items[i + 1]
        if nxt and i < last and not nxt.current then
            local d1 = s.current and os.date("%Y%m%d") or os.date("%Y%m%d", s.start_time)
            if d1 ~= os.date("%Y%m%d", nxt.start_time) then
                bb:paintRect(x + self.pad, ry + self.row_h - 1, self.width - 2 * self.pad, 1, Blitbuffer.COLOR_GRAY)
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

function SessionSpeed:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local face = self.face
    local th = self.text_h
    -- Y scale: round up to the next 100 wpm
    local top_wpm = math.max(p.max_wpm, p.session_wpm or 0, 100)
    top_wpm = math.ceil(top_wpm / 100) * 100
    local label_w = textWidth("000", face) + Size.padding.small
    local cx0 = x + self.pad + label_w           -- chart left
    local cw = self.width - 2 * self.pad - label_w -- chart width
    local cy0 = y + th                           -- chart top
    local ch = self.height - 3 * th - 2 * Size.padding.default -- chart height
    local base = cy0 + ch                        -- y of 0 wpm
    local function yOf(wpm) return base - math.floor(wpm * ch / top_wpm) end
    local function xOf(page) return cx0 + math.floor((page - 1) * cw / p.ref_total) end
    -- Grid lines every 100 wpm, with labels
    for v = 0, top_wpm, 100 do
        local ly = yOf(v)
        if v > 0 then
            for gx = cx0, cx0 + cw, Screen:scaleBySize(6) do
                bb:paintRect(gx, ly, Screen:scaleBySize(2), 1, Blitbuffer.COLOR_GRAY)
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
            bb:paintRect(bx, by, bw, base - by,
                         (i % 2 == 1) and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_GRAY_5)
            bb:paintRect(bx, by, bw, Size.line.thick, Blitbuffer.COLOR_BLACK) -- top edge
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
            bb:paintRect(gx, ay, math.min(dash, cx0 + cw - gx), Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
        local str = string.format("average %d", p.avg_wpm)
        local sw = textWidth(str, face)
        bb:paintRect(cx0 + cw - sw - 2 * Size.padding.small, ay - th - Size.padding.small,
                     sw + 2 * Size.padding.small, th, Blitbuffer.COLOR_WHITE)
        paintText(bb, str, face, cx0 + cw - sw - Size.padding.small, ay - th - Size.padding.small)
    end
    -- X axis, parts of the book (first TOC level) as ticks, current position as a triangle
    bb:paintRect(cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    local top_depth
    for _, item in ipairs(p.toc) do
        if not top_depth or item.depth < top_depth then top_depth = item.depth end
    end
    for _, item in ipairs(p.toc) do
        if item.depth == top_depth then
            bb:paintRect(xOf(item.page), base, Size.line.thick, math.floor(th / 2), Blitbuffer.COLOR_BLACK)
        end
    end
    local tri = math.floor(th * 0.6)
    local tx = xOf(p.cur_ref_page)
    for row = 0, tri - 1 do -- small upward triangle under the axis
        bb:paintRect(tx - row, base + Size.line.thick + 1 + row, 2 * row + 1, 1, Blitbuffer.COLOR_BLACK)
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
    return groupWpm(acc.words, acc.read_secs, acc.wpm_dur, acc.dur)
end

-- Local midnight of a timestamp, and day index between 2 midnights (safe with DST changes)
local function midnight(ts)
    local t = os.date("*t", ts)
    return os.time{ year = t.year, month = t.month, day = t.day, hour = 0 }
end

local function dayIndex(from_midnight, ts)
    return math.floor((midnight(ts) - from_midnight) / 86400 + 0.5)
end

local function dashedLine(bb, x1, y1, x2, y2, thickness, color)
    local len = math.max(math.abs(x2 - x1), math.abs(y2 - y1))
    local dash, gap = Screen:scaleBySize(8), Screen:scaleBySize(5)
    local step = 1
    local pos = 0
    while pos <= len do
        if pos % (dash + gap) < dash then
            local t = len > 0 and pos / len or 0
            bb:paintRect(math.floor(x1 + (x2 - x1) * t), math.floor(y1 + (y2 - y1) * t), thickness, thickness, color)
        end
        pos = pos + step
    end
end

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
    self.pad = Size.padding.large
    local sessions = p.data.sessions
    self.first_mid = midnight(sessions[1].start_time)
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
    -- Pace: pages read in the sessions of the last 14 days (or since the first session)
    local window = math.min(14, self.today_idx + 1)
    local from = now - window * 86400
    local pages = 0
    for _, s in ipairs(sessions) do
        if s.start_time >= from then
            pages = pages + (s.last_page - s.first_page + 1)
        end
    end
    pages = pages + (p.nb_current or 0)
    self.pace = pages / window
    self.left = math.max(0, p.ref_total - p.cur_ref_page)
    if self.pace > 0 and self.left > 0 then
        self.days_left = math.ceil(self.left / self.pace)
        self.finish_idx = self.today_idx + math.min(self.days_left, 365)
    end
end

function SessionProgress:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local p = self.parent
    local face, th = self.face, self.text_h
    local label_w = textWidth("0000", face) + Size.padding.small
    local cx0 = x + self.pad + label_w
    local cw = self.width - 2 * self.pad - label_w
    local cy0 = y + th
    local ch = self.height - 5 * th - 3 * Size.padding.default
    local base = cy0 + ch
    local last_idx = math.max(self.today_idx, self.finish_idx or 0)
    local nb_days = last_idx + 1
    local day_w = cw / nb_days
    local function xOf(d) return cx0 + math.floor(d * day_w) end
    local function yOf(page) return base - math.floor(page * ch / p.ref_total) end
    -- Y grid and labels: 0, half, last page
    for _, page in ipairs({ 0, math.floor(p.ref_total / 2), p.ref_total }) do
        local ly = yOf(page)
        if page > 0 then
            for gx = cx0, cx0 + cw, Screen:scaleBySize(6) do
                bb:paintRect(gx, ly, Screen:scaleBySize(2), 1, Blitbuffer.COLOR_GRAY)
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
            bb:paintRect(bx, by, bw, base - by,
                         self.read_day[d] and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    -- Forecast: dashed line from today to the last page
    if self.finish_idx then
        dashedLine(bb, xOf(self.today_idx + 1), yOf(self.progress[self.today_idx]),
                   xOf(self.finish_idx + 1) - 1, yOf(p.ref_total), Size.line.thick + 1, Blitbuffer.COLOR_BLACK)
    end
    bb:paintRect(cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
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
    -- Summary
    local line
    if self.left == 0 then
        line = "Book finished"
    elseif self.finish_idx then
        line = string.format("Pace: %.0f pages/day · %d left · about %d days, around %s",
            self.pace, self.left, self.days_left,
            os.date("%d/%m", self.first_mid + self.finish_idx * 86400 + 43200))
    else
        line = string.format("%d pages left · no reading in the last 14 days", self.left)
    end
    paintText(bb, line, face, x + self.pad, y + self.height - 2 * th - Size.padding.default,
              self.width - 2 * self.pad)
    paintText(bb, "Dark bar: day with reading · light: no reading · dashed: forecast", face,
              x + self.pad, y + self.height - th - Size.padding.small, self.width - 2 * self.pad)
end

-- ===== Hours: when you read this book, and how fast =====

local SessionHours = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionHours:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    self.hours = {}
    for h = 0, 23 do self.hours[h] = newAcc() end
    -- Each session split by the hours it covers
    for _, s in ipairs(p.data.sessions) do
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
    self.most, self.fastest, self.slowest = nil, nil, nil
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

function SessionHours:wpmColor(wpm)
    local t = 1
    if self.max_wpm > self.min_wpm then
        t = (wpm - self.min_wpm) / (self.max_wpm - self.min_wpm)
    end
    t = math.max(0, math.min(1, t))
    return Blitbuffer.Color8(math.floor(0xC8 * (1 - t)))
end

function SessionHours:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local cx0 = x + self.pad
    local cw = self.width - 2 * self.pad
    local cy0 = y + th
    local ch = self.height - 6 * th - 4 * Size.padding.default
    local base = cy0 + ch
    local slot = cw / 24
    local gap = slot >= 6 and Screen:scaleBySize(2) or 0
    for h = 0, 23 do
        local acc = self.hours[h]
        local bx = cx0 + math.floor(h * slot)
        local bw = math.max(1, math.floor((h + 1) * slot) - math.floor(h * slot) - gap)
        if acc.secs > 0 then
            local bh = math.max(2, math.floor(acc.secs * ch / self.max_secs))
            bb:paintRect(bx, base - bh, bw, bh, self:wpmColor(acc.wpm))
            bb:paintRect(bx, base - bh, bw, Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
        if h % 3 == 0 then
            local str = tostring(h)
            paintText(bb, str, face, bx + math.floor((bw - textWidth(str, face)) / 2),
                      base + Size.line.thick + Size.padding.small)
        end
    end
    bb:paintRect(cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    -- Text: the most read hour, the fastest and the slowest one
    local ty = base + th + 2 * Size.padding.default
    local lines = {}
    if self.most then
        table.insert(lines, string.format("You read the most at %d h (%s in total)", self.most,
            shortDuration(self.hours[self.most].secs)))
    end
    if self.fastest then
        table.insert(lines, string.format("Fastest at %d h: %d wpm · slowest at %d h: %d wpm",
            self.fastest, self.max_wpm, self.slowest, self.min_wpm))
    end
    table.insert(lines, "Height: time read · tone: wpm (dark = faster)")
    for i, line in ipairs(lines) do
        paintText(bb, line, face, x + self.pad, ty + (i - 1) * (th + Size.padding.small), self.width - 2 * self.pad)
    end
end

-- ===== Fonts: speed, time and pages with each font =====

local SessionFonts = Widget:extend{
    width = nil,
    height = nil,
    parent = nil, -- the SessionBookMap
}

function SessionFonts:init()
    local p = self.parent
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 15)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    local by_font, order = {}, {}
    for _, s in ipairs(p.data.sessions) do
        local name = (s.font_name and s.font_name ~= "") and s.font_name or "—"
        local acc = by_font[name]
        if not acc then
            acc = newAcc()
            acc.name = name
            acc.leg_sum, acc.leg_n = 0, 0
            by_font[name] = acc
            table.insert(order, acc)
        end
        accAdd(acc, s)
        acc.pages = acc.pages + (s.last_page - s.first_page + 1)
        acc.sessions = acc.sessions + 1
        if s.legibility then
            acc.leg_sum = acc.leg_sum + s.legibility
            acc.leg_n = acc.leg_n + 1
        end
    end
    self.max_wpm = 1
    for _, acc in ipairs(order) do
        acc.wpm = accWpm(acc)
        if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm end
    end
    table.sort(order, function(a, b) return a.wpm > b.wpm end)
    self.rows = order
    self.row_h = math.floor(self.text_h * 2.6)
end

function SessionFonts:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local W = self.width - 2 * self.pad
    local name_w = math.floor(W * 0.32)
    local num_w = textWidth("000 wpm", face)
    local bar_w = W - name_w - num_w - 2 * Size.padding.default
    local bar_h = math.floor(th * 0.7)
    local max_rows = math.max(1, math.floor((self.height - th) / self.row_h))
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
            bb:paintRect(cx, by, ww, bar_h, i == 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY)
        end
        cx = cx + bar_w + Size.padding.default
        paintText(bb, string.format("%d wpm", acc.wpm), face, cx, ry)
        -- Second line: time, pages, sessions, legibility
        local details = string.format("%s · %d pages · %d %s", shortDuration(acc.secs), acc.pages,
            acc.sessions, acc.sessions == 1 and "session" or "sessions")
        if acc.leg_n > 0 then
            details = details .. string.format(" · legibility %d", math.floor(acc.leg_sum / acc.leg_n + 0.5))
        end
        paintText(bb, details, self.small_face, x + self.pad + name_w, ry + th + Size.padding.small, bar_w + num_w)
        if i < math.min(#self.rows, max_rows) then
            bb:paintRect(x + self.pad, ry + self.row_h - Size.padding.small, W, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    if #self.rows == 1 and self.rows[1].name == "—" then
        paintText(bb, "The sessions of this book have no font saved.", self.small_face,
                  x + self.pad, y + self.row_h + th, W)
    end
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

function SessionHeader:paintTo(bb, x, y)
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
    self.view_mode = "table"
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
local VIEWS = { "table", "grid", "list", "speed", "progress", "hours", "fonts", "map" }
local VIEWS_NO_DOC = { "table", "grid", "list", "speed", "progress", "hours", "fonts" }

-- The views of this map: all of them, or all but the book map when the book is not open
function SessionBookMap:getViewsList()
    -- The book map view only needs the chapters: without the document, it is shown when they were saved
    if self.ui.document or #(self.toc or {}) > 0 then return VIEWS end
    return VIEWS_NO_DOC
end
local VIEW_TITLES = {
    table = "Reading history",
    grid = "Session map",
    list = "Sessions",
    speed = "Speed",
    progress = "Progress",
    hours = "Time of day",
    fonts = "Fonts",
    map = "Book map",
}
local VIEW_CLASSES = {
    grid = SessionGrid,
    list = SessionList,
    speed = SessionSpeed,
    progress = SessionProgress,
    hours = SessionHours,
    fonts = SessionFonts,
}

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
            ["Book total"] = "Book total",
            ["Actual reading total"] = "Actual reading",
            ["Visible period"] = "Visible period",
            ["Visible sessions"] = "Visible sessions",
            ["Daily avg"] = "Daily avg",
            ["Avg session"] = "Avg session",
            ["Med session"] = "Med session",
            ["Summary"] = "Summary",
            ["PAGES and SPEED count stable pages"] = "PAGES and SPEED count stable pages",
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
    local SPEED_MIN_DURATION_SECONDS = 120
    local SPEED_MIN_PAGES = 3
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

    local function formatSpeed(pages, seconds)
        if not pages or pages < SPEED_MIN_PAGES or not seconds or seconds < SPEED_MIN_DURATION_SECONDS then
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
                    duration = num("duration", i) or 0,
                    read_secs = num("read_secs", i),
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
        if pages < SPEED_MIN_PAGES or secs < SPEED_MIN_DURATION_SECONDS then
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
            local header_widget = TextWidget:new{ text = header_text, face = fonts.header, fgcolor = COLOR_MUTED }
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
                return fixedCol(TextWidget:new{ text = text, face = face, fgcolor = color or COLOR_TEXT }, layout.col_width)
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
                return fixedCol(TextWidget:new{ text = text, face = face, fgcolor = color or COLOR_TEXT }, layout.col_width)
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

    function DaySessions:build()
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
                    TextWidget:new{
                        text = string.format("%s · %d %s", formatDate(self.date), n, n == 1 and _("session") or _("sessions")),
                        face = fonts.title_main, fgcolor = COLOR_TEXT,
                    },
                    VerticalSpan:new{ height = Size.padding.tiny or 2 },
                    TextWidget:new{ text = totals, face = fonts.title_author, fgcolor = COLOR_MUTED },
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

    function DaySessions:onTapClose()
        UIManager:close(self, "ui", self.frame.dimen or self.dimen)
        if self.close_callback then self.close_callback() end
        return true
    end
    DaySessions.onSwipeClose = DaySessions.onTapClose
    DaySessions.onAnyKeyPressed = DaySessions.onTapClose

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
                TextWidget:new{
                    text = label,
                    face = enabled and fonts.cell or fonts.header,
                },
            }
        end

        local function makeSep()
            return LineWidget:new{
                dimen = Geom:new{ w = Size.line.thin, h = Screen:scaleBySize(24) },
                background = Blitbuffer.COLOR_LIGHT_GRAY,
            }
        end

        local page_lbl = TextWidget:new{
            text = string.format("%d / %d", current_page, total_pages),
            face = fonts.cell,
        }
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

        self.layout = buildLayout(screen_w, Size.padding.default, Screen:scaleBySize(4))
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
            first.read_secs = first.read_secs + session_duration
            first.sessions = first.sessions + 1
            if cur_pages then
                first.pages = (first.pages or 0) + cur_pages
                first.speed_pages = first.speed_pages + cur_pages
                first.speed_secs = first.speed_secs + session_duration
                if cur_first and (first.first_page == nil or new_day) then first.first_page = cur_first end
                if cur_last then first.last_page = cur_last end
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
                read_secs = session_duration,
                pages = cur_pages,
                first_page = cur_first,
                last_page = cur_last,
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
            actual_book_time = actual_book_time,
            days_read = days_read,
            book_title = getBookTitle(self.ui),
            book_author = getBookAuthor(self.ui),
        }
    end

    function ReadingStatsTable:buildContent()
        if not self._data then self:loadData() end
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
                    TextWidget:new{ text = label, face = fonts.stat_label, fgcolor = COLOR_MUTED },
                    TextWidget:new{ text = value, face = fonts.stat_value, fgcolor = COLOR_TEXT },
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

        local total_book_time = sumDuration(daily_stats)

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
        local book_row = statRow{
            { string.format("%dd", days_read), _("Days Read") },
            { formatDurationCompact(total_book_time), _("Book total") },
            { formatDurationCompact(actual_book_time), _("Actual reading total") },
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
        local pages_per_session = getPagesPerSession(visible_sessions)
        local progress_efficiency = getProgressEfficiency(all_stats)

        -- habits: time per day and per session, then speed
        local habits_row = statRow{
            { formatDurationCompact(daily_avg_seconds), _("Daily avg") },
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

        local session_widget = HorizontalGroup:new{
            TextWidget:new{ text = _("This session") .. "  ", face = fonts.session, fgcolor = COLOR_MUTED },
            TextWidget:new{ text = formatSeconds(session_duration), face = fonts.session_bold, fgcolor = COLOR_TEXT },
        }

        local note_widget = TextWidget:new{
            text = _("PAGES and SPEED count stable pages"),
            face = fonts.stat_label, fgcolor = COLOR_MUTED,
        }

        local summary_widget = TextWidget:new{
            text = string.format("%s: %s · %s %s · %s %s",
                _("Summary"),
                formatDurationCompact(all_time),
                formatProgressTotal((all_stats[1] and all_stats[1].progress) or 0), _("total"),
                formatProgressDelta((all_stats[1] and all_stats[1].delta_progress) or 0), _("gain")),
            face = fonts.summary, fgcolor = COLOR_MUTED,
        }

        local summary_block = VerticalGroup:new{
            align = "left",
            summary_widget,
            VerticalSpan:new{ height = Size.padding.tiny or 2 },
            note_widget,
        }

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
        self:goToPage(1)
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
                    if self:orderChanged() then self:goToPage(1) end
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
        local ok2, tbl = xpcall(function() return ReadingStatsTable:new{ ui = self.ui, start_page = 1, session = self.session } end,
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

-- Menu icon: next view (grid -> list -> speed -> progress -> hours -> fonts -> map -> grid)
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
        pcall(function() now_total = tonumber(self.ui.pagemap:getLastPageLabel(true)) end)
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

-- The tiles of the header: sessions, time, wpm, how much of the book is read, and the session in
-- progress (or the pages left when there is none)
function SessionBookMap:getSummaryTiles()
    local pct = math.floor(self.nb_read * 100 / self.ref_total + 0.5)
    local tiles = {
        { tostring(#self.data.sessions), #self.data.sessions == 1 and "session" or "sessions" },
        { shortDuration(self.total_secs), "read" },
        { self.avg_wpm > 0 and tostring(self.avg_wpm) or "–", "wpm" },
        { string.format("%d%%", pct), string.format("of %d pages", self.ref_total) },
    }
    if self.nb_current > 0 then
        local label = "this session"
        if self.session_wpm and self.session_wpm > 0 then
            label = string.format("now · %d wpm", self.session_wpm)
        end
        table.insert(tiles, { string.format("%d p", self.nb_current), label })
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
    bb:paintRoundedRect(x, ty, self.width, track_h, Blitbuffer.Color8(0xE6), math.floor(track_h / 2))
    if self.span_first and self.span_last then
        local sx = xOf(self.span_first)
        local sw = math.max(2, xOf(self.span_last + 1) - sx)
        bb:paintRect(sx, ty, sw, track_h, Blitbuffer.Color8(0x99))
    end
    local mw = math.max(3, Screen:scaleBySize(3))
    local mx = math.max(x, math.min(x + self.width - mw, xOf(self.page) - math.floor(mw / 2)))
    bb:paintRect(mx, y, mw, self.height, Blitbuffer.COLOR_BLACK)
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
    bb:paintRoundedRect(x, y, self.width, self.height, Blitbuffer.Color8(0xE6), r)
    local w = math.floor(self.width * math.max(0, math.min(1, self.ratio)))
    if w > 0 then
        w = math.max(w, self.height)
        if self.hatched then
            bb:hatchRect(x, y, w, self.height, math.max(1, math.floor(self.height / 3)), Blitbuffer.COLOR_BLACK)
        else
            bb:paintRoundedRect(x, y, w, self.height, Blitbuffer.COLOR_DARK_GRAY, r)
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
    pcall(function() now_total = tonumber(ui.pagemap:getLastPageLabel(true)) end)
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
        if map.nb_current > 0 then table.insert(d, string.format("%d pages so far", map.nb_current)) end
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

function SessionBookMap:showPageDetails(page)
    UIManager:show(PageDetailsDialog:new{ map = self, page = page })
end

-- ===== Gestures =====

function SessionBookMap:onTap(_, ges)
    if self.view_mode == "table" then
        local target = self:getTablePageAt(ges.pos.x, ges.pos.y)
        if target then
            self:showTable(target)
            return true
        end
        -- Tap on a day: its sessions, in a window over the table
        local tbl = self.history_table
        local day = tbl and tbl:getDayAt(ges.pos.y)
        if day then
            tbl:showDaySessions(day, function()
                -- order changed in the window: the table follows it, from its first page
                if tbl:orderChanged() then
                    tbl:goToPage(1)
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
        if self.view_mode ~= "grid" then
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

function SessionBookMap:onSwipe(_, ges)
    local direction = ges.direction
    -- One finger: left / right = next / previous view, up = next screen (next table page, next
    -- part of the map...), down = close. Two fingers left / right turn the screens.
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

-- Long press in the book map: one more chapter level (after the deepest, none)
function SessionBookMap:onHold()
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
    pcall(function() s.now_ref_total = tonumber(ui.pagemap:getLastPageLabel(true)) end)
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
            local last_end = tonumber(conn:rowexec(string.format(
                "SELECT max(start_time + duration) FROM wpm_stat_data WHERE id_book = %d;",
                stats.id_curr_book)))
            if last_end and (not s.start or last_end > s.start) then s.start = last_end end
            -- Reference total of the most recent saved session: the scale of ref_start / ref_end
            s.ref_total = tonumber(conn:rowexec(string.format(
                "SELECT ref_total FROM wpm_stat_data WHERE id_book = %d AND ref_total > 0 ORDER BY start_time DESC LIMIT 1;",
                stats.id_curr_book)))
            if s.start then
                db_secs = tonumber(conn:rowexec(string.format(
                    "SELECT sum(duration) FROM page_stat_data WHERE id_book = %d AND start_time >= %d;",
                    stats.id_curr_book, s.start))) or 0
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
    s.duration = db_secs + mem_secs + live_secs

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
    if stats.insertDB then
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
    }
    t("first screen built (table)")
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
    function PageTextInfo:onShowSessionBookMap()
        if not (self.ui and self.ui.document) then return false end
        local t = debugTimer()
        local session_wpm
        if self.getSessionWpm then
            local ok, wpm = pcall(self.getSessionWpm, self)
            session_wpm = ok and wpm or nil
        end
        t("getSessionWpm (before the map)")
        local ok, err = xpcall(function()
            SessionBookMap.show(self.ui, { session_wpm = session_wpm })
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

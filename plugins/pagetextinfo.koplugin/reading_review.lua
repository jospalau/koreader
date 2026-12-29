-- Review panel (three words looked up in this book) and, with a tap on it, a random highlight from another book.
-- Tap anywhere on the review: the quote. Hold a word: dictionary. Tap outside: close.
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local SQ3 = require("lua-ljsqlite3/init")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Review = {}

local function S(v) return math.floor(v * math.min(Screen:getWidth() / 1072, Screen:getHeight() / 1448) + 0.5) end
local function P(n) return math.max(1, S(n)) end

-- Three random words of this book saved by the vocabulary builder
local function getWords(title)
    local words = {}
    local path = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    if not title or lfs.attributes(path, "mode") ~= "file" then return words end
    local ok, conn = pcall(SQ3.open, path, "ro")
    if not ok or not conn then return words end
    local done, err = pcall(function()
        local stmt = conn:prepare([[
            SELECT v.word, v.prev_context, v.next_context FROM vocabulary v
            JOIN title t ON t.id = v.title_id WHERE t.name = ? ORDER BY random() LIMIT 3;]])
        stmt:bind(title)
        local row = stmt:step()
        while row do
            local word, before, after = row[1], row[2] or "", row[3] or ""
            -- a few words on each side are enough
            before = before:match("(%S*%s*%S*%s*%S*%s*%S*%s*)$") or before
            after = after:match("^(%s*%S*%s*%S*%s*%S*%s*%S*)") or after
            local sentence = (before .. word .. after):gsub("%s+", " ")
            table.insert(words, { word = word, sentence = (before ~= "" or after ~= "") and ("«…" .. sentence .. "…»") or nil })
            row = stmt:step()
        end
        stmt:close()
    end)
    if not done then logger.warn("Review: vocabulary:", err) end
    conn:close()
    return words
end

local function highlights(annotations)
    local found = {}
    for _, a in ipairs(annotations or {}) do
        -- same as the quotes tab of bookmarks-screen.lua: a highlight without note and not "no quote"
        if a.drawer and not a.no_quote and (not a.note or a.note == "") and a.text and a.text:match("%S") then
            table.insert(found, a)
        end
    end
    return found
end

local function makeQuote(a, title)
    local text = a.text:gsub("%s+", " ")
    local chars = require("util").splitToChars(text)
    if #chars > 400 then text = table.concat(chars, "", 1, 400) .. "…" end
    return {
        text = "«" .. text .. "»",
        source = (title or "") .. (a.datetime and ("  ·  " .. a.datetime:sub(1, 10)) or ""),
    }
end

-- A random highlight from another book of the history; from the open book if no other has any
local function getQuote(ui)
    local current = ui.document and ui.document.file
    local files = {}
    for _, item in ipairs(require("readhistory").hist) do
        if item.file ~= current then table.insert(files, item.file) end
    end
    local total, sidecars = #files, 0
    while #files > 0 do
        local file = table.remove(files, math.random(#files))
        if DocSettings:hasSidecarFile(file) then
            sidecars = sidecars + 1
            local settings = DocSettings:open(file)
            local found = highlights(settings:readSetting("annotations"))
            if #found > 0 then
                local props = settings:readSetting("doc_props") or {}
                return makeQuote(found[math.random(#found)], props.title or file:match("([^/]+)%.%w+$"))
            end
        end
    end
    local found = highlights(ui.annotation and ui.annotation.annotations)
    print("REVIEW quotes: history", total, "with sidecar", sidecars, "highlights in this book", #found)
    if #found > 0 then
        return makeQuote(found[math.random(#found)], ui.doc_props and ui.doc_props.display_title)
    end
end

local function textBox(text, face, size, width, bold, center)
    return TextBoxWidget:new{
        text = text, face = Font:getFace(face, size), width = width, bold = bold,
        alignment = center and "center" or "left",
    }
end

local function drawBox(bb, x, y, w, h, b)
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(x, y, w, b, black)
    bb:paintRect(x, y + h - b, w, b, black)
    bb:paintRect(x, y, b, h, black)
    bb:paintRect(x + w - b, y, b, h, black)
end

-- Bottom panel. items: list of { widgets = {...}, box = bool, word = string or nil }
local function showPanel(plugin, title, items, on_tap, on_hold)
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local margin, pad = S(22), S(14)
    local head_h = S(24) + 7 * P(6) + S(24)
    local height = head_h
    for _, item in ipairs(items) do
        item.h = 2 * pad
        for _, w in ipairs(item.widgets) do item.h = item.h + w:getSize().h end
        height = height + item.h + pad
    end
    local top = screen_h - height
    local area = Geom:new{ x = 0, y = top, w = screen_w, h = height }
    local everywhere = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
    local panel = InputContainer:new{
        dimen = everywhere,
        ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = everywhere } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = everywhere } },
            HoldWord = { GestureRange:new{ ges = "hold", range = everywhere } },
        },
        disable_double_tap = plugin:isDoubleTapDisabled(),
    }
    function panel:paintTo(bb)
        bb:paintRect(0, top, screen_w, height, Blitbuffer.COLOR_WHITE)
        bb:paintRect(0, top, screen_w, P(4), Blitbuffer.COLOR_BLACK)
        plugin:paintPixelText(bb, margin, top + S(24), title, P(6))
        local y = top + head_h
        for _, item in ipairs(items) do
            item.y = y
            if item.box then drawBox(bb, margin, y, screen_w - 2 * margin, item.h, P(3)) end
            local ty = y + pad
            for _, w in ipairs(item.widgets) do
                w:paintTo(bb, margin + pad, ty)
                ty = ty + w:getSize().h
            end
            y = y + item.h + pad
        end
    end
    function panel:onTapClose(_arg, ges)
        local pos = ges and ges.pos
        UIManager:close(self)
        if pos and pos.y >= top and on_tap then on_tap() end
        return true
    end
    function panel:onHoldWord(_arg, ges)
        local pos = ges and ges.pos
        if pos and on_hold then
            for _, item in ipairs(items) do
                if item.word and item.y and pos.y >= item.y and pos.y < item.y + item.h then
                    UIManager:close(self)
                    on_hold(item.word)
                    break
                end
            end
        end
        return true
    end
    function panel:onSwipeClose()
        UIManager:close(self)
        return true
    end
    function panel:onCloseWidget()
        for _, item in ipairs(items) do
            for _, w in ipairs(item.widgets) do w:free() end
        end
        UIManager:setDirty(nil, "ui", area)
    end
    UIManager:show(panel, "ui", area)
end

local function textWidth()
    return Screen:getWidth() - 2 * (S(22) + S(14))
end

function Review.showQuote(plugin)
    local quote = getQuote(plugin.ui)
    local width = textWidth()
    local widgets
    if quote then
        widgets = {
            textBox(quote.text, "noto/NotoSerif-Italic.ttf", 20, width, false, true),
            textBox(quote.source, "cfont", 15, width, false, true),
        }
    else
        widgets = { textBox("No highlights found.", "cfont", 18, width, false, true) }
    end
    showPanel(plugin, "QUOTE", { { widgets = widgets } })
end

function Review.show(plugin)
    local props = plugin.ui.doc_props
    local width = textWidth()
    local items = {}
    for _, w in ipairs(getWords(props and props.display_title)) do
        local widgets = { textBox(w.word, "cfont", 22, width, true) }
        if w.sentence then table.insert(widgets, textBox(w.sentence, "noto/NotoSerif-Italic.ttf", 18, width)) end
        table.insert(items, { widgets = widgets, box = true, word = w.word })
    end
    if #items == 0 then
        items[1] = { widgets = { textBox("No words looked up in this book yet. Tap for a quote.", "cfont", 18, width, false, true) } }
    end
    showPanel(plugin, "REVIEW", items, function()
        Review.showQuote(plugin)
    end, function(word)
        plugin.ui.dictionary:onLookupWord(word, true)
    end)
    return true
end

-- "On this day": what was read and highlighted on today's date in past years. With a tap on it: a week, a month and
-- a year ago, and this year against the previous one.
local highlights_cache -- the list of this session, rebuilt when the day or the book changes

local DATE_SQL = "strftime('%Y-%m-%d', p.start_time, 'unixepoch', 'localtime')"

-- Calls fn(conn) on the statistics database
local function withStats(fn)
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(path, "mode") ~= "file" then return end
    local ok, conn = pcall(SQ3.open, path, "ro")
    if not ok or not conn then return end
    local done, err = pcall(fn, conn)
    if not done then logger.warn("Review: statistics:", err) end
    conn:close()
end

-- Start and end of a day, to search by start_time: it is indexed, computing the date of every row is very slow
local function dayRange(year, month, day)
    return os.time{ year = year, month = month, day = day, hour = 0 },
        os.time{ year = year, month = month, day = day + 1, hour = 0 }
end

-- Books read at least a minute on the days of ranges (list of {from, to}): { [date] = { {title, minutes}, ... } }
local function getBooksRead(ranges)
    local dates = {}
    if #ranges == 0 then return dates end
    local where, args = {}, {}
    for _, range in ipairs(ranges) do
        table.insert(where, "(p.start_time >= ? AND p.start_time < ?)")
        table.insert(args, range[1])
        table.insert(args, range[2])
    end
    withStats(function(conn)
        local stmt = conn:prepare("SELECT " .. DATE_SQL .. ", b.title, sum(p.duration) "
            .. "FROM page_stat_data p JOIN book b ON b.id = p.id_book WHERE " .. table.concat(where, " OR ")
            .. " GROUP BY 1, b.id HAVING sum(p.duration) >= 60 ORDER BY 1 DESC, 3 DESC;")
        stmt:bind(unpack(args))
        local row = stmt:step()
        while row do
            local date = row[1]
            dates[date] = dates[date] or {}
            table.insert(dates[date], { title = row[2], minutes = math.floor(tonumber(row[3]) / 60) })
            row = stmt:step()
        end
        stmt:close()
    end)
    return dates
end

-- First year with statistics
local function firstYear()
    local year
    withStats(function(conn)
        local first = tonumber(conn:rowexec("SELECT min(start_time) FROM page_stat_data;"))
        if first then year = tonumber(os.date("%Y", first)) end
    end)
    return year
end

-- Highlights of each book of the history, kept on disk: a sidecar is only read again when it has changed
local function getSavedHighlights(current)
    local cache = require("luasettings"):open(DataStorage:getSettingsDir() .. "/review_highlights.lua")
    local saved = cache:readSetting("files") or {}
    local files, changed = {}, false
    for _, item in ipairs(require("readhistory").hist) do
        local sidecar = item.file ~= current and DocSettings:findSidecarFile(item.file)
        if sidecar then
            local mtime = lfs.attributes(sidecar, "modification")
            local entry = saved[item.file]
            if not entry or entry.mtime ~= mtime then
                local ok, data = pcall(dofile, sidecar)
                data = ok and type(data) == "table" and data or {}
                entry = { mtime = mtime, items = {},
                    title = data.doc_props and data.doc_props.title or item.file:match("([^/]+)%.%w+$") }
                for _, a in ipairs(highlights(data.annotations)) do
                    if a.datetime then
                        table.insert(entry.items, { date = a.datetime:sub(1, 10), text = a.text })
                    end
                end
                changed = true
            end
            files[item.file] = entry
        end
    end
    if changed then
        -- the open book is not looked at, keep what was known of it
        files[current or ""] = files[current or ""] or saved[current or ""]
        cache:saveSetting("files", files)
        cache:flush()
    end
    return files
end

-- Every highlight of the open book and of the history, with its date
local function getAllHighlights(ui)
    local today = os.date("%Y-%m-%d")
    local current = ui.document and ui.document.file
    if highlights_cache and highlights_cache.today == today and highlights_cache.file == current then
        return highlights_cache.list
    end
    local list = {}
    -- the open book: its highlights in memory are newer than its sidecar
    for _, a in ipairs(highlights(ui.annotation and ui.annotation.annotations)) do
        if a.datetime then
            table.insert(list, { date = a.datetime:sub(1, 10), text = a.text,
                title = ui.doc_props and ui.doc_props.display_title })
        end
    end
    for file, entry in pairs(getSavedHighlights(current)) do
        if file ~= current then
            for _, h in ipairs(entry.items) do
                table.insert(list, { date = h.date, text = h.text, title = entry.title })
            end
        end
    end
    highlights_cache = { today = today, file = current, list = list }
    return list
end

-- One box of the panels: a header, up to two books with their minutes and one of the highlights
local function dayItem(header, books, found, width, max_chars)
    local widgets = { textBox(header, "cfont", 20, width, true) }
    for j = 1, math.min(2, #books) do
        table.insert(widgets, textBox(books[j].title .. "  ·  " .. books[j].minutes .. " min", "cfont", 17, width))
    end
    if #found > 0 then
        local h = found[math.random(#found)]
        local text = h.text:gsub("%s+", " ")
        local chars = require("util").splitToChars(text)
        if #chars > max_chars then text = table.concat(chars, "", 1, max_chars) .. "…" end
        -- the book is only named if it is not already above
        local listed = false
        for j = 1, math.min(2, #books) do
            if books[j].title == h.title then listed = true end
        end
        table.insert(widgets, textBox("«" .. text .. "»" .. ((not listed and h.title) and ("  — " .. h.title) or ""),
            "noto/NotoSerif-Italic.ttf", 17, width))
    end
    if #widgets == 1 then
        table.insert(widgets, textBox("Nothing that day.", "cfont", 17, width))
    end
    return { widgets = widgets, box = true }
end

-- Today's date some months or days back; 31 March a month back is the last day of February
local function dateBack(months, days)
    local now = os.date("*t")
    local last = os.date("*t", os.time{ year = now.year, month = now.month - months + 1, day = 0, hour = 12 }).day
    return os.date("%Y-%m-%d", os.time{ year = now.year, month = now.month - months,
        day = math.min(now.day, last) - days, hour = 12 })
end

-- Time read from 1 January up to today's date, this year and the previous one
local function yearItem(width)
    local year = tonumber(os.date("%Y"))
    local seconds = {}
    local now_t = os.date("*t")
    withStats(function(conn)
        local stmt = conn:prepare("SELECT sum(duration) FROM page_stat_data WHERE start_time >= ? AND start_time < ?;")
        for _, y in ipairs{ year, year - 1 } do
            local _, to = dayRange(y, now_t.month, now_t.day)
            stmt:reset():bind(os.time{ year = y, month = 1, day = 1, hour = 0 }, to)
            local row = stmt:step()
            seconds[y] = row and tonumber(row[1]) or 0
        end
        stmt:close()
    end)
    local function hm(s) return string.format("%d h %02d min", math.floor(s / 3600), math.floor(s % 3600 / 60)) end
    local now, before = seconds[year] or 0, seconds[year - 1] or 0
    local balance = "No data for " .. (year - 1) .. " up to this date."
    if before > 0 then
        balance = hm(math.abs(now - before)) .. (now >= before and " ahead" or " behind")
    end
    return { box = true, widgets = {
        textBox("Your year up to today", "cfont", 20, width, true),
        textBox(year .. ": " .. hm(now) .. "    " .. (year - 1) .. ": " .. hm(before), "cfont", 17, width),
        textBox(balance, "cfont", 17, width, true),
    } }
end

function Review.showLookingBack(plugin)
    local periods = {
        { "A week ago", dateBack(0, 7) },
        { "A month ago", dateBack(1, 0) },
        { "A year ago", dateBack(12, 0) },
    }
    local ranges = {}
    for _, period in ipairs(periods) do
        local y, m, d = period[2]:match("(%d+)-(%d+)-(%d+)")
        table.insert(ranges, { dayRange(tonumber(y), tonumber(m), tonumber(d)) })
    end
    local books = getBooksRead(ranges)
    local all = getAllHighlights(plugin.ui)
    local width = textWidth()
    local items = {}
    for _, period in ipairs(periods) do
        local label, date = period[1], period[2]
        local found = {}
        for _, h in ipairs(all) do
            if h.date == date then table.insert(found, h) end
        end
        table.insert(items, dayItem(label .. "  ·  " .. date, books[date] or {}, found, width, 100))
    end
    table.insert(items, yearItem(width))
    showPanel(plugin, "LOOKING BACK", items)
end

function Review.showOnThisDay(plugin)
    local today = os.date("%Y-%m-%d")
    local this_year, day = today:sub(1, 4), today:sub(6)
    local years = {}
    local function yearData(year)
        years[year] = years[year] or { books = {}, highlights = {} }
        return years[year]
    end
    local ranges = {}
    local month, mday = tonumber(day:sub(1, 2)), tonumber(day:sub(4, 5))
    for year = firstYear() or tonumber(this_year), tonumber(this_year) - 1 do
        -- 29 February only exists in leap years
        local from, to = dayRange(year, month, mday)
        if os.date("%m-%d", from) == day then table.insert(ranges, { from, to }) end
    end
    for date, books in pairs(getBooksRead(ranges)) do yearData(date:sub(1, 4)).books = books end
    for _, h in ipairs(getAllHighlights(plugin.ui)) do
        if h.date:sub(6) == day and h.date:sub(1, 4) < this_year then
            table.insert(yearData(h.date:sub(1, 4)).highlights, h)
        end
    end
    local sorted = {}
    for year in pairs(years) do table.insert(sorted, year) end
    table.sort(sorted, function(a, b) return a > b end)
    local width = textWidth()
    local items = {}
    for i = 1, math.min(3, #sorted) do
        local year = sorted[i]
        local ago = tonumber(this_year) - tonumber(year)
        table.insert(items, dayItem(year .. "  ·  " .. ago .. (ago == 1 and " year ago" or " years ago"),
            years[year].books, years[year].highlights, width, 160))
    end
    if #items == 0 then
        items[1] = { widgets = { textBox("Nothing on this day in past years. Tap to look back.", "cfont", 18, width, false, true) } }
    end
    showPanel(plugin, "ON THIS DAY", items, function()
        Review.showLookingBack(plugin)
    end)
    return true
end

return Review

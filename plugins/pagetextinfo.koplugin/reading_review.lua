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

-- "On this day": what was read and highlighted on today's date in past years
local on_this_day_cache -- going through every sidecar takes a moment, once a day is enough

local function getReadOnThisDay(day, this_year, years)
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(path, "mode") ~= "file" then return end
    local ok, conn = pcall(SQ3.open, path, "ro")
    if not ok or not conn then return end
    local done, err = pcall(function()
        local stmt = conn:prepare([[
            SELECT strftime('%Y', p.start_time, 'unixepoch', 'localtime'), b.title, sum(p.duration)
            FROM page_stat_data p JOIN book b ON b.id = p.id_book
            WHERE strftime('%m-%d', p.start_time, 'unixepoch', 'localtime') = ?
                AND strftime('%Y', p.start_time, 'unixepoch', 'localtime') < ?
            GROUP BY 1, b.id HAVING sum(p.duration) >= 60 ORDER BY 1 DESC, 3 DESC;]])
        stmt:bind(day, this_year)
        local row = stmt:step()
        while row do
            local year = row[1]
            years[year] = years[year] or { books = {}, highlights = {} }
            table.insert(years[year].books, { title = row[2], minutes = math.floor(tonumber(row[3]) / 60) })
            row = stmt:step()
        end
        stmt:close()
    end)
    if not done then logger.warn("Review: statistics:", err) end
    conn:close()
end

local function getHighlightsOnThisDay(ui, day, this_year, years)
    local function add(annotations, title)
        for _, a in ipairs(highlights(annotations)) do
            local date = a.datetime
            if date and date:sub(6, 10) == day and date:sub(1, 4) < this_year then
                local year = date:sub(1, 4)
                years[year] = years[year] or { books = {}, highlights = {} }
                table.insert(years[year].highlights, { text = a.text, title = title })
            end
        end
    end
    -- the open book: its highlights in memory are newer than its sidecar
    local current = ui.document and ui.document.file
    add(ui.annotation and ui.annotation.annotations, ui.doc_props and ui.doc_props.display_title)
    for _, item in ipairs(require("readhistory").hist) do
        if item.file ~= current and DocSettings:hasSidecarFile(item.file) then
            local settings = DocSettings:open(item.file)
            local props = settings:readSetting("doc_props") or {}
            add(settings:readSetting("annotations"), props.title or item.file:match("([^/]+)%.%w+$"))
        end
    end
end

local function getOnThisDay(ui)
    local today = os.date("%Y-%m-%d")
    local file = ui.document and ui.document.file
    if on_this_day_cache and on_this_day_cache.today == today and on_this_day_cache.file == file then
        return on_this_day_cache.years
    end
    local this_year, day = today:sub(1, 4), today:sub(6)
    local years = {}
    getReadOnThisDay(day, this_year, years)
    getHighlightsOnThisDay(ui, day, this_year, years)
    on_this_day_cache = { today = today, file = file, years = years }
    return years
end

function Review.showOnThisDay(plugin)
    local years = getOnThisDay(plugin.ui)
    local sorted = {}
    for year in pairs(years) do table.insert(sorted, year) end
    table.sort(sorted, function(a, b) return a > b end)
    local width = textWidth()
    local items = {}
    for i = 1, math.min(3, #sorted) do
        local year = sorted[i]
        local data = years[year]
        local ago = tonumber(os.date("%Y")) - tonumber(year)
        local widgets = { textBox(year .. "  ·  " .. ago .. (ago == 1 and " year ago" or " years ago"), "cfont", 20, width, true) }
        for j = 1, math.min(2, #data.books) do
            local book = data.books[j]
            table.insert(widgets, textBox(book.title .. "  ·  " .. book.minutes .. " min", "cfont", 17, width))
        end
        if #data.highlights > 0 then
            local h = data.highlights[math.random(#data.highlights)]
            local text = h.text:gsub("%s+", " ")
            local chars = require("util").splitToChars(text)
            if #chars > 160 then text = table.concat(chars, "", 1, 160) .. "…" end
            -- the book is only named if it is not already above
            local listed = false
            for j = 1, math.min(2, #data.books) do
                if data.books[j].title == h.title then listed = true end
            end
            table.insert(widgets, textBox("«" .. text .. "»" .. ((not listed and h.title) and ("  — " .. h.title) or ""),
                "noto/NotoSerif-Italic.ttf", 17, width))
        end
        table.insert(items, { widgets = widgets, box = true })
    end
    if #items == 0 then
        items[1] = { widgets = { textBox("Nothing on this day in past years.", "cfont", 18, width, false, true) } }
    end
    showPanel(plugin, "ON THIS DAY", items)
    return true
end

return Review

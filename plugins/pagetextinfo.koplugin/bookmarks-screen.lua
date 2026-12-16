-- Bookmarks screen as cards, opened with a two finger swipe to the left.
-- Goes in plugins/pagetextinfo.koplugin/ (used by main.lua: gesture and event).
--
--   tap on a card ......... go there
--   hold on a card ........ KOReader's details window (edit note, edit text, remove)
--   swipe left / right .... next / previous page
--   two fingers right ..... close
--   "Recent" / "By page" ......... order of the list (it is remembered)
--   "•••" ......................... KOReader's own list (search, select, export...)

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local BookmarkBrowser = require("ui/widget/bookmarkbrowser")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local util = require("util")
local _ = require("gettext")
local Screen = Device.screen

local MUTED = Blitbuffer.COLOR_DARK_GRAY
local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE

local TABS = {
    { id = "all",       text = _("All") },
    { id = "highlight", text = _("Highlights") },
    { id = "quote",     text = _("Quotes") },
    { id = "note",      text = _("Notes") },
    { id = "bookmark",  text = _("Bookmarks") },
}

local TEXT_LINES = 4 -- lines of highlighted text on a card
local NOTE_LINES = 3 -- lines of the note
local BY_PAGE = "pagetextinfo_bookmarks_by_page" -- setting: list in page order instead of by date

local function S(n) return Screen:scaleBySize(n) end

local function line(text, face, max_width, color, bold)
    return TextWidget:new{ text = text, face = face, max_width = max_width, fgcolor = color or BLACK, bold = bold }
end

-- A text of at most max_lines lines, with an ellipsis when it is longer
local function paragraph(text, face, width, max_lines, color)
    local args = { text = text, face = face, width = width, fgcolor = color or BLACK }
    local box = TextBoxWidget:new(args)
    local max_h = max_lines * math.floor(1.3 * face.size + 0.5)
    if box:getSize().h > max_h then
        box:free()
        box = TextBoxWidget:new{ text = text, face = face, width = width, fgcolor = color or BLACK,
            height = max_h, height_adjust = true, height_overflow_show_ellipsis = true }
    end
    return box
end

local function formatDate(datetime)
    local y, m, d = tostring(datetime or ""):match("^(%d+)-(%d+)-(%d+)")
    if not y then return "" end
    local t = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
    local text = tonumber(d) .. " " .. os.date("%b", t)
    if y ~= os.date("%Y") then text = text .. " " .. y end
    return text
end

local function dayOf(offset)
    local now = os.date("*t")
    return os.date("%Y-%m-%d", os.time({ year = now.year, month = now.month, day = now.day - offset, hour = 12 }))
end

-- Name of the date group of an entry
local function dateGroup(datetime)
    local y, m, d = tostring(datetime or ""):match("^(%d+)-(%d+)-(%d+)")
    if not y then return _("Older") end
    local day = y .. "-" .. m .. "-" .. d
    if day >= dayOf(0) then return _("Today") end
    if day == dayOf(1) then return _("Yesterday") end
    if day > dayOf(7) then return _("Last 7 days") end
    local t = os.time({ year = tonumber(y), month = tonumber(m), day = 1, hour = 12 })
    local text = os.date("%B", t)
    if y ~= os.date("%Y") then text = text .. " " .. y end
    return text
end

-- Keep native annotation types for the details browser; classify tabs separately.
local function bookmarkType(annotation)
    if not annotation.drawer then return "bookmark" end
    return annotation.note and annotation.note ~= "" and "note" or "highlight"
end

local function tabType(item)
    if item.type == "highlight" and not item.no_quote
            and type(item.text) == "string" and item.text ~= "" then
        return "quote"
    end
    return item.type
end

-- The colored strip on the left of a card
local ColorBar = Widget:extend{ width = 0, height = 0, color = nil }

function ColorBar:getSize() return Geom:new{ w = self.width, h = self.height } end

function ColorBar:paintTo(bb, x, y)
    if self.color and Screen.isColorEnabled and Screen:isColorEnabled() and bb.paintRectRGB32 then
        bb:paintRectRGB32(x, y, self.width, self.height, self.color)
    else
        bb:paintRect(x, y, self.width, self.height, MUTED)
    end
end

-- A widget that reacts to tap and hold
local Touchable = InputContainer:extend{ on_tap = nil, on_hold = nil }

function Touchable:init()
    local size = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
    local function range() return self.dimen end
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = range } },
        Hold = { GestureRange:new{ ges = "hold", range = range } },
    }
end

function Touchable:onTap()
    if self.on_tap then self.on_tap() return true end
end

function Touchable:onHold()
    if self.on_hold then self.on_hold() return true end
end

local BookmarksScreen = InputContainer:extend{
    name = "pagetextinfo_bookmarks",
    covers_fullscreen = true,
    ui = nil,
}

function BookmarksScreen:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.filter = "all"
    local full = self.dimen
    if Device:isTouchDevice() then
        self.ges_events = {
            Swipe = { GestureRange:new{ ges = "swipe", range = full } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            NextPage = { { Device.input.group.PgFwd } },
            PrevPage = { { Device.input.group.PgBack } },
        }
    end

    self.by_page = G_reader_settings:isTrue(BY_PAGE)
    self:openList()
end

-- Loads the list and shows its first page: the newest entries, or the current position in page order
function BookmarksScreen:openList()
    self:loadItems()
    if not self.by_page then
        self.first = 1
        self:build()
        return
    end
    -- with the entry before the current position above it
    self.first = math.max(1, math.min(self.current_index - 1, #self.items))
    self:build()
    -- near the end: fill the page backwards
    if self.last == #self.items and self.first > 1 then
        self.first = self:pageStartBefore(#self.items + 1)
        self:build()
    end
end

-- Reads the annotations of the book: the most recent first, or in page order (as they are kept)
function BookmarksScreen:loadItems()
    local bookmark = self.ui.bookmark
    local all, shown = {}, {}
    local count = { all = 0, highlight = 0, quote = 0, note = 0, bookmark = 0 }
    for i, annotation in ipairs(self.ui.annotation.annotations) do
        local item = util.tableDeepCopy(annotation)
        item.text_orig = item.text or ""
        item.type = bookmarkType(item)
        item.text = item.text_orig
        item.anno_idx = i -- position among the annotations of the book (page order)
        item.datetime_updated = item.datetime_updated or item.datetime
        item.mandatory = bookmark:getBookmarkPageString(item.page)
        count.all = count.all + 1
        item.tab_type = tabType(item)
        count[item.tab_type] = count[item.tab_type] + 1
        table.insert(all, item)
    end
    if not self.by_page then
        table.sort(all, function(a, b) return (a.datetime or "") > (b.datetime or "") end)
    end
    local here = self.by_page
        and self.ui.annotation:getInsertionIndex({ page = bookmark:getCurrentPageNumber() })
    local current_index
    for i, item in ipairs(all) do
        item.idx = i -- position in the list, for the previous / next of the details window
        item.bookmark_idx = i
        if self.filter == "all" or self.filter == item.tab_type then
            table.insert(shown, item)
            if here and not current_index and i >= here then current_index = #shown end
        end
    end
    self.all_items = all
    self.items, self.count = shown, count
    self.current_index = here and (current_index or #shown + 1)
end

function BookmarksScreen:buildCard(item, width)
    local pad, bar_w = S(10), S(5)
    local inner = width - bar_w - pad
    local small = Font:getFace("cfont", 15)

    local page = _("p.") .. " " .. item.mandatory .. "  ·  " .. formatDate(item.datetime)
    local page_w = line(page, small, nil, MUTED)
    local chapter = item.chapter
    if (not chapter or chapter == "") and self.ui.toc then
        chapter = self.ui.toc:getTocTitleByPage(item.page)
    end
    if chapter == "" then chapter = nil end
    local chapter_w = line(chapter or "", small, inner - page_w:getSize().w - pad, BLACK, true)

    local compact = item.type == "bookmark" and not item.note
    if compact then
        -- a page bookmark alone takes a single line
        chapter_w = line("\u{F097}  " .. (chapter or _("Page bookmark")), small,
            inner - page_w:getSize().w - pad, MUTED)
    end
    local body = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            chapter_w,
            HorizontalSpan:new{ width = math.max(0, inner - chapter_w:getSize().w - page_w:getSize().w) },
            page_w,
        },
    }
    if not compact then
        table.insert(body, VerticalSpan:new{ width = S(4) })
    end
    if item.type ~= "bookmark" then
        table.insert(body, paragraph(item.text_orig, Font:getFace("NotoSerif-Regular.ttf", 18), inner, TEXT_LINES))
    end
    if item.note then
        local note_pad = S(6)
        table.insert(body, VerticalSpan:new{ width = S(5) })
        table.insert(body, FrameContainer:new{
            bordersize = 0, margin = 0, padding = note_pad,
            background = Blitbuffer.COLOR_GRAY_E,
            paragraph("\u{F040}  " .. item.note, Font:getFace("NotoSerif-Italic.ttf", 17),
                inner - 2 * note_pad, NOTE_LINES),
        })
    end

    local color
    if item.drawer and item.color and self.ui.highlight.getHighlightColor then
        color = self.ui.highlight:getHighlightColor(item.color)
    end
    local height = body:getSize().h
    local card = Touchable:new{
        FrameContainer:new{
            bordersize = 0, margin = 0, padding = 0,
            HorizontalGroup:new{
                align = "top",
                ColorBar:new{ width = bar_w, height = height, color = color },
                HorizontalSpan:new{ width = pad },
                body,
            },
        },
        on_tap = function() self:goTo(item) end,
        on_hold = function() self:showDetails(item) end,
    }
    return card
end

-- "You are here": between the entries before and after the current page (page order)
function BookmarksScreen:buildMarker(width)
    local label = line("  " .. _("you are here") .. "  ", Font:getFace("cfont", 14), nil, MUTED)
    local side = math.floor((width - label:getSize().w) / 2)
    local function rule()
        return LineWidget:new{ background = MUTED, dimen = Geom:new{ w = side, h = Size.line.thin } }
    end
    return HorizontalGroup:new{ rule(), label, rule() }
end

-- Title of a date group
function BookmarksScreen:buildGroupTitle(i, width)
    return line(dateGroup(self.items[i].datetime), Font:getFace("NotoSerif-Bold.ttf", 17), width)
end

function BookmarksScreen:startsGroup(i)
    return i == 1 or dateGroup(self.items[i].datetime) ~= dateGroup(self.items[i - 1].datetime)
end

function BookmarksScreen:buildHeader(width)
    local props = self.ui.doc_props or {}
    local function button(text, callback)
        return Touchable:new{
            FrameContainer:new{
                bordersize = 0, margin = 0, padding = S(8),
                TextWidget:new{ text = text, face = Font:getFace("cfont", 24) },
            },
            on_tap = callback,
        }
    end
    local more = button("•••", function()
        self:onClose()
        self.ui.bookmark:onShowBookmark()
    end)
    local close = button("×", function() self:onClose() end)
    local order = Touchable:new{
        FrameContainer:new{
            bordersize = Size.border.thin, margin = 0, padding = S(5), radius = S(5),
            TextWidget:new{ text = self.by_page and _("By page") or _("Recent"), face = Font:getFace("cfont", 16) },
        },
        on_tap = function() self:toggleOrder() end,
    }
    local buttons_w = order:getSize().w + more:getSize().w + close:getSize().w
    local title = line(props.display_title or _("Bookmarks"), Font:getFace("NotoSerif-Bold.ttf", 22),
        width - buttons_w)
    local header = HorizontalGroup:new{
        align = "center",
        title,
        HorizontalSpan:new{ width = math.max(0, width - buttons_w - title:getSize().w) },
        order,
        more,
        close,
    }

    local tabs = HorizontalGroup:new{ align = "top" }
    local tab_w = math.floor(width / #TABS)
    for _i, tab in ipairs(TABS) do
        local active = tab.id == self.filter
        local label = line(tab.text .. " " .. self.count[tab.id], Font:getFace("cfont", 16), tab_w,
            active and BLACK or MUTED, active)
        local side = math.max(0, math.floor((tab_w - label:getSize().w) / 2))
        table.insert(tabs, Touchable:new{
            VerticalGroup:new{
                VerticalSpan:new{ width = S(8) },
                HorizontalGroup:new{
                    HorizontalSpan:new{ width = side }, label,
                    HorizontalSpan:new{ width = math.max(0, tab_w - side - label:getSize().w) },
                },
                VerticalSpan:new{ width = S(8) },
                LineWidget:new{ background = active and BLACK or WHITE, dimen = Geom:new{ w = tab_w, h = S(3) } },
            },
            on_tap = function() self:setFilter(tab.id) end,
        })
    end

    return VerticalGroup:new{
        align = "left",
        header,
        tabs,
        LineWidget:new{ background = Blitbuffer.COLOR_GRAY, dimen = Geom:new{ w = width, h = Size.line.thin } },
    }
end

function BookmarksScreen:buildFooter(width)
    local face = Font:getFace("cfont", 18)
    local function arrow(text, enabled, callback)
        return Touchable:new{
            FrameContainer:new{
                bordersize = 0, margin = 0, padding = S(8), padding_left = S(24), padding_right = S(24),
                TextWidget:new{ text = text, face = Font:getFace("cfont", 26),
                    fgcolor = enabled and BLACK or Blitbuffer.COLOR_GRAY },
            },
            on_tap = callback,
        }
    end
    local prev = arrow(BD.mirroredUILayout() and "›" or "‹", self.first > 1, function() self:onPrevPage() end)
    local nxt = arrow(BD.mirroredUILayout() and "‹" or "›", self.last < #self.items, function() self:onNextPage() end)
    local text = #self.items == 0 and "" or
        string.format("%d–%d / %d", self.first, self.last, #self.items)
    local label = line(text, face, nil, MUTED)
    local gap = math.max(0, math.floor((width - prev:getSize().w - nxt:getSize().w - label:getSize().w) / 2))
    return HorizontalGroup:new{
        align = "center",
        prev, HorizontalSpan:new{ width = gap }, label, HorizontalSpan:new{ width = gap }, nxt,
    }
end

-- Room left for the cards, set by build()
function BookmarksScreen:cardGap() return S(18) end

-- Height taken by an entry: its card, and the "you are here" line when it goes above it
function BookmarksScreen:entryHeight(card, i)
    local h = card:getSize().h + self:cardGap()
    if i == self.current_index then
        h = h + self:buildMarker(self.width):getSize().h + S(8)
    end
    return h
end

function BookmarksScreen:titleHeight(i)
    return self:buildGroupTitle(i, self.width):getSize().h + S(8)
end

-- First entry of the page that ends just before "stop"
function BookmarksScreen:pageStartBefore(stop)
    local used, first = S(10), stop
    for i = stop - 1, 1, -1 do
        local card = self:buildCard(self.items[i], self.width)
        used = used + self:entryHeight(card, i)
        card:free()
        local top = 0
        if not self.by_page then
            if i + 1 < stop and self:startsGroup(i + 1) then
                used = used + self:titleHeight(i + 1)
            end
            top = self:titleHeight(i) -- a page always begins with the title of its group
        end
        if used + top > self.avail_h and first < stop then break end
        first = i
    end
    return math.max(1, first)
end

function BookmarksScreen:build()
    local margin = S(16)
    local width = self.dimen.w - 2 * margin
    self.width = width
    self.last = self.first
    local header = self:buildHeader(width)
    local footer_h = self:buildFooter(width):getSize().h
    self.avail_h = self.dimen.h - 2 * margin - header:getSize().h - footer_h - S(10)

    local list = VerticalGroup:new{ align = "left", VerticalSpan:new{ width = S(10) } }
    local used, last = S(10), self.first - 1
    for i = self.first, #self.items do
        local card = self:buildCard(self.items[i], width)
        local title = not self.by_page and (i == self.first or self:startsGroup(i))
        local h = self:entryHeight(card, i) + (title and self:titleHeight(i) or 0)
        if used + h > self.avail_h and i > self.first then
            card:free()
            break
        end
        if title then
            table.insert(list, self:buildGroupTitle(i, width))
            table.insert(list, VerticalSpan:new{ width = S(8) })
        end
        if i == self.current_index then
            table.insert(list, self:buildMarker(width))
            table.insert(list, VerticalSpan:new{ width = S(8) })
        end
        table.insert(list, card)
        table.insert(list, VerticalSpan:new{ width = self:cardGap() })
        used, last = used + h, i
    end
    self.last = math.max(last, 0)
    if #self.items == 0 then
        local empty = line(_("Nothing here yet"), Font:getFace("cfont", 20), width, MUTED)
        table.insert(list, VerticalSpan:new{ width = S(40) })
        table.insert(list, empty)
        used = used + S(40) + empty:getSize().h
    elseif self.current_index == #self.items + 1 and self.last == #self.items then
        local marker = self:buildMarker(width)
        if used + marker:getSize().h <= self.avail_h then
            table.insert(list, marker)
            used = used + marker:getSize().h
        end
    end
    table.insert(list, VerticalSpan:new{ width = math.max(0, self.avail_h - used) })

    self[1] = FrameContainer:new{
        width = self.dimen.w, height = self.dimen.h,
        bordersize = 0, margin = 0, padding = margin,
        background = WHITE,
        VerticalGroup:new{ align = "left", header, list, self:buildFooter(width) },
    }
end

function BookmarksScreen:redraw()
    self:build()
    UIManager:setDirty(self, "ui")
end

-- After an annotation was edited or removed
function BookmarksScreen:reload()
    self:loadItems()
    self.first = math.max(1, math.min(self.first, #self.items))
    self:redraw()
end

function BookmarksScreen:setFilter(filter)
    self.filter = filter
    self:loadItems()
    self.first = 1
    self:redraw()
end

function BookmarksScreen:toggleOrder()
    self.by_page = not self.by_page
    G_reader_settings:saveSetting(BY_PAGE, self.by_page)
    self:openList()
    UIManager:setDirty(self, "ui")
end

-- KOReader's details window (BookmarkBrowser), standing in for its list so it works on our cards
function BookmarksScreen:showDetails(item)
    local browser = BookmarkBrowser:new{ ui = self.ui }
    browser.books = browser:getBookList() -- the current book
    browser.filter_table = {}
    browser.sorting_mode = self.by_page and "page" or "date"
    browser.sorting_date_key = not self.by_page and "datetime" or nil
    -- with these two it asks for a refresh after changing the color or the style
    browser.bookmarks_items_show_color = true
    browser.bookmarks_items_show_color_side_line = true
    browser.bookmarks_items_show_style = true
    browser.getItemColor = function() end
    browser.getItemText = function(_self, entry) return entry.text_orig end

    local function refresh()
        self:reload()
        browser.books[1].bookmarks_nb = #self.all_items
        browser.bm_list.item_table = self.all_items
    end
    browser.bm_list = {
        item_table = self.all_items,
        onClose = function() self:onClose() end, -- "Go to bookmark"
    }
    browser.books[1].bookmarks_nb = #self.all_items
    browser.updateBookmarkList = function(_self, number)
        if number == nil or number == -1 then refresh() end -- a number only moves their list
    end
    browser.refreshBookmarkList = refresh
    browser:showBookmarkDetails(item)
end

function BookmarksScreen:goTo(item)
    self:onClose()
    self.ui.link:addCurrentLocationToStack()
    self.ui.bookmark:gotoBookmark(item.page, item.pos0)
end

function BookmarksScreen:onNextPage()
    if self.last < #self.items then
        self.first = self.last + 1
        self:redraw()
    end
    return true
end

function BookmarksScreen:onPrevPage()
    if self.first > 1 then
        self.first = self:pageStartBefore(self.first)
        self:redraw()
    end
    return true
end

function BookmarksScreen:onSwipe(_arg, ges)
    local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
    if direction == "west" then
        self:onNextPage()
    elseif direction == "east" then
        self:onPrevPage()
    elseif direction == "south" then
        self:onClose()
    end
    return true
end

function BookmarksScreen:onTwoFingerSwipe(_arg, ges)
    if BD.flipDirectionIfMirroredUILayout(ges.direction) == "east" then
        self:onClose()
    end
    return true
end

function BookmarksScreen:onClose()
    UIManager:close(self)
    return true
end

function BookmarksScreen:onShow()
    UIManager:setDirty(self, "ui")
end

function BookmarksScreen:onCloseWidget()
    UIManager:setDirty(nil, "ui")
end

return BookmarksScreen

-- Bookmarks screen as cards, the most recent first, opened with a two finger swipe to the left.
-- Goes in plugins/pagetextinfo.koplugin/ (used by main.lua: gesture and event).
--
--   tap on a card ......... go there
--   hold on a card ........ KOReader's details window (edit note, edit text, remove)
--   swipe left / right .... next / previous page
--   two fingers right ..... close
--   "•••" ......................... KOReader's own list (search, select, export...)

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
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
    { id = "note",      text = _("Notes") },
    { id = "bookmark",  text = _("Bookmarks") },
}

local TEXT_LINES = 4 -- lines of highlighted text on a card
local NOTE_LINES = 3 -- lines of the note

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

    -- ReaderBookmark's details window expects its own list to be open: this stands in for it
    local bookmark = self.ui.bookmark
    bookmark.sorting_mode = "date" -- the list is not in page order: entries are looked up one by one
    bookmark.is_reverse_sorting = false
    bookmark.match_table, bookmark.show_edited_only, bookmark.show_drawer_only = nil, nil, nil
    self.proxy = {
        item_table = {},
        switchItemTable = function() self:reload() end,
        close_callback = function() self:onClose() end,
    }
    bookmark.bookmark_menu = { self.proxy }

    self:loadItems()
    self.first = 1
    self:build()
end

-- Reads the annotations of the book, the most recent first
function BookmarksScreen:loadItems()
    local bookmark = self.ui.bookmark
    local all, shown = {}, {}
    local count = { all = 0, highlight = 0, note = 0, bookmark = 0 }
    for _i, annotation in ipairs(self.ui.annotation.annotations) do
        local item = util.tableDeepCopy(annotation)
        item.text_orig = item.text or ""
        item.type = bookmark.getBookmarkType(item)
        item.text = bookmark:getBookmarkItemText(item)
        item.mandatory = bookmark:getBookmarkPageString(item.page)
        count.all = count.all + 1
        count[item.type] = count[item.type] + 1
        table.insert(all, item)
    end
    table.sort(all, function(a, b) return (a.datetime or "") > (b.datetime or "") end)
    for i, item in ipairs(all) do
        item.idx = i -- position in the list, for the "1 / N" of the details window
        if self.filter == "all" or self.filter == item.type then
            table.insert(shown, item)
        end
    end
    self.proxy.item_table = all
    self.items, self.count = shown, count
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
    local chapter_w = line(chapter or "", small, inner - page_w:getSize().w - pad, BLACK, true)

    local body = VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            chapter_w,
            HorizontalSpan:new{ width = math.max(0, inner - chapter_w:getSize().w - page_w:getSize().w) },
            page_w,
        },
        VerticalSpan:new{ width = S(4) },
    }
    if item.type ~= "bookmark" then
        table.insert(body, paragraph(item.text_orig, Font:getFace("NotoSerif-Regular.ttf", 18), inner, TEXT_LINES))
    elseif not item.note then
        table.insert(body, line("\u{F097}  " .. _("Page bookmark"), small, inner, MUTED))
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
        on_hold = function() self.ui.bookmark:showBookmarkDetails(item) end,
    }
    return card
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
    local buttons_w = more:getSize().w + close:getSize().w
    local title = line(props.display_title or _("Bookmarks"), Font:getFace("NotoSerif-Bold.ttf", 22),
        width - buttons_w)
    local header = HorizontalGroup:new{
        align = "center",
        title,
        HorizontalSpan:new{ width = math.max(0, width - buttons_w - title:getSize().w) },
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

-- First entry of the page that ends just before "stop"
function BookmarksScreen:pageStartBefore(stop)
    local used, first = S(10), stop
    for i = stop - 1, 1, -1 do
        local card = self:buildCard(self.items[i], self.width)
        used = used + card:getSize().h + self:cardGap()
        card:free()
        if used > self.avail_h and first < stop then break end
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
        local h = card:getSize().h + self:cardGap()
        if used + h > self.avail_h and i > self.first then
            card:free()
            break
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
    local bookmark = self.ui.bookmark
    if bookmark.bookmark_menu and bookmark.bookmark_menu[1] == self.proxy then
        bookmark.bookmark_menu = nil
    end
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

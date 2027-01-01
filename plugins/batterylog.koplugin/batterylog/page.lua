-- The one full-screen page everything is shown on. A page is described by a
-- list of blocks (bands, cells, rows, bars, a level chart...); this lays them
-- out for whatever size the screen has now, splits them into pages and handles
-- taps. Blocks run from edge to edge and touch: lines and bands divide them,
-- not blank space.

local Device = require("device")
local Draw = require("batterylog/draw")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Text = require("batterylog/text")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template
local Screen = Device.screen
local px, mm = Draw.px, Draw.mm
local Cells = require("batterylog/cells")
local PAD, each = Cells.PAD, Cells.each
local Block = {}
for name, widget in pairs(require("batterylog/widgets")) do Block[name] = widget end
for name, chart in pairs(require("batterylog/charts")) do Block[name] = chart end

local function say(text) UIManager:show(InfoMessage:new{ text = text }) end

--- Calls fn, and shows what went wrong if it fails, such as a database that
-- can't be read. KOReader catches nothing that fails after a tap: it would stop.
local function guard(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    logger.warn("batterylog:", result)
    UIManager:nextTick(function() say(T(_("Battery log could not do that:\n%1"), Text.error(result))) end)
    return true
end

--- Asks first; fn may read or change the database.
local function ask(text, ok_text, fn)
    UIManager:show(ConfirmBox:new{ text = text, ok_text = ok_text, ok_callback = function() guard(fn) end })
end

------------------------------------------------------------ the page

-- build(page, compact) -> { title, subtitle (a caption at the right), blocks,
-- side (blocks that go beside the others on a wide screen), tabs ({ { icon,
-- text, selected, tap } }, at the bottom), menu, back and forward (page turns
-- past the last page, such as the next day), undo (what going back does
-- first), fit }. With fit, it should all be on one page: it's tried with
-- compact = 0, then 1 and 2.
local Page = InputContainer:extend{
    -- For SimpleUI. It brings its home screen back only after a full-screen page
    -- with a name (or a title bar): without one, sleeping here loses it. But it
    -- also closes the home screen when such a page opens, unless told to keep it.
    name = "batterylog",
    _sui_keep_homescreen = true,
    covers_fullscreen = true,
}

local shown = {} -- the open pages, the one on top last
local passed = false -- whether a gesture has gone to the screen below since the first page opened

-- The book, or else the file browser, that the pages are open over.
local function below()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return ReaderUI and ReaderUI.instance or FileManager and FileManager.instance or nil
end

-- KOReader sends actions, such as a gesture's, to the window on top, and what
-- that doesn't use to its active_widgets: hand it on from there. Touches and
-- keys are the page's alone.
local INPUT = { onGesture = true, onKeyPress = true, onKeyRepeat = true, onKeyRelease = true, onTextInput = true }
local actions = {
    handleEvent = function(_self, event)
        local ui = below()
        if INPUT[event.handler] or not ui then return false end
        ui:handleEvent(event)
        return true -- or the page this one was opened from would hand it on as well
    end,
}

function Page:init()
    local ui = below()
    if ui then self.disable_double_tap = ui.disable_double_tap end
    self.active_widgets = { actions }
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.page_no = 1
    self:layout()
    local range = function() return self.dimen end
    if Device:isTouchDevice() then
        self.ges_events.TapPage = { GestureRange:new{ ges = "tap", range = range } }
        self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = range } }
    end
    if Device:hasKeys() then
        self.key_events.GoBack = { { Device.input.group.Back } }
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
end

function Page:fill(...)
    if Draw.fill(...) then self.colored = true end
end

local function freeBlocks(def)
    for __, list in ipairs({ def.blocks, def.side or {} }) do
        for __, b in ipairs(list) do
            if b.free then b.free() end
        end
    end
end

-- Places blocks in a column; returns pages of { block, x, y, w, h }.
local function place(blocks, x, y0, w, avail)
    local pages, y, current = {}, 0, {}
    local function finish()
        local extra, stretchy = avail - y, 0
        for __, p in ipairs(current) do stretchy = stretchy + (p.block.stretch and 1 or 0) end
        local shift = 0
        for __, p in ipairs(current) do
            p.y = p.y + shift
            if p.block.stretch and extra > 0 then
                local add = math.floor(extra / stretchy)
                p.h, shift = p.h + add, shift + add
            end
        end
        pages[#pages + 1] = current
        current, y = {}, 0
    end
    local heights = {} -- the block after a band is asked for twice, and wraps its text each time
    local function height(b)
        heights[b] = heights[b] or b.height(w)
        return heights[b]
    end
    for i, b in ipairs(blocks) do
        local h = math.min(height(b), avail)
        local need = h
        if b.keep and blocks[i + 1] then need = need + height(blocks[i + 1]) end
        if y > 0 and y + need > avail then finish() end
        current[#current + 1] = { block = b, x = x, y = y0 + y, w = w, h = h }
        y = y + h
    end
    if #current > 0 or #pages == 0 then finish() end
    return pages
end

local HEADER, CELL, TABS = 50, 52, 62 -- before scaling

--- What the page shows has changed while it was under another: it is laid out
-- again when it's next painted.
function Page:changed() self.stale = true end

function Page:layout()
    self.stale = nil
    self.large = Draw.large
    self.dimen.w, self.dimen.h = Screen:getWidth(), Screen:getHeight()
    local w, h = self.dimen.w, self.dimen.h
    local top = math.max(px(HEADER), mm(8))
    local tabs_h, bottom, pager_h
    for compact = 0, 2 do
        local def = self.build(self, compact)
        -- only now: if building fails, what was there stays
        if self.def then freeBlocks(self.def) end
        self.def = def
        tabs_h = def.tabs and math.max(px(TABS), mm(9)) or 0
        bottom = h - tabs_h
        pager_h = Block.pager({}).height()
        local avail = bottom - top
        self.pages, self.split = nil, nil
        if def.side and w > h then
            local half = math.floor(w * 0.5)
            self.pages = place(def.blocks, 0, top, half, avail)
            local beside = place(def.side, half, top, w - half, avail)
            if #self.pages == 1 and #beside == 1 then
                for __, p in ipairs(beside[1]) do table.insert(self.pages[1], p) end
                self.split = half
            else
                self.pages = nil
            end
        end
        if not self.pages then
            local blocks = {}
            for __, b in ipairs(def.blocks) do blocks[#blocks + 1] = b end
            for __, b in ipairs(def.side or {}) do blocks[#blocks + 1] = b end
            self.pages = place(blocks, 0, top, w, avail)
            if #self.pages > 1 and not (def.fit and compact < 2) then
                self.pages = place(blocks, 0, top, w, avail - pager_h)
            end
        end
        if #self.pages == 1 or not def.fit or compact == 2 then break end
    end
    for i, placements in ipairs(self.pages) do
        for _, placement in ipairs(placements) do
            if placement.block.selected then self.page_no = i end
        end
    end
    self.header = Geom:new{ x = 0, y = 0, w = w, h = top }
    self.tabs = self.def.tabs and Geom:new{ x = 0, y = bottom, w = w, h = tabs_h } or nil
    self.footer = #self.pages > 1 and Geom:new{ x = 0, y = bottom - pager_h, w = w, h = pager_h } or nil
    self.page_no = math.max(1, math.min(self.page_no, #self.pages))
end

-- Title, and a cell for each thing the page can do: back at the left, the
-- menu and closing everything at the right.
function Page:paintHeader(bb, x, y)
    local def, w, h = self.def, self.header.w, self.header.h
    local cell, middle = px(CELL), y + math.floor(h / 2)
    local left, right = x + px(PAD), x + w - cell
    if not def.tabs then
        Draw.icon(bb, x + math.floor(cell / 2), middle, "arrow-left", 22)
        Draw.down(bb, x + cell, y, h)
        left = x + cell + px(PAD)
    end
    Draw.icon(bb, right + math.floor(cell / 2), middle, "x", 22)
    Draw.down(bb, right, y, h)
    if def.menu then
        right = right - cell
        Draw.icon(bb, right + math.floor(cell / 2), middle, "dots-three", 24)
        Draw.down(bb, right, y, h)
    end
    right = right - px(12)
    local base = middle + px(8)
    local title_w = Draw.text(bb, left, base, def.title, { base = true, face = "title", max = right - left }).w
    if def.subtitle then
        local room = right - left - title_w - px(16)
        if room >= Draw.caption(nil, 0, 0, def.subtitle) then
            Draw.caption(bb, right, base - px(2), def.subtitle, { align = "right" })
        end
    end
    Draw.across(bb, x, y + h - px(1.5), w, Draw.ink, px(1.5))
end

function Page:paintTabs(bb, x, y)
    local t = self.tabs
    y = y + t.y
    each(self.def.tabs, t.w, function(tab, left, w, i)
        local middle = x + left + math.floor(w / 2)
        if i > 1 then Draw.down(bb, x + left, y, t.h) end
        Draw.icon(bb, middle, y + math.floor(t.h * 0.36), tab.icon, 23)
        Draw.caption(bb, middle, y + math.floor(t.h * 0.82), tab.text, { align = "center", max = w - px(4) })
        if tab.selected then Draw.invert(bb, x + left, y, w, t.h) end
    end)
    Draw.across(bb, x, y, t.w, Draw.ink)
end

function Page:paintTo(bb, x, y)
    -- turned since: also for pages under others, which get no event
    if self.stale or self.large ~= Draw.large or self.dimen.w ~= Screen:getWidth() or self.dimen.h ~= Screen:getHeight() then guard(self.layout, self) end
    self.colored = false
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Draw.paper)
    for __, p in ipairs(self.pages[self.page_no]) do
        if p.block.selected then bb:paintRect(x + p.x, y + p.y, p.w, p.h, Draw.band) end
        p.block.paint(bb, x + p.x, y + p.y, p.w, p.h, self)
    end
    if self.split then
        Draw.down(bb, x + self.split, y + self.header.h, self.dimen.h - self.header.h - (self.tabs and self.tabs.h or 0))
    end
    if self.footer then
        local f, block = self.footer, Block.pager{
            text = T(_("%1 of %2"), self.page_no, #self.pages),
            prev = self.page_no > 1, next = self.page_no < #self.pages,
        }
        block.paint(bb, x, y + f.y, f.w, f.h)
    end
    self:paintHeader(bb, x, y)
    if self.tabs then self:paintTabs(bb, x, y) end
    self.shown_at = self.shown_at or time.now()
end

-- A page with colour on it is refreshed like a page of a book with a picture:
-- that brings the colours out, and flashes only as often as KOReader's setting
-- for full refreshes says. It must not name a region, or KOReader takes it for
-- a part of the screen, and shows it without its colours if flashing is to be
-- avoided. Everything else, and taps that only move a mark, needs less.
function Page:refresh(quick)
    UIManager:setDirty(self, function()
        if self.colored and not quick then return "partial", nil, true end
        return "ui", self.dimen
    end)
end

--- Builds the page again after something it shows was changed.
function Page:rebuild(quick)
    if not quick then self.page_no = 1 end
    self:layout()
    self:refresh(quick)
end

--- Shows something else in the same window.
function Page:replace(build)
    local before = self.build
    self.build = build
    local ok, err = pcall(self.rebuild, self)
    if not ok then
        self.build = before
        error(err, 0)
    end
    self.shown_at = nil
end

function Page:turn(by)
    local to = self.page_no + by
    if to >= 1 and to <= #self.pages then
        self.page_no = to
        self:refresh()
    elseif by > 0 and self.def.forward then self.def.forward(self)
    elseif by < 0 and self.def.back then self.def.back(self) end
    return true
end

function Page:onNextPage() return self:turn(1) end
function Page:onPrevPage() return self:turn(-1) end

-- the Back key and the arrow: undoes a step within the page first, if it has one
function Page:onGoBack()
    if self.def.undo then self.def.undo(self) else self:onClose() end
    return true
end
-- Returns false where there is nothing to tap.
function Page:onTapPage(_arg, ges)
    -- the rest of a burst of taps was meant for the page before this one
    if self.closing or not self.shown_at or time.now() - self.shown_at < time.ms(400) then return true end
    local x, y = ges.pos.x, ges.pos.y
    if y < self.header.h then
        local cell = px(CELL)
        if x >= self.header.w - cell then
            -- Not before the other taps that came with this one are done: the main
            -- menu's button is right below X, and SimpleUI doesn't bring its home
            -- screen back while a menu is open.
            self.closing = true
            UIManager:nextTick(function() self:closeAll() end)
        elseif self.def.menu and x >= self.header.w - 2 * cell then self.def.menu(self)
        elseif not self.def.tabs and x < cell * 2 then self:onGoBack()
        else return false end
        return true
    end
    if self.tabs and y >= self.tabs.y then
        each(self.def.tabs, self.tabs.w, function(tab, left, w)
            if x >= left and x < left + w and not tab.selected then tab.tap(self) end
        end)
        return true
    end
    if self.footer and y >= self.footer.y then
        if x < self.footer.w / 3 then self:onPrevPage()
        elseif x > self.footer.w * 2 / 3 then self:onNextPage() end
        return true
    end
    for __, p in ipairs(self.pages[self.page_no]) do
        if p.block.tap and x >= p.x and x < p.x + p.w and y >= p.y and y < p.y + p.h then
            p.block.tap(self, x - p.x, y - p.y, p.w, p.h)
            return true
        end
    end
    return false
end

function Page:onSwipe(_arg, ges)
    if self.def.swipe_period and (ges.direction == "west" or ges.direction == "east") then
        local move = self.def.back
        if ges.direction == "west" then move = self.def.forward end
        if move then move(self) end
        return true
    end
    if ges.direction == "west" or ges.direction == "north" then return self:turn(1) end
    if ges.direction == "east" then return self:turn(-1) end
    if ges.direction == "south" then self:onGoBack() end
    return true
end

for __, name in ipairs({ "onTapPage", "onSwipe", "onNextPage", "onPrevPage", "onGoBack" }) do
    local handler = Page[name]
    Page[name] = function(...) return guard(handler, ...) end
end
Page.onBack = Page.onGoBack -- the "Back" action of a gesture

-- Whether a touch zone of the book or file browser belongs to a gesture the
-- user set up, and not to KOReader's own menus and page turns: those of the
-- Gestures plugin, and Live Light's slides along the edges.
local function isGesture(ui, id)
    local plugin = ui.gestures
    return id == "multiswipe" or plugin and plugin.gestures and plugin.gestures[id] ~= nil
        or id:find("livelight_", 1, true) ~= nil
end

-- KOReader gives gestures only to the window on top. This does with one what the
-- book or file browser below would have done. Returns whether it did anything.
function Page:pass(ges)
    local ui = below()
    if not ui then return false end
    -- while touch is turned off, only gestures set to work regardless do
    local off = InputContainer.onGesture == InputContainer._onGestureFiltered
    local ok, done = pcall(function()
        for __, zone in ipairs(ui._ordered_touch_zones or {}) do
            local id = zone.def.id
            if isGesture(ui, id) and zone.gs_range:match(ges)
                and not (off and not ui:isGestureAlwaysActive(id, ges.multiswipe_directions)) then
                passed = true
                if zone.handler(ges) then return true end
            end
        end
        return false
    end)
    if not ok then logger.warn("batterylog: gesture:", done) end
    return not ok or done
end

-- As in a book, a swipe that starts at an edge goes to the gestures first. A tap
-- goes to what it hits on the page first.
function Page:onGesture(ges)
    if self.closing then return true end
    if ges.ges == "swipe" and self:pass(ges) then return true end
    if InputContainer.onGesture(self, ges) then return true end
    return ges.ges ~= "swipe" and self:pass(ges)
end

-- The page on top gets this first: let what's below turn the screen.
function Page:onSetRotationMode(mode)
    if mode == nil or mode == Screen:getRotationMode() then return end
    local ui = below()
    if not ui then Screen:setRotationMode(mode)
    else (ui.view or ui):onSetRotationMode(mode) end
    guard(self.layout, self)
    UIManager:setDirty(self, "full")
    return true
end

function Page:onShow()
    shown[#shown + 1] = self
    self:refresh()
    return true
end

function Page:onCloseWidget()
    freeBlocks(self.def)
    if self.on_close then self.on_close() end
    for i = #shown, 1, -1 do
        if shown[i] == self then table.remove(shown, i) end
    end
    if #shown == 0 then
        Draw.free()
        passed = false
    end
end

--- Closes this page and those it was opened from.
function Page:closeAll()
    for i = #shown, 1, -1 do shown[i]:onClose() end
end

--- The book or file browser below is closing, such as to go home: show what comes instead.
local function belowClosed()
    if #shown > 0 then shown[#shown]:closeAll() end
end

--- A setting was changed in KOReader's menu, which a gesture can open over the pages.
local function settingChanged()
    for __, page in ipairs(shown) do page:changed() end
    if #shown > 0 then shown[#shown]:refresh() end
end

--- The book below went to another page. If a gesture did that, show the book.
-- (Turning the screen changes the page numbers too.)
local function bookMoved()
    local top = shown[#shown]
    if passed and top and top.dimen.w == Screen:getWidth() then top:closeAll() end
end

function Page:onClose()
    UIManager:close(self, "ui")
    return true
end

return { Page = Page, Block = Block, guard = guard, ask = ask, say = say, bookMoved = bookMoved, belowClosed = belowClosed,
         settingChanged = settingChanged }

-- paragraph_line_reader.lua
-- Proof of concept. A half circle that bulges to the left, drawn from the bottom to the top (like a "("),
-- takes the text of the whole page (or only the paragraph in the middle of the gesture, see
-- READ_WHOLE_PAGE) and shows it BIG, one line at a time, changing line by itself after a few seconds.
--
-- Loaded from main.lua as a mixin (add "paragraph_line_reader" to the `mixins` list). The gesture is
-- detected in PageTextInfo:onMultiSwipe (see the line that calls PageTextInfo:isLeftArcUp).
--
-- In the reader window:
--   tap on the left third     previous line
--   tap on the right third    next line
--   tap in the middle         pause / continue
--   (the speed and the "word by word" option are in Page text info > Line reader)
--   at the end of the page    a "Next page" button turns the page (as any page turn) and goes on reading it
--   swipe down, hold, or the Back key     close

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local _ = require("gettext")
local FrameContainer = require("ui/widget/container/framecontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Notification = require("ui/widget/notification")
local RenderText = require("ui/rendertext")
local Screen = Device.screen
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")

-- Settings of the proof of concept (change them here)
local FONT_SIZE = 38             -- size of the line (it is scaled to the screen, 14 is a small text)
local SECONDS_PER_WORD = 0.22    -- time of a line = its words * this (about 270 words per minute)
-- Speeds of the menu (seconds per word, slowest first). The default is SECONDS_PER_WORD.
local SPEEDS = { 0.50, 0.40, 0.33, 0.28, 0.22, 0.18, 0.15, 0.12 }
local MIN_SECONDS = 1.0          -- but never less than this per line
local READ_WHOLE_PAGE = true    -- true: the text of the page; false: only the paragraph in the middle of the gesture
local MAX_WORDS = 800            -- the paragraph is cut here, in case something is wrong with the document
local SIDE_MARGIN = 0.06         -- part of the screen width left empty on each side

-- ---------------------------------------------------------------------------------------------
-- The gesture

-- Direction of every word that KOReader puts in `multiswipe_directions`: { x, y } (north is up: y < 0)
local DIRECTIONS = {
    north = { 0, -1 }, south = { 0, 1 }, east = { 1, 0 }, west = { -1, 0 },
    northeast = { 1, -1 }, northwest = { -1, -1 }, southeast = { 1, 1 }, southwest = { -1, 1 },
}

-- True for a half circle that bulges to the left, drawn from the bottom to the top: it goes first to
-- the left and then to the right (west north east, northwest northeast, northwest northeast southeast...)
-- and it ends above where it started. The ends may curl a little down, as a hand does. Only the shape
-- counts, not where on the screen it is drawn.
-- A gesture that never goes left (north east) is not this one: it is the font menu gesture.
local function isLeftArcUp(ges)
    if not (ges and ges.multiswipe_directions and ges.pos and ges.end_pos) then return false end
    local up, went_left, then_right = false, false, false
    local segments = 0
    for word in ges.multiswipe_directions:gmatch("%S+") do
        local d = DIRECTIONS[word]
        if not d then return false end
        segments = segments + 1
        if d[2] < 0 then up = true end
        if d[1] < 0 then went_left = true end
        if d[1] > 0 and went_left then then_right = true end
    end
    if segments < 2 or not (up and went_left and then_right) then return false end
    return ges.end_pos.y < ges.pos.y - Screen:scaleBySize(10)
end

-- ---------------------------------------------------------------------------------------------
-- The paragraph

-- Elements that start a new paragraph (the text inside <i>, <b>, <a>... belongs to the one around it)
local BLOCK = {
    p = true, div = true, li = true, blockquote = true, td = true, th = true, dd = true, dt = true,
    h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true, section = true, article = true,
    pre = true, body = true, aside = true, figcaption = true, caption = true,
}

-- The path of the paragraph that contains an xpointer:
-- "/body/DocFragment[3]/body/p[5]/i/text().12" -> "/body/DocFragment[3]/body/p[5]"
local function blockPath(xp)
    local path = tostring(xp)
    path = path:gsub("%.%d+$", "")
    path = path:gsub("/text%(%)%[?%d*%]?$", "")
    while true do
        local name = path:match("/([^/]+)$")
        if not name then break end
        local base = name:gsub("%[%d+%]$", ""):lower()
        if BLOCK[base] then break end
        path = path:gsub("/[^/]+$", "")
    end
    return path
end

-- The text of the paragraph that is at (x, y) of the screen, or nil. The start and the end are looked
-- for word by word, until the next word is in another block.
local function paragraphAt(doc, x, y)
    local res
    -- the point may fall between two lines: a few pixels up and down are tried
    for _, dy in ipairs({ 0, -12, 12, -24, 24, -40, 40 }) do
        local ok, found = pcall(function()
            return doc._document:getTextFromPositions(x, y + dy, x, y + dy, false, false)
        end)
        if ok and found and found.pos0 and found.pos1 and found.text and found.text:find("%S") then
            res = found
            break
        end
    end
    if not res then return nil end

    local path = blockPath(res.pos0)
    local first, last = res.pos0, res.pos1

    local ok = pcall(function()
        local xp, count = res.pos0, 0
        while count < MAX_WORDS do
            local prev = doc:getPrevVisibleWordStart(xp)
            if not prev or blockPath(prev) ~= path then break end
            first, xp, count = prev, prev, count + 1
        end
        xp, count = res.pos1, 0
        while count < MAX_WORDS do
            local start = doc:getNextVisibleWordStart(xp)
            local stop = start and doc:getNextVisibleWordEnd(start)
            if not stop or blockPath(start) ~= path then break end
            last, xp, count = stop, stop, count + 1
        end
    end)
    if not ok then return nil end

    local ok_t, text = pcall(function() return doc:getTextFromXPointers(first, last) end)
    if not ok_t or not text then return nil end
    -- soft hyphens and zero width spaces, line breaks and repeated spaces
    text = text:gsub("\xC2\xAD", ""):gsub("\xE2\x80\x8B", ""):gsub("%s+", " ")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    return text ~= "" and text or nil
end

-- The text of the whole page that is on the screen, or nil
local function pageText(doc)
    local ok, res = pcall(function()
        return doc._document:getTextFromPositions(0, 0, Screen:getWidth(), Screen:getHeight(), false, false)
    end)
    local text = ok and res and res.text
    if not text then return nil end
    text = text:gsub("\xC2\xAD", ""):gsub("\xE2\x80\x8B", ""):gsub("%s+", " ")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    return text ~= "" and text or nil
end

-- Splits the text in lines that fit in `width` with `face`
local function splitLines(text, face, width)
    local lines, current = {}, nil
    local function fits(s)
        return RenderText:sizeUtf8Text(0, width * 4, face, s, true, false).x <= width
    end
    for word in text:gmatch("%S+") do
        if current and fits(current .. " " .. word) then
            current = current .. " " .. word
        else
            if current then lines[#lines + 1] = current end
            current = word
        end
    end
    if current then lines[#lines + 1] = current end
    return lines
end

-- ---------------------------------------------------------------------------------------------
-- The window

local LineReader = InputContainer:extend{
    modal = true,
    name = "paragraph_line_reader",
    lines = nil,    -- the lines of the paragraph
    index = 1,      -- the one that is shown
    paused = false,
    at_end = false,       -- the last line is done: the "Next page" button is shown
    seconds_per_word = SECONDS_PER_WORD,
    word_by_word = false, -- the words of every line appear one by one
    shown = 0,            -- word by word: how many words of the line are on the screen
    on_next_page = nil,   -- called after closing, to turn the page and go on reading
}

function LineReader:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.face = Font:getFace("cfont", FONT_SIZE)
    self.small_face = Font:getFace("cfont", 14)
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    if Device:isTouchDevice() then
        self.ges_events.TapReader = { GestureRange:new{ ges = "tap", range = self.dimen } }
        self.ges_events.HoldReader = { GestureRange:new{ ges = "hold", range = self.dimen } }
        self.ges_events.SwipeReader = { GestureRange:new{ ges = "swipe", range = self.dimen } }
    end
    self._tick = function() self:onTick() end
    self.shown = self.word_by_word and 1 or 0
    self:build()
    self:schedule()
end

-- Draws the current line (and "3 / 27" under it)
function LineReader:build()
    if self[1] then self[1]:free() end
    local width = math.floor(Screen:getWidth() * (1 - 2 * SIDE_MARGIN))
    local status = string.format("%d / %d", self.index, #self.lines)
    if self.at_end then
        status = status .. "   end of the page"
    elseif self.paused then
        status = status .. "   (paused)"
    end
    local line = self.lines[self.index]
    local line_widget = TextWidget:new{ text = line, face = self.face, max_width = width }
    if self.word_by_word and self.shown < self:wordCount() then
        -- only the first words, but in the place they have in the whole line, so nothing moves
        local full = line_widget:getSize()
        local part = {}
        for word in line:gmatch("%S+") do
            if #part >= self.shown then break end
            part[#part + 1] = word
        end
        line_widget:free()
        line_widget = LeftContainer:new{
            dimen = Geom:new{ w = full.w, h = full.h },
            TextWidget:new{ text = table.concat(part, " "), face = self.face, max_width = width },
        }
    end
    local group = VerticalGroup:new{
        align = "center",
        line_widget,
        VerticalSpan:new{ width = Screen:scaleBySize(24) },
        TextWidget:new{ text = status, face = self.small_face, fgcolor = Blitbuffer.COLOR_DARK_GRAY },
    }
    self.next_btn = nil
    if self.at_end then
        group[#group + 1] = VerticalSpan:new{ width = Screen:scaleBySize(36) }
        self.next_btn = FrameContainer:new{
            bordersize = Size.border.thin,
            color = Blitbuffer.COLOR_DARK_GRAY,
            background = Blitbuffer.COLOR_WHITE,
            radius = Size.radius.button,
            padding = Screen:scaleBySize(14),
            margin = 0,
            TextWidget:new{ text = "Next page", face = Font:getFace("cfont", 22), fgcolor = Blitbuffer.COLOR_BLACK },
        }
        group[#group + 1] = self.next_btn
    end
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        width = self.dimen.w,
        height = self.dimen.h,
        CenterContainer:new{ dimen = self.dimen, group },
    }
end

function LineReader:refresh()
    self:build()
    UIManager:setDirty(self, "ui")
end

function LineReader:wordCount()
    local _, words = self.lines[self.index]:gsub("%S+", "")
    return words
end

-- How long the current line stays: according to its words. Word by word: the time of one word
function LineReader:delay()
    if self.word_by_word then return self.seconds_per_word end
    return math.max(MIN_SECONDS, self:wordCount() * self.seconds_per_word)
end

function LineReader:schedule()
    UIManager:unschedule(self._tick)
    if not self.paused and not self.at_end then UIManager:scheduleIn(self:delay(), self._tick) end
end

function LineReader:onTick()
    if self.word_by_word and self.shown < self:wordCount() then
        self.shown = self.shown + 1
        self:refresh()
        self:schedule()
        return
    end
    if self.index >= #self.lines then
        -- the last line is done: it waits for the "Next page" button
        self.at_end = true
        self.shown = self:wordCount()
        self:refresh()
        return
    end
    self.index = self.index + 1
    self.shown = self.word_by_word and 1 or 0
    self:refresh()
    self:schedule()
end

-- Closes the window and turns the page, as a normal page turn does (GotoViewRel), then the page
-- that is now on the screen is read
function LineReader:nextPage()
    local callback = self.on_next_page
    UIManager:close(self)
    if callback then callback() end
end

function LineReader:onTapReader(_, ges)
    if self.at_end and self.next_btn and self.next_btn.dimen and ges.pos:intersectWith(self.next_btn.dimen) then
        self:nextPage()
        return true
    end
    local third = Screen:getWidth() / 3
    -- at the end only the left third (back one line) and the button do something
    if self.at_end and ges.pos.x >= third then return true end
    if ges.pos.x < third then
        self.at_end = false
        self.index = math.max(1, self.index - 1)
        self.shown = self.word_by_word and 1 or 0
    elseif ges.pos.x > 2 * third then
        if self.index >= #self.lines then
            self.at_end = true      -- the button is shown now, without waiting for the time of the line
            self.shown = self:wordCount()
        else
            self.index = self.index + 1
            self.shown = self.word_by_word and 1 or 0
        end
    else
        self.paused = not self.paused
    end
    self:refresh()
    self:schedule()
    return true
end

-- Swipe down closes it
function LineReader:onSwipeReader(_, ges)
    if ges.direction == "south" then UIManager:close(self) end
    return true
end

function LineReader:onHoldReader()
    UIManager:close(self)
    return true
end

function LineReader:onClose()
    UIManager:close(self)
    return true
end

function LineReader:onCloseWidget()
    UIManager:unschedule(self._tick)
    UIManager:setDirty(nil, "ui")   -- the page under it is painted again
end

-- ---------------------------------------------------------------------------------------------

return function(PageTextInfo)
    -- True when the multiswipe `ges` is the half circle of this feature
    function PageTextInfo:isLeftArcUp(ges)
        local result = isLeftArcUp(ges)
        if ges and ges.multiswipe_directions then
            require("logger").dbg("[paragraph_line_reader]", ges.multiswipe_directions,
                result and "= half circle" or "= not a half circle")
        end
        return result
    end

    -- Seconds per word chosen in the menu (or the default)
    function PageTextInfo:getLineReaderSeconds()
        local value = self.settings and tonumber(self.settings:readSetting("line_reader_seconds_per_word"))
        return value or SECONDS_PER_WORD
    end

    -- Menu entry "Line reader": speed (Faster / Slower) and word by word
    function PageTextInfo:getLineReaderMenuItem()
        local plugin = self
        local function index()
            local current, best, best_diff = plugin:getLineReaderSeconds(), 1, math.huge
            for i, v in ipairs(SPEEDS) do
                if math.abs(v - current) < best_diff then best, best_diff = i, math.abs(v - current) end
            end
            return best
        end
        local function move(step)
            return function(touchmenu_instance)
                local i = math.max(1, math.min(#SPEEDS, index() + step))
                plugin.settings:saveSetting("line_reader_seconds_per_word", SPEEDS[i])
                plugin.settings:flush()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end
        end
        return {
            text = _("Line reader"),
            sub_item_table = {
                {
                    text_func = function()
                        return string.format(_("Speed: %d words per minute"), math.floor(60 / SPEEDS[index()] + 0.5))
                    end,
                    enabled_func = function() return false end,
                },
                {
                    text = _("Faster"),
                    keep_menu_open = true,
                    enabled_func = function() return index() < #SPEEDS end,
                    callback = move(1),
                },
                {
                    text = _("Slower"),
                    keep_menu_open = true,
                    separator = true,
                    enabled_func = function() return index() > 1 end,
                    callback = move(-1),
                },
                {
                    text = _("Word by word"),
                    checked_func = function() return plugin.settings:isTrue("line_reader_word_by_word") end,
                    callback = function()
                        plugin.settings:saveSetting("line_reader_word_by_word", not plugin.settings:isTrue("line_reader_word_by_word"))
                        plugin.settings:flush()
                    end,
                },
            },
        }
    end

    -- Shows the text of the page (or the paragraph in the middle of the gesture), line by line. Returns true when it was shown.
    function PageTextInfo:onReadParagraphLines(ges)
        local doc = self.ui and self.ui.document
        if not (doc and doc.getPrevVisibleWordStart) then return false end   -- only for documents with text (epub...)
        local text
        if READ_WHOLE_PAGE or not ges then
            text = pageText(doc)
        else
            local y = math.floor((ges.pos.y + ges.end_pos.y) / 2)   -- the paragraph at the middle of the gesture
            text = paragraphAt(doc, math.floor(Screen:getWidth() / 2), y)
        end
        if not text then
            UIManager:show(Notification:new{ text = "No text here" })
            return true
        end
        local face = Font:getFace("cfont", FONT_SIZE)
        local lines = splitLines(text, face, math.floor(Screen:getWidth() * (1 - 2 * SIDE_MARGIN)))
        if #lines == 0 then return true end
        local plugin = self
        local settings = self.settings
        UIManager:show(LineReader:new{
            lines = lines,
            seconds_per_word = PageTextInfo.getLineReaderSeconds(self),
            word_by_word = settings and settings:isTrue("line_reader_word_by_word") or false,
            on_next_page = function()
                -- the same event as any page turn, so the statistics and the rest of the plugin see it
                plugin.ui:handleEvent(Event:new("GotoViewRel", 1))
                -- the new page is read once it is on the screen
                UIManager:nextTick(function() plugin:onReadParagraphLines(nil) end)
            end,
        })
        return true
    end

    -- The pure functions, so they can be tested outside KOReader
    PageTextInfo._paragraph_line_reader = {
        isLeftArcUp = isLeftArcUp, blockPath = blockPath, splitLines = splitLines,
        paragraphAt = paragraphAt, LineReader = LineReader,
    }
end

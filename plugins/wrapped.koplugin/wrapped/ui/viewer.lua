--[[--
The full-screen Wrapped viewer: one widget that paints the current screen
straight into the framebuffer and handles navigation (SCREENS.md "Navigation"):
tap the right two thirds = next, left third = previous, swipe left/right,
tap the top-left corner (or Back) = close. Every screen change asks for one
full e-ink refresh; nothing animates.

Screens are plain modules with paint(ctx) and an optional tap(ctx, x, y)
that may return true to swallow a tap (the Share screen's buttons).

Taps that arrive while a screen is still being drawn are dropped. Drawing a
screen with covers takes a moment on e-ink; people tap again, and the queued
tap used to turn a second page as soon as the first one appeared.
--]]

local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")

local Screen = Device.screen

-- After a screen is drawn, ignore input this long (seconds). Taps queued during
-- the draw are delivered right after it, so they fall inside this window.
local INPUT_GRACE = 0.4
local INPUT_FAILSAFE = 3   -- never stay blocked longer than this

local SCREENS = {
    "wrapped/ui/screens/intro", "wrapped/ui/screens/hours", "wrapped/ui/screens/top_book",
    "wrapped/ui/screens/streak", "wrapped/ui/screens/rhythm", "wrapped/ui/screens/top5",
    "wrapped/ui/screens/authors", "wrapped/ui/screens/library", "wrapped/ui/screens/share",
}

local Viewer = InputContainer:extend{
    covers_fullscreen = true,
    data = nil,          -- the Wrapped result (core/stats.lua shape)
    branding = nil,
    covers = nil,        -- wrapped/ui/covers instance
    plugin_path = nil,
    index = 1,
}

local function device_label()
    local model = Device.model or ""
    if model:find("PaperWhite") then return "Paperwhite" end
    if model:find("Oasis") then return "Oasis" end
    if model:find("Scribe") then return "Scribe" end
    if model:find("Kindle") then return "Kindle" end
    return "KOReader"
end

function Viewer:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.screens = {}
    for i, name in ipairs(SCREENS) do self.screens[i] = require(name) end
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            Next = { { Device.input.group.PgFwd } },
            Prev = { { Device.input.group.PgBack } },
        }
    end
    self.state = {}   -- per-screen scratch space (e.g. the share server)
    self.unblock = function() self.input_blocked = false end
end

function Viewer:blockInput(seconds)
    self.input_blocked = true
    UIManager:unschedule(self.unblock)
    UIManager:scheduleIn(seconds or INPUT_FAILSAFE, self.unblock)
end

--- The drawing context handed to every screen.
function Viewer:context(bb)
    local W, H = self.dimen.w, self.dimen.h
    local u = W / 536
    return {
        bb = bb, W = W, H = H, u = u, pad = math.floor(40 * u),
        data = self.data, branding = self.branding, covers = self.covers,
        index = self.index, total = #self.screens, device_label = device_label(),
        viewer = self, state = self.state, plugin_path = self.plugin_path,
    }
end

-- A screen error must never take KOReader down: log it and paint a message instead.
function Viewer:paintTo(bb, x, y)
    self.cover_pending = false   -- set by the cover widget when it drew a placeholder
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, draw.PAPER)
    local screen = self.screens[self.index]
    local ok, err = pcall(screen.paint, self:context(bb))
    if not ok then
        logger.err("Wrapped: screen", self.index, "failed:", err)
        bb:paintRect(x, y, self.dimen.w, self.dimen.h, draw.PAPER)
        local face = fonts.face("serif", 32 * self.dimen.w / 1072)
        draw.paragraph(bb, face, draw.wrap(face, "This screen could not be drawn. Tap to continue.",
            self.dimen.w - 160), 80, 200, 50, draw.INK)
    end
    if self.input_blocked then self:blockInput(INPUT_GRACE) end
end

function Viewer:go(step)
    local target = self.index + step
    if target < 1 then return true end
    if target > #self.screens then return self:onClose() end
    local leaving = self.screens[self.index]
    if leaving.leave then pcall(leaving.leave, self:context(nil)) end
    self.index = target
    local entering = self.screens[self.index]
    if entering.enter then
        local ok, err = pcall(entering.enter, self:context(nil))
        if not ok then logger.err("Wrapped: enter screen", self.index, err) end
    end
    self:blockInput()
    UIManager:setDirty(self, "full")
    return true
end

--- Repaint the current screen (screens call this after async work, e.g. covers loaded).
function Viewer:refresh(mode)
    UIManager:setDirty(self, mode or "ui")
end

--- Called when background cover extraction finishes. Redraw only if this screen
--- actually drew a placeholder while waiting, and without a black flash: covers
--- that were already cached never cause a second refresh.
function Viewer:onCoversReady()
    if self.closed then return end
    if self.cover_pending then self:refresh("partial") end
end

function Viewer:onTap(_, ges)
    if self.input_blocked then return true end
    local x, y = ges.pos.x, ges.pos.y
    local W, H = self.dimen.w, self.dimen.h
    if x < W * 0.15 and y < H * 0.08 then return self:onClose() end
    local screen = self.screens[self.index]
    if screen.tap then
        local ok, handled = pcall(screen.tap, self:context(nil), x, y)
        if ok and handled then return true end
    end
    return self:go(x < W / 3 and -1 or 1)
end

function Viewer:onSwipe(_, ges)
    if self.input_blocked then return true end
    if ges.direction == "west" then return self:go(1) end
    if ges.direction == "east" then return self:go(-1) end
    return true
end

function Viewer:onNext() return self.input_blocked or self:go(1) end
function Viewer:onPrev() return self.input_blocked or self:go(-1) end

function Viewer:onShow()
    local first = self.screens[self.index]
    if first.enter then pcall(first.enter, self:context(nil)) end
    self:blockInput()
    UIManager:setDirty(self, "full")
    return true
end

function Viewer:onClose()
    UIManager:close(self, "full")
    return true
end

function Viewer:onCloseWidget()
    self.closed = true
    UIManager:unschedule(self.unblock)
    for _, screen in ipairs(self.screens) do
        if screen.leave then pcall(screen.leave, self:context(nil)) end
    end
    if self.covers then self.covers:free() end
    draw.free()
end

--- Show a short message on top of the viewer.
function Viewer:toast(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

return Viewer

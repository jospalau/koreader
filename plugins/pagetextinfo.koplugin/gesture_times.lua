-- Gesture times: after a gesture, shows big over the page how long it took.
-- No core file is touched. While it is off, nothing is hooked at all.
--
-- Loaded from main.lua, next to the other modules:  require("gesture_times")(PageTextInfo)
--
--   gesto     finger down -> gesture detected (how you make the gesture)
--   crear     gesture detected -> its handler returns (running the action: building the widget...)
--   dibujar   handler returned -> first screen refresh requested (painting)
--             (both together as "accion" if the handler refreshes the screen itself)
--   pantalla  time inside the refresh calls, without waits (the ioctl that was slow with the EPDC asleep)
--   espera    waits for the EPDC inside the refresh calls (only shown if >= 20 ms)
--   otros     the rest: short waits, EPDC wake up, work between refreshes
--   TOTAL     gesture detected -> last refresh call returned (the ink still has to change after that)
-- Work that an action defers (nextTick, scheduleIn) is counted in "dibujar".

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Screen = Device.screen

-- Same look as the big "Double tap on / off" of main.lua: font of the document (regular) and the colour of
-- "Big texts color". The result stays on screen until a tap; meanwhile the gestures do nothing else.
local CFG = {
    quiet = 0.7,        -- seconds without refreshes before the result is shown
    no_refresh = 2,     -- seconds: a gesture whose action has not refreshed anything by then is forgotten
    font = "NotoSans-Regular.ttf", -- only if the font of the book cannot be used
    font_size = 70,     -- reduced if it does not fit
    color = 0x77,       -- grey, only if main.lua cannot give the chosen one
    min_wait = 20,      -- ms: shorter waits are not shown
}

local IGNORED = { pan = true, hold_pan = true, touch = true }
local WAITS = { "mech_wait_update_complete", "mech_wait_update_submission" }
local REFRESH_IMPS = { -- only used where there is no mech_refresh (emulator, other screens)
    "refreshFullImp", "refreshPartialImp", "refreshFlashPartialImp", "refreshUIImp",
    "refreshFlashUIImp", "refreshFastImp", "refreshA2Imp",
}

-- The state lives here, not in the instance: there is a new instance for each book / file manager
local state = { enabled = false, restore = {} }

local function ms(from, to)
    return time.to_ms(to - from)
end

-- Font of the open book (regular) and grey of the big texts, as showSessionOverlay of main.lua does
local function textStyle()
    local names, color = {}, CFG.color
    pcall(function()
        local ui = require("apps/reader/readerui").instance
        pcall(function() color = ui.pagetextinfo:getOverlayColor() end)
        local family = ui.document._document:getFontFace()
        names = { family:gsub("%s+", "") .. "-Regular", family }
    end)
    return names, color
end

local function getFace(names, size)
    for _i, name in ipairs(names) do
        local ok, face = pcall(Font.getFace, Font, name, size)
        if ok and face then return face end
    end
    return Font:getFace(CFG.font, size)
end

-- Not a toast: it takes all the gestures until a tap closes it
local Overlay = WidgetContainer:extend{
    name = "gesturetimes_overlay",
    modal = true,
    disable_double_tap = true, -- the closing tap does not wait for a second one
}

function Overlay:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local n = #self.texts
    local max_w, max_h = math.floor(sw * 0.92), math.floor(sh / n * 0.8)
    local names, color = textStyle()
    self.widgets, self.positions, self.regions = {}, {}, {}
    for i, text in ipairs(self.texts) do
        local size, w = CFG.font_size, nil
        while true do
            w = TextWidget:new{ text = text, face = getFace(names, size),
                fgcolor = Blitbuffer.Color8(color), padding = 0 }
            local s = w:getSize()
            if (s.w <= max_w and s.h <= max_h) or size <= 24 then break end
            w:free()
            size = size - 6
        end
        local s = w:getSize()
        local x = math.floor((sw - s.w) / 2)
        local y = math.floor(sh * (2 * i - 1) / (2 * n) - s.h / 2)
        local pad = math.ceil(size * 0.2)
        self.widgets[i] = w
        self.positions[i] = { x = x, y = y }
        self.regions[i] = Geom:new{ x = math.max(0, x - pad), y = math.max(0, y - pad),
            w = math.min(sw, s.w + 2 * pad), h = s.h + 2 * pad }
    end
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
end

function Overlay:paintTo(bb)
    for i, w in ipairs(self.widgets) do
        w:paintTo(bb, self.positions[i].x, self.positions[i].y)
    end
end

local function closeOverlay()
    local overlay = state.overlay
    if not overlay then return end
    state.overlay = nil
    UIManager:close(overlay, "ui", overlay.regions[1])
    for i = 2, #overlay.regions do
        UIManager:setDirty(nil, "ui", overlay.regions[i])
    end
end

function Overlay:handleEvent(event)
    if event.handler == "onGesture" then
        local ges = event.args and event.args[1]
        if ges and ges.ges == "tap" then closeOverlay() end
        return true -- nothing reaches the page below
    end
    if event.handler == "onCloseWidget" then
        if state.overlay == self then state.overlay = nil end -- closed by someone else
        for _i, w in ipairs(self.widgets) do w:free() end
    end
    return false
end

local function report()
    local m = state.measure
    state.measure = nil -- before showing: our own refreshes are not measured
    if not m or not m.first then return end
    local texts = {}
    if m.finger then texts[#texts + 1] = string.format("gesto %d", m.finger) end
    if m.handled and m.handled <= m.first then
        texts[#texts + 1] = string.format("crear %d", ms(m.detected, m.handled))
        texts[#texts + 1] = string.format("dibujar %d", ms(m.handled, m.first))
    else
        texts[#texts + 1] = string.format("acción %d", ms(m.detected, m.first))
    end
    texts[#texts + 1] = string.format("pantalla %d", m.send)
    if m.wait >= CFG.min_wait then texts[#texts + 1] = string.format("espera %d", m.wait) end
    local total = ms(m.detected, m.last)
    -- what is left, so that the lines add up to TOTAL: short waits, wake up of the EPDC, work between refreshes
    local others = total - ms(m.detected, m.first) - m.send - (m.wait >= CFG.min_wait and m.wait or 0)
    if others > 0 then texts[#texts + 1] = string.format("otros %d", others) end
    texts[#texts + 1] = string.format("TOTAL %d ms", total)
    logger.info("[GestureTimes]", m.name, table.concat(texts, " | "), "refrescos=" .. m.count)
    table.insert(texts, 1, m.name)

    closeOverlay()
    state.overlay = Overlay:new{ texts = texts }
    UIManager:show(state.overlay, "ui", state.overlay.regions[1])
    for i = 2, #state.overlay.regions do
        UIManager:setDirty(state.overlay, "ui", state.overlay.regions[i])
    end
end

-- Replaces obj[key] by make(original) and remembers how to put it back
local function hook(obj, key, make)
    local original = obj[key]
    if type(original) ~= "function" then return false end
    local own = rawget(obj, key)
    local wrapper = make(original)
    obj[key] = wrapper
    table.insert(state.restore, function()
        -- wrapped again by someone else: ours stays below, it passes through while off
        if rawget(obj, key) == wrapper then obj[key] = own end
    end)
    return true
end

local function after(done, ...)
    done()
    return ...
end

local function onGesture(ges)
    local name = ges.ges
    if not state.enabled or IGNORED[name] then return end
    if state.overlay then return end -- result on screen: the tap that closes it is not measured
    local m = state.measure
    -- releasing a long press must not throw away the measure of the long press itself
    if name == "hold_release" and m and m.first then return end
    UIManager:unschedule(report)
    local now = time.now()
    local detail = ges.multiswipe_directions or ges.direction
    state.measure = {
        name = detail and (name .. " " .. detail) or name,
        detected = now,
        finger = state.down and ms(state.down, now),
        send = 0, wait = 0, count = 0,
    }
end

local function installHooks()
    local gd = Device.input.gesture_detector

    hook(gd, "feedEvent", function(original)
        return function(self, tevs, ...)
            if self.contact_count == 0 then
                for _i, tev in ipairs(tevs) do
                    if tev.id and tev.id ~= -1 then
                        state.down = time.now()
                        break
                    end
                end
            end
            return original(self, tevs, ...)
        end
    end)

    -- every detected gesture goes through here, also the delayed ones (tap with double tap on, long press)
    hook(gd, "adjustGesCoordinate", function(original)
        return function(self, ges, ...)
            local result = original(self, ges, ...)
            if result then onGesture(result) end
            return result
        end
    end)

    -- the gesture event: when this returns, the action has run (widgets built and shown, not painted yet)
    hook(UIManager, "sendEvent", function(original)
        return function(self, event, ...)
            local m = state.measure
            if not (m and not m.handled and event and event.handler == "onGesture") then
                return original(self, event, ...)
            end
            return after(function()
                m.handled = m.handled or time.now()
                -- no refresh soon after the action: forget it, or a later one (clock...) would be taken for it
                UIManager:scheduleIn(CFG.no_refresh, function()
                    if state.measure == m and not m.first then state.measure = nil end
                end)
            end, original(self, event, ...))
        end
    end)

    local function timedRefresh(original)
        return function(...)
            local m = state.measure
            if not m or state.in_refresh then return original(...) end
            state.in_refresh = true
            local start = time.now()
            state.inside = 0 -- time spent in waits and wake up inside this call
            m.first = m.first or start
            return after(function()
                local now = time.now()
                state.in_refresh = false
                m.send = m.send + math.max(0, ms(start, now) - state.inside)
                m.last = now
                m.count = m.count + 1
                UIManager:unschedule(report)
                UIManager:scheduleIn(CFG.quiet, report)
            end, original(...))
        end
    end

    if not hook(Screen, "mech_refresh", timedRefresh) then
        for _i, key in ipairs(REFRESH_IMPS) do hook(Screen, key, timedRefresh) end
        return
    end

    local function timedPart(is_wait)
        return function(original)
            return function(...)
                if not state.in_refresh or state.in_part then return original(...) end
                state.in_part = true
                local m, start = state.measure, time.now()
                return after(function()
                    state.in_part = false
                    local spent = ms(start, time.now())
                    state.inside = state.inside + spent
                    if is_wait and m then m.wait = m.wait + spent end
                end, original(...))
            end
        end
    end
    for _i, key in ipairs(WAITS) do hook(Screen, key, timedPart(true)) end
    hook(Screen, "mech_poweron", timedPart(false))
end

local function setEnabled(enabled)
    if enabled == state.enabled then return end
    state.enabled = enabled
    if enabled then
        installHooks()
    else
        for i = #state.restore, 1, -1 do state.restore[i]() end
        state.restore = {}
        state.measure, state.down, state.in_refresh = nil, nil, false
        state.in_part = false
        UIManager:unschedule(report)
        closeOverlay()
    end
end

return function(PageTextInfo)

-- Gesture action "Gesture times: on/off" (registered in onDispatcherRegisterActions of main.lua)
function PageTextInfo:onToggleGestureTimes()
    setEnabled(not state.enabled)
    local Notification = require("ui/widget/notification")
    UIManager:show(Notification:new{
        text = state.enabled and _("Gesture times on") or _("Gesture times off"),
    })
    return true
end

function PageTextInfo:getGestureTimesMenuItem()
    return {
        text = _("Gesture times"),
        help_text = _([[Show big over the page how long the last gesture took to reach the screen. Nothing is hooked while it is off. It is off again after a restart.]]),
        checked_func = function() return state.enabled end,
        callback = function() setEnabled(not state.enabled) end,
    }
end

end

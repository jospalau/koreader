-- Gesture times: after a gesture, shows big over the page how long it took.
-- No core file is touched. While it is off, nothing is hooked at all.
--
-- Loaded from main.lua, next to the other modules:  require("gesture_times")(PageTextInfo)
--
--   gesture   finger down -> gesture detected (how you make the gesture)
--   create    gesture detected -> its handler returns (running the action: building the widget...)
--             under it, in the "functions" mode: the three functions with most own time. That mode traces every
--             call with the JIT off, so "create" is bigger (marked with *)
--   draw      handler returned -> first screen refresh requested (painting)
--             (both together as "action" if the handler refreshes the screen itself)
--   screen    time inside the refresh calls, without waits (the ioctl that was slow with the EPDC asleep)
--   wait      waits for the EPDC inside the refresh calls (only shown if >= 20 ms)
--   other     the rest: short waits, EPDC wake up, work between refreshes
--   TOTAL     gesture detected -> last refresh call returned (the ink still has to change after that)
-- Work that an action defers (nextTick, scheduleIn) is counted in "draw".
-- Switched on and off with the settings "gesturetimes_enabled" and "gesturetimes_functions" (menu "Gesture times"),
-- which are kept after a restart.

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
    small_size = 32,    -- size of the lines with the function names
}

local IGNORED = { pan = true, hold_pan = true, touch = true }
local WAITS = { "mech_wait_update_complete", "mech_wait_update_submission" }
local REFRESH_IMPS = { -- only used where there is no mech_refresh (emulator, other screens)
    "refreshFullImp", "refreshPartialImp", "refreshFlashPartialImp", "refreshUIImp",
    "refreshFlashUIImp", "refreshFastImp", "refreshA2Imp",
}

local ENABLED_KEY = "gesturetimes_enabled"
local FUNCTIONS_KEY = "gesturetimes_functions" -- also show the three functions with most own time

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
-- Runs fn(...) tracing every Lua call. Each interval between two events goes to the Lua function that was running
-- (own time, without what the functions it calls take; time in C functions, like a database step, goes to the Lua
-- function that called them). Leaves the three first in m.top and logs them.
local function profile(m, fn, ...)
    local own = debug.getinfo(1, "S").short_src
    local spent, names, last = {}, {}, nil
    local function onEvent(event)
        local now = time.monotonic()
        -- 2: the function of the event. Before a call, the one running until now was its caller
        local level = event == "call" and 3 or 2
        local info = debug.getinfo(level, "nS")
        -- C functions, Lua builtins, the SQLite binding and this file are counted in whoever called them
        while info and (info.what == "C" or info.linedefined < 0 or info.short_src == own
                or info.short_src:find("ljsqlite3", 1, true)) do
            level = level + 1
            info = debug.getinfo(level, "nS")
        end
        if info then
            -- folder/file, as there are many main.lua
            local file = info.short_src:match("([^/]+/[^/]+)$") or info.short_src
            local key = file:gsub('"%]$', "") .. ":" .. info.linedefined
            spent[key] = (spent[key] or 0) + (now - last)
            names[key] = names[key] or info.name
        end
        last = time.monotonic()
    end

    local jit_was_on = jit and jit.status()
    if jit_was_on then jit.off() jit.flush() end -- compiled code does not call the hook
    local old_hook, old_mask, old_count = debug.gethook()

    local function finish(ok, ...)
        if old_hook then debug.sethook(old_hook, old_mask, old_count) else debug.sethook() end
        if jit_was_on then jit.on() end
        local list = {}
        for key, t in pairs(spent) do list[#list + 1] = { key = key, t = t } end
        table.sort(list, function(a, b) return a.t > b.t end)
        m.top = {}
        for i = 1, math.min(3, #list) do
            local e = list[i]
            local text = string.format("%s %s %d ms", names[e.key] or "(anonymous)", e.key, time.to_ms(e.t))
            m.top[i] = i .. ". " .. text
            logger.info("[GestureTimes] function", i, text)
        end
        if not ok then error((...), 0) end
        return ...
    end

    last = time.monotonic()
    debug.sethook(onEvent, "cr")
    return finish(pcall(fn, ...))
end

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
    for i, item in ipairs(self.texts) do
        local small = type(item) == "table"
        local text = small and item.text or item
        local size, w = small and CFG.small_size or CFG.font_size, nil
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
    if m.finger then texts[#texts + 1] = string.format("gesture %d", m.finger) end
    if m.handled and m.handled <= m.first then
        texts[#texts + 1] = string.format("create %d", ms(m.detected, m.handled))
        texts[#texts + 1] = string.format("draw %d", ms(m.handled, m.first))
    else
        texts[#texts + 1] = string.format("action %d", ms(m.detected, m.first))
    end
    texts[#texts + 1] = string.format("screen %d", m.send)
    if m.wait >= CFG.min_wait then texts[#texts + 1] = string.format("wait %d", m.wait) end
    local total = ms(m.detected, m.last)
    -- what is left, so that the lines add up to TOTAL: short waits, wake up of the EPDC, work between refreshes
    local others = total - ms(m.detected, m.first) - m.send - (m.wait >= CFG.min_wait and m.wait or 0)
    if others > 0 then texts[#texts + 1] = string.format("other %d", others) end
    texts[#texts + 1] = string.format("TOTAL %d ms", total)
    logger.info("[GestureTimes]", m.name, table.concat(texts, " | "), "refreshes=" .. m.count,
        "cpu_create=" .. tostring(m.cpu))
    -- only in the log: what each refresh was and what it waited for
    for _i, line in ipairs(m.detail or {}) do
        logger.info("[GestureTimes]    ", line)
    end
    if m.top then
        -- the three functions right under "create" (or "action"), smaller
        for i, text in ipairs(texts) do
            if text:find("^create") or text:find("^action") then
                texts[i] = text .. " *" -- traced: bigger than without tracing
                for j, line in ipairs(m.top) do
                    table.insert(texts, i + j, { text = line })
                end
                break
            end
        end
    end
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
        cpu_detected = os.clock(), -- CPU time of KOReader, to compare with the elapsed time of "create"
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
            local function done()
                if not m.handled then
                    m.handled = time.now()
                    m.cpu = math.floor((os.clock() - m.cpu_detected) * 1000 + 0.5)
                end
                -- no refresh soon after the action: forget it, or a later one (clock...) would be taken for it
                UIManager:scheduleIn(CFG.no_refresh, function()
                    if state.measure == m and not m.first then state.measure = nil end
                end)
            end
            if state.functions and not state.profiling then
                state.profiling = true
                return after(function() state.profiling = false done() end, profile(m, original, self, event, ...))
            end
            return after(done, original(self, event, ...))
        end
    end)

    local function timedRefresh(original)
        return function(...)
            local m = state.measure
            if not m or state.in_refresh then return original(...) end
            state.in_refresh = true
            -- mech_refresh(fb, is_flashing, waveform_mode, x, y, w, h, dither)
            local _fb, flash, wfm, _x, _y, w, h, dither = ...
            if type(flash) == "boolean" then
                m.detail = m.detail or {}
                m.detail[#m.detail + 1] = string.format("refresh flash=%s wfm=%s area=%sx%s dither=%s",
                    tostring(flash), tostring(wfm), tostring(w), tostring(h), tostring(dither or false))
            end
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

    local function timedPart(is_wait, label)
        return function(original)
            return function(...)
                if not state.in_refresh or state.in_part then return original(...) end
                state.in_part = true
                local m, start = state.measure, time.now()
                return after(function()
                    state.in_part = false
                    local spent = ms(start, time.now())
                    state.inside = state.inside + spent
                    if is_wait and m then
                        m.wait = m.wait + spent
                        m.detail = m.detail or {}
                        m.detail[#m.detail + 1] = string.format("  %s %d ms", label, spent)
                    end
                end, original(...))
            end
        end
    end
    for _i, key in ipairs(WAITS) do
        -- "complete": until the panel finishes an update. "submission": until the driver submits it to the panel
        local label = key == "mech_wait_update_complete" and "wait complete" or "wait submission"
        hook(Screen, key, timedPart(true, label))
    end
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
        state.profiling = false
        UIManager:unschedule(report)
        closeOverlay()
    end
end

local function saveSettings()
    G_reader_settings:saveSetting(ENABLED_KEY, state.enabled)
    G_reader_settings:saveSetting(FUNCTIONS_KEY, state.functions)
    G_reader_settings:flush()
end

return function(PageTextInfo)

-- Gesture action "Gesture times: on/off" (registered in onDispatcherRegisterActions of main.lua)
-- Each call goes to the next mode: off -> times (clean figures) -> times and functions -> off
function PageTextInfo:onToggleGestureTimes()
    local text
    if not state.enabled then
        state.functions = false
        setEnabled(true)
        text = _("Gesture times on")
    elseif not state.functions then
        state.functions = true
        text = _("Gesture times + functions")
    else
        state.functions = false
        setEnabled(false)
        text = _("Gesture times off")
    end
    saveSettings()
    state.measure = nil -- the gesture that changed the mode is not measured
    local Notification = require("ui/widget/notification")
    UIManager:show(Notification:new{ text = text })
    return true
end

function PageTextInfo:getGestureTimesMenuItem()
    return {
        text = _("Gesture times"),
        sub_item_table = {
            {
                text = _("Show gesture times"),
                help_text = _([[Show big over the page how long the last gesture took to reach the screen. A tap closes the result. Nothing is hooked while it is off.]]),
                checked_func = function() return state.enabled end,
                callback = function()
                    setEnabled(not state.enabled)
                    saveSettings()
                end,
            },
            {
                text = _("Show top functions"),
                help_text = _([[Also show the three functions with most own time. It traces every call with the JIT off, so the "create" time is bigger.]]),
                enabled_func = function() return state.enabled end,
                checked_func = function() return state.functions == true end,
                callback = function()
                    state.functions = not state.functions
                    state.measure = nil -- this tap is not measured
                    saveSettings()
                end,
            },
        },
    }
end

-- As it was left: switched on from the start if the setting says so
state.functions = G_reader_settings:isTrue(FUNCTIONS_KEY)
if G_reader_settings:isTrue(ENABLED_KEY) then
    local ok, err = pcall(setEnabled, true)
    if not ok then logger.warn("[GestureTimes] could not be switched on:", err) end
end

end

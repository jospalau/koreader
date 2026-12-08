-- Custom dogear, module of the pagetextinfo plugin. Loaded from main.lua at top level:
--     require("dogear-custom")(PageTextInfo)
--
-- 1) Replaces the stock dogear icon with your own image (dogear-custom.png / .svg), drawn SCALE times bigger.
-- 2) Makes sure the dogear is painted ON TOP of everything else the ReaderView draws (Bookends, other view modules),
--    without editing readerview.lua and without an extra overlay widget.
--
-- Stock KOReader paints the dogear in ReaderView:paintTo() BEFORE the view modules, so a module such as Bookends can
-- cover it. Here ReaderView:paintTo() is wrapped: the early stock paint is skipped, the original runs, and the dogear is
-- painted last. The original runs under pcall, so even if a view module raises an error halfway the dogear is still
-- painted and then the error is re-thrown unchanged (nothing is hidden).
--
-- Because nothing is changed in readerview.lua any more, you can undo your edit of that file.
--
-- Where to put the icons: ONLY in <koreader>/settings/dogears/
--   <koreader>/settings/dogears/dogear-custom.png   (or .svg)  = default icon
--   plus any other dogear-*.png / .svg you want to pick from the Page text info menu ("Dogear icon", defined here).
-- If no icon is found the stock one is used.

local BD = require("ui/bidi")
local DataStorage = require("datastorage")
local Device = require("device")
local ImageWidget = require("ui/widget/imagewidget")
local ReaderDogear = require("apps/reader/modules/readerdogear")
local ReaderView = require("apps/reader/modules/readerview")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

-- Size relative to the stock dogear (stock = 1/32 of the short screen side, reduced to fit the page margins)
local SCALE = 4
local ICON_NAMES = { "dogear-custom.png", "dogear-custom.svg" }

-- Size in percent, set from the Page text info menu ("Dogear size"). 100 = SCALE times the stock dogear.
local function getSizePct()
    local ok, pct = pcall(function() return G_reader_settings:readSetting("custom_dogear_size_pct") end)
    if ok and type(pct) == "number" then
        return math.max(10, math.min(400, pct))
    end
    return 100
end

-- The icon can be picked from the Page text info menu ("Dogear icon"): its file name is stored in the global setting
-- "custom_dogear_icon". "@stock" = use KOReader's own dogear. Nothing stored / file missing = dogear-custom.png.
local function findIcon()
    local ok, selected = pcall(function() return G_reader_settings:readSetting("custom_dogear_icon") end)
    if ok and selected == "@stock" then
        return nil
    end
    local names = {}
    if ok and type(selected) == "string" and selected ~= "" then
        names[#names + 1] = selected
    end
    for _, name in ipairs(ICON_NAMES) do names[#names + 1] = name end

    local dir = DataStorage:getSettingsDir() .. "/dogears/"
    for _, name in ipairs(names) do
        local path = dir .. name
        if lfs.attributes(path, "mode") == "file" then
            return path
        end
    end
end

-- ===== Icon picker =====
local function selectedIcon()
    return G_reader_settings:readSetting("custom_dogear_icon")
end

-- Every dogear-*.png / dogear-*.svg in <koreader>/settings/dogears, sorted by name
local function listIcons()
    local found = {}
    local ok, iter, dir_obj = pcall(lfs.dir, DataStorage:getSettingsDir() .. "/dogears")
    if ok and iter then
        for entry in iter, dir_obj do
            local lower = entry:lower()
            if lower:match("^dogear%-.*%.png$") or lower:match("^dogear%-.*%.svg$") then
                table.insert(found, entry)
            end
        end
    end
    table.sort(found, function(a, b) return a:lower() < b:lower() end)
    return found
end

-- Stores the choice and rebuilds the dogear of the open book
local function chooseIcon(ui, value, touchmenu_instance)
    G_reader_settings:saveSetting("custom_dogear_icon", value)
    G_reader_settings:flush()
    local dogear = ui and ui.view and ui.view.dogear
    if dogear and dogear.reloadCustomIcon then
        pcall(dogear.reloadCustomIcon, dogear)
    end
    if touchmenu_instance then touchmenu_instance:updateItems() end
    UIManager:setDirty("all", "ui")
end

local function addIconPicker(PageTextInfo)
    -- Sub menu with the icons (rescanned each time the menu opens)
    function PageTextInfo:getDogearIconMenu()
        local items = {}
        for __, name in ipairs(listIcons()) do
            table.insert(items, {
                text = name,
                checked_func = function()
                    local sel = selectedIcon()
                    return sel == name or (sel == nil and name == ICON_NAMES[1])
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance) chooseIcon(self.ui, name, touchmenu_instance) end,
            })
        end
        if #items == 0 then
            table.insert(items, {
                text = _("No dogear-*.png found in koreader/settings/dogears"),
                enabled = false,
            })
        end
        table.insert(items, {
            text = _("KOReader default dogear"),
            checked_func = function() return selectedIcon() == "@stock" end,
            keep_menu_open = true,
            callback = function(touchmenu_instance) chooseIcon(self.ui, "@stock", touchmenu_instance) end,
        })
        return items
    end

    -- The "Dogear icon: ..." entry of the Page text info menu
    function PageTextInfo:getDogearIconMenuItem()
        return {
            text_func = function()
                local sel = selectedIcon()
                if sel == "@stock" then return _("Dogear icon") .. ": " .. _("KOReader default") end
                return _("Dogear icon") .. ": " .. (sel or ICON_NAMES[1])
            end,
            sub_item_table_func = function() return self:getDogearIconMenu() end,
        }
    end
end

return function(PageTextInfo)
    addIconPicker(PageTextInfo)

    -- ===== Custom icon =====
    if not ReaderDogear._custom_dogear_patched then
        ReaderDogear._custom_dogear_patched = true

        local orig_setupDogear = ReaderDogear.setupDogear
        ReaderDogear.setupDogear = function(self, new_dogear_size)
            local base_size = new_dogear_size or self.dogear_max_size
            -- Already built for this stock size: nothing to do.
            -- (Without this, every margin / layout event rebuilt the icon from scratch.)
            -- Only while the widgets are really there: the Dogear manager plugin clears dogear_size and frees the icon
            -- before calling setupDogear (applyDogearToLive, at every book opening). Returning then left dogear_size and
            -- icon nil, and the next updateDogearOffset (switching to scroll mode) crashed on the nil size.
            if self._custom_base_size == base_size and self._custom_icon_active and self.dogear_size and self.icon then
                return
            end
            self._custom_base_size, self._custom_icon_active = nil, nil

            orig_setupDogear(self, new_dogear_size)

            local icon_path = findIcon()
            if not icon_path or not self.icon or not self.vgroup then
                return   -- stock icon stays
            end

            local scaled_size = math.max(8, math.ceil(base_size * SCALE * getSizePct() / 100))
            local ok, err = pcall(function()
                -- Build the new widget first: if it fails, the stock icon is left untouched
                local new_icon = ImageWidget:new{
                    file = icon_path,
                    width = scaled_size,
                    height = scaled_size,
                    alpha = true,
                    is_icon = true,
                    rotation_angle = BD.mirroredUILayout() and 90 or 0,   -- same mirroring as the stock icon
                }
                self.icon:free()
                self.icon = new_icon
                self.dogear_size = scaled_size
                self.vgroup[2] = new_icon
                self.vgroup:resetLayout()
                if self[1] and self[1].dimen then
                    self[1].dimen.w = Screen:getWidth()
                    self[1].dimen.h = (self.dogear_y_offset or 0) + scaled_size
                end
            end)
            if ok then
                self._custom_base_size = base_size
                self._custom_icon_active = true
            else
                logger.warn("custom dogear: could not load", icon_path, err)
            end
        end
    end

    -- Rebuild the dogear with the currently selected icon (called by the Page text info menu after a new icon is picked).
    function ReaderDogear:reloadCustomIcon()
        local base = self._custom_base_size or self.dogear_size or self.dogear_max_size
        self._custom_base_size, self._custom_icon_active = nil, nil
        self.dogear_size = nil                  -- makes the original setupDogear rebuild the widgets
        self:setupDogear(base)
    end

    -- ===== Safety net =====
    -- KOReader asks the dogear for its refresh region when a bookmark is toggled (ReaderBookmark:onToggleBookmark ->
    -- ReaderDogear:getRefreshRegion), and the stock code simply does `return self.icon.dimen`: if `icon` is ever nil that
    -- takes the whole reader down ("attempt to index field 'icon' (a nil value)"). Instead of crashing, rebuild the icon
    -- (and log it) and, if even that fails, fall back to the container's own area.
    if not ReaderDogear._custom_dogear_region_patched then
        ReaderDogear._custom_dogear_region_patched = true

        local orig_getRefreshRegion = ReaderDogear.getRefreshRegion
        ReaderDogear.getRefreshRegion = function(self)
            if self.icon then
                return orig_getRefreshRegion(self)
            end
            logger.warn("custom dogear: icon was nil in getRefreshRegion, rebuilding it")
            self._custom_base_size, self._custom_icon_active = nil, nil
            self.dogear_size = nil                       -- forces setupDogear to rebuild
            pcall(self.setupDogear, self)
            if self.icon then
                return self.icon.dimen
            end
            return self[1] and self[1].dimen
        end
    end

    -- ===== Always on top =====
    if not ReaderView._custom_dogear_top_patched then
        ReaderView._custom_dogear_top_patched = true

        local orig_paintTo = ReaderView.paintTo
        ReaderView.paintTo = function(self, bb, x, y)
            local dogear = self.dogear
            -- ReaderView:paintTo() calls itself again when a partial rerendering (typesetting change) moved the page:
            -- the outer call already muted the dogear and paints it at the end, so the inner one only paints the page
            if not dogear or self._custom_dogear_painting then
                return orig_paintTo(self, bb, x, y)
            end
            -- Skip the early stock paint WITHOUT touching dogear_visible: other view modules (e.g. the top bar moves its
            -- corner mark to the bottom-right while a bookmark dogear is showing) read that flag while they paint.
            -- So the dogear widget's own paintTo is muted for the duration of the original paint instead.
            -- It is muted always, not only when visible: after a typesetting change the bookmark state of the new page is
            -- only known WHILE the page is drawn (ReaderRolling:handlePartialRerendering() sends PageUpdate from inside
            -- this paint), so whether to paint the dogear is decided after the original paint, with the final state.
            local real_paintTo = dogear.paintTo
            local own_paintTo = rawget(dogear, "paintTo")
            dogear.paintTo = function() end
            self._custom_dogear_painting = true
            local ok, err = pcall(orig_paintTo, self, bb, x, y)
            self._custom_dogear_painting = nil
            dogear.paintTo = own_paintTo         -- nil removes the override again
            local visible = self.dogear_visible and true or false
            if visible then
                pcall(real_paintTo, dogear, bb, x, y)   -- on top of everything
            end
            rawset(dogear, "_painted_visible", visible)  -- what is on screen now (see "Stale dogear" below)
            if not ok then
                error(err, 0)                    -- keep the original behaviour for real errors
            end
        end
    end

    -- ===== Stale dogear =====
    -- The bookmark state of the page is updated on PageUpdate/PosUpdate, which can come AFTER the page has been painted
    -- (after a typesetting change the page is repainted while dogear_visible still says the old page had a bookmark). If
    -- then only a strip of the top is refreshed (top bar, page text info), half of the old dogear stays on screen.
    -- So when the visibility changes from what was last painted, the whole dogear corner is repainted.
    if not ReaderDogear._custom_dogear_visibility_patched then
        ReaderDogear._custom_dogear_visibility_patched = true
        local Geom = require("ui/geometry")

        local orig_onSetDogearVisibility = ReaderDogear.onSetDogearVisibility
        ReaderDogear.onSetDogearVisibility = function(self, visible)
            local ret = orig_onSetDogearVisibility(self, visible)
            local painted = rawget(self, "_painted_visible")
            -- (not while the page is being painted: the paint itself then decides with the new state)
            if painted ~= nil and painted ~= (visible and true or false) and self.view and self.view.dialog
                    and not self.view._custom_dogear_painting then
                local size = self.dogear_size or 0
                local h = (self.dogear_y_offset or 0) + size
                if size > 0 then
                    local w = Screen:getWidth()
                    local region = Geom:new{ x = BD.mirroredUILayout() and 0 or (w - size), y = 0, w = size, h = h }
                    UIManager:setDirty(self.view.dialog, function() return "ui", region end)
                end
            end
            return ret
        end
    end

    -- ===== Book already being opened =====
    -- A user patch runs before any book exists; a plugin can be loaded for the first time while ReaderUI is being built,
    -- when the dogear is already there with the stock icon. Once the book is open, it is rebuilt with the custom one.
    UIManager:nextTick(function()
        local ui = require("apps/reader/readerui").instance
        local view = ui and ui.view
        local dogear = view and view.dogear
        if not dogear or dogear._custom_icon_active then return end
        dogear:reloadCustomIcon()
        if view.dogear_visible then UIManager:setDirty(view.dialog, "ui") end
    end)
end

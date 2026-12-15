--[[--
Kindle Wrapped: a "Spotify Wrapped" for your KOReader reading statistics.

Adds "Reading Wrapped" to the Tools menu. Everything heavy is required lazily
inside callbacks, so the plugin costs almost nothing at KOReader startup, and
every entry point is wrapped in pcall so an error shows a message instead of
crashing KOReader.

@module koplugin.Wrapped
--]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local Wrapped = WidgetContainer:extend{
    name = "wrapped",
    is_doc_only = false,
}

local function show_error(what, err)
    logger.err("Wrapped:", what, err)
    UIManager:show(InfoMessage:new{
        text = _("Reading Wrapped could not ") .. what .. ".\n\n" .. tostring(err):sub(1, 300),
    })
end

function Wrapped:init()
    local ok, err = pcall(function()
        self.branding = dofile(self.path .. "/branding.lua")
        require("wrapped/ui/fonts").init(self.path)
    end)
    if not ok then logger.err("Wrapped: init failed", err) end
    self.ui.menu:registerToMainMenu(self)
end

function Wrapped:addToMainMenu(menu_items)
    menu_items.reading_wrapped = {
        text = _("Reading Wrapped"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local ok, items = pcall(self.menuItems, self)
            if ok then return items end
            logger.err("Wrapped: menu failed", items)
            return { { text = _("Error: see crash.log"), enabled = false } }
        end,
    }
end

--- The year shown by default: this year, or last year during January.
local function default_year(years)
    local now = os.date("*t")
    local preferred = now.month == 1 and now.year - 1 or now.year
    for _, y in ipairs(years) do
        if y == preferred then return y end
    end
    return years[1]
end

function Wrapped:menuItems()
    local data = require("wrapped/ui/data")
    local years = data.years()
    local items = {}
    local first = default_year(years)
    if first then
        items[#items + 1] = {
            text = _("Show my ") .. first .. _(" Wrapped"),
            callback = function() self:open(first) end,
        }
        local others = {}
        for _, y in ipairs(years) do
            if y ~= first then
                others[#others + 1] = { text = tostring(y), callback = function() self:open(y) end }
            end
        end
        if #others > 0 then
            items[#items + 1] = { text = _("Other years"), sub_item_table = others }
        end
    else
        items[#items + 1] = {
            text = data.has_stats() and _("No reading recorded yet") or _("Reading statistics are off"),
            enabled = false,
        }
    end
    items[#items + 1] = {
        text = _("Recompute (clear cache)"),
        callback = function()
            local ok, err = pcall(function()
                data.clear_cache()
                require("wrapped/ui/covers").clear()
            end)
            UIManager:show(InfoMessage:new{
                text = ok and _("Cache cleared. Your Wrapped will be recounted next time.") or tostring(err),
                timeout = 3,
            })
        end,
        separator = true,
    }
    items[#items + 1] = {
        text = _("About Reading Wrapped"),
        keep_menu_open = true,
        callback = function()
            local b = self.branding or {}
            UIManager:show(InfoMessage:new{
                text = _("Reading Wrapped: your year in books, made on your Kindle.") ..
                    "\n\nInstagram @" .. (b.instagram or "") .. "\nGitHub " .. (b.github or ""),
            })
        end,
    }
    return items
end

--- Computes (or loads) the year, then shows the viewer.
--- There is no demo mode on the device: people only ever see their own reading (D28).
function Wrapped:open(year)
    local msg = InfoMessage:new{ text = _("Counting your pages…") }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:nextTick(function()
        local ok, err = pcall(function()
            local data = require("wrapped/ui/data")
            local result = data.get(year, self.branding)
            local Covers = require("wrapped/ui/covers")
            local Viewer = require("wrapped/ui/viewer")
            local covers = Covers:new{}
            UIManager:close(msg)
            local viewer = Viewer:new{
                data = result,
                branding = self.branding,
                covers = covers,
                plugin_path = self.path,
            }
            UIManager:show(viewer, "full")
            -- Covers are found in the background; screens draw placeholders until then.
            covers:prepare_async(result, function(report)
                self.last_cover_report = report
                viewer:onCoversReady()
            end)
        end)
        if not ok then
            UIManager:close(msg)
            show_error(_("open"), err)
        end
    end)
end

return Wrapped

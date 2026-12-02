--[[--
Real pixels per inch of the screen, to turn pixel rows into millimetres (and millimetres into pixels).

Device:getDeviceScreenDPI() / Screen:getDPI() are the DPI KOReader draws the text with. On Android that is the system
"density" (e.g. 520 on a Xiaomi 14T Pro), a software setting, not the real ppi of the panel (about 446). Use this one
wherever a length in mm is worked out from pixels (or the other way round); keep the system DPI for pt -> px, which has
to match how KOReader sizes the text.

Only the models listed below get a corrected value. Any other device (Kobo, Kindle, other phones...) keeps whatever
the system reports, so nothing changes for them.

    local mm = rows * 25.4 / require("physical_dpi")()
]]

local Device = require("device")
local Screen = Device.screen

-- Real ppi of the devices whose system DPI is not the physical one, keyed by the lowercase Android model
-- (android.prop.model, the same one the typography popup shows as the device model).
local PHYSICAL_DPI_BY_MODEL = {
    ["2407fpn8eg"] = 446,   -- Xiaomi 14T Pro: 2712x1220 on 6.67" (the system reports 520)
}

local function system_dpi()
    return Device:getDeviceScreenDPI() or Screen:getDPI()
end

local cached
return function()
    if cached then return cached end
    local dpi
    if Device:isAndroid() then
        local ok, model = pcall(function() return require("android").prop.model end)
        if ok and type(model) == "string" then
            dpi = PHYSICAL_DPI_BY_MODEL[model:lower()]
        end
    end
    cached = dpi or system_dpi()
    return cached
end

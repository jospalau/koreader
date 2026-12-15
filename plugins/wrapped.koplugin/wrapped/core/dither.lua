--[[--
The dither texture, the visual signature of the e-ink screens: an ordered grid
of round dots (SCREENS.md: period 4 px mockup = 8 px device, about 40 to 50
percent ink). Pure Lua: returns a mask the UI turns into a reusable tile.
--]]

local dither = {}

--- period x period mask, mask[y][x] = true where ink goes (1-based).
--- The dot is a disc of radius `radius_ratio * period` centered in the cell.
function dither.mask(period, radius_ratio)
    radius_ratio = radius_ratio or 0.375
    local r = radius_ratio * period
    local c = (period - 1) / 2
    local mask = {}
    for y = 1, period do
        mask[y] = {}
        for x = 1, period do
            local dx, dy = x - 1 - c, y - 1 - c
            mask[y][x] = dx * dx + dy * dy <= r * r
        end
    end
    return mask
end

--- Fraction of inked pixels in a mask.
function dither.coverage(mask)
    local ink, n = 0, 0
    for _, row in ipairs(mask) do
        for _, v in ipairs(row) do
            n = n + 1
            if v then ink = ink + 1 end
        end
    end
    return ink / n
end

return dither

--[[--
Geometry for the poster motifs, shared idea with web/cards.js so the e-ink
screens match the story cards: the pixel star, halftone dot sizes, triangle
scanlines (sunburst rays, clock bars) and month calendar grids.
Pure Lua, no KOReader modules: unit-tested in tests/test_shapes.lua.
--]]

local dates = require("wrapped/core/dates")

local max, min, cos, sin, pi = math.max, math.min, math.cos, math.sin, math.pi

local shapes = {}

-- A 4-point sparkle on a 9 x 9 grid (the owner's reel-cover stars).
shapes.STAR = { "....#....", "....#....", "...###...", "..#####..", "#########",
                "..#####..", "...###...", "....#....", "....#...." }

--- Filled cells of the star as { col, row } (0-based), and the grid size.
function shapes.star_cells()
    local cells = {}
    for r, row in ipairs(shapes.STAR) do
        for c = 1, #row do
            if row:sub(c, c) == "#" then cells[#cells + 1] = { c - 1, r - 1 } end
        end
    end
    return cells, #shapes.STAR
end

--- Halftone dot radius at relative position fx, fy (0..1) inside its box. Dots
--- grow toward `corner` ("tl", "tr", "bl", "br") and vanish before the far side.
function shapes.dot_radius(fx, fy, corner, gap)
    if corner == "tl" or corner == "bl" then fx = 1 - fx end
    if corner == "tl" or corner == "tr" then fy = 1 - fy end
    return gap * 0.46 * max(0, (fx + fy) / 2 * 1.4 - 0.4)
end

--- Horizontal extent xl, xr of triangle a, b, c (points { x, y }) on the line y,
--- or nil when the line misses it.
function shapes.triangle_span(a, b, c, y)
    local xl, xr
    local pts = { a, b, c }
    for i = 1, 3 do
        local p, q = pts[i], pts[i % 3 + 1]
        local y1, y2 = p[2], q[2]
        if y1 ~= y2 and y >= min(y1, y2) and y <= max(y1, y2) then
            local x = p[1] + (y - y1) * (q[1] - p[1]) / (y2 - y1)
            xl = xl and min(xl, x) or x
            xr = xr and max(xr, x) or x
        end
    end
    return xl, xr
end

--- A bar pointing out from (cx, cy) at `angle`, from radius r0 to r1, `width` wide:
--- returned as two triangles.
function shapes.radial_bar(cx, cy, angle, r0, r1, width)
    local dx, dy = cos(angle), sin(angle)
    local nx, ny = -dy * width / 2, dx * width / 2
    local p1 = { cx + dx * r0 + nx, cy + dy * r0 + ny }
    local p2 = { cx + dx * r0 - nx, cy + dy * r0 - ny }
    local p3 = { cx + dx * r1 - nx, cy + dy * r1 - ny }
    local p4 = { cx + dx * r1 + nx, cy + dy * r1 + ny }
    return { p1, p2, p3 }, { p1, p3, p4 }
end

--- Ray i of a sunburst with `rays` rays (each half a slice wide), as a triangle.
function shapes.ray(cx, cy, r, i, rays, turn)
    local a0 = i / rays * 2 * pi + (turn or 0)
    local a1 = a0 + pi / rays
    return { cx, cy }, { cx + r * cos(a0), cy + r * sin(a0) }, { cx + r * cos(a1), cy + r * sin(a1) }
end

--- Weekday of the 1st of a month (0 = Sunday) and the number of days in it.
function shapes.month_grid(year, month)
    return dates.weekday(dates.days_from_civil(year, month, 1)), dates.days_in_month(year, month)
end

return shapes

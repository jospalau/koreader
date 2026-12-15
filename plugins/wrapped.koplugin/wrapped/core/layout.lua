--[[--
Layout math for the screens, as pure functions returning rectangles and sizes.
Widgets only paint what these return, so the geometry is unit tested.

Sizes are in device pixels. `unit` = device pixels per mockup pixel
(Screen:getWidth() / 536, i.e. 2 on a Paperwhite 4), so mockup numbers from
SCREENS.md scale to any screen.
--]]

local dates = require("wrapped/core/dates")

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max

local layout = {}

-- Cover wall (SCREENS.md section 8) -------------------------------------------------

--- Gap between covers, in mockup px: shrinks as the library grows.
function layout.wall_gap(n)
    if n <= 24 then return 10 end
    if n <= 60 then return 5 end
    if n <= 200 then return 3 end
    return 2
end

--- Every one of `n` covers on one screen inside `area` = {x, y, w, h}.
--- Tries every column count, keeps the one giving the widest 2:3 cell, centers the grid.
--- Returns { cols, rows, w, h, gap, cells = { {x, y, w, h}, ... } } (row-major,
--- last row left-aligned like the mockup).
function layout.cover_wall(n, area, unit)
    unit = unit or 1
    local result = { cols = 0, rows = 0, w = 0, h = 0, gap = 0, cells = {} }
    if n <= 0 then return result end
    local g = max(1, floor(layout.wall_gap(n) * unit + 0.5))
    local max_w = 120 * unit
    local best_c, best_w = 1, -1
    for c = 1, n do
        local r = ceil(n / c)
        local w = min((area.w - (c - 1) * g) / c, ((area.h - (r - 1) * g) / r) * 2 / 3, max_w)
        -- Ties happen when the 120 px cap binds: then prefer more columns (fewer rows).
        if w > best_w + 1e-9 or (math.abs(w - best_w) <= 1e-9 and c > best_c) then best_c, best_w = c, w end
    end
    local c, r = best_c, ceil(n / best_c)
    local w = max(1, floor(best_w))
    local h = floor(w * 1.5)
    local x0 = area.x + floor((area.w - (c * w + (c - 1) * g)) / 2)
    local y0 = area.y + floor((area.h - (r * h + (r - 1) * g)) / 2)
    for i = 0, n - 1 do
        local col, row = i % c, floor(i / c)
        result.cells[i + 1] = { x = x0 + col * (w + g), y = y0 + row * (h + g), w = w, h = h }
    end
    result.cols, result.rows, result.w, result.h, result.gap = c, r, w, h, g
    return result
end

-- Bars ------------------------------------------------------------------------------

--- Bar heights proportional to values; the largest is exactly `max_h`, any
--- non-zero value gets at least `min_h` so it stays visible. Returns heights and
--- the index of the largest value (first on ties; nil if all zero).
function layout.bar_heights(values, max_h, min_h)
    min_h = min_h or 1
    local top, top_i = 0, nil
    for i, v in ipairs(values) do
        if v > top then top, top_i = v, i end
    end
    local out = {}
    for i, v in ipairs(values) do
        if top == 0 or v <= 0 then
            out[i] = 0
        else
            out[i] = max(min_h, floor(v / top * max_h + 0.5))
        end
    end
    return out, top_i
end

-- Heatmap (SCREENS.md section 4) ----------------------------------------------------

--- Week grid for a year: columns are weeks starting on Sunday, rows are weekdays,
--- and Jan 1 sits in row = its weekday. Returns { cols, cells = { [date] = {col, row} },
--- month_cols = { [1..12] = column of the 1st } }. Usually 53 columns; 54 when a leap
--- year starts on Saturday.
function layout.heatmap_grid(year)
    local first = dates.days_from_civil(year, 1, 1)
    local offset = dates.weekday(first)
    local n = dates.days_in_year(year)
    local cells, month_cols = {}, {}
    for i = 0, n - 1 do
        local slot = offset + i
        local date = dates.from_day(first + i)
        cells[date] = { col = floor(slot / 7), row = slot % 7 }
        if date:sub(9, 10) == "01" then month_cols[tonumber(date:sub(6, 7))] = floor(slot / 7) end
    end
    return { cols = ceil((offset + n) / 7), cells = cells, month_cols = month_cols }
end

--- Square cell size and gap so `cols` columns fill `width`.
--- The gap keeps the mockup's 7 : 1.5 cell-to-gap ratio.
function layout.heatmap_cell(width, cols)
    local pitch = width / cols                       -- cell + gap
    local gap = max(1, floor(pitch * 1.5 / 8.5 + 0.5))
    local cell = max(1, floor((width + gap) / cols) - gap)
    return cell, gap
end

--- Darkness level per read day: 1..4 by quartile of reading time among read days
--- (4 = the most). Days not in the list are level 0. Equal times share a level.
function layout.heat_levels(read_days)
    local n = #read_days
    local sorted = {}
    for i, d in ipairs(read_days) do sorted[i] = d.seconds end
    table.sort(sorted)
    local levels = {}
    for _, d in ipairs(read_days) do
        -- count of days with time <= this one (binary search for the upper bound)
        local lo, hi = 1, n + 1
        while lo < hi do
            local mid = floor((lo + hi) / 2)
            if sorted[mid] <= d.seconds then lo = mid + 1 else hi = mid end
        end
        levels[d.date] = ceil((lo - 1) * 4 / n)
    end
    return levels
end

--- Crop-to-fill: scale an iw x ih image so it covers a cw x ch cell, centered.
--- Returns {w, h} = scaled image size and {x, y} = where the cell starts inside it.
--- Real covers are close to 2:3, so the crop only trims a sliver; odd shapes stay readable.
function layout.cover_fit(iw, ih, cw, ch)
    local s = math.max(cw / iw, ch / ih)
    local w = math.max(cw, math.floor(iw * s + 0.5))
    local h = math.max(ch, math.floor(ih * s + 0.5))
    return { w = w, h = h, x = math.floor((w - cw) / 2), y = math.floor((h - ch) / 2) }
end

--- Largest size with the image's aspect ratio that fits inside bw x bh: w, h.
function layout.contain(iw, ih, bw, bh)
    local s = math.min(bw / iw, bh / ih)
    return math.max(1, math.floor(iw * s + 0.5)), math.max(1, math.floor(ih * s + 0.5))
end

return layout

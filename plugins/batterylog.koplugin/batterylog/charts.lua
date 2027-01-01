local Draw = require("batterylog/draw")
local Cells = require("batterylog/cells")
local PAD, each, tapCell = Cells.PAD, Cells.each, Cells.tapCell
local px, mm = Draw.px, Draw.mm
local Text = require("batterylog/text")
local _ = require("batterylog/gettext")
local Block = {}

--- A bar across: label, optional tag, note, parts ({ { share (0 to 1), style } }, end to end), tap
function Block.bar(b)
    return {
        tap = b.tap,
        height = function() return math.max(b.tap and mm(9) or 0, px(62)) end,
        paint = function(bb, x, y, w, h, page)
            local left, right = x + px(PAD), x + w - px(PAD)
            local top = y + math.floor((h - px(62)) / 2)
            if b.tap then
                Draw.icon(bb, right - px(5), y + math.floor(h / 2), "caret-right", 18)
                right = right - px(24)
            end
            local inner = right - left
            local note = Draw.text(bb, right, top + px(26), b.note,
                { base = true, face = "small", align = "right", max = math.floor(inner * 0.66) })
            local label_x = left
            if b.tag then
                local w = Draw.caption(bb, left + px(5), top + px(24), b.tag) + px(10)
                bb:paintBorder(left, top + px(9), w, px(20), px(1), Draw.ink)
                label_x = left + w + px(10)
            end
            Draw.text(bb, label_x, top + px(26), b.label, { base = true, max = right - label_x - note.w - px(8) })
            local bar_y, bar_h = top + px(36), px(12)
            local from = left
            for __, part in ipairs(b.parts or {}) do
                local bar_w = math.min(math.floor(inner * part[1]), right - from)
                if part[1] > 0 then
                    bar_w = math.max(bar_w, px(3))
                    page:fill(bb, from, bar_y, bar_w, bar_h, part[2])
                    from = from + bar_w
                end
            end
            bb:paintRect(from, bar_y + bar_h - px(1), right - from, px(1), Draw.rule)
            Draw.across(bb, x, y + h - px(1), w)
        end,
    }
end

--- Standing bars. items: { { label, short (used by all if a label doesn't fit;
-- without it every other label is left out), value (above), sub (below the label), parts
-- (as for a bar, from the bottom up), current (label underlined), empty (nothing
-- to show: a dashed line), tap, opens (the tap opens a page: a chevron by the
-- label), sub_style (a sample of that fill before sub, to say what it's about)
-- } }; min: height
function Block.columns(items, min)
    local block = { stretch = true, tap = tapCell(items, px(PAD)) }
    function block.height() return px(min or 190) end
    function block.paint(bb, x, y, w, h, page)
        local subs = false
        for __, c in ipairs(items) do subs = subs or c.sub end
        local bottom = y + h - px(subs and 53 or 34)
        local room = bottom - y - px(34)
        x, w = x + px(PAD), w - 2 * px(PAD)
        local tight = false
        each(items, w, function(c, _left, cell_w)
            tight = tight or Draw.caption(nil, 0, 0, c.label) + (c.opens and px(20) or 0) > cell_w - px(3)
        end)
        local samples, size = true, px(11)
        each(items, w, function(c, _left, cell_w)
            local room = cell_w - px(6)
            samples = samples and (not c.sub or Draw.measure(c.sub, { face = "small" }).w + size + px(5) <= room)
        end)
        each(items, w, function(c, left, cell_w, i)
            local label = tight and (c.short or (#items - i) % 2 == 1 and "") or c.label
            local bar_w = math.min(px(60), math.floor(cell_w * 0.72))
            local middle = x + left + math.floor(cell_w / 2)
            local bar_x = middle - math.floor(bar_w / 2)
            local top = bottom
            if c.empty then
                for at = bar_x, bar_x + bar_w - px(4), px(9) do bb:paintRect(at, bottom - px(1), px(5), px(1), Draw.off) end
            else
                for __, part in ipairs(c.parts or {}) do
                    local part_h = math.floor(room * part[1])
                    if part_h > 0 then
                        page:fill(bb, bar_x, top - part_h, bar_w, part_h, part[2])
                        top = top - part_h
                    end
                end
                bb:paintRect(bar_x, bottom - px(1), bar_w, px(1), Draw.ink)
            end
            if c.value then
                Draw.text(bb, middle, top - px(8), c.value, { base = true, face = "small", align = "center", max = cell_w })
            end
            local shift = c.opens and px(10) or 0
            if c.narrow and Draw.caption(nil, 0, 0, label) > cell_w - 2 * shift then label = c.narrow end
            local label_w = Draw.caption(bb, middle - shift, bottom + px(19), label,
                { align = "center", max = tight and not c.short and 2 * cell_w or cell_w - 2 * shift })
            if c.opens then
                Draw.icon(bb, middle - shift + math.floor(label_w / 2) + px(9), bottom + px(15), "caret-right", 18)
            end
            if c.current and label_w > 0 then bb:paintRect(middle - math.floor(label_w / 2), bottom + px(22), label_w, px(1.5), Draw.ink) end
            if c.sub then
                local sample = c.sub_style and samples
                local at = middle + (sample and math.floor((size + px(5)) / 2) or 0)
                local sub_w = Draw.text(bb, at, bottom + px(41), c.sub, { base = true, face = "small", align = "center", max = cell_w - px(2) }).w
                if sample then page:fill(bb, at - math.floor(sub_w / 2) - px(5) - size, bottom + px(41) - size, size, size, c.sub_style) end
            end
        end)
    end
    return block
end

--- Samples of the fills, each with its name. items: { { style, label } }; last:
-- nothing below that needs a line
function Block.legend(items, last)
    local function flow(w, fn)
        local x, y, line_h = 0, 0, px(24)
        for __, item in ipairs(items) do
            local item_w = (item.style and px(26) or 0) + Draw.measure(item.label, { face = "small" }).w
            if x > 0 and x + item_w > w - 2 * px(PAD) then x, y = 0, y + line_h end
            if fn then fn(item, x, y) end
            x = x + item_w + px(12)
        end
        return y + line_h
    end
    return {
        height = function(w) return (#items > 0 or last) and flow(w) + px(14) or 0 end,
        paint = function(bb, x, y, w, h, page)
            if h == 0 then return end
            flow(w, function(item, ix, iy)
                ix, iy = x + px(PAD) + ix, y + px(5) + iy
                if item.style then page:fill(bb, ix, iy + px(5), px(18), px(14), item.style) end
                Draw.text(bb, ix + (item.style and px(26) or 0), iy + px(17), item.label, { base = true, face = "small" })
            end)
            if not last then Draw.across(bb, x, y + h - px(1), w) end
        end,
    }
end

------------------------------------------------------------ the level chart

-- Whole-day marks for periods of days, clock times for shorter ones.
local function timeMarks(from, to)
    local marks, span = {}, to - from
    if span <= 2 * 86400 then
        local every = 1 -- on the hour, at most five of them
        for __, hours in ipairs({ 1, 2, 3, 6, 12 }) do
            every = hours
            if span / 3600 <= hours * 4.5 then break end
        end
        local d = os.date("*t", from)
        for hour = 0, 72, every do
            local ts = os.time{ year = d.year, month = d.month, day = d.day, hour = hour }
            if ts >= from and ts <= to then
                local text = Text.time(ts)
                if #marks == 0 or os.date("%H", ts) == "00" then text = os.date("%a ", ts) .. text end
                marks[#marks + 1] = { ts = ts, text = text }
            end
        end
    else
        local every = math.ceil(span / 86400 / 6)
        for i = 0, 6 do
            local ts = Text.dayStart(from, i * every)
            if ts >= from and ts <= to - span / 12 then
                marks[#marks + 1] = { ts = ts, text = os.date(span <= 8 * 86400 and "%a %d" or "%d %b", ts), align = "left" }
            end
        end
    end
    return marks
end

--- Battery level over time with a band below for how the time was spent.
-- c: timeline (Analysis.timeline), from, to, min (height), strip (show the band; without
-- it only charges are marked there), selected (a time to
-- mark, with a line and a ring), now (a dot at the end of the line), marks (moments on the line, oldest first: { ts, level, text, above:
-- over the chart, or else by the line, beside: start to the right of it }; a
-- text that has no room is left out), tap(page), or on_tap(time, page)
function Block.level(c)
    local block = { stretch = true, tap = c.tap }
    local function edges(x, w)
        local left = x + px(PAD) + Draw.caption(nil, 0, 0, "100%") + px(7)
        return left, x + w - px(PAD) - left
    end
    function block.height() return px(c.min or 230) end
    function block.paint(bb, x, y, w, h, page)
        local left, plot_w = edges(x, w)
        local marks = c.marks or {}
        local top, bottom = y + px(#marks > 0 and 30 or 18), y + h - px(66)
        local span = math.max(1, c.to - c.from)
        local function tx(ts) return left + math.floor((math.max(c.from, math.min(c.to, ts)) - c.from) * plot_w / span) end
        local function ly(level) return bottom - math.floor(level * (bottom - top) / 100) end
        for level = 0, 100, bottom - top > px(120) and 25 or 50 do
            if level > 0 then Draw.dots(bb, left, ly(level), plot_w)
            else bb:paintRect(left, bottom, plot_w, px(1), Draw.ink) end
            Draw.caption(bb, left - px(7), ly(level) + px(4), level .. "%", { align = "right" })
        end
        local free = x -- where the next label can begin
        for __, m in ipairs(timeMarks(c.from, c.to)) do
            bb:paintRect(math.min(tx(m.ts), left + plot_w - 1), bottom, px(1), px(5), Draw.ink)
            local label_w, at = Draw.caption(nil, 0, 0, m.text), tx(m.ts)
            if m.align ~= "left" then
                at = math.max(left, math.min(at - math.floor(label_w / 2), left + plot_w - label_w))
            end
            if at >= free then
                Draw.caption(bb, at, bottom + px(Draw.large and 22 or 19), m.text)
                free = at + label_w + px(10)
            end
        end
        -- the band: what the device was doing, or over many days just the charges
        local band_y, band_h = bottom + px(30), px(c.strip and 26 or 14)
        do
            local i, free = 1, left
            while c.timeline[i] do
                local first = c.timeline[i]
                local finish = first.end_ts
                while c.timeline[i + 1] and c.timeline[i + 1].state == first.state do
                    i = i + 1
                    finish = c.timeline[i].end_ts
                end
                local x0 = tx(first.start_ts)
                if c.strip then
                    page:fill(bb, x0, band_y, math.max(1, tx(finish) - x0), band_h, first.state)
                elseif first.state == "charging" then
                    local mark_w = math.max(px(10), tx(finish) - x0)
                    x0 = math.min(x0, left + plot_w - mark_w)
                    if x0 >= free then
                        page:fill(bb, x0, band_y, mark_w, band_h, "charging")
                        free = x0 + mark_w + px(2)
                    end
                end
                i = i + 1
            end
        end
        -- the line itself; nothing is drawn across time that isn't known
        local thick, line, end_x, end_y = px(2.5), {}, nil, nil
        local selected_y
        for __, r in ipairs(c.timeline) do
            if r.state ~= "off" and r.state ~= "unknown" and r.end_ts > r.start_ts then
                local s, e = math.max(r.start_ts, c.from), math.min(r.end_ts, c.to)
                local slope = (r.batt_end - r.batt_start) / (r.end_ts - r.start_ts)
                local x0, x1 = tx(s), tx(e)
                local y0 = ly(r.batt_start + slope * (s - r.start_ts))
                local y1 = ly(r.batt_start + slope * (e - r.start_ts))
                end_x, end_y = x1, y1
                if c.selected and c.selected >= s and c.selected <= e then
                    selected_y = ly(r.batt_start + slope * (c.selected - r.start_ts))
                end
                line[#line + 1] = { x0, y0, x1, y1 }
                local steps = math.max(1, x1 - x0, math.abs(y1 - y0))
                for i = 0, steps, math.max(1, thick - 1) do
                    bb:paintRect(math.min(x0 + math.floor((x1 - x0) * i / steps), left + plot_w - thick),
                        y0 + math.floor((y1 - y0) * i / steps) - math.floor(thick / 2), thick, thick,
                        Draw.ink)
                end
            end
        end
        -- does the line run through this box?
        local function crossed(x0, y0, x1, y1)
            for __, s in ipairs(line) do
                local a, ya, b, yb = s[1], s[2], s[3], s[4]
                if a <= x1 and b >= x0 then
                    local slope = b > a and (yb - ya) / (b - a) or 0
                    local from, to = ya + slope * (math.max(a, x0) - a), yb - slope * (b - math.min(b, x1))
                    if math.min(from, to) <= y1 and math.max(from, to) >= y0 then return true end
                end
            end
        end
        local taken = {}
        for i = #marks, 1, -1 do -- the newest first: older ones make room
            local m = marks[i]
            local mx, my = tx(m.ts), ly(m.level)
            local label_w, up, down = Draw.caption(nil, 0, 0, m.text), px(Draw.large and 16 or 13), px(3)
            local middle = mx - math.floor(label_w / 2)
            local places = m.above and { { m.beside and mx or middle, top - px(9) } }
                or m.beside and { { mx + px(10), my + px(5) }, { mx, my + px(20) } }
                or { { middle, my + px(20) } }
            for __, p in ipairs(places) do
                local x0, base = math.max(left, math.min(p[1], left + plot_w - label_w)), p[2]
                local x1, fits = x0 + label_w, x0 + label_w <= left + plot_w and base + down < bottom
                for __, t in ipairs(taken) do
                    if x0 < t[3] + px(8) and x1 > t[1] - px(8) and base - up < t[4] and base + down > t[2] then fits = false end
                end
                if fits and (m.above or not crossed(x0, base - up, x1, base + down)) then
                    Draw.caption(bb, x0, base, m.text)
                    taken[#taken + 1] = { x0, base - up, x1, base + down }
                    break
                end
            end
            bb:paintCircle(math.min(math.max(mx, left + px(1)), left + plot_w - px(3)), my, px(3.5), Draw.ink)
        end
        if c.now and end_x then
            local r = px(5)
            bb:paintCircle(math.min(end_x, x + w - r - 1), end_y, r, Draw.ink)
        end
        if c.selected then
            local last = c.timeline[#c.timeline]
            if not selected_y and last and c.selected >= last.end_ts then selected_y = end_y end
            local sx, ring = tx(c.selected), px(6)
            bb:paintRect(sx, top, px(1.5), bottom - top, Draw.ink)
            if selected_y then
                bb:paintCircle(sx, selected_y, ring, Draw.ink)
                bb:paintCircle(sx, selected_y, ring - px(2.5), Draw.paper)
            end
        end
    end
    if c.on_tap then
        function block.tap(page, tap_x, _y, w)
            local left, plot_w = edges(0, w)
            local share = math.max(0, math.min(1, (tap_x - left) / plot_w))
            c.on_tap(c.from + share * (c.to - c.from), page)
        end
    end
    return block
end

--- A line through a value per period, broken where one is missing.
-- points: { rate, value (text above the point), label or finish (a date) }
-- c: step (between grid lines), ticks (at least this many), format (of the axis),
-- selected (the point to mark), on_tap(index, page)
function Block.trend(points, c)
    c = c or {}
    local low, high, any = 0, 0, false
    for _, p in ipairs(points) do
        if p.rate then
            low, high, any = math.min(low, p.rate), math.max(high, p.rate), true
        end
    end
    local step = c.step
    if not step then
        step = any and math.max(0.1, math.ceil((high - low) * 2) / 10) or 1
        if step >= 0.5 then step = math.ceil(step) end
    end
    local bottom = math.floor(low / step)
    local ticks = math.max(c.ticks or 5, math.ceil(high / step) - bottom)
    local format = c.format or (step < 1 and "%.1f%%" or "%.0f%%")
    local ringed = c.selected or #points
    local graph = { stretch = true, height = function() return px(190) end }
    local function axis(i) return string.format(format, (bottom + i) * step) end
    -- where the first point is, clear of the axis labels, and how far it is to the last
    local function span(w)
        local label_w = math.max(Draw.caption(nil, 0, 0, axis(0)), Draw.caption(nil, 0, 0, axis(ticks)))
        local left = math.max(px(60), px(PAD) + label_w + px(9))
        return left, w - left - px(42)
    end
    if c.on_tap then
        function graph.tap(page, x, _y, w)
            local left, plot_w = span(w)
            local index = 1 + math.floor((x - left) * (#points - 1) / plot_w + 0.5)
            c.on_tap(math.max(1, math.min(#points, index)), page)
        end
    end
    function graph.paint(bb, x, y, w, h)
        local left, plot_w = span(w)
        local x0, y0 = x + left, y + h - px(44)
        local dx, dy = plot_w / (#points - 1), (h - px(84)) / ticks
        for i = 0, ticks do
            local yy = y0 - math.floor(i * dy)
            Draw.dots(bb, x0, yy, plot_w + px(20))
            Draw.caption(bb, x0 - px(9), yy + px(4), axis(i), { align = "right" })
        end
        local lx, ly
        for i, p in ipairs(points) do
            local xx = x0 + math.floor((i - 1) * dx)
            if i == c.selected then bb:paintRect(xx - px(15), y0 + px(30), px(30), px(2), Draw.ink) end
            Draw.caption(bb, xx, y0 + px(24), p.label or Text.shortDate(p.finish), { align = "center", max = math.floor(dx) })
            if p.rate then
                local yy = y0 - math.floor(dy * (p.rate / step - bottom))
                if lx then
                    local steps = math.max(xx - lx, math.abs(yy - ly))
                    for j = 1, steps - 1 do
                        bb:paintRect(lx + math.floor((xx - lx) * j / steps), ly + math.floor((yy - ly) * j / steps),
                            px(2), px(2), Draw.ink)
                    end
                end
                bb:paintCircle(xx, yy, px(5), Draw.ink)
                if i == ringed then bb:paintCircle(xx, yy, px(3), Draw.paper) end
                if p.value then
                    Draw.text(bb, xx, yy - px(14), p.value,
                        { align = "center", base = true, face = "small", max = math.floor(dx) })
                end
                lx, ly = xx, yy
            else
                lx = nil -- leave a break for periods with insufficient observations
            end
        end
        if not any then
            local label = _("No data yet")
            local size = Draw.measure(label, { max = plot_w })
            local center = x0 + math.floor(plot_w / 2)
            local top = y0 - math.floor((ticks * dy + size.h) / 2)
            bb:paintRect(center - math.floor(size.w / 2) - px(5), top, size.w + px(10), size.h, Draw.paper)
            Draw.text(bb, center, top, label, { align = "center", max = plot_w })
        end
    end
    return graph
end

return Block

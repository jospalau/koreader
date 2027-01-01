local Draw = require("batterylog/draw")
local Cells = require("batterylog/cells")
local PAD, each, tapCell = Cells.PAD, Cells.each, Cells.tapCell
local px, mm = Draw.px, Draw.mm
local _ = require("batterylog/gettext")
local TextBoxWidget = require("ui/widget/textboxwidget")

-- A block has height(width) and paint(bb, x, y, w, h, page), and may have
-- tap(page, x, y, w, h) (within the block), stretch (takes the room left over),
-- keep (stay on the same page as the next one) and free().
local Block = {}

-- text, or short (if there is one) where text is wider than room; face is "small" if not given
local function fitting(text, short, room, face)
    if not short then return text end
    local w = face == "caption" and Draw.caption(nil, 0, 0, text) or Draw.measure(text, { face = face or "small" }).w
    return w > room and short or text
end

-- text that wraps, with the weight that goes with its face
local function wrapped(text, face, width)
    return TextBoxWidget:new{ text = text, face = Draw.face[face], bold = Draw.bold[face], width = width }
end

--- What there is to say, largest first: each { text, face }, and each wraps. A
-- line is a space if there is nothing to say but it should keep its room. last:
-- nothing below that needs a line
function Block.statement(lines, last)
    local boxes = {}
    local block = {}
    function block.free()
        for __, box in ipairs(boxes) do box:free() end
        boxes = {}
    end
    function block.height(w)
        block.free()
        local h = px(20)
        for i, line in ipairs(lines) do
            boxes[i] = wrapped(line[1], line[2] or "small", w - 2 * px(PAD))
            h = h + boxes[i]:getSize().h
        end
        return h
    end
    function block.paint(bb, x, y, w, h)
        local at = y + px(9)
        for __, box in ipairs(boxes) do
            box:paintTo(bb, x + px(PAD), at)
            at = at + box:getSize().h
        end
        if not last then Draw.across(bb, x, y + h - px(1), w) end
    end
    return block
end

--- Text that wraps. opts: face, rule (a line below)
function Block.text(text, opts)
    opts = opts or {}
    return Block.statement({ { text, opts.face or "normal" } }, not opts.rule)
end

--- A shaded band that names what follows, with a figure at the right. opts: tap,
-- short (for where the figure doesn't fit), list (a tap opens a list of choices,
-- so it has an arrow down, and is tall enough for a finger)
function Block.band(text, right, opts)
    opts = opts or {}
    local tap, short, list = opts.tap, opts.short, opts.list
    return {
        keep = true, tap = tap,
        height = function() return list and math.max(px(38), mm(7.5)) or px(30) end,
        paint = function(bb, x, y, w, h)
            bb:paintRect(x, y, w, h, Draw.band)
            Draw.across(bb, x, y, w)
            Draw.across(bb, x, y + h - px(1), w)
            local base = y + math.floor(h / 2) + px(4)
            local left, edge = x + px(PAD), x + w - px(PAD)
            if tap then
                Draw.icon(bb, edge - px(5), y + math.floor(h / 2), list and "caret-down" or "caret-right", 18)
                edge = edge - px(20)
            end
            local room = edge - left - px(12) - Draw.caption(nil, 0, 0, text)
            local right_w = right and Draw.caption(bb, edge, base, fitting(right, short, room, "caption"),
                { align = "right", max = math.floor((edge - left) * 0.68) }) or 0
            Draw.caption(bb, left, base, text, { max = edge - left - right_w - px(12) })
        end,
    }
end

--- Figures side by side. A cell: caption, note (at the right of the caption),
-- before (small, before the figure), figure, unit, detail (wraps), short ({
-- caption, unit, detail } for where the full ones don't fit), mark (a warning), level (0 to 100: a battery bar), tap. opts: size ("huge", "figure",
-- "compact"), last (nothing below that brings its own line)
function Block.cells(cells, opts)
    opts = opts or {}
    local size = opts.size or "figure"
    local figure_h = size == "huge" and 62 or size == "figure" and 42 or 33
    local details
    local block = { tap = tapCell(cells, 0) }
    local function free()
        for __, d in pairs(details or {}) do d:free() end
        details = nil
    end
    block.free = free
    function block.height(w)
        free()
        details = {}
        local most = 0
        each(cells, w, function(c, _left, cell_w, i)
            if c.detail then
                local room = cell_w - 2 * px(PAD)
                details[i] = wrapped(fitting(c.detail, c.short and c.short.detail, room), "small", room)
                most = math.max(most, details[i]:getSize().h)
            end
            if c.level then most = math.max(most, px(17)) end
        end)
        return px(34 + figure_h) + most + px(12)
    end
    function block.paint(bb, x, y, w, h)
        each(cells, w, function(c, left, cell_w, i)
            left = x + left
            local inner, edge = left + px(PAD), left + cell_w - px(PAD)
            local base = y + px(23)
            if i > 1 then Draw.down(bb, left, y, h) end
            local note = c.note
            if note and c.short and c.short.note then
                note = fitting(note, c.short.note, edge - inner - Draw.caption(nil, 0, 0, c.caption) - px(8), "caption")
            end
            local note_w = note and Draw.caption(bb, edge, base, note, { align = "right" }) + px(8) or 0
            if c.tap and not c.note then
                Draw.icon(bb, edge - px(4), base - px(4), "caret-right", 18)
                note_w = px(18)
            end
            local at = inner
            if c.mark then
                Draw.warning(bb, at, base - px(12), px(15))
                at = at + px(21)
            end
            local short = c.short or {}
            local room = edge - at - note_w
            Draw.caption(bb, at, base, fitting(c.caption, short.caption, room, "caption"), { max = room })
            base, at = y + px(27 + figure_h), inner
            if c.before then at = at + Draw.text(bb, at, base, c.before, { base = true }).w + px(5) end
            at = at + Draw.text(bb, at, base, c.figure, { base = true, face = size, max = edge - at }).w
            if c.unit then
                room = edge - at - px(7)
                Draw.text(bb, at + px(7), base, fitting(c.unit, short.unit, room), { base = true, face = "small", max = room })
            end
            local below = y + px(34 + figure_h)
            if c.level then
                local bar_w = edge - inner
                bb:paintBorder(inner, below + px(3), bar_w, px(10), px(1), Draw.ink)
                bb:paintRect(inner, below + px(3), math.floor(bar_w * c.level / 100), px(10), Draw.ink)
            elseif details and details[i] then details[i]:paintTo(bb, inner, below) end
        end)
        if not opts.last then Draw.across(bb, x, y + h - px(1), w) end
    end
    return block
end

--- One line of a list: text, sub (smaller, below), right (a caption), value
-- (plain text) or figure and unit, mark (a warning), tap, button (what a tap
-- does at once, in a box; without it a tap opens something, and a chevron says so),
-- switch (true or false: Off and On in joined boxes, and a tap changes it)
-- fill(r), if given, adds the texts when the row is first painted: for long lists.
function Block.row(r)
    return {
        tap = r.tap,
        height = function() return math.max(r.tap and mm(8.5) or 0, px(r.sub and (Draw.large and 74 or 60) or r.tap and 46 or 38)) end,
        paint = function(bb, x, y, w, h)
            if r.fill then
                r.fill(r)
                r.fill = nil
            end
            local left, right = x + px(PAD), x + w - px(PAD)
            local middle = y + math.floor(h / 2)
            local base = middle + px(r.sub and (Draw.large and -5 or -3) or 6)
            if r.switch ~= nil then
                local half, box_h = px(46), px(34)
                local box, top = right - 2 * half, middle - math.floor(box_h / 2)
                bb:paintBorder(box, top, 2 * half, box_h, px(1), Draw.ink)
                bb:paintRect(r.switch and box + half or box, top, half, box_h, Draw.ink)
                for i, word in ipairs({ _("Off"), _("On") }) do
                    Draw.text(bb, box + math.floor((i - 0.5) * half), middle + px(5), word,
                        { base = true, face = "small", align = "center", color = r.switch == (i == 2) and Draw.paper or nil })
                end
                right = box - px(12)
            elseif r.button then
                local box_w = Draw.measure(r.button, { face = "small" }).w + px(28)
                local box_h = math.min(h - px(12), px(40))
                bb:paintBorder(right - box_w, middle - math.floor(box_h / 2), box_w, box_h, px(1), Draw.ink)
                Draw.text(bb, right - math.floor(box_w / 2), middle + px(5), r.button, { base = true, face = "small", align = "center" })
                right = right - box_w - px(12)
            elseif r.tap then
                Draw.icon(bb, right - px(5), middle, "caret-right", 18)
                right = right - px(24)
            end
            local sub_right = right
            if r.right then
                -- beside both lines, or beside the first if there's no chevron to line up with
                local caption_w = Draw.caption(bb, right, r.sub and r.tap and middle + px(4) or base, r.right,
                    { align = "right", max = math.floor((right - left) * 0.62) })
                right = right - caption_w - px(12)
                if r.tap then sub_right = right end
            elseif r.figure then
                local unit_w = Draw.text(bb, right, middle + px(9), r.unit, { base = true, face = "small", align = "right" }).w
                right = right - unit_w - px(5)
                right = right - Draw.text(bb, right, middle + px(9), r.figure,
                    { base = true, face = "row", align = "right" }).w - px(12)
                sub_right = right
            elseif r.value then
                right = right - Draw.text(bb, right, base, r.value,
                    { base = true, face = "small", align = "right", max = math.floor((right - left) * 0.7) }).w - px(12)
            end
            if r.mark then
                Draw.warning(bb, left, base - px(14), px(17))
                left = left + px(25)
            end
            Draw.text(bb, left, base, r.text, { base = true, max = right - left })
            if r.sub then
                Draw.text(bb, x + px(PAD), base + px(Draw.large and 26 or 21), r.sub,
                    { base = true, face = "small", max = sub_right - x - px(PAD) })
            end
            Draw.across(bb, x, y + h - px(1), w)
        end,
    }
end

--- Choices in joined boxes, the one in force solid black: { { text, selected, tap } }.
-- One without a tap is not available. With a label (at the left) and join (more
-- of them below), they are an option. One with list opens a list, and has an
-- arrow down; short is its text where the full one doesn't fit. rule: a line below.
function Block.segments(cells, label, join, rule)
    local function area(w)
        local left = px(PAD) + (label and math.floor(w * (Draw.large and 0.25 or 0.2)) or 0)
        return left, w - left - px(PAD)
    end
    return {
        height = function() return math.max(px(54), mm(7.5) + px(16)) - (join and px(8) or 0) end,
        paint = function(bb, x, y, w, h)
            local left_edge, inner = area(w)
            if rule then Draw.across(bb, x, y + h - px(1), w) end
            y, h = y + px(8), h - px(join and 8 or 16)
            if label then
                Draw.text(bb, x + px(PAD), y + math.floor(h / 2) + px(6), label, { base = true, max = left_edge - px(PAD) - px(8) })
            end
            x, w = x + left_edge, inner
            bb:paintBorder(x, y, w, h, px(1), Draw.ink)
            each(cells, w, function(c, left, cell_w, i)
                if i > 1 then Draw.down(bb, x + left, y, h, Draw.ink) end
                if c.selected then bb:paintRect(x + left, y, cell_w, h, Draw.ink) end
                if c.list then
                    local room = cell_w - px(38)
                    Draw.text(bb, x + left + px(10), y + math.floor(h / 2) + px(5), fitting(c.text, c.short, room), { base = true, face = "small", max = room })
                    Draw.icon(bb, x + left + cell_w - px(14), y + math.floor(h / 2), "caret-down", 18)
                    return
                end
                local room = cell_w - px(10)
                Draw.text(bb, x + left + math.floor(cell_w / 2), y + math.floor(h / 2) + px(5), fitting(c.text, c.short, room),
                    { base = true, face = "small", align = "center", max = room,
                      color = c.selected and Draw.paper or not c.tap and Draw.off or nil })
            end)
        end,
        tap = function(page, tx, _y, w)
            local left_edge, inner = area(w)
            tapCell(cells, 0)(page, tx - left_edge, _y, inner)
        end,
    }
end

--- Steps back and forward, with where you are between them: text, prev, next,
-- list (what a tap on the text opens; an arrow beside it says so), open (it is open)
function Block.pager(p)
    return {
        height = function() return math.max(px(46), mm(8)) end,
        paint = function(bb, x, y, w, h)
            local cell, middle = px(56), y + math.floor(h / 2)
            Draw.icon(bb, x + math.floor(cell / 2), middle, p.prev and "caret-left" or "caret-left-off")
            Draw.icon(bb, x + w - math.floor(cell / 2), middle, p.next and "caret-right" or "caret-right-off")
            Draw.down(bb, x + cell, y, h)
            Draw.down(bb, x + w - cell, y, h)
            local center = x + math.floor(w / 2) - (p.list and px(11) or 0)
            local room = w - 2 * cell - px(p.list and 60 or 16)
            local text_w = Draw.text(bb, center, middle + px(6), fitting(p.text, p.short, room, "normal"),
                { base = true, align = "center", max = room }).w
            if p.list then Draw.icon(bb, center + math.ceil(text_w / 2) + px(15), middle, p.open and "caret-up" or "caret-down", 18) end
            Draw.across(bb, x, y, w)
            Draw.across(bb, x, y + h - px(1), w)
        end,
        tap = function(page, tx, _y, w)
            if tx < w / 3 then
                if p.prev then p.prev(page) end
            elseif tx > w * 2 / 3 then
                if p.next then p.next(page) end
            elseif p.list then p.list(page) end
        end,
    }
end

--- Rows of equal cells to choose from, such as the days of a month: { { text,
-- chosen (black), shaded, tap } }, and {} for an empty one. head: a word above
-- each column. It is always equally high, however many rows there are.
function Block.grid(rows, head)
    local head_h = head and px(30) or px(8)
    local function rowHeight(h) return math.floor((h - head_h - px(8)) / #rows) end
    return {
        height = function() return px(38) + 6 * math.max(px(40), mm(7.5)) end,
        paint = function(bb, x, y, w, h)
            local left_edge, inner, row_h = x + px(PAD), w - 2 * px(PAD), rowHeight(h)
            each(head or {}, inner, function(text, left, cell_w)
                Draw.text(bb, left_edge + left + math.floor(cell_w / 2), y + px(21), text, { base = true, face = "small", align = "center" })
            end)
            for i, row in ipairs(rows) do
                local top = y + head_h + (i - 1) * row_h
                each(row, inner, function(c, left, cell_w)
                    if not c.text then return end
                    if c.chosen or c.shaded then
                        bb:paintRect(left_edge + left, top, cell_w, row_h, c.chosen and Draw.ink or Draw.band)
                    end
                    Draw.text(bb, left_edge + left + math.floor(cell_w / 2), top + math.floor(row_h / 2) + px(6), c.text,
                        { base = true, align = "center", color = c.chosen and Draw.paper or not c.tap and Draw.off or nil })
                end)
            end
            Draw.across(bb, x, y + h - px(1), w)
        end,
        tap = function(page, tx, ty, w, h)
            local row = rows[math.floor((ty - head_h) / rowHeight(h)) + 1]
            if row then tapCell(row, px(PAD))(page, tx, ty, w) end
        end,
    }
end

return Block

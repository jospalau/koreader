-- Shared spacing and hit testing for rows of equal-width cells.
local PAD = 17 -- at the sides, before scaling

-- Calls fn(cell, left, width, i) for equal cells side by side; they meet exactly.
local function each(cells, w, fn)
    for i, c in ipairs(cells) do
        local left = math.floor((i - 1) * w / #cells)
        fn(c, left, math.floor(i * w / #cells) - left, i)
    end
end

local function tapCell(cells, inset)
    return function(page, tx, _y, w)
        each(cells, w - 2 * inset, function(c, left, cell_w)
            if c.tap and tx - inset >= left and tx - inset < left + cell_w then c.tap(page) end
        end)
    end
end


return { PAD = PAD, each = each, tapCell = tapCell }

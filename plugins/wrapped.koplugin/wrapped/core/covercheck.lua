--[[--
Is this picture a book's title page rather than its cover? Pure Lua, no KOReader.

Some ebooks have no cover image at all; the first picture in their text is a
scanned title page: black type on white, no color. Showing that as the "cover"
looks like an error, so such books get the typographic cover instead.

Only used for the weakest cover source (core/mobi.lua "first_text_image"); a cover
the book declares itself is always kept.

Thresholds come from the owner's real books, sampled on a 64 x 64 grid:
  scanned title page                      colored 0.000, near-white 0.46
  palest real cover (white, pale drawing) colored 0.069 (chroma > 12), white 0.69
  other real covers                       colored 0.18 .. 0.85
"Colored" means max(r,g,b) - min(r,g,b) > 16, well above JPEG noise on gray.
--]]

local covercheck = {}

covercheck.GRID = 64
covercheck.CHROMA = 16          -- a sample is "colored" above this channel spread
covercheck.MAX_COLORED = 0.01   -- a title page has (almost) no colored samples
covercheck.MIN_WHITE = 0.30     -- and a lot of paper
covercheck.WHITE = 225          -- every channel at least this is "paper"

--- sample(x, y) -> r, g, b (0..255) for 0 <= x < w, 0 <= y < h.
--- Returns is_title_page, colored_fraction, white_fraction.
function covercheck.title_page(sample, w, h)
    if not (w and h and w > 0 and h > 0) then return false, 0, 0 end
    local n, colored, white = 0, 0, 0
    local g = covercheck.GRID
    for i = 0, g - 1 do
        local x = math.floor((i + 0.5) * w / g)
        for j = 0, g - 1 do
            local y = math.floor((j + 0.5) * h / g)
            local r, gr, b = sample(x, y)
            local hi, lo = math.max(r, gr, b), math.min(r, gr, b)
            n = n + 1
            if hi - lo > covercheck.CHROMA then colored = colored + 1 end
            if lo >= covercheck.WHITE then white = white + 1 end
        end
    end
    local cf, wf = colored / n, white / n
    return cf < covercheck.MAX_COLORED and wf >= covercheck.MIN_WHITE, cf, wf
end

return covercheck

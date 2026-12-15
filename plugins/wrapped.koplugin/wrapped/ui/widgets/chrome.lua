--[[--
The frame shared by every screen (SCREENS.md "Footer component"): the label
row at the top, the page dots / handle / hint row at the bottom, and a
space-between vertical layout for the blocks in between.
All sizes are mockup px times ctx.u (device px per mockup px). Colours follow
the screen's poster mood (ui/poster.lua) when the screen set one in ctx.m.
--]]

local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")

local floor = math.floor

local chrome = {}

local function fg(ctx) return ctx.m and ctx.m.fg or draw.INK end
local function soft(ctx) return ctx.m and ctx.m.soft or draw.gray(0x55) end

local function label_face(ctx) return fonts.face("sans_bold", 13 * ctx.u) end

function chrome.header_height(ctx) return floor(13 * 1.25 * ctx.u) end
function chrome.footer_height(ctx) return floor(18 * ctx.u) end

--- Top row: uppercase label with wide tracking on the left, small soft text on the right.
function chrome.header(ctx, left, right)
    local face, u = label_face(ctx), ctx.u
    local tracking = floor(0.22 * 13 * u + 0.5)
    local baseline = draw.baseline(face, ctx.pad, chrome.header_height(ctx))
    -- On a poster the labels are knocked out of any dots or rays behind them.
    local function knockout(x, w)
        if ctx.m then draw.rect(ctx.bb, x - floor(6 * u), ctx.pad - floor(4 * u), w + floor(12 * u), chrome.header_height(ctx) + floor(8 * u), ctx.m.bg) end
    end
    left = left:upper()
    knockout(ctx.pad, draw.width(face, left, tracking))
    draw.text(ctx.bb, face, left, ctx.pad, baseline, fg(ctx), tracking)
    if right then
        right = right:upper()
        local small = fonts.face("sans_bold", 11 * u)
        local st = floor(0.2 * 11 * u + 0.5)
        local w = draw.width(small, right, st)
        knockout(ctx.W - ctx.pad - w, w)
        draw.text(ctx.bb, small, right, ctx.W - ctx.pad - w, baseline, soft(ctx), st)
    end
end

--- Bottom row: 9 page dots, the Instagram handle, and the hint at the right.
function chrome.footer(ctx, hint, show_handle)
    local bb, u = ctx.bb, ctx.u
    local h = chrome.footer_height(ctx)
    local top = ctx.H - ctx.pad - h
    local cy = top + floor(h / 2)

    local d, gap = floor(11 * u), floor(8 * u)
    local r = floor(d / 2)
    for i = 1, ctx.total do
        local cx = ctx.pad + r + (i - 1) * (d + gap)
        if i == ctx.index then
            draw.circle(bb, cx, cy, r, fg(ctx))
        else
            draw.circle(bb, cx, cy, r, fg(ctx), floor(2 * u))
        end
    end
    local dots_right = ctx.pad + ctx.total * d + (ctx.total - 1) * gap

    local hint_face = fonts.face("sans_bold", 15 * u)
    local hint_w = draw.width(hint_face, hint)
    local hint_x = ctx.W - ctx.pad - hint_w
    draw.text(bb, hint_face, hint, hint_x, draw.baseline(hint_face, top, h), fg(ctx))

    if show_handle ~= false and ctx.branding and ctx.branding.instagram ~= "" then
        local handle = "@" .. ctx.branding.instagram
        local face = fonts.face("sans_bold", 13 * u)
        local w = draw.width(face, handle)
        local x = floor((dots_right + hint_x - w) / 2)
        draw.text(bb, face, handle, x, draw.baseline(face, top, h), fg(ctx))
    end
end

--- CSS "justify-content: space-between" for [header, blocks..., footer]:
--- returns the top y of each block given their heights.
function chrome.stack(ctx, heights)
    local header_h, footer_h = chrome.header_height(ctx), chrome.footer_height(ctx)
    local used = header_h + footer_h
    for _, h in ipairs(heights) do used = used + h end
    local gap = (ctx.H - 2 * ctx.pad - used) / (#heights + 1)
    local tops, y = {}, ctx.pad + header_h + gap
    for i, h in ipairs(heights) do
        tops[i] = floor(y)
        y = y + h + gap
    end
    return tops
end

return chrome

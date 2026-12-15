--[[--
Greedy word wrapping with an injected width function, so it is testable
without fonts. On the device `measure` is RenderText-based (ui/draw.lua).
--]]

local textwrap = {}

-- The last UTF-8 character of a string (so trimming never splits one).
local UTF8_LAST = "[%z\1-\127\194-\244][\128-\191]*$"

--- Splits `text` into lines no wider than `max_width` (a single word wider
--- than the limit gets its own line). At most `max_lines` lines; the last kept
--- line ends in an ellipsis if text was dropped.
function textwrap.wrap(text, max_width, measure, max_lines)
    local lines, current = {}, nil
    for word in text:gmatch("%S+") do
        local candidate = current and (current .. " " .. word) or word
        if current and measure(candidate) > max_width then
            lines[#lines + 1] = current
            current = word
        else
            current = candidate
        end
    end
    if current then lines[#lines + 1] = current end
    if max_lines and #lines > max_lines then
        -- Fill the last line with as many characters as fit ("The Brothers Kar…", not "The…"):
        -- drop whole words while the overflow is beyond the last word, then single characters.
        local last = table.concat(lines, " ", max_lines)
        local function fits(s) return measure(s .. "…") <= max_width end
        while last:find("%s") and not fits((last:gsub("%s+[^%s]+$", ""))) do
            last = last:gsub("%s+[^%s]+$", "")
        end
        while #last > 1 and not fits(last) do
            last = last:gsub(UTF8_LAST, "")
        end
        last = last:gsub("[%s,.:;-]+$", "")
        lines[max_lines] = last .. "…"
        for i = #lines, max_lines + 1, -1 do lines[i] = nil end
    end
    return lines
end

return textwrap

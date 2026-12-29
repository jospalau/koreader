local CreDocument = require("document/credocument")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local ffi = require("ffi")
local logger = require("logger")
local Screen = Device.screen

-- Do not stretch pages with more free space than this (chapter endings, etc.).
local MAX_FREE_LINES = 4
-- Maximum extra space added to a single gap, as a fraction of the line height.
local MAX_GAP_RATIO = 0.5

-- Allow small differences between PaperBG's decoded image and the background
-- as rendered by crengine. This is a per-channel RGB tolerance.
local BG_PIXEL_TOLERANCE = 10

-- Use libc's memcmp when available. Unlike ffi.string(), this compares rows
-- without allocating/copying a Lua string for every row checked.
local memcmp
pcall(ffi.cdef, "int memcmp(const void *s1, const void *s2, size_t n);")
pcall(function() memcmp = ffi.C.memcmp end)

local function sameBytes(a, b, count)
    if memcmp then return memcmp(a, b, count) == 0 end
    for i = 0, count - 1 do
        if a[i] ~= b[i] then return false end
    end
    return true
end

-- Compare one pixel with the expected paper color.
-- For RGB32, the fourth byte is ignored because alpha differences do not
-- necessarily represent visible differences in the rendered page.
local function samePaperPixel(a, b, bpp)
    local delta = a[0] - b[0]
    if delta < -BG_PIXEL_TOLERANCE or delta > BG_PIXEL_TOLERANCE then
        return false
    end

    if bpp == 1 then
        return true
    end

    delta = a[1] - b[1]
    if delta < -BG_PIXEL_TOLERANCE or delta > BG_PIXEL_TOLERANCE then
        return false
    end

    delta = a[2] - b[2]
    if delta < -BG_PIXEL_TOLERANCE or delta > BG_PIXEL_TOLERANCE then
        return false
    end

    return true
end

-- Return true when a complete row matches the expected paper.
local function samePaperRow(row, paper, width, bpp, row_len)
    if sameBytes(row, paper, row_len) then
        return true
    end

    for x = 0, width - 1 do
        local offset = x * bpp
        if not samePaperPixel(row + offset, paper + offset, bpp) then
            return false
        end
    end

    return true
end

-- PaperBG's prepared PNG is screen-sized. Keep one decoded copy so page turns
-- do not decode the same image repeatedly. It is converted to the page buffer's
-- pixel format, just like PaperDots' Ink module does.
local bg_cache
local bg_cache_key

local function releaseBackground()
    if bg_cache and bg_cache.buffer then
        pcall(bg_cache.buffer.free, bg_cache.buffer)
    end
    bg_cache, bg_cache_key = nil, nil
end

local function getBackground(doc, page_buffer, bpp)
    local path = doc._paperbg_bg_path
    if type(path) ~= "string" or path == "" then
        releaseBackground()
        return nil
    end

    if bpp ~= 1 and bpp ~= 4 then return false end

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    if not screen_w or not screen_h or screen_w <= 0 or screen_h <= 0 then
        return false
    end

    -- Match Ink.attach(): crengine may invert image pixels in night mode.
    local invert = Screen.night_mode and doc._nightmode_images == true
    local key = table.concat({
        path,
        screen_w,
        screen_h,
        tostring(page_buffer:getType()),
        invert and "1" or "0",
    }, "|")

    if bg_cache_key == key then
        if bg_cache and bg_cache.failed then return false end
        return bg_cache
    end

    releaseBackground()
    bg_cache_key = key

    local ok_module, RenderImage = pcall(require, "ui/renderimage")
    if not ok_module then
        bg_cache = { failed = true }
        logger.warn("vertical-justify: RenderImage is unavailable; adjustment skipped")
        return false
    end

    local ok_image, image = pcall(
        RenderImage.renderImageFile,
        RenderImage,
        path,
        false,
        screen_w,
        screen_h
    )
    if not ok_image or not image then
        bg_cache = { failed = true }
        logger.warn("vertical-justify: could not decode PaperBG image; adjustment skipped")
        return false
    end

    local output
    local ok_build, build_error = pcall(function()
        if image:getWidth() ~= screen_w or image:getHeight() ~= screen_h then
            error("PaperBG image dimensions do not match the screen")
        end

        output = Blitbuffer.new(screen_w, screen_h, page_buffer:getType())
        output:blitFrom(image, 0, 0, 0, 0, screen_w, screen_h)
    end)
    pcall(image.free, image)

    if not ok_build or not output then
        if output then pcall(output.free, output) end
        bg_cache = { failed = true }
        logger.warn("vertical-justify: could not prepare PaperBG reference:", build_error)
        return false
    end

    -- The page buffer must be compared against the background as crengine
    -- actually renders it, not necessarily against the unmodified PNG.
    if invert then
        local data = ffi.cast("uint8_t*", output.data)
        local stride = tonumber(output.stride)

        if bpp == 1 then
            for y = 0, screen_h - 1 do
                local row = data + y * stride
                for x = 0, screen_w - 1 do
                    row[x] = 255 - row[x]
                end
            end
        else
            for y = 0, screen_h - 1 do
                local row = data + y * stride
                for x = 0, screen_w - 1 do
                    local p = x * 4
                    row[p] = 255 - row[p]
                    row[p + 1] = 255 - row[p + 1]
                    row[p + 2] = 255 - row[p + 2]
                end
            end
        end
    end

    bg_cache = {
        buffer = output,
        data = ffi.cast("uint8_t*", output.data),
        stride = tonumber(output.stride),
        width = screen_w,
        height = screen_h,
        failed = false,
    }

    return bg_cache
end

-- Find the text lines on screen, merging boxes that share the same row.
local function getLines(doc, w, h)
    local range = doc._document:getTextFromPositions(0, 0, w, h, false, false)
    if not (range and range.pos0 and range.pos1) then return end

    local boxes = doc._document:getWordBoxesFromPositions(
        range.pos0,
        range.pos1,
        true
    )
    if not boxes or #boxes == 0 then return end

    table.sort(boxes, function(a, b)
        return a.y0 < b.y0
    end)

    local lines = {}
    for _, box in ipairs(boxes) do
        if box.y1 > box.y0 and box.y0 >= 0 and box.y1 <= h then
            local last = lines[#lines]
            if last and box.y0 < (last.y0 + last.y1) / 2 then
                last.y1 = math.max(last.y1, box.y1)
            else
                lines[#lines + 1] = {
                    y0 = math.floor(box.y0),
                    y1 = math.floor(box.y1),
                }
            end
        end
    end

    return lines
end

-- Move rows in-place, bottom-up. Because every destination row is below its
-- source row and the segment shifts are nondecreasing, a destination inside
-- the affected area has already been cleared. No full-page scratch copy is
-- needed.
local function moveRowsOnPlainPaper(data, stride, row_len, blank_row, segments)
    for i = #segments, 1, -1 do
        local segment = segments[i]
        local shift = segment.shift

        if shift > 0 then
            for source_y = segment.y1 - 1, segment.y0, -1 do
                local source = data + source_y * stride
                local destination = data + (source_y + shift) * stride

                ffi.copy(destination, source, row_len)
                ffi.copy(source, blank_row, row_len)
            end
        end
    end
end

-- PaperBG path:
-- Keep the paper image at its original screen coordinates and move only
-- pixels that differ visibly from that row of the image. Small color/alpha
-- conversion differences are treated as paper, not as foreground content.
local function moveRowsOnImagePaper(
        data, stride, row_len, width, bpp,
        bg, screen_x, screen_y, segments)

    local bg_data, bg_stride = bg.data, bg.stride

    for i = #segments, 1, -1 do
        local segment = segments[i]
        local shift = segment.shift

        if shift > 0 then
            for source_y = segment.y1 - 1, segment.y0, -1 do
                local source = data + source_y * stride
                local paper = bg_data
                    + (screen_y + source_y) * bg_stride
                    + screen_x * bpp

                -- Skip rows that are entirely paper, allowing small pixel
                -- differences introduced by the renderer.
                if not samePaperRow(source, paper, width, bpp, row_len) then
                    local destination = data + (source_y + shift) * stride

                    for x = 0, width - 1 do
                        local p = x * bpp

                        if not samePaperPixel(source + p, paper + p, bpp) then
                            if bpp == 1 then
                                destination[x] = source[x]
                            else
                                destination[p] = source[p]
                                destination[p + 1] = source[p + 1]
                                destination[p + 2] = source[p + 2]
                                destination[p + 3] = source[p + 3]
                            end
                        end
                    end
                end

                -- Restore the source row from the cached image. A lower line
                -- may later be moved into it.
                ffi.copy(source, paper, row_len)
            end
        end
    end
end

-- Where to cut the page and how much to move each block (nil: leave the page as it is).
local function findSegments(doc, data, stride, row_len, w, h, bpp, bg, screen_x, screen_y)
    local lines = getLines(doc, w, h)
    if not lines or #lines < 2 then return end

    local margins = doc._document:getPageMargins()
    local bottom_margin = margins and tonumber(margins.bottom) or 0
    local target = math.max(0, math.min(h, h - bottom_margin))

    local function isBlank(y)
        local row = data + y * stride

        if bg then
            local paper = bg.data
                + (screen_y + y) * bg.stride
                + screen_x * bpp

            return samePaperRow(row, paper, w, bpp, row_len)
        end

        -- With no PaperBG image, the first row is in the page margin and
        -- supplies the uniform page background.
        return sameBytes(row, data, row_len)
    end

    -- Lowest row containing anything visibly different from the actual page
    -- background. For PaperBG, tolerate minor renderer/conversion differences.
    local ink_bottom = h - 1

    while ink_bottom >= 0 do
        local blank

        if bg then
            local row = data + ink_bottom * stride
            local paper = bg.data
                + (screen_y + ink_bottom) * bg.stride
                + screen_x * bpp

            blank = samePaperRow(row, paper, w, bpp, row_len)
        else
            blank = isBlank(ink_bottom)
        end

        if not blank then break end
        ink_bottom = ink_bottom - 1
    end

    if ink_bottom < 0 then return end

    local bottom = math.max(ink_bottom + 1, lines[#lines].y1)
    if bottom > h then bottom = h end

    local heights = {}
    for _, line in ipairs(lines) do
        heights[#heights + 1] = line.y1 - line.y0
    end

    table.sort(heights)

    local line_h = heights[math.ceil(#heights / 2)]
    if not line_h or line_h <= 0 then return end

    local free_space = math.floor(target - bottom)

    if free_space <= 0 or free_space > line_h * MAX_FREE_LINES then
        return
    end

    -- Find a completely empty row between each pair of text lines.
    local cuts = {}

    for i = 1, #lines - 1 do
        local upper, lower = lines[i], lines[i + 1]

        local from = math.max(
            0,
            math.floor((upper.y0 + upper.y1) / 2)
        )
        local to = math.min(
            h - 1,
            math.floor((lower.y0 + lower.y1) / 2)
        )

        local best

        for y = from, to do
            if isBlank(y)
                and (not best or math.abs(y - upper.y1) < math.abs(best - upper.y1)) then
                best = y
            end
        end

        if best and best < bottom and best > (cuts[#cuts] or -1) then
            cuts[#cuts + 1] = best
        end
    end

    local count = #cuts
    if count == 0 then return end

    free_space = math.min(
        free_space,
        math.floor(count * line_h * MAX_GAP_RATIO)
    )

    if free_space <= 0 or bottom + free_space > target then
        return
    end

    local segments = {}

    for i = 1, count do
        segments[i] = {
            y0 = cuts[i],
            y1 = cuts[i + 1] or bottom,
            shift = math.floor(free_space * i / count + 0.5),
        }
    end

    return segments
end

local function justify(doc, page_buffer, screen_x, screen_y)
    if not G_reader_settings:isTrue("vertical_justify") then return end
    if doc._view_mode ~= doc.PAGE_VIEW_MODE
        or doc:getVisiblePageCount() > 1 then
        return
    end

    local w, h = page_buffer:getWidth(), page_buffer:getHeight()
    if w <= 0 or h <= 0 then return end

    local bpp = math.floor(page_buffer:getBpp() / 8)
    if bpp ~= 1 and bpp ~= 4 then return end

    local stride = tonumber(page_buffer.stride)
    local row_len = w * bpp
    if not stride or stride < row_len then return end

    local data = ffi.cast("uint8_t*", page_buffer.data)
    local bg = getBackground(doc, page_buffer, bpp)
    if bg == false then return end

    screen_x = math.floor(tonumber(screen_x) or 0)
    screen_y = math.floor(tonumber(screen_y) or 0)

    if bg and (screen_x < 0 or screen_y < 0
        or screen_x + w > bg.width or screen_y + h > bg.height) then
        return
    end

    -- While text is being selected, crengine paints it into the page and fills gaps between
    -- lines: the cuts must be the ones of the clean page or the text moves under the finger.
    local key = table.concat({
        tostring(doc:getCurrentPage()), tostring(doc:getCurrentPos()), tostring(doc:getDocumentRenderingHash()),
        tostring(doc.getPartialRerenderingsCount and doc:getPartialRerenderingsCount()),
        w, h, tostring(doc._paperbg_bg_path),
    }, "|")
    -- KOReader empties its cre cache on anything that changes the layout (font size, margins...)
    if not doc._vj_cache or doc._vj_cache_owner ~= doc._global_call_cache then
        doc._vj_cache, doc._vj_cache_owner = {}, doc._global_call_cache
    end
    local segments = doc._vj_cache[key]
    if segments == nil then
        segments = findSegments(doc, data, stride, row_len, w, h, bpp, bg, screen_x, screen_y) or false
        doc._vj_cache[key] = segments
    end
    if not segments then return end

    if bg then
        moveRowsOnImagePaper(
            data,
            stride,
            row_len,
            w,
            bpp,
            bg,
            screen_x,
            screen_y,
            segments
        )
    else
        moveRowsOnPlainPaper(data, stride, row_len, data, segments)
    end

    return segments
end

-- Page coordinate (as laid out by crengine) -> adjusted screen coordinate.
local function toScreen(doc, y)
    if type(y) ~= "number" then return y end

    local segments = doc._vj_segments
    if not segments then return y end

    for i = #segments, 1, -1 do
        local segment = segments[i]

        if y >= segment.y0 then
            return y < segment.y1 and y + segment.shift or y
        end
    end

    return y
end

-- Adjusted screen coordinate -> original crengine page coordinate.
local function toPage(doc, y)
    if type(y) ~= "number" then return y end

    local segments = doc._vj_segments
    if not segments then return y end

    for i = #segments, 1, -1 do
        local segment = segments[i]

        if y >= segment.y0 + segment.shift then
            return y < segment.y1 + segment.shift and y - segment.shift or y
        end

        local previous_end = i > 1
            and segments[i - 1].y1 + segments[i - 1].shift
            or segment.y0

        if y >= previous_end then
            return segment.y0 -- a tap inside an added gap
        end
    end

    return y
end

local function pagePos(doc, pos)
    if type(pos) ~= "table" then return pos end

    local adjusted = {}
    for k, v in pairs(pos) do
        adjusted[k] = v
    end

    adjusted.y = toPage(doc, pos.y)
    return adjusted
end

if not CreDocument._vertical_justify_hooked then
    local original_draw = CreDocument.drawCurrentView

    if type(original_draw) == "function" then
        local warned = false

        -- Intercept only the final blit. The buffer has already been rendered
        -- by crengine, but PaperDots' outer Ink proxy has not processed it yet.
        -- We edit that same buffer and let the normal blit happen exactly once.
        CreDocument.drawCurrentView = function(self, target, x, y, rect, ...)
            self._vj_segments = nil

            local proxy = setmetatable({}, {
                __index = function(_, key)
                    local value = target[key]

                    if type(value) == "function" then
                        local method = value
                        return function(_, ...)
                            return method(target, ...)
                        end
                    end

                    return value
                end,
            })

            proxy.blitFrom = function(_, source, ...)
                if source == self.buffer then
                    local ok, segments = pcall(justify, self, source, x, y)

                    if ok then
                        self._vj_segments = segments
                        for k in pairs(self._tag_call_cache or {}) do
                            if k:find("^getScreen") or k:find("^getPageLinks") then
                                self._tag_call_cache[k] = nil
                            end
                        end
                    elseif not warned then
                        warned = true
                        logger.warn("vertical-justify:", segments)
                    end
                end

                return target:blitFrom(source, ...)
            end

            return original_draw(self, proxy, x, y, rect, ...)
        end

        CreDocument._vertical_justify_hooked = true
    else
        logger.warn("vertical-justify: CreDocument.drawCurrentView is unavailable")
    end
end

-- Keep selections, highlights, links, images and taps aligned with shifted text.
if not CreDocument._vertical_justify_coordinates_hooked then
    local original_boxes = CreDocument.getScreenBoxesFromPositions

    CreDocument.getScreenBoxesFromPositions = function(self, ...)
        local boxes = original_boxes(self, ...)

        for _, box in ipairs(boxes or {}) do
            box.y = toScreen(self, box.y)
        end

        return boxes
    end

    local original_word = CreDocument.getWordFromPosition

    CreDocument.getWordFromPosition = function(self, pos, ...)
        local word = original_word(self, pagePos(self, pos), ...)

        if word and word.sbox then
            word.sbox.y = toScreen(self, word.sbox.y)
        end

        return word
    end

    local original_nearest = CreDocument.getNearestWordFromPosition

    if original_nearest then
        CreDocument.getNearestWordFromPosition = function(self, pos, ...)
            return original_nearest(self, pagePos(self, pos), ...)
        end
    end

    local original_nearest_box = CreDocument.getNearestWordAndBoxFromPosition

    if original_nearest_box then
        CreDocument.getNearestWordAndBoxFromPosition = function(self, pos, ...)
            local word = original_nearest_box(self, pagePos(self, pos), ...)

            if word and word.sbox then
                word.sbox.y = toScreen(self, word.sbox.y)
            end

            return word
        end
    end

    local original_text = CreDocument.getTextFromPositions

    CreDocument.getTextFromPositions = function(self, pos0, pos1, ...)
        return original_text(
            self,
            pagePos(self, pos0),
            pagePos(self, pos1),
            ...
        )
    end

    local original_link = CreDocument.getLinkFromPosition

    CreDocument.getLinkFromPosition = function(self, pos, ...)
        return original_link(self, pagePos(self, pos), ...)
    end

    local original_image = CreDocument.getImageFromPosition

    CreDocument.getImageFromPosition = function(self, pos, ...)
        return original_image(self, pagePos(self, pos), ...)
    end

    local original_links = CreDocument.getPageLinks

    CreDocument.getPageLinks = function(self, ...)
        local links = original_links(self, ...)

        local function move(box)
            if type(box) ~= "table" then return end
            if type(box.y0) == "number" then
                box.y0 = toScreen(self, box.y0)
            end
            if type(box.y1) == "number" then
                box.y1 = toScreen(self, box.y1)
            end
        end

        for _, link in ipairs(links or {}) do
            move(link)

            for _, segment in ipairs(link.segments or {}) do
                move(segment)
            end
        end

        return links
    end

    local original_xp = CreDocument.getScreenPositionFromXPointer

    CreDocument.getScreenPositionFromXPointer = function(self, xp)
        local screen_y, screen_x = original_xp(self, xp)
        return toScreen(self, screen_y), screen_x
    end

    CreDocument._vertical_justify_coordinates_hooked = true
end
       
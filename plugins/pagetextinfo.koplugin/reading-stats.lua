-- Module of the pagetextinfo plugin, loaded from main.lua at top level (the plugin folder is only in package.path while
-- the plugin loads):
--     require("reading-stats")(PageTextInfo)
-- Daily totals come from wpm_stat_data (stored sessions, sum of duration) instead of page_stat

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local ReaderUI = require("apps/reader/readerui")
local RightContainer = require("ui/widget/container/rightcontainer")
local Screen = Device.screen
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local SQ3 = require("lua-ljsqlite3/init")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Size = require("ui/size")
local _ = require("gettext")
-- shared with top_reading_sessions.lua; asked for now, while the plugin folder is in package.path
local ok_common, Common = pcall(require, "reading_common")
if not ok_common or type(Common) ~= "table" then Common = {} end

-- Same look as the "Longest Reading Sessions" window. reading_common.lua gives the grays, the face and the spacing,
-- with a fallback without it.
local function getLook()
	return {
		text = Blitbuffer.COLOR_BLACK,
		muted = Common.COLOR_MUTED or Blitbuffer.COLOR_GRAY_4,
		accent = Common.COLOR_ACCENT or Blitbuffer.COLOR_BLACK,
		bar = Common.COLOR_BAR or Blitbuffer.COLOR_GRAY_9,
		track = Common.COLOR_TRACK or Blitbuffer.COLOR_GRAY_E,
		face = Common.getFace or function(size) return Font:getFace("cfont", size) end,
		space = Common.SPACE or {
			xs = Screen:scaleBySize(2), s = Screen:scaleBySize(3), m = Screen:scaleBySize(5),
			l = Screen:scaleBySize(8), xl = Screen:scaleBySize(10),
		},
		roundedRect = Common.roundedRect or function(bb, x, y, w, h, color, radius)
			bb:paintRoundedRect(x, y, w, h, color, radius)
		end,
	}
end

-- A rounded bar filling `ratio` of its width. On colour screens it has a light track behind it; on black and white
-- ones there is none, as grays look poor there.
local ProgressTrack = Widget:extend({ width = 0, height = 0, ratio = 0 })

function ProgressTrack:init()
	self.dimen = Geom:new({ w = self.width, h = self.height })
end

function ProgressTrack:getSize()
	return self.dimen
end

function ProgressTrack:paintTo(bb, x, y)
	self.dimen.x, self.dimen.y = x, y
	local radius = math.floor(self.height / 2)
	if Screen:isColorEnabled() then
		self.look.roundedRect(bb, x, y, self.width, self.height, self.look.track, radius)
	end
	if self.ratio > 0 then
		local w = math.max(self.height, math.floor(self.width * math.min(self.ratio, 1)))
		self.look.roundedRect(bb, x, y, w, self.height, self.color, radius)
	end
end

local ReadingHoursWindow = InputContainer:extend({
	modal = true,
	name = "reading_hours_window",
})

function ReadingHoursWindow:init()
	self.show_all_days = G_reader_settings:readSetting("reading_hours_show_all_days") or false
	self.show_sessions = G_reader_settings:readSetting("reading_hours_show_sessions") or false
	-- days opened or closed with a tap, by date; the others follow show_sessions
	self.expanded = self.expanded or {}
	local screen_width = Screen:getWidth()
	local screen_height = Screen:getHeight()
	local w_width = math.floor(screen_width * 0.65)
	if screen_width > screen_height then
		w_width = math.floor(w_width * screen_height / screen_width)
	end

	local look = getLook()
	local SPACE = look.space
	local FONT_BIG, FONT_TITLE, FONT_TEXT, FONT_SUMMARY, FONT_CAPTION, FONT_MIN = 24, 20, 15, 14, 13, 9
	local padding_external = Screen:scaleBySize(10)

	local function vertical_spacing(h)
		return VerticalSpan:new({ width = math.floor(SPACE.xl * (h or 1)) })
	end

	local function text(txt, size, color, bold, max_width)
		return TextWidget:new({
			text = txt,
			face = look.face(size),
			fgcolor = color or look.text,
			bold = bold,
			max_width = max_width,
		})
	end

	local function textWidth(txt, size, bold)
		local widget = text(txt, size, nil, bold)
		local w = widget:getSize().w
		widget:free()
		return w
	end

	local function textHeight(size)
		local widget = text("0", size)
		local h = widget:getSize().h
		widget:free()
		return h
	end

	-- Equal columns, each a value (bold) over its caption (muted), as the figures of the Today view
	local function buildColumns(width, cols)
		local col_w = math.floor(width / #cols)
		local avail = col_w - SPACE.m
		local size = FONT_BIG
		for _i, c in ipairs(cols) do
			while size > FONT_MIN and textWidth(c[1], size, true) > avail do size = size - 1 end
		end
		local row = HorizontalGroup:new({ align = "top" })
		for _i, c in ipairs(cols) do
			local vg = VerticalGroup:new({
				align = "center",
				text(c[1], size, look.text, true, avail),
				VerticalSpan:new({ width = SPACE.xs }),
				text(c[2], FONT_SUMMARY, look.muted, false, avail),
			})
			table.insert(row, CenterContainer:new({ dimen = Geom:new({ w = col_w, h = vg:getSize().h }), vg }))
		end
		return row
	end

	local function secsToTimestring(secs)
		local h = math.floor(secs / 3600)
		local m = math.floor((secs % 3600) / 60)
		if h == 0 and m < 1 then
			return "< 1m"
		elseif h == 0 then
			return string.format("%dm", m)
		elseif m == 0 then
			return string.format("%dh", h)
		else
			return string.format("%dh %dm", h, m)
		end
	end

	local function buildWindow()
		local settings_dir = DataStorage:getSettingsDir()
		if not settings_dir then
			return nil, "Cannot access settings directory"
		end

		local db_location = settings_dir .. "/statistics.sqlite3"
		local conn = SQ3.open(db_location)
		if not conn then
			return nil, "Statistics database not found"
		end

		local seconds_in_day = 86400
		local days_to_show = 30
		local cutoff_time = os.time() - (days_to_show * seconds_in_day)

		local sql_stmt = string.format(
			[[
                SELECT
                    strftime('%%Y-%%m-%%d', start_time, 'unixepoch', 'localtime') AS date,
                    ROUND(SUM(duration), 0) AS seconds
                FROM wpm_stat_data
                WHERE start_time > %d
                GROUP BY date
                ORDER BY date DESC;
            ]],
			cutoff_time
		)

		local ok, pre_result = pcall(conn.exec, conn, sql_stmt)

		-- Sessions of each day (same table as the daily totals), only when the sessions view is on
		local sessions_by_date = {}
		if ok then
			local sess_sql = string.format(
				[[
                SELECT
                    strftime('%%Y-%%m-%%d', w.start_time, 'unixepoch', 'localtime') AS date,
                    w.start_time AS st,
                    w.duration AS dur,
                    COALESCE(b.title, '') AS title
                FROM wpm_stat_data w
                LEFT JOIN book b ON w.id_book = b.id
                WHERE w.start_time > %d AND w.duration > 0
                ORDER BY w.start_time DESC;
            ]],
				cutoff_time
			)
			local ok_s, sres = pcall(conn.exec, conn, sess_sql)
			if ok_s and sres and sres.date then
				for i = 1, #sres.date do
					local d = tostring(sres.date[i])
					sessions_by_date[d] = sessions_by_date[d] or {}
					table.insert(sessions_by_date[d], {
						start = tonumber(sres.st[i]) or 0,
						dur = tonumber(sres.dur[i]) or 0,
						title = tostring(sres.title[i] or ""),
					})
				end
			end
		end

		-- Session in progress: it is not in wpm_stat_data until it is saved, so its clock time is added here, as the
		-- Today view does: from the start of the session (or the end of the last saved row of this book inside it)
		-- until now. A session that crosses midnight is split between the two days.
		local live_pieces = {}
		if ok and self.live_start and self.live_start > 0 then
			pcall(function()
				local reader = ReaderUI.instance
				local stats = reader and reader.statistics
				local book = stats and tonumber(stats.id_curr_book)
				local now = os.time()
				local covered_until = self.live_start
				local live_title = (stats and stats.data and stats.data.title) or ""
				if book and book > 0 then
					-- (the extra parentheses keep one value: rowexec() returns nothing when the result is NULL)
					local last_end = tonumber((conn:rowexec(string.format(
						"SELECT max(start_time + duration) FROM wpm_stat_data WHERE id_book = %d AND start_time + duration > %d;",
						book, self.live_start))))
					if last_end and last_end > covered_until then covered_until = last_end end
					local t = (conn:rowexec(string.format("SELECT title FROM book WHERE id = %d;", book)))
					if t and tostring(t) ~= "" then live_title = tostring(t) end
				end
				local left = now - covered_until
				if left < 5 then return end
				local t0 = covered_until
				while left > 0 do
					local d = os.date("*t", t0)
					local to_midnight = seconds_in_day - (d.hour * 3600 + d.min * 60 + d.sec)
					local chunk = math.min(left, math.max(1, to_midnight))
					table.insert(live_pieces, { start = t0, dur = chunk, title = live_title })
					t0, left = t0 + chunk, left - chunk
				end
			end)
		end
		conn:close()

		if not ok then
			return nil, "Failed to query statistics database"
		end

		if (not pre_result or not pre_result.date or #pre_result.date == 0) and #live_pieces == 0 then
			return nil, "No reading over the last 30 days"
		end

		local lookup = {}
		if pre_result and pre_result.date then
			for i = 1, #pre_result.date do
				lookup[tostring(pre_result.date[i])] = tonumber(pre_result.seconds[i])
			end
		end
		for _i, piece in ipairs(live_pieces) do
			local d = os.date("%Y-%m-%d", piece.start)
			lookup[d] = (lookup[d] or 0) + piece.dur
			sessions_by_date[d] = sessions_by_date[d] or {}
			table.insert(sessions_by_date[d], 1, { start = piece.start, dur = piece.dur, title = piece.title })
		end

		local required_dates = {}
		local tm = os.time()
		for i = 1, days_to_show do
			local date_str = os.date("%Y-%m-%d", tm)
			local seconds = lookup[date_str] or 0
			if self.show_all_days or seconds > 0 then
				table.insert(required_dates, { date_str, seconds })
			end
			tm = tm - seconds_in_day
		end

		-- Total de sesiones de los dias listados (altura fija con o sin sesiones visibles)
		local total_sessions = 0
		for _, entry in ipairs(required_dates) do
			total_sessions = total_sessions + #(sessions_by_date[entry[1]] or {})
		end

		local max_seconds = 0
		for _, entry in ipairs(required_dates) do
			local secs = entry[2]
			if secs > max_seconds then
				max_seconds = secs
			end
		end

		if max_seconds == 0 then
			max_seconds = 1
		end

		local scrollbar_width = ScrollableContainer:getScrollbarWidth()
		local content_width = w_width - scrollbar_width
		local gap = SPACE.xl
		-- Days and sessions are rows of the same height, and the scroll shows a whole number of them: no row is ever
		-- cut and no gap is left at the bottom
		local row_h = math.max(Screen:scaleBySize(28), textHeight(FONT_TEXT) + SPACE.m)

		local today = os.date("%Y-%m-%d")
		local days, date_w, dur_w = {}, 0, 0
		local total_seconds, days_read = 0, 0
		for _i, entry in ipairs(required_dates) do
			local date_str, seconds = entry[1], entry[2]
			local timestamp = os.time({
				year = tonumber(date_str:sub(1, 4)),
				month = tonumber(date_str:sub(6, 7)),
				day = tonumber(date_str:sub(9, 10)),
				hour = 12,
			})
			local day = {
				date = date_str,
				seconds = seconds,
				label = os.date("%b %d", timestamp),
				time = seconds == 0 and "---" or secsToTimestring(seconds),
			}
			days[#days + 1] = day
			date_w = math.max(date_w, textWidth(day.label, FONT_TEXT, true))
			dur_w = math.max(dur_w, textWidth(day.time, FONT_TEXT, true))
			total_seconds = total_seconds + seconds
			if seconds > 0 then days_read = days_read + 1 end
		end
		local track_w = content_width - date_w - dur_w - 2 * gap

		-- columns of the sessions of a day: time range | duration | book
		local range_w = textWidth("00:00 - 00:00", FONT_CAPTION)
		local sdur_w = textWidth("23h 59m", FONT_CAPTION)
		local title_w = content_width - range_w - sdur_w - 2 * gap

		local function cell(Container, w, h, widget)
			return Container:new({ dimen = Geom:new({ w = w, h = h }), widget })
		end

		local rows = VerticalGroup:new({ align = "left" })
		-- the day each row belongs to, and the number of sessions of each day, for the taps
		local row_dates, session_count = {}, {}
		for i, day in ipairs(days) do
			row_dates[#row_dates + 1] = day.date
			session_count[day.date] = #(sessions_by_date[day.date] or {})
			local is_today = (day.date == today)
			-- the separator line takes its place inside the row of the day, not between rows
			local line_h = i > 1 and Size.line.thin or 0
			local day_h = row_h - line_h
			local day_row = HorizontalGroup:new({
				align = "center",
				cell(LeftContainer, date_w, day_h,
					text(day.label, FONT_TEXT, is_today and look.text or look.muted, true)),
				HorizontalSpan:new({ width = gap }),
				ProgressTrack:new({
					look = look,
					width = track_w,
					height = Screen:scaleBySize(Screen:isColorEnabled() and 10 or 6),
					ratio = day.seconds / max_seconds,
					color = (not Screen:isColorEnabled() and Blitbuffer.COLOR_BLACK)
						or (is_today and look.accent or look.bar),
				}),
				HorizontalSpan:new({ width = gap }),
				cell(RightContainer, dur_w, day_h,
					text(day.time, FONT_TEXT, day.seconds > 0 and look.text or look.muted, true)),
			})
			if line_h > 0 then
				table.insert(rows, VerticalGroup:new({
					align = "left",
					LineWidget:new({
						background = look.track,
						dimen = Geom:new({ w = content_width, h = line_h }),
					}),
					day_row,
				}))
			else
				table.insert(rows, day_row)
			end

			local open = self.expanded[day.date]
			if open == nil then open = self.show_sessions end
			if open then
				local sessions = sessions_by_date[day.date] or {}
				for _j, s in ipairs(sessions) do
					local range = os.date("%H:%M", s.start) .. " - " .. os.date("%H:%M", s.start + s.dur)
					local srow = HorizontalGroup:new({
						align = "center",
						cell(LeftContainer, range_w, row_h, text(range, FONT_CAPTION, look.muted)),
						HorizontalSpan:new({ width = gap }),
						cell(RightContainer, sdur_w, row_h,
							text(secsToTimestring(s.dur), FONT_CAPTION, look.text, false, sdur_w)),
					})
					if title_w > Screen:scaleBySize(30) then
						table.insert(srow, HorizontalSpan:new({ width = gap }))
						table.insert(srow, cell(LeftContainer, title_w, row_h,
							text(s.title, FONT_CAPTION, look.muted, false, title_w)))
					end
					table.insert(rows, srow)
					row_dates[#row_dates + 1] = day.date
				end
			end
		end

		local datetime = require("datetime")
		local ui = require("apps/reader/readerui").instance
		local user_duration_format = "modern"

		local read_book = "0:00"
		local session_time = "0:00"
		local wpm = 0

		local topbar = ui.view and ui.view.topbar
		if topbar then
			local session_secs = os.time() - topbar.start_session_time
			local total_secs = topbar.initial_total_time_book + session_secs

			local percentage_read = ui.view.footer.pageno / ui.view.footer.pages
			local Math = require("optmath")
			local words_read = Math.round(topbar.total_words * percentage_read)
			wpm = math.floor(words_read / (total_secs / 60))
			session_time = session_secs > 86400
				and math.floor(session_secs / 60 / 60 / 24 * 100) / 100 .. "d"
				or datetime.secondsToClockDuration(user_duration_format, session_secs, false)

			read_book = total_secs > 86400
				and math.floor(total_secs / 60 / 60 / 24 * 100) / 100 .. "d"
				or datetime.secondsToClockDuration(user_duration_format, total_secs, false)
		end

		-- header: the title of the book, and the two buttons on the right
		local icon_size = Screen:scaleBySize(30)
		local function button(icon, args)
			args = args or {}
			args.icon, args.width, args.height = icon, icon_size, icon_size
			-- the frame remembers where it was painted: it is the tap area
			return FrameContainer:new({
				bordersize = 0,
				margin = 0,
				padding = SPACE.m,
				IconWidget:new(args),
			})
		end
		self.sessions_button = button("appbar.menu", { alpha = true })
		self.toggle_button = button("appbar.contrast", { rotation_angle = self.show_all_days and 180 or 0 })
		local buttons = HorizontalGroup:new({ self.sessions_button, self.toggle_button })
		local buttons_size = buttons:getSize()
		local title_max_w = w_width - buttons_size.w - gap
		local book_title = (topbar and topbar.title)
			or (ui.document and ui.document.file and ui.document.file:match("([^/]+)$")) or ""
		local title = HorizontalGroup:new({
			align = "center",
			cell(LeftContainer, w_width - buttons_size.w, buttons_size.h,
				text(book_title, FONT_TITLE, look.text, true, title_max_w)),
			buttons,
		})

		local info = buildColumns(w_width, {
			{ datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock")), _("Time") },
			{ session_time, _("Session") },
			{ read_book, _("This book") },
			{ tostring(wpm), _("wpm") },
		})

		-- Fixed height: it does not depend on whether the sessions are shown
		local visible_rows = math.floor(math.min(12 * row_h, screen_height * 0.6) / row_h)
		local scroll_h = math.min(#days + total_sessions, visible_rows) * row_h
		local scrollable = ScrollableContainer:new({
			dimen = Geom:new({
				w = w_width,
				h = scroll_h,
			}),
			show_parent = self,
			-- a swipe moves exactly what is shown, so it always lands on a row. A drag would scroll freely
			swipe_full_view = true,
			ignore_events = { "pan", "pan_release", "hold", "hold_pan", "hold_release" },
			rows,
		})

		self.scrollable, self.row_h, self.row_dates, self.session_count = scrollable, row_h, row_dates, session_count
		if self.scroll_y then
			local max_y = math.max(0, #row_dates * row_h - scroll_h)
			scrollable:setScrolledOffset(Geom:new({ x = 0, y = math.min(self.scroll_y, max_y) }))
		end

		local summary = text(string.format("%s %s  \xC2\xB7  %d %s  \xC2\xB7  %s",
			_("Total"), secsToTimestring(total_seconds), days_read, days_read == 1 and _("day read") or _("days read"),
			_("last 30 days")), FONT_SUMMARY, look.muted, false, w_width)

		return VerticalGroup:new({
			align = "left",
			title,
			vertical_spacing(1.2),
			info,
			vertical_spacing(1.2),
			scrollable,
			vertical_spacing(0.8),
			summary,
		})
	end

	local content, error_msg = buildWindow()

	if not content then
		self[1] = FrameContainer:new({
			background = Blitbuffer.COLOR_WHITE,
			TextWidget:new({ text = "", face = Font:getFace("cfont", 1) }),
		})

		UIManager:nextTick(function()
			UIManager:close(self)
			UIManager:show(InfoMessage:new({ text = _(error_msg or "Unknown error") }))
		end)

		return
	end

	local frame = FrameContainer:new({
		radius = Screen:scaleBySize(28),
		bordersize = Screen:scaleBySize(2),
		padding = padding_external,
		background = Blitbuffer.COLOR_WHITE,
		content,
	})

	self[1] = CenterContainer:new({
		dimen = Screen:getSize(),
		frame,
	})

	self.dimen = Geom:new({
		x = 0,
		y = 0,
		w = screen_width,
		h = screen_height,
	})

	if Device:hasDPad() then
		self.key_events.Close = { { Device.input.group.Back } }
	end
	if Device:isTouchDevice() then
		self.ges_events.TapClose = {
			GestureRange:new({
				ges = "tap",
				range = self.dimen,
			}),
		}
	end
end

function ReadingHoursWindow:onShow()
	UIManager:setDirty(self, function()
		return "ui", self[1][1].dimen
	end)
	return true
end

-- Refresh only the area of the window. A real close in black and white flashes it once ("flashui") to clear ghosting.
-- Without this, closing leaves the repaint with no refresh asked, and UIManager does a "partial" one of the whole screen, which every few times is a full flash
function ReadingHoursWindow:onCloseWidget()
	local region = self[1] and self[1][1] and self[1][1].dimen
	-- no flash when it is reopened after a tap, nor on colour screens
	local mode = (self.reopening or Screen:isColorEnabled()) and "ui" or "flashui"
	UIManager:setDirty(nil, function()
		return mode, region
	end)
end

function ReadingHoursWindow:onClose()
	UIManager:close(self)
	return true
end

function ReadingHoursWindow:onToggle()
	local new_state = not self.show_all_days
	G_reader_settings:saveSetting("reading_hours_show_all_days", new_state)
	self.reopening = true
	UIManager:close(self)
	UIManager:show(ReadingHoursWindow:new({ live_start = self.live_start, expanded = self.expanded }), "ui")
end

-- Opens or closes the sessions of one day, keeping the list where it was (moved up as needed to show them)
function ReadingHoursWindow:onToggleDay(date)
	local count = self.session_count[date] or 0
	if count == 0 then return end
	local first, shown = nil, 0
	for i, d in ipairs(self.row_dates) do
		if d == date then
			first = first or i
			shown = shown + 1
		end
	end
	local opening = shown == 1
	local scroll_y = self.scrollable:getScrolledOffset().y
	if opening then
		local bottom = (first + count) * self.row_h
		if bottom > scroll_y + self.scrollable.dimen.h then
			scroll_y = math.min((first - 1) * self.row_h, bottom - self.scrollable.dimen.h)
		end
	end
	self.expanded[date] = opening
	self.reopening = true
	UIManager:close(self)
	UIManager:show(ReadingHoursWindow:new({
		live_start = self.live_start, expanded = self.expanded, scroll_y = scroll_y,
	}), "ui")
end

function ReadingHoursWindow:onToggleSessions()
	G_reader_settings:saveSetting("reading_hours_show_sessions", not self.show_sessions)
	self.reopening = true
	UIManager:close(self)
	UIManager:show(ReadingHoursWindow:new({ live_start = self.live_start }), "ui")
end

function ReadingHoursWindow:onTapClose(arg, ges_ev)
	local pos = ges_ev and ges_ev.pos
	local function on(button)
		return pos and button and button.dimen and button.dimen:contains(pos)
	end
	if on(self.toggle_button) then
		self:onToggle()
	elseif on(self.sessions_button) then
		self:onToggleSessions()
	else
		-- a tap on a day (or on one of its sessions) opens or closes it; anywhere else closes the window
		local area = self.scrollable and self.scrollable.dimen
		local date
		if pos and area and area:contains(pos) then
			local y = pos.y - area.y + self.scrollable:getScrolledOffset().y
			date = self.row_dates[math.floor(y / self.row_h) + 1]
		end
		if date then
			self:onToggleDay(date)
		else
			self:onClose()
		end
	end
	return true
end

return function(PageTextInfo)
	Dispatcher:registerAction("show_reading_hours_daily", {
		category = "none",
		event = "ShowReadingHoursDaily",
		title = _("Reading times stats"),
		general = true,
	})

	function PageTextInfo:onShowReadingHoursDaily()
	    local util = require("util")
	    local is_pdf = self.ui.document and util.getFileNameSuffix(self.ui.document.file) == "pdf"
	    if is_pdf then return true end
		-- Start of the session in progress, taken BEFORE insertDB() (it puts start_current_period back to "now")
		local topbar = self.ui.view and self.ui.view.topbar
		local live_start = (topbar and topbar.start_session_time)
			or (self.ui.statistics and tonumber(self.ui.statistics.start_current_period))
		if self.ui.statistics then
			self.ui.statistics:insertDB()
		end
		local widget = ReadingHoursWindow:new({ live_start = live_start })
		UIManager:show(widget, "ui", widget.dimen)
		return true
	end
end

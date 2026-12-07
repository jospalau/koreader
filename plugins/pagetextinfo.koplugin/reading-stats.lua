local logger = require("logger")
logger.info("Applying reading hours patch")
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
local ProgressWidget = require("ui/widget/progresswidget")
local ReaderUI = require("apps/reader/readerui")
local RightContainer = require("ui/widget/container/rightcontainer")
local Screen = Device.screen
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local SQ3 = require("lua-ljsqlite3/init")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local ReadingHoursWindow = InputContainer:extend({
	modal = true,
	name = "reading_hours_window",
})

function ReadingHoursWindow:init()
	self.show_all_days = G_reader_settings:readSetting("reading_hours_show_all_days") or false
	self.show_sessions = G_reader_settings:readSetting("reading_hours_show_sessions") or false
	local screen_width = Screen:getWidth()
	local screen_height = Screen:getHeight()
	local w_width = math.floor(screen_width * 0.7)
	if screen_width > screen_height then
		w_width = math.floor(w_width * screen_height / screen_width)
	end

	local w_font = {
		face = "cfont",
		size = { big = 22, med = 18, small = 15 },
		color = {
			black = Blitbuffer.COLOR_BLACK,
			gray = Blitbuffer.COLOR_GRAY_4,
		},
	}

	local w_padding = {
		internal = Screen:scaleBySize(10),
		external = Screen:scaleBySize(10),
	}

	local function vertical_spacing(h)
		h = h or 1
		return VerticalSpan:new({ width = math.floor(w_padding.internal * h) })
	end

	local function textt(txt, size, color)
		return TextWidget:new({
			text = txt,
			face = Font:getFace(w_font.face, size),
			fgcolor = color or w_font.color.black,
			padding = Screen:scaleBySize(2),
		})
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
		local bar_max_width = content_width - Screen:scaleBySize(140)
		local rows = VerticalGroup:new({})
		local session_rows = 0

		for _, entry in ipairs(required_dates) do
			local date_str = entry[1]
			local seconds = entry[2]

			local timestamp = os.time({
				year = tonumber(date_str:sub(1, 4)),
				month = tonumber(date_str:sub(6, 7)),
				day = tonumber(date_str:sub(9, 10)),
				hour = 0,
				min = 0,
				sec = 0,
			})
			local date_label = os.date("%b %d", timestamp)
			local time_str = seconds == 0 and "---" or secsToTimestring(seconds)

			local date_widget = textt(date_label, w_font.size.small, w_font.color.black)
			local time_widget = textt(time_str, w_font.size.small, w_font.color.black)

			local bar = ProgressWidget:new({
				width = bar_max_width,
				height = Screen:scaleBySize(10),
				percentage = seconds / max_seconds,
				ticks = nil,
				last = nil,
				margin_h = 0,
				margin_v = 0,
				radius = Screen:scaleBySize(3),
				bordersize = 0,
				bgcolor = Blitbuffer.COLOR_WHITE,
				fillcolor = Blitbuffer.COLOR_BLACK,
			})

			local row = HorizontalGroup:new({
				align = "center",
				LeftContainer:new({
					dimen = Geom:new({ w = Screen:scaleBySize(60), h = Screen:scaleBySize(20) }),
					date_widget,
				}),
				HorizontalSpan:new({ width = Screen:scaleBySize(10) }),
				bar,
				HorizontalSpan:new({ width = Screen:scaleBySize(10) }),
				LeftContainer:new({
					dimen = Geom:new({ w = Screen:scaleBySize(50), h = Screen:scaleBySize(20) }),
					time_widget,
				}),
			})

			table.insert(rows, row)
			table.insert(rows, vertical_spacing(0.5))

			-- Tabulated sessions of the day: time range | duration | book
			if self.show_sessions then
				local indent = Screen:scaleBySize(70)
				local clock_w = Screen:scaleBySize(45)
				local dash_w = Screen:scaleBySize(28)
				local time_w = clock_w * 2 + dash_w
				local dur_w = Screen:scaleBySize(60)
				local gap = Screen:scaleBySize(10)
				local title_w = content_width - indent - time_w - dur_w - gap
				local function cell(txt, w, align)
					local Container = align == "right" and RightContainer or align == "center" and CenterContainer or LeftContainer
					return Container:new({
						dimen = Geom:new({ w = w, h = Screen:scaleBySize(20) }),
						TextWidget:new({
							text = txt,
							face = Font:getFace(w_font.face, w_font.size.small),
							fgcolor = w_font.color.gray,
							max_width = w,
							padding = Screen:scaleBySize(2),
						}),
					})
				end
				for _i, s in ipairs(sessions_by_date[date_str] or {}) do
					local srow = HorizontalGroup:new({
						align = "center",
						HorizontalSpan:new({ width = indent }),
						cell(os.date("%H:%M", s.start), clock_w, "right"),
						cell("-", dash_w, "center"),
						cell(os.date("%H:%M", s.start + s.dur), clock_w),
						cell(secsToTimestring(s.dur), dur_w, "right"),
					})
					if title_w > Screen:scaleBySize(30) then
						table.insert(srow, HorizontalSpan:new({ width = gap }))
						table.insert(srow, cell(s.title, title_w))
					end
					table.insert(rows, srow)
					table.insert(rows, vertical_spacing(0.5))
					session_rows = session_rows + 1
				end
			end
		end

		local icon_size = Screen:scaleBySize(30)
		local icon1 = IconWidget:new({
			icon = "calendar",
			width = icon_size,
			height = icon_size,
		})
		local icon2 = IconWidget:new({
			icon = "reading",
			width = icon_size,
			height = icon_size,
		})

		local toggle_button = IconWidget:new({
			icon = "appbar.contrast",
			width = icon_size,
			height = icon_size,
			rotation_angle = self.show_all_days and 180 or 0,
		})

		local sessions_button = IconWidget:new({
			icon = "appbar.menu",
			width = icon_size,
			height = icon_size,
			alpha = true,
		})

		local center_icons = HorizontalGroup:new({
			icon1,
			HorizontalSpan:new({ width = Screen:scaleBySize(5) }),
			icon2,
		})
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

        local title_text = TextWidget:new{
            text = (ui.view.topbar and ui.view.topbar.title) or (ui.document and ui.document.file and ui.document.file:match("([^/]+)$")) or "",
            face = Font:getFace("cfont", 18),
            bold = true,
        }
        local icons_width = center_icons:getSize().w
		local toggle_width = toggle_button:getSize().w
		-- local total_content = icons_width + toggle_width
		-- local left_spacer = (content_width - total_content) / 2

		local total_content = title_text:getSize().w
		local left_spacer = content_width - total_content - sessions_button:getSize().w - Screen:scaleBySize(8)
		local title = HorizontalGroup:new({
            title_text,
			-- HorizontalSpan:new({ width = left_spacer - title_text:getSize().w + center_icons:getSize().w / 2}),
			-- center_icons,
			HorizontalSpan:new({ width = math.max(0, left_spacer) }),
			sessions_button,
			HorizontalSpan:new({ width = Screen:scaleBySize(8) }),
			toggle_button,
		})

		local row_height = Screen:scaleBySize(20) + math.floor(w_padding.internal * 0.5)
		-- Altura fija: no depende de si las sesiones estan visibles
		local num_items = #required_dates + total_sessions
		local max_items = 12
		local scrollable_height = math.min(num_items, max_items) * row_height

		local scrollable = ScrollableContainer:new({
			dimen = Geom:new({
				w = w_width,
				h = scrollable_height,
			}),
			show_parent = self,
			rows,
		})

        local info = HorizontalGroup:new({
            align = "center",
            LeftContainer:new({
                dimen = Geom:new({ w = scrollable:getSize().w, h = Screen:scaleBySize(20) }),
                TextWidget:new{
                    text = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
                    .. " - " .. session_time
                    .. " - " .. read_book
                    .. " - " .. wpm .. "wpm",
                    face = Font:getFace("cfont", 16),
                    bold = false,
                },
                -- HorizontalSpan:new({ width = scrollable:getSize().w }),
            }),
        })

		return VerticalGroup:new({
			title,
            info,
			vertical_spacing(),
			scrollable,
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
		radius = Screen:scaleBySize(22),
		bordersize = Screen:scaleBySize(2),
		padding = w_padding.external,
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

	local frame_dimen = frame:getSize()
	local toggle_size = Screen:scaleBySize(30)
	local toggle_padding = w_padding.external
	self.toggle_area = Geom:new({
		x = (screen_width - frame_dimen.w) / 2 + frame_dimen.w - toggle_size - toggle_padding,
		y = (screen_height - frame_dimen.h) / 2 + toggle_padding,
		w = toggle_size + toggle_padding,
		h = toggle_size + toggle_padding,
	})
	local sessions_gap = Screen:scaleBySize(8)
	self.sessions_area = Geom:new({
		x = self.toggle_area.x - toggle_size - sessions_gap,
		y = self.toggle_area.y,
		w = toggle_size + sessions_gap,
		h = self.toggle_area.h,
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

-- Refresh only the area of the window, with "ui" (it never flashes). Without this, closing leaves the repaint with
-- no refresh asked, and UIManager does a "partial" one of the whole screen, which every few times is a full flash
function ReadingHoursWindow:onCloseWidget()
	local region = self[1] and self[1][1] and self[1][1].dimen
	UIManager:setDirty(nil, function()
		return "ui", region
	end)
end

function ReadingHoursWindow:onClose()
	UIManager:close(self)
	return true
end

function ReadingHoursWindow:onToggle()
	local new_state = not self.show_all_days
	G_reader_settings:saveSetting("reading_hours_show_all_days", new_state)
	UIManager:close(self)
	UIManager:show(ReadingHoursWindow:new({ live_start = self.live_start }), "ui")
end

function ReadingHoursWindow:onToggleSessions()
	G_reader_settings:saveSetting("reading_hours_show_sessions", not self.show_sessions)
	UIManager:close(self)
	UIManager:show(ReadingHoursWindow:new({ live_start = self.live_start }), "ui")
end

function ReadingHoursWindow:onTapClose(arg, ges_ev)
	if ges_ev and ges_ev.pos and self.toggle_area:contains(ges_ev.pos) then
		self:onToggle()
	elseif ges_ev and ges_ev.pos and self.sessions_area and self.sessions_area:contains(ges_ev.pos) then
		self:onToggleSessions()
	else
		self:onClose()
	end
	return true
end

Dispatcher:registerAction("show_reading_hours_daily", {
	category = "none",
	event = "ShowReadingHoursDaily",
	title = _("Reading times stats"),
	general = true,
})

function ReaderUI:onShowReadingHoursDaily()
    local util = require("util")
    local is_pdf = self.document and util.getFileNameSuffix(self.document.file) == "pdf"
    if is_pdf then return end
	-- Start of the session in progress, taken BEFORE insertDB() (it puts start_current_period back to "now")
	local topbar = self.view and self.view.topbar
	local live_start = (topbar and topbar.start_session_time)
		or (self.statistics and tonumber(self.statistics.start_current_period))
	if self.statistics then
		self.statistics:insertDB()
	end
	local widget = ReadingHoursWindow:new({ live_start = live_start })
	UIManager:show(widget, "ui", widget.dimen)
end

logger.info("Reading hours patch applied")

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local FALLBACK_WORDS_PER_PAGE = 250

local SprintLock = WidgetContainer:extend{
    name = "sprintlock",
}

local function countWords(str)
    if type(str) ~= "string" or str == "" then return 0 end
    local n = 0
    for _w in str:gmatch("%S+") do
        n = n + 1
    end
    return n
end

local function flattenText(raw)
    if type(raw) == "string" then return raw end
    if type(raw) == "table" then
        local parts = {}
        for _i, item in ipairs(raw) do
            if type(item) == "string" then
                parts[#parts + 1] = item
            elseif type(item) == "table" and type(item.word) == "string" then
                parts[#parts + 1] = item.word
            elseif type(item) == "table" and type(item.text) == "string" then
                parts[#parts + 1] = item.text
            end
        end
        return table.concat(parts, " ")
    end
    return ""
end

function SprintLock:init()
    self.active = false
    self.timer_cb = nil
    self.start_page = nil
    self.start_ts = nil
    self.duration_min = nil
    self.prev_footer_disabled = nil
    self.hooked_menu = nil
    self.orig_onShowMenu = nil

    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end

    local sw = (Device.screen and Device.screen:getWidth()) or 600
    local sh = (Device.screen and Device.screen:getHeight()) or 800
    self.ges_events = {
        HoldCorner = {
            GestureRange:new{
                ges = "hold",
                range = Geom:new{
                    x = math.floor(sw * 0.72),
                    y = 0,
                    w = math.ceil(sw * 0.28),
                    h = math.floor(sh * 0.16),
                },
            },
        },
    }
end

function SprintLock:onHoldCorner()
    if self.active then
        self:endSprint(true)
        return true
    end
    return false
end

function SprintLock:onDispatcherRegisterActions()
    Dispatcher:registerAction("sprintlock_launch", {
        category = "none",
        event = "SprintLockLaunch",
        title = _("Reading Sprint (Choose Duration)"),
        general = true,
    })
    Dispatcher:registerAction("sprintlock_15", {
        category = "none",
        event = "SprintLock15",
        title = _("Start 15 min Reading Sprint"),
        general = true,
    })
    Dispatcher:registerAction("sprintlock_25", {
        category = "none",
        event = "SprintLock25",
        title = _("Start 25 min Reading Sprint"),
        general = true,
    })
    Dispatcher:registerAction("sprintlock_end", {
        category = "none",
        event = "SprintLockEnd",
        title = _("End Sprint Early"),
        general = true,
    })
end

function SprintLock:addToMainMenu(menu_items)
    menu_items.sprint_lock = {
        text = _("Reading Sprint"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("15 min Sprint"),
                enabled_func = function() return not self.active end,
                callback = function() self:startSprint(15) end,
            },
            {
                text = _("25 min Sprint"),
                enabled_func = function() return not self.active end,
                callback = function() self:startSprint(25) end,
            },
            {
                text = _("45 min Sprint"),
                enabled_func = function() return not self.active end,
                callback = function() self:startSprint(45) end,
            },
            {
                text = _("Custom Minutes..."),
                enabled_func = function() return not self.active end,
                callback = function() self:promptCustomSprint() end,
            },
            {
                text = _("End Sprint Early"),
                enabled_func = function() return self.active end,
                callback = function() self:endSprint(true) end,
            },
        },
    }
end

function SprintLock:onSprintLockLaunch()
    if self.active then
        self:endSprint(true)
        return
    end
    local dlg
    dlg = ButtonDialog:new{
        title = _("Start Reading Sprint"),
        buttons = {
            {
                { text = _("15 min"), callback = function() UIManager:close(dlg); self:startSprint(15) end },
                { text = _("25 min"), callback = function() UIManager:close(dlg); self:startSprint(25) end },
            },
            {
                { text = _("45 min"), callback = function() UIManager:close(dlg); self:startSprint(45) end },
                { text = _("Custom..."), callback = function() UIManager:close(dlg); self:promptCustomSprint() end },
            },
        },
    }
    UIManager:show(dlg)
end

function SprintLock:onSprintLock15()
    self:startSprint(15)
end

function SprintLock:onSprintLock25()
    self:startSprint(25)
end

function SprintLock:onSprintLockEnd()
    if self.active then
        self:endSprint(true)
    end
end

function SprintLock:promptCustomSprint()
    local dlg
    dlg = InputDialog:new{
        title = _("Custom Sprint (Minutes)"),
        input = "20",
        input_type = "number",
        buttons = {
            {
                { text = _("Cancel"), callback = function() UIManager:close(dlg) end },
                {
                    text = _("Start"),
                    is_enter_default = true,
                    callback = function()
                        local mins = tonumber(dlg:getInputText())
                        UIManager:close(dlg)
                        if mins and mins >= 1 and mins <= 180 then
                            self:startSprint(math.floor(mins))
                        else
                            UIManager:show(InfoMessage:new{ text = _("Enter 1–180 minutes."), timeout = 2 })
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function SprintLock:lockUI()
    -- Hide ReaderFooter cleanly
    local footer = self.ui and self.ui.footer
    if footer then
        if footer.settings and self.prev_footer_disabled == nil then
            self.prev_footer_disabled = footer.settings.disable_footer and true or false
        end
        if footer.setDisableFooter then
            pcall(function() footer:setDisableFooter(true) end)
        elseif footer.hideFooter then
            pcall(function() footer:hideFooter(true) end)
        end
    end

    -- Disable accidental top-menu edge taps
    local menu = self.ui and self.ui.menu
    if menu and self.hooked_menu ~= menu and type(menu.onShowMenu) == "function" then
        self.hooked_menu = menu
        self.orig_onShowMenu = menu.onShowMenu
        local plugin = self
        menu.onShowMenu = function(m, ...)
            if plugin.active then
                return true
            end
            return plugin.orig_onShowMenu(m, ...)
        end
    end
end

function SprintLock:restoreUI()
    local footer = self.ui and self.ui.footer
    if footer and self.prev_footer_disabled ~= nil then
        local prev = self.prev_footer_disabled
        self.prev_footer_disabled = nil
        if footer.setDisableFooter then
            pcall(function() footer:setDisableFooter(prev) end)
        elseif footer.hideFooter then
            pcall(function() footer:hideFooter(prev) end)
        end
    end

    if self.hooked_menu and self.orig_onShowMenu then
        self.hooked_menu.onShowMenu = self.orig_onShowMenu
    end
    self.hooked_menu = nil
    self.orig_onShowMenu = nil
end

function SprintLock:estimateWordsRead(start_p, end_p, pages_read)
    if pages_read <= 0 then return 0 end
    local doc = self.ui and self.ui.document
    if not doc or not doc.getPageText then
        return pages_read * FALLBACK_WORDS_PER_PAGE
    end
    local samples = { start_p, math.floor((start_p + end_p) / 2), end_p }
    local total_w, count = 0, 0
    for _i, p in ipairs(samples) do
        local ok, raw = pcall(function() return doc:getPageText(p) end)
        if ok and raw then
            local w = countWords(flattenText(raw))
            raw = nil
            if w > 0 then
                total_w = total_w + w
                count = count + 1
            end
        end
    end
    local avg_wpp = (count > 0) and (total_w / count) or FALLBACK_WORDS_PER_PAGE
    return math.floor(pages_read * avg_wpp + 0.5)
end

function SprintLock:startSprint(minutes)
    if self.active then return end
    self.active = true
    self.duration_min = minutes
    self.start_ts = os.time()
    self.start_page = (self.view and self.view.state and self.view.state.page) or 1

    self:lockUI()

    self.timer_cb = function()
        self.timer_cb = nil
        self:endSprint(false)
    end
    UIManager:scheduleIn(minutes * 60, self.timer_cb)

    UIManager:show(InfoMessage:new{
        text = string.format(_("Sprint started: %d min.\nLong-press top-right corner to end early."), minutes),
        timeout = 2,
    })
end

function SprintLock:cancelTimer()
    if self.timer_cb then
        UIManager:unschedule(self.timer_cb)
        self.timer_cb = nil
    end
end

function SprintLock:endSprint(ended_early, silent)
    if not self.active then return end
    self.active = false
    self:cancelTimer()
    self:restoreUI()

    local end_ts = os.time()
    local elapsed_sec = math.max(1, end_ts - (self.start_ts or end_ts))
    local cur_page = (self.view and self.view.state and self.view.state.page) or (self.start_page or 1)
    local start_p = self.start_page or cur_page
    local pages_read = math.max(0, cur_page - start_p)
    local words_read = self:estimateWordsRead(start_p, cur_page, pages_read)
    local pages_per_hr = math.floor((pages_read / elapsed_sec) * 3600 + 0.5)
    local est_wpm = math.floor((words_read / elapsed_sec) * 60 + 0.5)

    self.start_page = nil
    self.start_ts = nil
    self.duration_min = nil

    if silent then
        collectgarbage("step", 20)
        return
    end

    local em = math.floor(elapsed_sec / 60)
    local es = elapsed_sec % 60
    local title = ended_early and _("Sprint Ended Early") or _("Sprint Complete!")
    local summary = string.format(
        "%s\n\n%s: %dm %02ds\n%s: %d (~%d words)\n%s: %d pages/hr (~%d WPM)",
        title,
        _("Duration"), em, es,
        _("Pages Read"), pages_read, words_read,
        _("Average Pace"), pages_per_hr, est_wpm
    )

    UIManager:show(ConfirmBox:new{
        text = summary,
        ok_text = _("Start Another Sprint"),
        cancel_text = _("Done"),
        ok_callback = function()
            self:onSprintLockLaunch()
        end,
    })
    collectgarbage("step", 20)
end

function SprintLock:onSuspend()
    if self.active then
        self:endSprint(true, true)
    end
end

function SprintLock:onCloseDocument()
    if self.active then
        self:endSprint(true, true)
    end
end

return SprintLock

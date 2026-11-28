--@ module = true
-- In-game info and buttons for the Dwarven Slavery mod, drawn on DF's own
-- screens with DFHack's overlay framework. Registered in slavery.lua.
-- Players can move or disable these with gui/overlay.
--
-- DF's sheets are right-side panels whose layout shifts with the window size,
-- so each widget finds a known piece of DF's text on screen ("Overview",
-- "Squad:", "Resident", "Weight:") and positions itself relative to it, the same
-- way DFHack's own mood overlay does. Until it has found its anchor (or if the
-- player has moved it with gui/overlay), it stays hidden or where it was put.

local gui = require('gui')
local widgets = require('gui.widgets')
local overlay = require('plugins.overlay')
local core = reqscript('internal/slavery/core')

local view_sheets = df.global.game.main_interface.view_sheets

-- e.g. "the Humans of The Nation of Reason", or 'parts unknown'
function civ_label(civ_id)
    local en = df.historical_entity.find(tonumber(civ_id) or -1)
    if not en then return 'parts unknown' end
    local name = dfhack.translation.translateName(en.name, true)
    local race = ''
    if en.race >= 0 then
        race = dfhack.units.getRaceNamePluralById(en.race):gsub('^%l', string.upper)
    end
    if race ~= '' and name ~= '' then return ('the %s of %s'):format(race, name) end
    return name ~= '' and name or race
end

local function capitalize(s)
    return (s:gsub('^%l', string.upper))
end

local function act(ok, err)
    if not ok and err then dfhack.gui.showAnnouncement(err, COLOR_LIGHTRED) end
end

---------------------------------------------------------------------------
-- finding DF's own text on screen

local function row_text(y, x1, x2)
    local chars = {}
    for x = x1, x2 do
        local tile = dfhack.screen.readTile(x, y)
        local ch = tile and tile.ch or 0
        chars[#chars + 1] = (ch > 31 and ch < 127) and string.char(ch) or ' '
    end
    return table.concat(chars)
end

-- screen position of `text` in rows y1..y2, searching only the right-hand
-- `width` columns (where DF's sheets are). returns x, y or nil
local function find_text(text, y1, y2, width)
    local sw, sh = dfhack.screen.getWindowSize()
    local x1 = math.max(0, sw - (width or 110))
    for y = math.max(0, y1), math.min(sh - 1, y2) do
        local s = row_text(y, x1, sw - 1):find(text, 1, true)
        if s then return x1 + s - 1, y end
    end
end

local function window_key()
    local sw, sh = dfhack.screen.getWindowSize()
    return sw * 10000 + sh
end

-- true if the player dragged this widget somewhere with gui/overlay
local function user_moved(widget)
    local config = overlay.get_state().config[widget.name]
    return config and config.pos
        and (config.pos.x ~= widget.default_pos.x or config.pos.y ~= widget.default_pos.y)
end

local function place(widget, l, t, w, h)
    local f = widget.frame
    if f.l == l and f.t == t and f.w == w and f.h == h then return end
    f.l, f.t, f.r, f.b, f.w, f.h = l, t, nil, nil, w, h
    widget:updateLayout(gui.ViewRect{rect=gui.get_interface_rect()})
end

-- where things are on a creature sheet's Overview tab. Cached per window
-- size, because once we paint over "Resident" it can no longer be found.
sheet_layout = sheet_layout or {}

local function get_sheet_layout()
    local key = window_key()
    if sheet_layout.key ~= key then sheet_layout = {key=key} end
    local L = sheet_layout
    if not L.top then
        local ox, oy = find_text('Overview', 3, 30)
        if not ox then return nil end
        -- (not `ox and find_text(...)`: that would keep only the first result)
        local sx, sy = find_text('Squad:', oy + 1, oy + 40)
        if not sx then
            -- visitors and captives have no "Squad:" line. The sheet's boxes
            -- sit at fixed offsets from the Overview tab (DFHack's mood overlay
            -- relies on the same), so use those, but don't cache the guess
            return {left=ox - 2, top=oy + 16, divider=ox + 27, overview_y=oy}
        end
        -- the empty box left of "Squad:" (left edge as DFHack's mood overlay uses it)
        L.left, L.top, L.divider, L.overview_y = ox - 2, sy, sx - 1, oy
    end
    return L
end

-- the "Resident" (or "Citizen") / "No official position" lines (searched for only on a
-- slave's sheet, so we never cache a noble's or visitor's layout)
local function get_citizen_label(L)
    if not L.citizen_x then
        -- slaves are kept out of the fort's government, so DF says "Resident"
        -- ("Citizen" for a moment after an older version of the mod)
        local cx, cy = find_text('Resident', L.overview_y + 1, L.top - 1)
        if not cx then cx, cy = find_text('Citizen', L.overview_y + 1, L.top - 1) end
        if not cx or cx < L.divider then return nil end
        L.citizen_x, L.citizen_y = cx, cy
    end
    return L.citizen_x, L.citizen_y
end

---------------------------------------------------------------------------
-- creature sheet: who they are as a slave or captive, plus a button

local function sheet_unit()
    return df.unit.find(view_sheets.active_id)
end

-- 'slave', 'captive', or nil (nothing to show)
local function sheet_mode()
    if not core.started then return nil end
    local unit = sheet_unit()
    if not unit then return nil end
    if core.is_slave(unit) then return 'slave' end
    if (unit.flags1.caged or unit.flags1.chained) and core.can_enslave(unit, false) then
        return 'captive'
    end
end

SlaveSheetOverlay = defclass(SlaveSheetOverlay, overlay.OverlayWidget)
SlaveSheetOverlay.ATTRS{
    desc='On a creature\'s sheet, shows whether they are your slave or a captive and where they came from, with Enslave/Free buttons.',
    default_pos={x=-60, y=27},
    default_enabled=true,
    version=2,
    viewscreens={'dwarfmode/ViewSheets/UNIT/Overview'},
    frame={w=29, h=6},
    overlay_onupdate_max_freq_seconds=0,
}

function SlaveSheetOverlay:init()
    self:addviews{
        widgets.Label{
            view_id='text',
            frame={t=0, l=0, r=0, b=1},
            auto_height=false,
            text='',
        },
        widgets.HotkeyLabel{
            frame={b=0, l=0},
            key='CUSTOM_CTRL_E',
            label='Enslave this captive',
            auto_width=true,
            visible=function() return sheet_mode() == 'captive' end,
            on_activate=function() act(core.enslave(sheet_unit())) end,
        },
        widgets.HotkeyLabel{
            frame={b=0, l=0},
            key='CUSTOM_CTRL_F',
            label='Free this slave',
            auto_width=true,
            visible=function() return sheet_mode() == 'slave' end,
            on_activate=function() act(core.free(sheet_unit())) end,
        },
    }
end

function SlaveSheetOverlay:overlay_onupdate()
    if user_moved(self) then
        self.anchored = true
        return
    end
    if not sheet_mode() then return end
    local L = get_sheet_layout()
    if not L then return end
    place(self, L.left, L.top, math.max(20, L.divider - L.left - 1), 6)
    self.anchored = true
end

-- the info lines, wrapped to the box: {{text=, pen=}, ...}
function SlaveSheetOverlay:lines(mode, unit, width)
    local paragraphs
    if mode == 'slave' then
        local _, lacking = core.treatment(unit)
        local care = core.treatment_word(unit)
        if #lacking > 0 then care = care .. ', needs ' .. table.concat(lacking, ', ') end
        paragraphs = {
            {('SLAVE of %s.'):format(civ_label(df.global.plotinfo.civ_id)), COLOR_YELLOW},
            {('Taken from %s.'):format(civ_label(core.get_record(unit).orig_civ)), COLOR_GREY},
            {('%s, %s.'):format(capitalize(core.temperament_word(unit)), care), COLOR_GREY},
        }
    else
        paragraphs = {
            {'CAPTIVE, held in your fortress.', COLOR_LIGHTCYAN},
            {('Of %s.'):format(civ_label(unit.civ_id)), COLOR_GREY},
        }
    end
    local out = {}
    for _, p in ipairs(paragraphs) do
        for _, line in ipairs(p[1]:wrap(width, {return_as_table=true})) do
            if #out < 5 then table.insert(out, {text=line, pen=p[2]}) end
        end
    end
    return out
end

function SlaveSheetOverlay:onRenderBody(dc)
    local mode, unit = sheet_mode(), sheet_unit()
    local key = mode and table.concat{mode, unit.id, core.treatment_word(unit), self.frame.w} or ''
    -- only rewrite the label when it changes; setText forces a relayout
    if key ~= self.last_key then
        self.last_key = key
        local text = {}
        if mode then
            for _, line in ipairs(self:lines(mode, unit, self.frame.w)) do
                table.insert(text, line)
                table.insert(text, NEWLINE)
            end
        end
        self.subviews.text:setText(text)
    end
    SlaveSheetOverlay.super.onRenderBody(self, dc)
end

function SlaveSheetOverlay:render(dc)
    if not self.anchored or not sheet_mode() then return end
    SlaveSheetOverlay.super.render(self, dc)
end

function SlaveSheetOverlay:onInput(keys)
    if not self.anchored or not sheet_mode() then return false end
    return SlaveSheetOverlay.super.onInput(self, keys)
end

---------------------------------------------------------------------------
-- creature sheet: "Resident" -> "Slave", "No official position" -> "Property of the fort"

SlaveLabelOverlay = defclass(SlaveLabelOverlay, overlay.OverlayWidget)
SlaveLabelOverlay.ATTRS{
    desc='On a slave\'s sheet, shows "Slave" and "Property of the fort" where DF says "Resident" and "No official position".',
    default_pos={x=-35, y=18},
    default_enabled=true,
    version=1,
    viewscreens={'dwarfmode/ViewSheets/UNIT/Overview'},
    frame={w=20, h=2},
    frame_background=gui.CLEAR_PEN, -- blank out DF's text underneath before drawing ours
    overlay_onupdate_max_freq_seconds=0,
}

function SlaveLabelOverlay:init()
    self:addviews{
        widgets.Label{
            frame={t=0, l=0},
            text={
                {text='Slave', width=20, pen=COLOR_YELLOW}, NEWLINE,
                {text='Property of the fort', width=20, pen=COLOR_GREY},
            },
        },
    }
end

function SlaveLabelOverlay:overlay_onupdate()
    if sheet_mode() ~= 'slave' then return end
    local L = get_sheet_layout()
    if not L then return end
    local x, y = get_citizen_label(L)
    if not x then return end
    place(self, x, y, 20, 2)
    self.anchored = true
end

function SlaveLabelOverlay:render(dc)
    if not self.anchored or sheet_mode() ~= 'slave' then return end
    SlaveLabelOverlay.super.render(self, dc)
end

---------------------------------------------------------------------------
-- cage sheet: the prisoner inside (DF's cage sheet doesn't list them), plus a button

local function cage_prisoner()
    if not core.started then return nil end
    local unit = core.get_selected_unit()
    if unit and unit.flags1.caged and core.can_enslave(unit, false) then return unit end
end

CageOverlay = defclass(CageOverlay, overlay.OverlayWidget)
CageOverlay.ATTRS{
    desc='On a cage\'s sheet, shows the prisoner inside with an Enslave button.',
    default_pos={x=-60, y=10},
    default_enabled=true,
    version=2,
    viewscreens={'dwarfmode/ViewSheets/ITEM'},
    frame={w=56, h=2},
    overlay_onupdate_max_freq_seconds=0,
}

function CageOverlay:init()
    self:addviews{
        widgets.Label{
            frame={t=0, l=0},
            text={{text=function() return self:line() end, pen=COLOR_LIGHTCYAN}},
        },
        widgets.HotkeyLabel{
            frame={t=1, l=0},
            key='CUSTOM_CTRL_E',
            label='Enslave this prisoner',
            auto_width=true,
            on_activate=function() act(core.enslave(cage_prisoner())) end,
        },
    }
end

function CageOverlay:overlay_onupdate()
    if user_moved(self) then
        self.anchored = true
        return
    end
    if not cage_prisoner() then return end
    local key = window_key()
    if self.layout_key == key and self.anchored then return end
    -- below "Weight: ..." comes a blank line and the one-line description
    local wx, wy = find_text('Weight:', 1, 20)
    if not wx then return end
    self.layout_key = key
    place(self, wx - 5, wy + 5, 56, 2)
    self.anchored = true
end

function CageOverlay:line()
    local unit = cage_prisoner()
    if not unit then return '' end
    return ('Prisoner: %s, of %s'):format(core.name_of(unit), civ_label(unit.civ_id))
end

function CageOverlay:render(dc)
    if not self.anchored or not cage_prisoner() then return end
    CageOverlay.super.render(self, dc)
end

function CageOverlay:onInput(keys)
    if not self.anchored or not cage_prisoner() then return false end
    return CageOverlay.super.onInput(self, keys)
end

-- Window for the Dwarven Slavery mod.
--[====[
gui/slavery
===========

Tags: fort | gameplay | units | interface

Point-and-click window for the Dwarven Slavery mod.

- The **Captives** list shows every caged or chained prisoner on the map that
  can be enslaved. Click one to go to it; double-click (or shift-click, or
  Shift+Enter) to enslave it.
- Or select a creature, a cage, or a cage trap in the game and use the
  buttons at the top.
- Set your citizens' stance on slavery, unrest, and the burrow slaves are
  confined to.
- The **Slaves** list shows your slaves and their mood. Press Enter or
  double-click one to zoom to them.

Usage
-----

    gui/slavery
]====]

local gui = require('gui')
local widgets = require('gui.widgets')
local core = reqscript('internal/slavery/core')

local REFRESH_MS = 1000

local STANCE_OPTIONS = {
    {label="Own people's law", value='default', pen=COLOR_GREY},
    {label='Accept slavery', value='accept', pen=COLOR_YELLOW},
    {label='Oppose slavery', value='oppose', pen=COLOR_LIGHTGREEN},
}

local DIFFICULTY_OPTIONS = {
    {label='Easy', value='easy', pen=COLOR_LIGHTGREEN},
    {label='Normal', value='normal', pen=COLOR_YELLOW},
    {label='Hard', value='hard', pen=COLOR_LIGHTRED},
}

local DIFFICULTY_BLURBS = {
    easy='Slaves sour slowly; rebels fight alone, bare-handed.',
    normal='Rebels grab nearby weapons; unhappy slaves may join them.',
    hard='Slaves break fast; uprisings are frequent and armed.',
}

local function option_index(options, value)
    for i, opt in ipairs(options) do
        if opt.value == value then return i end
    end
    return 1
end

local function burrow_options()
    local opts = {{label='(none)', value=-1}}
    for _, b in ipairs(df.global.plotinfo.burrows.list) do
        table.insert(opts, {label=core.burrow_name(b), value=b.id})
    end
    return opts
end

local function selected_unit()
    return core.get_selected_unit()
end

local function unit_pos(unit)
    local x, y, z = dfhack.units.getPosition(unit)
    if x then return xyz2pos(x, y, z) end
end

---------------------------------------------------------------------------

SlaveryWindow = defclass(SlaveryWindow, widgets.Window)
SlaveryWindow.ATTRS{
    frame_title='Dwarven Slavery',
    frame={w=58, h=41, r=2, t=14},
    resizable=true,
    resize_min={w=50, h=33},
}

function SlaveryWindow:init()
    self.message = ''
    self.next_refresh_ms = 0
    self.captive_count = 0

    local burrows = burrow_options()

    self:addviews{
        widgets.Label{
            frame={t=0, l=0},
            text={
                'Selected: ',
                {text=function() return self:selected_tag() end,
                 pen=function() return self:selected_pen() end},
            },
        },
        widgets.Label{
            frame={t=1, l=2},
            text={{text=function() return self:selected_name() end,
                   pen=function() return self:selected_pen() end}},
        },
        widgets.Label{
            frame={t=2, l=2},
            text={{text=function() return self:selected_treatment() end,
                   pen=function() return self:selected_treatment_pen() end}},
        },
        widgets.HotkeyLabel{
            frame={t=3, l=0},
            key='CUSTOM_E',
            label='Enslave selected captive',
            on_activate=function() self:do_enslave(selected_unit(), false) end,
            enabled=function() return core.can_enslave(selected_unit(), false) end,
        },
        widgets.HotkeyLabel{
            frame={t=4, l=0},
            key='CUSTOM_SHIFT_E',
            label='Force-enslave (skip captive check)',
            on_activate=function() self:do_enslave(selected_unit(), true) end,
            enabled=function() return core.can_enslave(selected_unit(), true) end,
        },
        widgets.HotkeyLabel{
            frame={t=5, l=0},
            key='CUSTOM_F',
            label='Free selected slave',
            on_activate=function() self:do_free(selected_unit()) end,
            enabled=function() return core.is_slave(selected_unit()) end,
        },
        widgets.Divider{
            frame={t=7, h=1},
            frame_style_l=false,
            frame_style_r=false,
        },
        widgets.CycleHotkeyLabel{
            view_id='stance',
            frame={t=8, l=0},
            key='CUSTOM_D',
            label='Your citizens:',
            options=STANCE_OPTIONS,
            initial_option=option_index(STANCE_OPTIONS, core.state.ethic),
            on_change=function(value)
                core.set_ethic(value)
                self:set_message('Stance changed.', COLOR_WHITE)
            end,
        },
        widgets.WrappedLabel{
            view_id='stance_text',
            frame={t=9, l=2, h=2},
            text_pen=COLOR_GREY,
            text_to_wrap=function() return '-> ' .. core.stance_text() end,
        },
        widgets.ToggleHotkeyLabel{
            view_id='unrest',
            frame={t=12, l=0},
            key='CUSTOM_U',
            label='Unrest (escapes and revolts):',
            initial_option=core.state.unrest and 1 or 2,
            on_change=function(value) core.set_unrest(value) end,
        },
        widgets.CycleHotkeyLabel{
            view_id='burrow',
            frame={t=13, l=0},
            key='CUSTOM_B',
            label='Confine slaves to burrow:',
            options=burrows,
            initial_option=option_index(burrows, tonumber(core.state.burrow_id) or -1),
            on_change=function(value)
                local ok, err = core.set_burrow(value)
                if ok then
                    local b = core.slave_burrow()
                    self:set_message(not b and 'Slaves are no longer confined.'
                        or ('Slaves are confined to ' .. core.burrow_name(b) .. '.'), COLOR_WHITE)
                else
                    self:set_message(err, COLOR_LIGHTRED)
                end
            end,
        },
        widgets.CycleHotkeyLabel{
            view_id='difficulty',
            frame={t=14, l=0},
            key='CUSTOM_H',
            label='Difficulty:',
            options=DIFFICULTY_OPTIONS,
            initial_option=option_index(DIFFICULTY_OPTIONS, core.state.difficulty or 'normal'),
            on_change=function(value)
                core.set_difficulty(value)
                self:set_message(DIFFICULTY_BLURBS[value], COLOR_WHITE)
            end,
        },
        widgets.Divider{
            frame={t=16, h=1},
            frame_style_l=false,
            frame_style_r=false,
        },
        widgets.Label{
            frame={t=17, l=0},
            text={
                {text=function() return ('Captives: %d'):format(self.captive_count) end},
                {text='  (click: go to, double-click: enslave)', pen=COLOR_GREY},
            },
        },
        widgets.List{
            view_id='captives',
            frame={t=18, l=0, h=6},
            on_submit=function(_, choice) self:zoom_to(choice) end,
            on_submit2=function(_, choice) self:enslave_choice(choice) end,
            on_double_click=function(_, choice) self:enslave_choice(choice) end,
        },
        widgets.Label{
            frame={t=25, l=0},
            text={
                {text=function() return ('Slaves: %d'):format(core.slave_count()) end},
                {text='  (click: go to)', pen=COLOR_GREY},
            },
        },
        widgets.List{
            view_id='slaves',
            frame={t=26, l=0, b=3},
            on_submit=function(_, choice) self:zoom_to(choice) end,
            on_double_click=function(_, choice) self:zoom_to(choice) end,
        },
        widgets.WrappedLabel{
            view_id='message',
            frame={b=0, l=0, h=2},
            text_to_wrap=function() return self.message end,
        },
    }
    self:refresh_lists()
end

function SlaveryWindow:selected_tag()
    local unit = selected_unit()
    if not unit then return 'nothing (click a creature or a cage)' end
    if core.is_slave(unit) then
        return 'slave, ' .. core.mood_word(unit)
    elseif unit.flags1.caged or unit.flags1.chained then
        return 'captive'
    elseif dfhack.units.isCitizen(unit, true) then
        return 'citizen'
    end
    return 'not a captive'
end

function SlaveryWindow:selected_name()
    local unit = selected_unit()
    return unit and core.name_of(unit) or ''
end

-- for a selected slave: how they are kept, e.g. "neglected; needs bed, rest"
function SlaveryWindow:selected_treatment()
    local unit = selected_unit()
    if not unit or not core.is_slave(unit) then return '' end
    local _, lacking = core.treatment(unit)
    local text = core.treatment_word(unit)
    if #lacking > 0 then text = text .. '; needs ' .. table.concat(lacking, ', ') end
    return text
end

function SlaveryWindow:selected_treatment_pen()
    local unit = selected_unit()
    if not unit or not core.is_slave(unit) then return COLOR_GREY end
    local score = core.treatment(unit)
    if score >= 1 then return COLOR_LIGHTGREEN end
    if score >= 0.5 then return COLOR_YELLOW end
    return COLOR_LIGHTRED
end

function SlaveryWindow:selected_pen()
    local unit = selected_unit()
    if not unit then return COLOR_GREY end
    if core.is_slave(unit) then return COLOR_YELLOW end
    if unit.flags1.caged or unit.flags1.chained then return COLOR_LIGHTCYAN end
    return COLOR_WHITE
end

-- wrapped labels only re-wrap on layout, so refresh the layout after changes
function SlaveryWindow:set_message(text, pen)
    self.message = text or ''
    self.subviews.message.text_pen = pen or COLOR_WHITE
    self:updateLayout()
end

function SlaveryWindow:do_enslave(unit, force)
    local name = unit and core.name_of(unit)
    local ok, err = core.enslave(unit, {force=force})
    if ok then
        self:set_message(core.name_of(unit) .. ' has been enslaved.', COLOR_YELLOW)
    else
        self:set_message(err or ('Could not enslave ' .. (name or 'that creature') .. '.'), COLOR_LIGHTRED)
    end
    self:refresh_lists()
end

function SlaveryWindow:do_free(unit)
    local ok, err = core.free(unit)
    if ok then
        self:set_message(core.name_of(unit) .. ' is free.', COLOR_LIGHTGREEN)
    else
        self:set_message(err, COLOR_LIGHTRED)
    end
    self:refresh_lists()
end

function SlaveryWindow:enslave_choice(choice)
    if not choice then return end
    local unit = df.unit.find(choice.unit_id)
    if not unit then
        self:set_message('That captive is gone.', COLOR_LIGHTRED)
        self:refresh_lists()
        return
    end
    self:do_enslave(unit, false)
end

function SlaveryWindow:refresh_lists()
    local captives = {}
    for _, u in ipairs(core.list_captives()) do
        table.insert(captives, {
            text={
                {text=core.name_of(u), width=30},
                ' ',
                {text=dfhack.units.getRaceName(u), pen=COLOR_LIGHTCYAN},
            },
            unit_id=u.id,
        })
    end
    self.subviews.captives:setChoices(captives)
    self.captive_count = #captives

    local slaves = {}
    for _, s in ipairs(core.list_slaves()) do
        local text
        if s.unit then
            text = {
                {text=core.name_of(s.unit), width=26},
                ' ',
                {text=dfhack.units.getRaceName(s.unit), width=8, pen=COLOR_GREY},
                ' ',
                {text=core.mood_word(s.unit), width=9, pen=COLOR_YELLOW},
                ' ',
                {text=core.temperament_word(s.unit), pen=COLOR_GREY},
            }
        else
            text = {{text=(s.rec.name or '?') .. ' (not on the map)', pen=COLOR_GREY}}
        end
        table.insert(slaves, {text=text, unit_id=s.id})
    end
    self.subviews.slaves:setChoices(slaves)

    self.next_refresh_ms = dfhack.getTickCount() + REFRESH_MS
end

function SlaveryWindow:zoom_to(choice)
    if not choice then return end
    local unit = df.unit.find(choice.unit_id)
    local pos = unit and unit_pos(unit)
    if pos then
        dfhack.gui.revealInDwarfmodeMap(pos, true, true)
    end
end

function SlaveryWindow:onRenderFrame(dc, rect)
    if dfhack.getTickCount() >= (self.next_refresh_ms or 0) then
        self:refresh_lists()
    end
    SlaveryWindow.super.onRenderFrame(self, dc, rect)
end

---------------------------------------------------------------------------

SlaveryScreen = defclass(SlaveryScreen, gui.ZScreen)
SlaveryScreen.ATTRS{
    focus_path='slavery',
}

function SlaveryScreen:init()
    self:addviews{SlaveryWindow{}}
end

function SlaveryScreen:onDismiss()
    view = nil
end

if not core.in_fort() then
    qerror('gui/slavery needs a loaded fortress.')
end
if not core.mod_active() then
    qerror('Dwarven Slavery is not active in this world. Activate the mod when you create a world.')
end
core.ensure_started()

view = view and view:raise() or SlaveryScreen{}:show()

-- Enslave captives and manage your fortress's slaves (Dwarven Slavery mod).
--@ module = true
--@ enable = true
--[====[
slavery
=======

Tags: fort | gameplay | units

Part of the Dwarven Slavery mod. Enslave captured prisoners, choose whether
your citizens accept slavery, and manage the slaves you keep. Slaves work like
citizens but are barred from noble positions, offices and the military. They
grow stressed over time and may escape or revolt.

For a point-and-click window, run ``gui/slavery``.

Usage
-----

    slavery [status]
    slavery list
    slavery enslave [--unit <id>] [--force]
    slavery free [--unit <id>]
    slavery ethic accept|oppose|default
    slavery difficulty easy|normal|hard
    slavery unrest on|off
    slavery burrow <burrow name>|none
    slavery tick
    enable slavery
    disable slavery

Commands
--------

``status``
    Show settings and a summary (the default).
``list``
    List your slaves and their mood, and any captives you could enslave.
``enslave``
    Enslave the selected creature, or the prisoner in the selected cage (or
    ``--unit <id>``). It must be a caged or chained sapient captive unless
    ``--force`` is given.
``free``
    Free the selected slave. They become an ordinary citizen.
``ethic``
    Set whether your citizens accept slavery. ``default``: each judges by
    their own people's law (vanilla dwarves and elves oppose it, humans
    and goblins accept it). ``accept`` or ``oppose`` decide for everyone.
``difficulty``
    How hard slaves are to keep. ``easy``: slaves grow unhappy slowly, unrest
    is rare, rebels fight bare-handed and alone. ``normal``: defiant slaves
    break within a season or so, rebels grab nearby weapons and other unhappy
    slaves may join them. ``hard``: faster, more frequent, and bigger uprisings.
``unrest``
    Turn slave escapes and revolts on or off.
``burrow``
    Confine all slaves to the named burrow, or ``none``.
``tick``
    Run the once-a-day upkeep right now (for testing).
]====]

local argparse = require('argparse')
local core = reqscript('internal/slavery/core')
local overlays = reqscript('internal/slavery/overlays')

-- in-game buttons and info on creature and cage sheets (see gui/overlay)
OVERLAY_WIDGETS = {
    sheet=overlays.SlaveSheetOverlay,
    sheetlabel=overlays.SlaveLabelOverlay,
    cage=overlays.CageOverlay,
}

function isEnabled()
    return core.is_enabled()
end

dfhack.onStateChange[core.GLOBAL_KEY] = function(sc)
    core.on_state_change(sc)
    if sc == SC_MAP_UNLOADED then
        -- stop listening; if the next world also has the mod active, DFHack
        -- reloads this script and the hook is registered again
        dfhack.onStateChange[core.GLOBAL_KEY] = nil
    end
end

-- covers the case where this script is first loaded after the map is up
if core.in_fort() then
    core.ensure_started()
end

if dfhack_flags.module then
    return
end

---------------------------------------------------------------------------
-- command line

if not core.in_fort() then
    qerror('slavery needs a loaded fortress.')
end
if not core.mod_active() then
    qerror('Dwarven Slavery is not active in this world. Activate the mod when you create a world.')
end
core.ensure_started()

local function fail(ok, msg)
    if not ok then qerror(dfhack.df2console(msg or 'failed')) end
end

if dfhack_flags.enable then
    fail(core.set_enabled(dfhack_flags.enable_state))
    print('Dwarven Slavery is now ' .. (dfhack_flags.enable_state and 'enabled' or 'disabled') .. '.')
    return
end

local opts = {help=false, force=false, unit=nil}
local positionals = argparse.processArgsGetopt({...}, {
    {'h', 'help', handler=function() opts.help = true end},
    {'f', 'force', handler=function() opts.force = true end},
    {'u', 'unit', hasArg=true,
     handler=function(arg) opts.unit = argparse.nonnegativeInt(arg, 'unit') end},
})

local cmd = positionals[1] or 'status'
if opts.help or cmd == 'help' then
    print(dfhack.script_help())
    return
end

local function target_unit()
    local unit
    if opts.unit then
        unit = df.unit.find(opts.unit)
        if not unit then qerror('No unit with id ' .. opts.unit .. '.') end
    else
        unit = core.get_selected_unit()
        if not unit then qerror('Select a creature or a cage first, or pass --unit <id>.') end
    end
    return unit
end

local function on_off(word)
    if word == 'on' or word == 'true' or word == 'yes' then return true end
    if word == 'off' or word == 'false' or word == 'no' then return false end
    qerror('Expected on or off.')
end

local function print_status()
    local s = core.state
    local b = core.slave_burrow()
    local burrow = b and core.burrow_name(b) or '(none)'
    if not b and (tonumber(s.burrow_id) or -1) >= 0 then burrow = '(deleted burrow)' end
    print(('Dwarven Slavery is %s.'):format(s.enabled and 'enabled' or 'DISABLED'))
    print('Your citizens: ' .. dfhack.df2console(core.stance_text()))
    print('Difficulty:    ' .. (s.difficulty or 'normal'))
    print('Unrest:        ' .. (s.unrest and 'on (slaves may escape or revolt)' or 'off'))
    print('Slave burrow:  ' .. dfhack.df2console(burrow))
    print('Slaves:        ' .. core.slave_count())
    local st = s.stats
    print(('Totals:        %d enslaved, %d freed, %d escaped, %d revolted, %d died')
        :format(st.enslaved or 0, st.freed or 0, st.escaped or 0, st.revolted or 0, st.died or 0))
end

local function print_list()
    local captives = core.list_captives()
    if #captives > 0 then
        print('Captives you could enslave:')
        for _, u in ipairs(captives) do
            print(('%6d  %-40s %s'):format(u.id, dfhack.df2console(core.name_of(u)),
                dfhack.df2console(dfhack.units.getRaceName(u))))
        end
        print('')
    end
    local slaves = core.list_slaves()
    if #slaves == 0 then
        print('You have no slaves.')
        return
    end
    print('Slaves:')
    for _, s in ipairs(slaves) do
        if s.unit then
            local _, lacking = core.treatment(s.unit)
            print(('%6d  %-40s %-10s %-10s %-8s %s%s'):format(s.id,
                dfhack.df2console(core.name_of(s.unit)),
                dfhack.df2console(dfhack.units.getRaceName(s.unit)),
                core.mood_word(s.unit), core.temperament_word(s.unit),
                core.treatment_word(s.unit),
                #lacking > 0 and (' (needs ' .. table.concat(lacking, ', ') .. ')') or ''))
        else
            print(('%6d  %-40s (not on the map)'):format(s.id, s.rec.name or '?'))
        end
    end
end

if cmd == 'status' then
    print_status()
elseif cmd == 'list' then
    print_list()
elseif cmd == 'enslave' then
    fail(core.enslave(target_unit(), {force=opts.force}))
elseif cmd == 'free' then
    fail(core.free(target_unit()))
elseif cmd == 'ethic' or cmd == 'stance' then
    if positionals[2] then
        fail(core.set_ethic(positionals[2]))
    end
    print('Your citizens: ' .. dfhack.df2console(core.stance_text()))
elseif cmd == 'difficulty' then
    if positionals[2] then
        fail(core.set_difficulty(positionals[2]))
    end
    print('Difficulty is ' .. (core.state.difficulty or 'normal') .. '.')
elseif cmd == 'unrest' then
    if positionals[2] then
        core.set_unrest(on_off(positionals[2]))
    end
    print('Unrest is ' .. (core.state.unrest and 'on' or 'off') .. '.')
elseif cmd == 'burrow' then
    local name = table.concat(positionals, ' ', 2)
    if name ~= '' then
        fail(core.set_burrow(name))
    end
    local b = core.slave_burrow()
    print('Slave burrow: ' .. (b and dfhack.df2console(core.burrow_name(b)) or '(none)'))
elseif cmd == 'tick' then
    core.daily()
    print('Ran daily upkeep.')
else
    qerror('Unknown command "' .. cmd .. '". Run "slavery help" for usage.')
end

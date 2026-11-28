--@ module = true
-- Core logic for the Dwarven Slavery mod. Used by the `slavery` command and
-- the `gui/slavery` window; not meant to be run directly.

local utils = require('utils')
local repeatUtil = require('repeat-util')
local scriptmanager = require('script-manager')
local makeown = reqscript('makeown')
local addThought = reqscript('add-thought')
local linkUtils = reqscript('internal/emigration/unit-link-utils')

GLOBAL_KEY = 'dwarf_slavery'
MOD_ID = 'dwarf_slavery' -- must match [ID:...] in info.txt
local STATE_VERSION = 1

-- Balance knobs. Stress is DF's internal stress score (higher = more
-- stressed; 10000+ is unhappy, 25000+ miserable, 50000+ breaking).
-- One in-game day is 1200 ticks.
TUNING = {
    slave_enslaved_stress = 5000,   -- one-off, for the newly enslaved
    slave_daily_stress = 300,       -- every day, for an average slave (x defiance x difficulty)
    witness_enslave_stress = 2500,  -- one-off, objecting citizens (x conscience)
    witness_daily_stress = 120,     -- every day, objecting citizens (x conscience x sqrt(#slaves))
    escape_chance_by_stress_cat = {[0]=4, [1]=1, [2]=0.25}, -- % per day by stress category (0 = worst), x difficulty
    confined_escape_multiplier = 0.5,  -- slaves kept in the slave burrow escape less
    well_kept_ceiling = 9000,          -- the mod never pushes a well-kept slave past this (unhappy is 10000)
}

-- Difficulty presets: how hard slaves are to keep.
--   stress:    multiplier on the daily stress slaves accumulate
--   unrest:    multiplier on the daily chance of escape/revolt
--   armed:     rebels seize a weapon lying within weapon_radius tiles
--   uprisings: other unhappy slaves may join a revolt (join = chance multiplier)
DIFFICULTY_ORDER = {'easy', 'normal', 'hard'}
DIFFICULTIES = {
    easy={stress=0.5, unrest=0.5, armed=false, weapon_radius=0, uprisings=false, join=0},
    normal={stress=1.0, unrest=1.0, armed=true, weapon_radius=12, uprisings=true, join=1.0},
    hard={stress=1.5, unrest=2.0, armed=true, weapon_radius=20, uprisings=true, join=1.5},
}

-- Reactions show up in a unit's thoughts as "<emotion> due to <syndrome name>",
-- using syndromes defined (but never given to anyone) in the mod's raws
-- (objects/inorganic_dwarf_slavery.txt). DF has no fitting built-in thoughts:
-- the closest ones read "after abducting somebody" or "that a criminal could not
-- be properly punished". The first emotion that exists in this DF version is used.
-- Worlds created before these raws existed get no thought, only the stress.
local REACTIONS = {
    enslaved = {syndrome='enslavement',                -- "She was in despair due to enslavement."
                emotions={'DESPAIR', 'HOPELESSNESS', 'MISERY', 'ANGER'}},
    freed = {syndrome='emancipation',                  -- "She felt free due to emancipation."
             emotions={'FREEDOM', 'RELIEF', 'JOY'}},
    disapprove = {syndrome='the slavery practiced here', -- "She felt indignant due to the slavery practiced here."
                  emotions={'RIGHTEOUS_INDIGNATION', 'OUTRAGE', 'DISGUST', 'ANGER'}},
}

-- syndrome name -> id (or false if this world's raws don't have it); reset on load
syndrome_ids = {}

local function syndrome_id(name)
    if syndrome_ids[name] == nil then
        syndrome_ids[name] = false
        for _, syn in ipairs(df.global.world.raws.mat_table.syndromes.all) do
            if syn.syn_name == name then
                syndrome_ids[name] = syn.id
                break
            end
        end
    end
    return syndrome_ids[name] or nil
end

-- ethic_response values that count as "this civilization is fine with slavery"
local ACCEPTING_RESPONSES = utils.invert{
    'NOT_APPLICABLE', 'ACCEPTABLE', 'PERSONAL_MATTER', 'REQUIRED',
    'JUSTIFIED_IF_NO_REPERCUSSIONS', 'JUSTIFIED_IF_GOOD_REASON', 'ONLY_IF_SANCTIONED',
}

local SlaveLink = df.histfig_entity_link_slavest
local FormerSlaveLink = df.histfig_entity_link_former_slavest
local LINK_TYPE = df.histfig_entity_link_type

---------------------------------------------------------------------------
-- state

local function default_state()
    return {
        version=STATE_VERSION,
        enabled=true,
        ethic='default',   -- 'default' | 'accept' | 'oppose'
        difficulty='normal', -- see DIFFICULTIES
        unrest=true,
        burrow_id=-1,      -- id of the burrow slaves are confined to (-1 = none)
        slaves={},         -- [tostring(unit_id)] = {hf=, orig_civ=, name=, year=, tick=}
        stats={enslaved=0, freed=0, escaped=0, revolted=0, died=0},
    }
end

state = state or default_state()
started = started or false

-- Lua's math.random restarts from the same seed every time DFHack runs a
-- command, so every roll (and every name DFHack generates) would come out the
-- same. Use DFHack's own generator, seeded from the clock, instead.
rng = rng or dfhack.random.new()

-- a random number in [0, 100)
local function roll_percent()
    return rng:drandom() * 100
end

function in_fort()
    return dfhack.isMapLoaded() and dfhack.world.isFortressMode()
end

-- true if the mod was activated for the loaded world (chosen at world creation)
function mod_active()
    local ok, mods = pcall(scriptmanager.get_active_mods)
    if not ok then return true end -- can't tell; don't block
    for _, m in ipairs(mods) do
        if m.id == MOD_ID then return true end
    end
    return false
end

function load_state()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(GLOBAL_KEY, {}))
    state.slaves = state.slaves or {}
    state.stats = state.stats or {}
end

function save_state()
    if in_fort() then
        dfhack.persistent.saveSiteData(GLOBAL_KEY, state)
    end
end

---------------------------------------------------------------------------
-- small helpers

function name_of(unit)
    return dfhack.units.getReadableName(unit)
end

local function announce(text, color)
    dfhack.gui.showAnnouncement(text, color or COLOR_WHITE)
    print(dfhack.df2console(text))
end

local function key_of(unit)
    return tostring(unit.id)
end

function get_record(unit)
    return unit and state.slaves[key_of(unit)] or nil
end

function is_slave(unit)
    return get_record(unit) ~= nil
end

function is_sapient(unit)
    local cf = unit.enemy.caste_flags
    return cf.CAN_SPEAK or cf.CAN_LEARN
end

local function personality_of(unit)
    local soul = unit.status.current_soul
    return soul and soul.personality or nil
end

local function facet(unit, name)
    local p = personality_of(unit)
    if not p then return 50 end
    local ok, v = pcall(function() return p.traits[df.personality_facet_type[name]] end)
    return (ok and tonumber(v)) or 50
end

local function add_stress(unit, amount)
    local p = personality_of(unit)
    amount = math.floor(amount)
    if p and amount ~= 0 then
        p.stress = p.stress + amount
    end
end

local function pick_enum(enum, names)
    for _, name in ipairs(names) do
        local v = enum[name]
        if v ~= nil then return v end
    end
end

local function add_reaction(unit, reaction, strength)
    if not personality_of(unit) then return end
    local syndrome = syndrome_id(reaction.syndrome)
    local emotion = pick_enum(df.emotion_type, reaction.emotions)
    if syndrome == nil or emotion == nil then return end
    -- severity 0: the emotion is shown in the unit's thoughts, stress is applied separately
    pcall(addThought.addEmotionToUnit, unit, df.unit_thought_type.Syndrome, emotion, 0,
        strength or 2, syndrome)
end

-- 0 (callous) .. ~1.4 (deeply compassionate)
function conscience(unit)
    local altruism = facet(unit, 'ALTRUISM')
    local cruelty = facet(unit, 'CRUELTY')
    return math.max(0, (altruism + (100 - cruelty)) / 100 - 0.6)
end

-- how hard a slave resists bondage: 0 (meek) .. 100 (defiant), average 50
function defiance(unit)
    return (facet(unit, 'BRAVERY') + facet(unit, 'ANGER_PROPENSITY')
            + facet(unit, 'PRIDE') + facet(unit, 'ASSERTIVENESS')) / 4
end

function temperament_word(unit)
    local d = defiance(unit)
    if d >= 62 then return 'defiant' end
    if d <= 38 then return 'meek' end
    return 'sullen'
end

-- the difficulty preset in effect
function difficulty()
    return DIFFICULTIES[state.difficulty] or DIFFICULTIES.normal
end

function set_difficulty(name)
    if not DIFFICULTIES[name] then
        return false, 'difficulty must be easy, normal, or hard'
    end
    state.difficulty = name
    save_state()
    return true
end

---------------------------------------------------------------------------
-- treatment: well-kept slaves resent their lot far less

local TICKS_PER_DAY = 1200
local TICKS_PER_YEAR = 403200
-- the same thresholds DF uses for "Hungry", "Thirsty" and "Drowsy"
local HUNGRY, THIRSTY, DROWSY = 50000, 25000, 57600
local ROUGH_SLEEP = utils.invert{'SleptFloor', 'SleptMud', 'SleptGrass', 'SleptRoughFloor',
    'SleptRocks', 'SleptIce', 'SleptDirt', 'SleptDriftwood'}

local function owns_bedroom(unit)
    for _, b in ipairs(unit.owned_buildings) do
        if df.building_bedst:is_instance(b) then return true end
        local ok, is_bedroom = pcall(function()
            return b:getType() == df.building_type.Civzone and b:getSubtype() == df.civzone_type.Bedroom
        end)
        if ok and is_bedroom then return true end
    end
    return false
end

local function slept_rough_recently(unit, days)
    local p = personality_of(unit)
    if not p then return false end
    local now = df.global.cur_year * TICKS_PER_YEAR + df.global.cur_year_tick
    for _, e in ipairs(p.emotions) do
        local name = df.unit_thought_type[e.thought]
        if name and ROUGH_SLEEP[name]
            and now - (e.year * TICKS_PER_YEAR + e.year_tick) <= days * TICKS_PER_DAY
        then
            return true
        end
    end
    return false
end

local function any_flag_set(bitfield)
    for _, v in pairs(bitfield) do
        if v == true then return true end
    end
    return false
end

-- true if the unit is actually hurt. DF keeps harmless wound records too (no
-- damage, pain or bleeding), so the mere presence of a wound doesn't count.
function needs_healing(unit)
    local body = unit.body
    if body.blood_max > 0 and body.blood_count < body.blood_max * 0.95 then return true end
    for _, wound in ipairs(body.wounds) do
        for _, part in ipairs(wound.parts) do
            if part.bleeding > 0 or part.pain > 0
                or any_flag_set(part.flags1) or any_flag_set(part.flags2)
            then
                return true
            end
        end
    end
    local ok, needs_care = pcall(function() return any_flag_set(unit.health.flags) end)
    return ok and needs_care or false
end

-- how well a slave is kept. returns a score from 0 (badly) to 1 (well), and
-- a list of what is lacking, e.g. {'bed', 'food & drink'}
function treatment(unit)
    local lacking = {}
    -- a bed of their own, or at least not sleeping on the floor (e.g. a dormitory)
    if not owns_bedroom(unit) and slept_rough_recently(unit, 3) then
        table.insert(lacking, 'bed')
    end
    local ok, c = pcall(function() return unit.counters2 end)
    if ok and c then
        if c.hunger_timer > HUNGRY or c.thirst_timer > THIRSTY then table.insert(lacking, 'food & drink') end
        if c.sleepiness_timer > DROWSY then table.insert(lacking, 'rest') end
    end
    if needs_healing(unit) then table.insert(lacking, 'healing') end
    return (4 - #lacking) / 4, lacking
end

function treatment_word(unit)
    local score = treatment(unit)
    if score >= 1 then return 'well kept' end
    if score >= 0.5 then return 'neglected' end
    return 'mistreated'
end

-- stress a slave gains per day: 0.3x (meek) .. 1.7x (defiant), times
-- difficulty; good treatment cuts it by up to 80%
function daily_slave_stress(unit)
    local pressure = 0.3 + 1.4 * defiance(unit) / 100
    local care = 1 - 0.8 * treatment(unit)
    return math.floor(TUNING.slave_daily_stress * pressure * care * difficulty().stress)
end

-- the stress the mod actually adds today. A well-kept slave is never pushed
-- past TUNING.well_kept_ceiling, just short of "unhappy": slavery alone won't
-- drive them to unrest, only real hardships (deaths, injuries, hunger...) can.
function daily_slave_gain(unit)
    local amount = daily_slave_stress(unit)
    if treatment(unit) >= 1 then
        local p = personality_of(unit)
        local room = TUNING.well_kept_ceiling - (p and p.stress or 0)
        amount = math.max(0, math.min(amount, room))
    end
    return amount
end

function stress_category(unit)
    local ok, cat = pcall(dfhack.units.getStressCategory, unit)
    return ok and cat or nil
end

---------------------------------------------------------------------------
-- finding captives

local function units_in_cage(item)
    local out = {}
    for _, ref in ipairs(item.general_refs) do
        if df.general_ref_contains_unitst:is_instance(ref) then
            local u = df.unit.find(ref.unit_id)
            if u then table.insert(out, u) end
        end
    end
    return out
end

-- cage items held by a building (a built cage or a cage trap)
local function cages_in_building(bld)
    local out = {}
    pcall(function()
        for _, ci in ipairs(bld.contained_items) do
            if df.item_cagest:is_instance(ci.item) then table.insert(out, ci.item) end
        end
    end)
    return out
end

-- the selected creature, or else a prisoner inside the selected cage / cage trap
function get_selected_unit()
    local unit = dfhack.gui.getSelectedUnit(true)
    if unit then return unit end
    local cages = {}
    local item = dfhack.gui.getSelectedItem(true)
    if item and df.item_cagest:is_instance(item) then table.insert(cages, item) end
    local bld = dfhack.gui.getSelectedBuilding(true)
    if bld then
        for _, c in ipairs(cages_in_building(bld)) do table.insert(cages, c) end
    end
    local fallback
    for _, cage in ipairs(cages) do
        for _, u in ipairs(units_in_cage(cage)) do
            if can_enslave(u, false) then return u end
            fallback = fallback or u
        end
    end
    return fallback
end

-- every caged or chained sapient prisoner on the map that could be enslaved
function list_captives()
    local out = {}
    for _, u in ipairs(df.global.world.units.active) do
        if (u.flags1.caged or u.flags1.chained) and can_enslave(u, false) then
            table.insert(out, u)
        end
    end
    return out
end

---------------------------------------------------------------------------
-- your citizens' stance on slavery

-- an entity raw's law on slavery, e.g. 'PUNISH_CAPITAL', or nil
local function raw_slavery_response(entity_raw)
    if not entity_raw then return nil end
    local ok, val = pcall(function() return entity_raw.ethic[df.ethic_type.SLAVERY] end)
    if not ok or val == nil then return nil end
    return df.ethic_response[val]
end

function civ_slavery_response()
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    return civ and raw_slavery_response(civ.entity_raw)
end

function civ_default_accepts()
    local resp = civ_slavery_response()
    return resp ~= nil and ACCEPTING_RESPONSES[resp] ~= nil
end

-- the fort-wide stance: your own civilization's law, unless overridden
function dwarves_accept()
    if state.ethic == 'accept' then return true end
    if state.ethic == 'oppose' then return false end
    return civ_default_accepts()
end

-- the law of the civilization type a race usually lives in (humans: acceptable,
-- elves: exile, ...). false when no civilization lists the race
race_responses = {}

local function race_slavery_response(race)
    if race_responses[race] == nil then
        race_responses[race] = false
        pcall(function()
            for _, raw in ipairs(df.global.world.raws.entities) do
                for _, cid in ipairs(raw.creature_ids) do
                    if cid == race then
                        race_responses[race] = raw_slavery_response(raw) or false
                        return
                    end
                end
            end
        end)
    end
    return race_responses[race] or nil
end

-- the law of the people a citizen comes from: your civilization's for your own
-- race, else the civilization they used to belong to, else their race's usual one
function own_people_response(unit)
    local ours = df.historical_entity.find(df.global.plotinfo.civ_id)
    if not ours or unit.race == ours.race then return civ_slavery_response() end
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if hf then
        for _, l in ipairs(hf.entity_links) do
            if df.histfig_entity_link_former_memberst:is_instance(l) then
                local en = df.historical_entity.find(l.entity_id)
                if en and en.type == df.historical_entity_type.Civilization and en.race == unit.race then
                    local resp = raw_slavery_response(en.entity_raw)
                    if resp then return resp end
                end
            end
        end
    end
    return race_slavery_response(unit.race) or civ_slavery_response()
end

local function was_enslaved(unit)
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if not hf or not FormerSlaveLink then return false end
    for _, l in ipairs(hf.entity_links) do
        if FormerSlaveLink:is_instance(l) and l.entity_id == df.global.plotinfo.civ_id then
            return true
        end
    end
    return false
end

-- whether this citizen is troubled by the slaves kept here. Accept/Oppose
-- settles it for everyone; by default each judges by their own people's law,
-- and someone who was once enslaved here always objects
function objects_to_slavery(unit)
    if state.ethic == 'accept' then return false end
    if state.ethic == 'oppose' then return true end
    if was_enslaved(unit) then return true end
    local resp = own_people_response(unit)
    return not (resp and ACCEPTING_RESPONSES[resp])
end

function set_ethic(mode)
    if mode ~= 'accept' and mode ~= 'oppose' and mode ~= 'default' then
        return false, 'stance must be accept, oppose, or default'
    end
    state.ethic = mode
    save_state()
    return true
end

local RESPONSE_WORDS = {
    NOT_APPLICABLE='no opinion', ACCEPTABLE='acceptable', PERSONAL_MATTER='a personal matter',
    REQUIRED='required', JUSTIFIED_IF_NO_REPERCUSSIONS='fine if nobody finds out',
    JUSTIFIED_IF_GOOD_REASON='fine with good reason', JUSTIFIED_IF_EXTREME_REASON='only in extremes',
    JUSTIFIED_IF_SELF_DEFENSE='only in self-defense', ONLY_IF_SANCTIONED='fine if sanctioned',
    MISGUIDED='misguided', SHUN='shunned', APPALLING='appalling',
    PUNISH_REPRIMAND='reprimanded', PUNISH_SERIOUS='severely punished',
    PUNISH_EXILE='punished by exile', PUNISH_CAPITAL='punished by death', UNTHINKABLE='unthinkable',
}

-- your civilization's law on slavery in plain words, e.g. "punished by death"
function civ_law_text()
    local resp = civ_slavery_response()
    if not resp then return 'unknown' end
    return RESPONSE_WORDS[resp] or resp:lower()
end

function stance_text()
    local verdict = dwarves_accept() and 'ACCEPT' or 'OPPOSE'
    if state.ethic == 'default' then
        return ('%s (your civilization\'s law: %s; other races follow their own)')
            :format(verdict, civ_law_text())
    end
    return ('%s (your choice; your civilization\'s law: %s)'):format(verdict, civ_law_text())
end

---------------------------------------------------------------------------
-- historical figure links and events

local function has_link(hf, cls, entity_id)
    for _, l in ipairs(hf.entity_links) do
        if cls:is_instance(l) and l.entity_id == entity_id then return true end
    end
    return false
end

local function link_event(add, entity_id, hf_id, link_type, position_id)
    if link_type == nil then return end
    local ev = add and df.history_event_add_hf_entity_linkst:new()
                    or df.history_event_remove_hf_entity_linkst:new()
    ev.year = df.global.cur_year
    ev.seconds = df.global.cur_year_tick
    ev.civ = entity_id
    ev.histfig = hf_id
    ev.link_type = link_type
    ev.position_id = position_id or -1
    ev.id = df.global.hist_event_next_id
    df.global.world.history.events:insert('#', ev)
    df.global.hist_event_next_id = df.global.hist_event_next_id + 1
end

-- replaces every link of class from_cls to entity_id with a link of class to_cls
local function convert_links(hf, entity_id, from_cls, to_cls)
    local changed = false
    for k = #hf.entity_links - 1, 0, -1 do
        local l = hf.entity_links[k]
        if from_cls:is_instance(l) and l.entity_id == entity_id then
            local nl = to_cls:new()
            nl.entity_id = entity_id
            nl.link_strength = l.link_strength
            hf.entity_links[k] = nl
            l:delete()
            changed = true
        end
    end
    return changed
end

local function remove_hf_from_entity(hf, entity_id)
    local en = df.historical_entity.find(entity_id)
    if not en then return end
    utils.erase_sorted(en.histfig_ids, hf.id)
    utils.erase_sorted(en.hist_figures, hf, 'id')
    if hf.nemesis_id >= 0 then
        utils.erase_sorted(en.nemesis_ids, hf.nemesis_id)
    end
end

-- Slaves are kept out of the fortress's site government: that membership is
-- what DF calls "Citizen" (and what offices and elections draw on). Without it
-- the sheet says "Resident", and they still work like anyone else. They stay
-- members of the civilization, which keeps them under your control.
local function leave_fort_government(hf, record_event)
    local gid = df.global.plotinfo.group_id
    local changed = false
    for k = #hf.entity_links - 1, 0, -1 do
        local l = hf.entity_links[k]
        if df.histfig_entity_link_memberst:is_instance(l) and l.entity_id == gid then
            hf.entity_links:erase(k)
            l:delete()
            changed = true
        end
    end
    if changed then
        remove_hf_from_entity(hf, gid)
        if record_event then link_event(false, gid, hf.id, LINK_TYPE.MEMBER) end
    end
    return changed
end

local function join_fort_government(hf)
    local gid = df.global.plotinfo.group_id
    local en = df.historical_entity.find(gid)
    if not en or has_link(hf, df.histfig_entity_link_memberst, gid) then return end
    local link = df.histfig_entity_link_memberst:new()
    link.entity_id = gid
    link.link_strength = 100
    hf.entity_links:insert('#', link)
    utils.insert_sorted(en.histfig_ids, hf.id)
    utils.insert_sorted(en.hist_figures, hf, 'id')
    if hf.nemesis_id >= 0 then utils.insert_sorted(en.nemesis_ids, hf.nemesis_id) end
    link_event(true, gid, hf.id, LINK_TYPE.MEMBER)
end

local function add_slave_link(hf, civ_id)
    if not SlaveLink or has_link(hf, SlaveLink, civ_id) then return end
    local link = SlaveLink:new()
    link.entity_id = civ_id
    link.link_strength = 100
    hf.entity_links:insert('#', link)
    link_event(true, civ_id, hf.id, LINK_TYPE.SLAVE)
end

local function end_slave_link(hf, civ_id)
    if not SlaveLink or not FormerSlaveLink then return end
    if convert_links(hf, civ_id, SlaveLink, FormerSlaveLink) then
        link_event(false, civ_id, hf.id, LINK_TYPE.SLAVE)
    end
end

---------------------------------------------------------------------------
-- cages and chains

local function release_from_cage(unit)
    local cage = dfhack.units.getContainer(unit)
    local x, y, z
    if cage then
        x, y, z = dfhack.items.getPosition(cage)
        for i = #cage.general_refs - 1, 0, -1 do
            local ref = cage.general_refs[i]
            if df.general_ref_contains_unitst:is_instance(ref) and ref.unit_id == unit.id then
                cage.general_refs:erase(i)
                ref:delete()
            end
        end
        pcall(function()
            local bld = dfhack.items.getHolderBuilding(cage)
            if bld and df.building_cagest:is_instance(bld) then
                for i = #bld.assigned_units - 1, 0, -1 do
                    if bld.assigned_units[i] == unit.id then bld.assigned_units:erase(i) end
                end
            end
        end)
    end
    for i = #unit.general_refs - 1, 0, -1 do
        local ref = unit.general_refs[i]
        if df.general_ref_contained_in_itemst:is_instance(ref) then
            unit.general_refs:erase(i)
            ref:delete()
        end
    end
    unit.flags1.caged = false
    if not x then x, y, z = dfhack.units.getPosition(unit) end
    if x then dfhack.units.teleport(unit, xyz2pos(x, y, z)) end
end

local function release_from_chain(unit)
    pcall(function()
        for _, bld in ipairs(df.global.world.buildings.other.CHAIN) do
            if bld.chained == unit then bld.chained = nil end
        end
    end)
    unit.flags1.chained = false
end

local function release_restraints(unit)
    if unit.flags1.caged then release_from_cage(unit) end
    if unit.flags1.chained then release_from_chain(unit) end
end

---------------------------------------------------------------------------
-- confinement burrow

-- the name DF shows for a burrow (unnamed burrows are shown as "Burrow N")
function burrow_name(b)
    if #b.name > 0 then return b.name end
    return ('Burrow %d'):format(b.id + 1)
end

local function burrow_by_id(id)
    for _, b in ipairs(df.global.plotinfo.burrows.list) do
        if b.id == id then return b end
    end
end

-- accepts a burrow id (number), a burrow's name, or its "Burrow N" display name
function find_burrow(spec)
    if type(spec) == 'number' then return burrow_by_id(spec) end
    for _, b in ipairs(df.global.plotinfo.burrows.list) do
        if b.name == spec or burrow_name(b) == spec then return b end
    end
    return dfhack.burrows.findByName(spec, true)
end

function slave_burrow()
    local id = tonumber(state.burrow_id) or -1
    if id < 0 then return nil end
    return burrow_by_id(id)
end

local function confine(unit)
    local b = slave_burrow()
    if b and not dfhack.burrows.isAssignedUnit(b, unit) then
        dfhack.burrows.setAssignedUnit(b, unit, true)
    end
end

local function unconfine(unit)
    local b = slave_burrow()
    if b then dfhack.burrows.setAssignedUnit(b, unit, false) end
end

function each_present_slave(fn)
    for key in pairs(state.slaves) do
        local unit = df.unit.find(tonumber(key))
        if unit and dfhack.units.isActive(unit) and not dfhack.units.isDead(unit) then
            fn(unit, state.slaves[key])
        end
    end
end

-- spec: nil / '' / 'none' / -1 to stop confining, else see find_burrow()
function set_burrow(spec)
    each_present_slave(unconfine)
    if spec == nil or spec == '' or spec == 'none' or spec == -1 then
        state.burrow_id = -1
        save_state()
        return true
    end
    local b = find_burrow(spec)
    if not b then
        state.burrow_id = -1
        save_state()
        return false, 'There is no burrow called "' .. tostring(spec) .. '".'
    end
    state.burrow_id = b.id
    each_present_slave(confine)
    save_state()
    return true
end

---------------------------------------------------------------------------
-- civic exclusion

local function position_title(pos)
    local ok, title = pcall(function() return pos.name[0] end)
    if ok and title and title ~= '' then return title end
    return pos.code or 'office'
end

-- removes the unit from every noble position / office. returns the count removed.
function unassign_positions(unit, quiet)
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if not hf then return 0 end
    local nps = dfhack.units.getNoblePositions(unit)
    if not nps then return 0 end
    local n = 0
    for _, np in ipairs(nps) do
        local a, ent, pos = np.assignment, np.entity, np.position
        if a.histfig == hf.id then a.histfig = -1 end
        if a.histfig2 == hf.id then a.histfig2 = -1 end
        for k = #hf.entity_links - 1, 0, -1 do
            local l = hf.entity_links[k]
            if df.histfig_entity_link_positionst:is_instance(l)
                and l.entity_id == ent.id and l.assignment_id == a.id
            then
                local start_year = l.start_year
                hf.entity_links:erase(k)
                l:delete()
                hf.entity_links:insert('#', {
                    new=df.histfig_entity_link_former_positionst,
                    assignment_id=a.id,
                    start_year=start_year,
                    end_year=df.global.cur_year,
                    entity_id=ent.id,
                    link_strength=100,
                })
            end
        end
        link_event(false, ent.id, hf.id, LINK_TYPE.POSITION, pos.id)
        n = n + 1
        if not quiet then
            announce(('%s cannot serve as %s: slaves have no place in civic life.')
                :format(name_of(unit), position_title(pos)), COLOR_YELLOW)
        end
    end
    return n
end

function remove_from_military(unit, quiet)
    if unit.military.squad_id == -1 then return false end
    local ok = pcall(dfhack.military.removeFromSquad, unit.id)
    if ok and not quiet then
        announce(('%s has been dismissed from the military: slaves may not bear arms.')
            :format(name_of(unit)), COLOR_YELLOW)
    end
    return ok
end

function has_labors(unit)
    for _, enabled in ipairs(unit.status.labors) do
        if enabled then return true end
    end
    return false
end

-- converted units start with every labor off, so they would never take a job;
-- give them the labors the game gives migrants, from the current work details
local function ensure_labors(unit)
    if not has_labors(unit) then
        pcall(dfhack.units.setAutomaticProfessions, unit)
    end
end

-- applies all slave restrictions (and fixes) to one unit
function enforce(unit, quiet)
    unassign_positions(unit, quiet)
    remove_from_military(unit, quiet)
    confine(unit)
    ensure_labors(unit)
    -- also undoes a citizenship petition granted to a slave
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if hf then leave_fort_government(hf, false) end
end

---------------------------------------------------------------------------
-- enslaving and freeing

function can_enslave(unit, force)
    if not unit then return false, 'No unit selected.' end
    if is_slave(unit) then return false, name_of(unit) .. ' is already a slave.' end
    if dfhack.units.isDead(unit) or not dfhack.units.isActive(unit) then
        return false, 'That creature is not alive on this map.'
    end
    if dfhack.units.isUndead(unit) or dfhack.units.isGhost(unit) then
        return false, 'The dead cannot be enslaved.'
    end
    if not is_sapient(unit) then
        return false, 'Only sapient creatures can be enslaved.'
    end
    if not unit.status.current_soul then
        return false, 'That creature has no mind to break.'
    end
    if not force then
        if dfhack.units.isCitizen(unit, true) or dfhack.units.isResident(unit, true) then
            return false, name_of(unit) .. ' belongs to your fortress. Use force to enslave your own people.'
        end
        if not unit.flags1.caged and not unit.flags1.chained then
            return false, name_of(unit) .. ' is not a captive. Catch them in a cage first, or use force.'
        end
    end
    return true
end

local function reactions_to_enslavement(slave)
    add_reaction(slave, REACTIONS.enslaved, 5)
    add_stress(slave, TUNING.slave_enslaved_stress)
    local upset = 0
    for _, u in ipairs(dfhack.units.getCitizens(true)) do
        if u.id ~= slave.id and not is_slave(u) and objects_to_slavery(u) then
            local c = conscience(u)
            if c > 0 then
                add_stress(u, TUNING.witness_enslave_stress * c)
                add_reaction(u, REACTIONS.disapprove, c >= 1 and 5 or 2)
                upset = upset + 1
            end
        end
    end
    if upset > 0 then
        announce(('%d of your citizens are disturbed that slavery is practiced here.'):format(upset),
            COLOR_LIGHTRED)
    end
end

-- opts.force: skip the captive / not-a-citizen checks
function enslave(unit, opts)
    opts = opts or {}
    local ok, why = can_enslave(unit, opts.force)
    if not ok then return false, why end

    local our_civ = df.global.plotinfo.civ_id
    local hf_before = df.historical_figure.find(unit.hist_figure_id)
    local orig_civ = unit.civ_id
    if orig_civ < 0 or orig_civ == our_civ then
        orig_civ = hf_before and hf_before.civ_id or -1
    end
    if orig_civ == our_civ then orig_civ = -1 end
    local was_member = dfhack.units.isCitizen(unit, true) or dfhack.units.isResident(unit, true)

    release_restraints(unit)
    if not was_member then
        -- makeown names nameless captives with math.random; reseed it so each
        -- slave gets a different name
        math.randomseed(rng:random())
        makeown.make_own(unit)
    end
    if not dfhack.units.isOwnCiv(unit) then
        return false, 'DFHack could not bring ' .. name_of(unit) .. ' into your fortress.'
    end

    local hf = df.historical_figure.find(unit.hist_figure_id)
    if hf then
        add_slave_link(hf, our_civ)
        -- (makeown just made a captive a citizen; only a citizen being
        -- enslaved has really "left" the fortress in Legends)
        leave_fort_government(hf, was_member)
    end

    state.slaves[key_of(unit)] = {
        hf=hf and hf.id or -1,
        orig_civ=orig_civ,
        name=dfhack.df2utf(name_of(unit)),
        year=df.global.cur_year,
        tick=df.global.cur_year_tick,
    }
    state.stats.enslaved = (state.stats.enslaved or 0) + 1

    enforce(unit, false)
    reactions_to_enslavement(unit)
    save_state()
    announce(name_of(unit) .. ' has been enslaved.', COLOR_YELLOW)
    return true
end

function free(unit)
    if not unit then return false, 'No unit selected.' end
    if not is_slave(unit) then return false, name_of(unit) .. ' is not a slave.' end
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if hf then
        end_slave_link(hf, df.global.plotinfo.civ_id)
        join_fort_government(hf)
    end
    unconfine(unit)
    state.slaves[key_of(unit)] = nil
    state.stats.freed = (state.stats.freed or 0) + 1
    add_reaction(unit, REACTIONS.freed, 5)
    save_state()
    announce(name_of(unit) .. ' has been freed and is now a citizen of the fortress.', COLOR_LIGHTGREEN)
    return true
end

---------------------------------------------------------------------------
-- unrest: escapes and revolts

-- cuts every tie between the unit and the fortress
local function sever(unit, rec)
    local our_civ = df.global.plotinfo.civ_id
    local group_id = df.global.plotinfo.group_id
    unassign_positions(unit, true)
    remove_from_military(unit, true)
    if unit.job.current_job then
        pcall(dfhack.job.removeJob, unit.job.current_job) -- drop whatever they were doing
    end
    linkUtils.removeUnitAssociations(unit) -- rooms, workshops, work details, burrows
    local hf = df.historical_figure.find(unit.hist_figure_id)
    if hf then
        for _, eid in ipairs{group_id, our_civ} do
            if convert_links(hf, eid, df.histfig_entity_link_memberst, df.histfig_entity_link_former_memberst) then
                link_event(false, eid, hf.id, LINK_TYPE.MEMBER)
            end
            remove_hf_from_entity(hf, eid)
        end
        end_slave_link(hf, our_civ)
        hf.civ_id = rec.orig_civ or -1
    end
    unit.following = nil
    state.slaves[key_of(unit)] = nil
end

function escape(unit, rec)
    rec = rec or get_record(unit)
    if not rec then return false, 'not a slave' end
    sever(unit, rec)
    linkUtils.markUnitForEmigration(unit, rec.orig_civ or -1, true) -- walks off the map
    state.stats.escaped = (state.stats.escaped or 0) + 1
    save_state()
    announce(name_of(unit) .. ' has slipped their bonds and is fleeing the fortress!', COLOR_LIGHTRED)
    return true
end

local function is_restrained(unit)
    if unit.flags1.caged or unit.flags1.chained then return true end
    local ok, unconscious = pcall(function() return unit.counters.unconscious end)
    return ok and (tonumber(unconscious) or 0) > 0
end

local function temper(unit)
    return (facet(unit, 'VIOLENT') + facet(unit, 'ANGER_PROPENSITY') + facet(unit, 'BRAVERY')) / 3
end

local function holding_weapon(unit)
    for _, inv in ipairs(unit.inventory) do
        if inv.mode == df.inv_item_role_type.Weapon then return true end
    end
    return false
end

-- index of a grasping body part (a hand) the unit still has
local function grasping_part(unit)
    local caste = dfhack.units.getCasteRaw(unit)
    for i, bp in ipairs(caste.body_info.body_parts) do
        if bp.flags.GRASP then
            local ok, missing = pcall(function() return unit.body.components.body_part_status[i].missing end)
            if not (ok and missing) then return i end
        end
    end
end

local function weapon_is_free(item)
    local ok, free = pcall(function()
        local f = item.flags
        return not (f.in_inventory or f.in_building or f.construction or f.in_job
                    or f.garbage_collect or f.removed or f.trader)
    end)
    return ok and free
end

-- a rebel grabs the nearest weapon (incl. picks and axes) within `radius`
-- tiles. returns the item, or nil
function seize_weapon(unit, radius)
    if not radius or radius <= 0 or holding_weapon(unit) then return nil end
    local ux, uy, uz = dfhack.units.getPosition(unit)
    if not ux then return nil end
    local best, best_d
    for _, item in ipairs(df.global.world.items.other.WEAPON) do
        if weapon_is_free(item) then
            local x, y, z = dfhack.items.getPosition(item)
            if x and math.abs(z - uz) <= 1 then
                local d = math.max(math.abs(x - ux), math.abs(y - uy))
                if d <= radius and (not best_d or d < best_d) then best, best_d = item, d end
            end
        end
    end
    local hand = best and grasping_part(unit)
    if not hand then return nil end
    if dfhack.items.moveToInventory(best, unit, df.inv_item_role_type.Weapon, hand) then
        return best
    end
end

-- opts.joined:      this rebel joined someone else's uprising
-- opts.join_chance: force the % chance that each other unhappy slave joins (testing)
-- opts.candidates:  list of {unit=, rec=} that may join, instead of all slaves (testing)
function revolt(unit, rec, opts)
    opts = opts or {}
    rec = rec or get_record(unit)
    if not rec then return false, 'not a slave' end
    local diff = difficulty()
    sever(unit, rec)
    unit.civ_id = rec.orig_civ or -1
    unit.flags1.marauder = true
    unit.flags1.active_invader = true
    state.stats.revolted = (state.stats.revolted or 0) + 1
    if opts.joined then
        announce(name_of(unit) .. ' joins the uprising!', COLOR_LIGHTRED)
    else
        announce(name_of(unit) .. ' has risen up against their masters!', COLOR_LIGHTRED)
    end
    if diff.armed then
        local weapon = seize_weapon(unit, diff.weapon_radius)
        if weapon then
            local desc = dfhack.items.getDescription(weapon, 1)
            local article = desc:match('^[AEIOUaeiou]') and 'an' or 'a'
            announce(('%s seizes %s %s!'):format(name_of(unit), article, desc), COLOR_LIGHTRED)
        end
    end

    -- other unhappy slaves may rise up too (only the first rebel can spark this)
    if not opts.joined and diff.uprisings then
        local others = opts.candidates
        if not others then
            others = {}
            each_present_slave(function(u, r) table.insert(others, {unit=u, rec=r}) end)
        end
        for _, o in ipairs(others) do
            local cat = stress_category(o.unit)
            if cat and cat <= 2 and not is_restrained(o.unit) then
                local chance = opts.join_chance
                    or math.max(5, math.min(90, temper(o.unit) - 10)) * diff.join
                if roll_percent() < chance then
                    revolt(o.unit, o.rec, {joined=true})
                end
            end
        end
    end

    save_state()
    pcall(function() df.global.pause_state = true end)
    return true
end

function check_unrest(unit, rec)
    local cat = stress_category(unit)
    local chance = (cat and TUNING.escape_chance_by_stress_cat[cat] or 0) * difficulty().unrest
    if chance <= 0 or is_restrained(unit) then return end
    local b = slave_burrow()
    if b and dfhack.burrows.isAssignedUnit(b, unit) then
        chance = chance * TUNING.confined_escape_multiplier
    end
    if roll_percent() >= chance then return end
    if roll_percent() < temper(unit) - 20 then
        revolt(unit, rec)
    else
        escape(unit, rec)
    end
end

---------------------------------------------------------------------------
-- daily upkeep

function daily()
    if not state.enabled or not in_fort() then return end
    local present, changed = {}, false
    for key, rec in pairs(state.slaves) do
        local unit = df.unit.find(tonumber(key))
        if not unit or dfhack.units.isDead(unit) then
            state.slaves[key] = nil
            changed = true
            if unit then state.stats.died = (state.stats.died or 0) + 1 end
        elseif dfhack.units.isActive(unit) then
            table.insert(present, {unit=unit, rec=rec})
        end
    end
    for _, s in ipairs(present) do
        -- an uprising earlier in this loop may already have taken this slave
        if is_slave(s.unit) then
            enforce(s.unit, false)
            add_stress(s.unit, daily_slave_gain(s.unit))
            if state.unrest then check_unrest(s.unit, s.rec) end
        end
    end
    if #present > 0 then
        local scale = math.sqrt(#present)
        for _, u in ipairs(dfhack.units.getCitizens(true)) do
            if not is_slave(u) and objects_to_slavery(u) then
                local c = conscience(u)
                if c > 0 then add_stress(u, TUNING.witness_daily_stress * c * scale) end
            end
        end
    end
    if changed then save_state() end
end

---------------------------------------------------------------------------
-- queries for the UI

-- returns a sorted list of {id=, unit=(or nil if gone), rec=}
function list_slaves()
    local out = {}
    for key, rec in pairs(state.slaves) do
        local id = tonumber(key)
        table.insert(out, {id=id, unit=df.unit.find(id), rec=rec})
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

function slave_count()
    local n = 0
    for _ in pairs(state.slaves) do n = n + 1 end
    return n
end

-- which thoughts/emotions this DF version supports, and other facts (for testing)
function diagnostics()
    local out = {
        civ_response=civ_slavery_response() or 'unknown',
        dwarves_accept=dwarves_accept(),
        slave_link_supported=(SlaveLink ~= nil and FormerSlaveLink ~= nil),
        reactions={},
    }
    for name, r in pairs(REACTIONS) do
        local s = syndrome_id(r.syndrome)
        local e = pick_enum(df.emotion_type, r.emotions)
        out.reactions[name] = {
            thought=s and ('"due to ' .. r.syndrome .. '" (syndrome ' .. s .. ')') or 'NONE',
            emotion=e and df.emotion_type[e] or 'NONE',
        }
    end
    return out
end

local STRESS_WORDS = {[0]='breaking', [1]='miserable', [2]='unhappy', [3]='fine',
                      [4]='content', [5]='happy', [6]='ecstatic'}
function mood_word(unit)
    local cat = stress_category(unit)
    return cat and STRESS_WORDS[cat] or '?'
end

---------------------------------------------------------------------------
-- lifecycle

local function schedule()
    repeatUtil.cancel(GLOBAL_KEY)
    if not state.enabled then return end
    -- scheduleEvery fires once immediately; use that first call only to
    -- re-apply restrictions, so loading a save doesn't count as an extra day
    local first = true
    repeatUtil.scheduleEvery(GLOBAL_KEY, 1, 'days', function()
        if first then
            first = false
            each_present_slave(function(unit) enforce(unit, false) end)
            return
        end
        daily()
    end)
end

function start()
    if not in_fort() or not mod_active() then return end
    syndrome_ids = {}
    race_responses = {}
    load_state()
    started = true
    schedule()
end

function stop()
    repeatUtil.cancel(GLOBAL_KEY)
    started = false
    state = default_state()
end

function ensure_started()
    if not started and in_fort() then start() end
    return started
end

function is_enabled()
    return started and state.enabled
end

function set_enabled(on)
    if not ensure_started() then return false, 'Load a fortress first.' end
    state.enabled = on and true or false
    save_state()
    schedule()
    return true
end

function set_unrest(on)
    state.unrest = on and true or false
    save_state()
end

function on_state_change(sc)
    if sc == SC_MAP_LOADED then
        start()
    elseif sc == SC_MAP_UNLOADED then
        stop()
    end
end

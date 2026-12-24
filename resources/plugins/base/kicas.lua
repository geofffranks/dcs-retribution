-- KICAS sequential wingman workflow, hosted in Recon's per-client Warden Intel
-- submenus. A reported cluster with identified eligible threats moves through
-- SAFE/UNSAFE, an optional generic engage command, and an explicit resume step.
-- Only currently AI-controlled members are tasked, including vacated client
-- slots; units with a player are never tasked. One attack record per flight
-- prevents conflicting orders.

if not dcsRetribution or type(dcsRetribution.ReconReporting) ~= "table" then
    if env and env.info then
        env.info("DCSRetribution|Recon reporting metadata absent; KICAS clearance/attack feature idle this mission")
    end
    return
end

KICAS_ELIGIBLE_THREAT_CLASSES = { AAA = true, SAM = true, ARMOR = true }
KICAS_AUDIO_PHRASES = {
    clearance_prompt = true,
    clearance_safe = true,
    clearance_unsafe = true,
    attack_ordered = true,
    recall = true,
    attack_complete = true,
    winchester = true,
    wingmen_lost = true,
}

kicas = {
    _flights = {},
    _site_index = {},
    _unit_sites = {},
    _unit_threat = {},
    _unit_ids = {},
    _unit_metadata = {},
    _dead_seen = { dead_events = 0, crash_events = 0, unit_lost_events = 0, kill_events = 0 },
    _dead_names = {},
    _audio = nil,
    _flag_counter = 0,
}

local state = kicas
local category_to_threat_class = { aaa = "AAA", sam = "SAM", armor = "ARMOR" }

local function sorted_keys(values)
    local keys = {}
    for key in pairs(values or {}) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b)
        if type(a) == "number" and type(b) == "number" then return a < b end
        return tostring(a) < tostring(b)
    end)
    return keys
end

for _, site_uuid in ipairs(sorted_keys(dcsRetribution.ReconReporting.Sites)) do
    local site = dcsRetribution.ReconReporting.Sites[site_uuid]
    if type(site) == "table" and type(site.uuid) == "string" then
        state._site_index[site.uuid] = site
        for _, unit_index in ipairs(sorted_keys(site.units)) do
            local unit = site.units[unit_index]
            if type(unit) == "table" and type(unit.name) == "string" then
                state._unit_metadata[unit.name] = unit
                local threat_class = category_to_threat_class[unit.threatClass]
                if threat_class then
                    state._unit_sites[unit.name] = site.uuid
                    state._unit_threat[unit.name] = threat_class
                    state._unit_ids[unit.name] = tonumber(unit.unitId)
                end
            end
        end
    end
end

for _, flight_meta in ipairs(dcsRetribution.ReconReporting.Flights or {}) do
    if type(flight_meta) == "table" and tonumber(flight_meta.groupId)
        and flight_meta.role == "KICAS" then
        local group_id = tonumber(flight_meta.groupId)
        local members = {}
        local has_client = false
        for _, unit in ipairs(flight_meta.units or {}) do
            if type(unit) == "table" and type(unit.name) == "string" then
                local member = {
                    name = unit.name,
                    client = unit.client == "true" or unit.client == true,
                    callsign = unit.callsign,
                }
                members[#members + 1] = member
                if member.client then has_client = true end
            end
        end
        table.sort(members, function(a, b) return a.name < b.name end)
        if has_client then
            state._flights[group_id] = {
                group_id = group_id,
                name = flight_meta.name or tostring(group_id),
                aircraft_callsign = flight_meta.aircraftCallsign or flight_meta.name or tostring(group_id),
                units = members,
                clients = {},
                attack = nil,
                collateral_reported = false,
            }
            for _, member in ipairs(members) do
                if member.client then
                    state._flights[group_id].clients[member.name] = { member = member }
                end
            end
        end
    end
end

-- DCS helpers -----------------------------------------------------------------

local function existing_object(get_by_name, name)
    if type(get_by_name) ~= "function" then return nil end
    local ok, object = pcall(get_by_name, name)
    if not ok or not object or type(object.isExist) ~= "function" then return nil end
    local ok_exists, exists = pcall(function() return object:isExist() end)
    if ok_exists and exists == true then return object end
    return nil
end

local function unit_by_name(name)
    return existing_object(Unit and Unit.getByName, name)
end

local function target_by_name(name)
    return unit_by_name(name)
        or existing_object(StaticObject and StaticObject.getByName, name)
end

local function player_name_of(unit)
    local ok, name = pcall(function() return unit:getPlayerName() end)
    if ok then return name end
    return nil
end

local function recon_client_active(unit_name, group_id)
    local recon_flight = recon_reporting and recon_reporting._flights
        and recon_reporting._flights[group_id]
    local recon_client = recon_flight and recon_flight.clients
        and recon_flight.clients[unit_name]
    return recon_client ~= nil and recon_client.active == true
end

local function reporting_client(flight, unit_name)
    local client = flight.clients[unit_name]
    if not client or not client.member.client then return nil end
    local unit = unit_by_name(unit_name)
    if not unit or player_name_of(unit) == nil then return nil end
    if not recon_client_active(unit_name, flight.group_id) then return nil end
    local recon_flight = recon_reporting and recon_reporting._flights
        and recon_reporting._flights[flight.group_id]
    local recon_client = recon_flight and recon_flight.clients
        and recon_flight.clients[unit_name]
    if not recon_client then return nil end
    return client, recon_client
end

local function workflow_for(flight, unit_name, cluster_id)
    local client, recon_client = reporting_client(flight, unit_name)
    if not client then return nil end
    local workflow = recon_client.workflow
    if type(workflow) ~= "table" or workflow.id ~= tonumber(cluster_id) then
        return nil
    end
    return workflow, recon_client
end

local function refresh_menus(group_id)
    if type(recon_reporting) == "table"
        and type(recon_reporting.refresh_menus) == "function" then
        pcall(recon_reporting.refresh_menus, group_id)
    end
end

local function callsign_for(flight, unit_name)
    local client = flight.clients[unit_name]
    return client and client.member.callsign or flight.aircraft_callsign
end

local function flight_player_units(flight)
    local names = {}
    for _, member in ipairs(flight.units) do
        if member.client then
            local unit = unit_by_name(member.name)
            if unit and player_name_of(unit) ~= nil then names[#names + 1] = member.name end
        end
    end
    table.sort(names)
    return names
end

local function first_occupied_callsign(flight)
    local names = flight_player_units(flight)
    if #names == 0 then return flight.aircraft_callsign end
    return callsign_for(flight, names[1])
end

-- Address each occupied client slot through native DCS; MIST is not bundled.
local function send_message_to_units(player_units, text, display_time)
    if not (trigger and trigger.action and trigger.action.outTextForUnit) then return end
    for _, unit_name in ipairs(player_units) do
        local unit = unit_by_name(unit_name)
        local unit_id = unit and unit.getID and unit:getID()
        if unit_id then
            pcall(trigger.action.outTextForUnit, unit_id, text, display_time, false)
        end
    end
end

-- Death evidence and stores ----------------------------------------------------

local event_arrays = { "dead_events", "crash_events", "unit_lost_events", "kill_events" }

local function refresh_dead_names()
    for _, array_name in ipairs(event_arrays) do
        local events = rawget(_G, array_name)
        if type(events) == "table" then
            local seen = state._dead_seen[array_name]
            for i = seen + 1, #events do
                local name = events[i]
                if type(name) == "string" then state._dead_names[name] = true end
            end
            state._dead_seen[array_name] = #events
        end
    end
end

-- Returns true only for confirmed death, false for a live target, and nil when
-- the object or its state cannot be resolved. Despawn is not death evidence.
local function target_liveness(target_name)
    if state._dead_names[target_name] then return true end
    local target = target_by_name(target_name)
    if not target then return nil end
    local ok, life = pcall(function() return target:getLife() end)
    if not ok or type(life) ~= "number" then return nil end
    if life <= 0 then return true end
    return false
end

local function target_is_dead(target_name)
    return target_liveness(target_name) == true
end

local weapon_enums = nil
local function resolve_weapon_enums()
    if weapon_enums ~= nil then return weapon_enums end
    local ok = pcall(function()
        weapon_enums = {
            rocket = Weapon.Category.ROCKET,
            bomb = Weapon.Category.BOMB,
            missile = Weapon.Category.MISSILE,
            aam = Weapon.MissileCategory.AAM,
        }
    end)
    if not ok then weapon_enums = false end
    return weapon_enums
end

local function relevant_ground_stores(unit)
    local enums = resolve_weapon_enums()
    if not enums then return nil end
    local ok, ammo = pcall(function() return unit:getAmmo() end)
    if not ok or type(ammo) ~= "table" then return nil end
    local total = 0
    for _, entry in pairs(ammo) do
        if type(entry) == "table" and type(entry.desc) == "table" then
            local count = tonumber(entry.count) or 0
            if count > 0 then
                local category = entry.desc.category
                if category == enums.rocket or category == enums.bomb then
                    total = total + count
                elseif category == enums.missile
                    and entry.desc.missileCategory ~= enums.aam then
                    total = total + count
                end
            end
        end
    end
    return total
end

kicas._test_relevant_ground_stores = relevant_ground_stores

-- Audio ------------------------------------------------------------------------

local function play_audio(first, second)
    if type(state._audio) == "function" and first and second then
        pcall(state._audio, first, second)
    end
end

local function audio_lines(builder, ...)
    if type(recon_kicas_audio) ~= "table"
        or type(recon_kicas_audio[builder]) ~= "function" then
        return nil, nil
    end
    return recon_kicas_audio[builder](...)
end

function kicas.register_audio(fn)
    if type(fn) == "function" then state._audio = fn end
end

local function clearance_audio(flight, unit_name, affirmative)
    local first, second = audio_lines("clearance_lines", callsign_for(flight, unit_name), affirmative)
    play_audio(first, second)
end

function kicas.reprimand(group_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    send_message_to_units(flight_player_units(flight),
        "Your coalition forfeits all income for this turn.", 10)
end

-- Target and wingman sampling --------------------------------------------------

local function surviving_targets(workflow)
    local survivors = {}
    for _, target_name in ipairs(workflow.targets or {}) do
        if state._unit_threat[target_name] and not target_is_dead(target_name) then
            survivors[#survivors + 1] = target_name
        end
    end
    table.sort(survivors)
    return survivors
end

local function current_ai_wingmen(flight)
    local wingmen = {}
    for _, member in ipairs(flight.units) do
        local unit = unit_by_name(member.name)
        if unit and player_name_of(unit) == nil
            and not target_is_dead(member.name) then
            wingmen[#wingmen + 1] = { member = member, unit = unit }
        end
    end
    table.sort(wingmen, function(a, b) return a.member.name < b.member.name end)
    return wingmen
end

-- Menu entries are built by KICAS but installed and signature-gated by Recon.
local function command(order, key, label, handler, args)
    return { order = order, key = key, label = label, handler = handler, args = args }
end

local function resume_entry(flight, unit_name, workflow, label)
    return command(30, "resume:" .. tostring(workflow.id), label,
        kicas.on_resume_pressed, { flight.group_id, unit_name, workflow.id })
end

local function client_menu_entries(group_id, unit_name)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return {} end
    local client, recon_client = reporting_client(flight, unit_name)
    if not client then return {} end
    local workflow = recon_client.workflow
    if type(workflow) ~= "table" or workflow.id == nil then return {} end
    local entries = {}
    local id = workflow.id
    if flight.attack ~= nil and flight.attack.client ~= unit_name
        and workflow.phase ~= "clearance" then
        if workflow.phase ~= "resume" and workflow.phase ~= "complete" then
            workflow.phase = "resume"
            workflow.resume_label = "Resume mission (wingmen busy)"
        end
        -- Shared AI is owned by another client's attack. This client may clear
        -- only its own workflow; it cannot issue engage or recall orders.
        return { resume_entry(flight, unit_name, workflow,
            workflow.resume_label or "Resume mission (wingmen busy)") }
    end

    if workflow.phase == "clearance" then
        if #surviving_targets(workflow) == 0 then
            workflow.phase = "resume"
            workflow.resume_label = "No eligible threats remain, resuming mission"
        else
            entries[#entries + 1] = command(20, "safe:" .. tostring(id), "SAFE",
                kicas.on_safe_pressed, { flight.group_id, unit_name, id })
            entries[#entries + 1] = command(21, "unsafe:" .. tostring(id), "UNSAFE",
                kicas.on_unsafe_pressed, { flight.group_id, unit_name, id })
        end
    end
    if workflow.phase == "safe" then
        if #surviving_targets(workflow) == 0 then
            workflow.phase = "resume"
            workflow.resume_label = "No eligible threats remain, resuming mission"
        elseif flight.attack ~= nil then
            workflow.phase = "resume"
            workflow.resume_label = "Resume mission (wingmen busy)"
            entries[#entries + 1] = resume_entry(flight, unit_name, workflow,
                workflow.resume_label)
        elseif #current_ai_wingmen(flight) > 0 then
            entries[#entries + 1] = command(20, "engage:" .. tostring(id),
                "Engage wingmen on reported cluster", kicas.on_engage_pressed,
                { flight.group_id, unit_name, id })
        else
            workflow.phase = "resume"
            workflow.resume_label = "Resume mission (no AI wingmen)"
            entries[#entries + 1] = resume_entry(flight, unit_name, workflow,
                workflow.resume_label)
        end
    elseif workflow.phase == "active" then
        local attack = flight.attack
        if attack and attack.client == unit_name and attack.cluster_id == id then
            entries[#entries + 1] = command(20, "recall:" .. tostring(id),
                "Recall wingmen", kicas.on_recall_pressed,
                { flight.group_id, unit_name, id })
        else
            workflow.phase = "complete"
            workflow.resume_label = "Attack ended, resuming mission"
            entries[#entries + 1] = resume_entry(flight, unit_name, workflow,
                workflow.resume_label)
        end
    elseif workflow.phase == "complete" then
        entries[#entries + 1] = resume_entry(flight, unit_name, workflow,
            workflow.resume_label or "Attack complete, resuming mission")
    elseif workflow.phase == "resume" then
        entries[#entries + 1] = resume_entry(flight, unit_name, workflow,
            workflow.resume_label or "Resume mission")
    end
    return entries
end

local function is_reporting_blocked(group_id, unit_name)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return false end
    local client, recon_client = reporting_client(flight, unit_name)
    return client ~= nil and (type(recon_client.workflow) == "table"
        and recon_client.workflow.id ~= nil)
end

-- Attack tasking ---------------------------------------------------------------

local function fresh_flag(group_id)
    state._flag_counter = state._flag_counter + 1
    return "Kicas" .. tostring(group_id) .. "_"
        .. tostring(math.floor(timer.getTime() * 100)) .. "_"
        .. tostring(state._flag_counter)
end

local function push_attack_task(unit, target_unit, target_name, group_id, flag)
    if player_name_of(unit) ~= nil then return nil end
    local ok_controller, controller = pcall(function() return unit:getController() end)
    if not ok_controller or not controller then return nil end
    local target_id = state._unit_ids[target_name]
    if type(target_id) ~= "number" then
        local ok_id, live_id = pcall(function() return target_unit:getID() end)
        if not ok_id or type(live_id) ~= "number" then return nil end
        target_id = live_id
    end
    flag = flag or fresh_flag(group_id)
    local task = {
        id = "ControlledTask",
        params = {
            task = {
                id = "AttackUnit",
                params = {
                    unitId = target_id,
                    groupAttack = false,
                    expend = "Auto",
                    weaponType = 1073741822,
                },
            },
            stopCondition = { userFlag = flag, userFlagValue = true },
        },
    }
    local ok_push = pcall(function() controller:pushTask(task) end)
    if not ok_push then return nil end
    return flag, target_id
end

local function set_attack_flags(attack)
    for _, flag in ipairs(attack.flags or {}) do
        pcall(trigger.action.setUserFlag, flag, true)
    end
end

local function finish_attack(flight, label, successful)
    local attack = flight.attack
    if not attack then return end
    set_attack_flags(attack)
    flight.attack = nil
    local recon_flight = recon_reporting._flights[flight.group_id]
    local recon_client = recon_flight and recon_flight.clients[attack.client]
    if recon_client and type(recon_client.workflow) == "table"
        and recon_client.workflow.id == attack.cluster_id then
        recon_client.workflow.phase = "complete"
        recon_client.workflow.resume_label = label
        recon_client.workflow.engagement = successful and "complete" or "ended"
    end
    if successful then
        local first, second = audio_lines("destruction_lines",
            attack.aircraft_callsign, flight.name)
        play_audio(first, second)
    end
end

function kicas.on_engage_pressed(group_id, unit_name, cluster_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight or flight.attack ~= nil then return end
    local workflow = workflow_for(flight, unit_name, cluster_id)
    if not workflow or workflow.phase ~= "safe" then return end
    local targets = surviving_targets(workflow)
    local wingmen = current_ai_wingmen(flight)
    if #targets == 0 or #wingmen == 0 then
        refresh_menus(flight.group_id)
        return
    end

    local attack = {
        client = unit_name,
        cluster_id = workflow.id,
        targets = {},
        target_set = {},
        flags = {},
        pushed = {},
        unit_flags = {},
        aircraft_callsign = callsign_for(flight, unit_name),
    }
    -- Cover every eligible target even when there are fewer wingmen than
    -- threats. Task creation is transactional: any failed push stops all tasks
    -- already pushed by this click instead of leaving a partial active attack.
    for _, wingman in ipairs(wingmen) do
        for _, target_name in ipairs(targets) do
            local target_unit = target_by_name(target_name)
            local flag = fresh_flag(flight.group_id)
            attack.flags[#attack.flags + 1] = flag
            local pushed_flag = target_unit and not target_is_dead(target_name)
                and push_attack_task(wingman.unit, target_unit, target_name,
                    flight.group_id, flag) or nil
            if not pushed_flag then
                set_attack_flags(attack)
                workflow.phase = "resume"
                workflow.resume_label = "Attack could not be tasked, resuming mission"
                refresh_menus(flight.group_id)
                return
            end
            attack.pushed[wingman.member.name] = true
            attack.unit_flags[wingman.member.name] = attack.unit_flags[wingman.member.name] or {}
            local unit_flags = attack.unit_flags[wingman.member.name]
            unit_flags[#unit_flags + 1] = flag
            if not attack.target_set[target_name] then
                attack.target_set[target_name] = true
                attack.targets[#attack.targets + 1] = target_name
            end
        end
    end
    table.sort(attack.targets)
    flight.attack = attack
    workflow.phase = "active"
    workflow.engagement = "active"
    refresh_menus(flight.group_id)
end

function kicas.on_safe_pressed(group_id, unit_name, cluster_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    local workflow = workflow_for(flight, unit_name, cluster_id)
    if not workflow or workflow.phase ~= "clearance" then return end
    if #surviving_targets(workflow) == 0 then
        refresh_menus(flight.group_id)
        return
    end
    workflow.phase = "safe"
    workflow.clearance = "safe"
    clearance_audio(flight, unit_name, true)
    -- SAFE records a player judgment; it does not change weapons or ROE.
    -- Address only the answering client because clearances are per client.
    send_message_to_units({ unit_name },
        "Attack commands are now available for this contact.", 10)
    refresh_menus(flight.group_id)
end

function kicas.on_unsafe_pressed(group_id, unit_name, cluster_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    local workflow = workflow_for(flight, unit_name, cluster_id)
    if not workflow or workflow.phase ~= "clearance" then return end
    workflow.phase = "resume"
    workflow.clearance = "unsafe"
    workflow.engagement = "none"
    workflow.resume_label = "Resume mission"
    clearance_audio(flight, unit_name, false)
    refresh_menus(flight.group_id)
end

function kicas.on_recall_pressed(group_id, unit_name, cluster_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight or not flight.attack then return end
    local workflow = workflow_for(flight, unit_name, cluster_id)
    local attack = flight.attack
    if not workflow or workflow.phase ~= "active"
        or attack.client ~= unit_name or attack.cluster_id ~= tonumber(cluster_id) then
        return
    end
    finish_attack(flight, "Attack ended, resuming mission", false)
    refresh_menus(flight.group_id)
end

function kicas.on_resume_pressed(group_id, unit_name, cluster_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    local workflow, recon_client = workflow_for(flight, unit_name, cluster_id)
    if not workflow or (workflow.phase ~= "resume" and workflow.phase ~= "complete") then
        return
    end
    local attack = flight.attack
    if attack and attack.client == unit_name and attack.cluster_id == tonumber(cluster_id) then
        return
    end
    recon_client.workflow = nil
    recon_client.offered_cluster = nil
    refresh_menus(flight.group_id)
end

-- Reporting callbacks ----------------------------------------------------------

local function on_cluster_reported(group_id, unit_name, cluster_id,
    cluster_units, observed_units, identified_units)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return false end
    local client, recon_client = reporting_client(flight, unit_name)
    if not client then return false end
    local workflow = recon_client.workflow
    if type(workflow) == "table" and workflow.id ~= nil then return false end
    local targets = {}
    local target_set = {}
    for _, member in ipairs(cluster_units or {}) do
        local name = member.name
        if identified_units and identified_units[name]
            and state._unit_threat[name] and not target_set[name]
            and not target_is_dead(name) then
            target_set[name] = true
            targets[#targets + 1] = name
        end
    end
    if #targets == 0 then return false end
    table.sort(targets)
    recon_client.workflow = {
        id = tonumber(cluster_id),
        phase = "clearance",
        targets = targets,
        engagement = "none",
    }
    return true
end

function kicas.on_collateral(group_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight or flight.collateral_reported then return end
    flight.collateral_reported = true
    local first, second = audio_lines("collateral_lines", flight.name, first_occupied_callsign(flight))
    play_audio(first, second)
end

local function abandon_attack(flight, unit_name)
    local attack = flight.attack
    if attack and (unit_name == nil or attack.client == unit_name) then
        finish_attack(flight, "Attack ended, resuming mission", false)
    end
end

local function resume_abandoned_workflow(flight, unit_name)
    local recon_flight = recon_reporting._flights[flight.group_id]
    local recon_client = recon_flight and recon_flight.clients[unit_name]
    local workflow = recon_client and recon_client.workflow
    if type(workflow) == "table" and workflow.phase ~= "complete" then
        workflow.phase = "resume"
        workflow.resume_label = "Client left, resuming mission"
    end
end

local function on_flight_abandoned(group_id)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    abandon_attack(flight, nil)
    for _, unit_name in ipairs(sorted_keys(flight.clients)) do
        resume_abandoned_workflow(flight, unit_name)
    end
    refresh_menus(group_id)
end

local function on_client_abandoned(group_id, unit_name)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    abandon_attack(flight, unit_name)
    resume_abandoned_workflow(flight, unit_name)
    refresh_menus(group_id)
end

local function on_client_resumed(group_id)
    refresh_menus(group_id)
end

-- Periodic termination checks --------------------------------------------------

local function stop_missing_wingmen(attack)
    local any_alive = false
    for _, unit_name in ipairs(sorted_keys(attack.pushed)) do
        local unit = unit_by_name(unit_name)
        if not unit or target_is_dead(unit_name) or player_name_of(unit) ~= nil then
            for _, flag in ipairs(attack.unit_flags[unit_name] or {}) do
                pcall(trigger.action.setUserFlag, flag, true)
            end
            attack.pushed[unit_name] = nil
            attack.unit_flags[unit_name] = nil
        else
            any_alive = true
        end
    end
    return any_alive
end

local function attack_is_winchester(attack)
    local sampled_any = false
    for _, unit_name in ipairs(sorted_keys(attack.pushed)) do
        local unit = unit_by_name(unit_name)
        if not unit then return false end
        local stores = relevant_ground_stores(unit)
        if stores == nil or stores > 0 then return false end
        sampled_any = true
    end
    return sampled_any
end

-- Returns true for confirmed completion, false while any target remains live,
-- and nil when an unresolved target requires a safe attack ending.
local function attack_targets_complete(workflow)
    local unresolved = false
    for _, target_name in ipairs(workflow.targets or {}) do
        local liveness = target_liveness(target_name)
        if liveness == false then return false end
        if liveness == nil then unresolved = true end
    end
    if unresolved then return nil end
    return #(workflow.targets or {}) > 0
end

function kicas.tick()
    if next(state._flights) == nil then return end
    refresh_dead_names()
    for _, group_id in ipairs(sorted_keys(state._flights)) do
        local flight = state._flights[group_id]
        local attack = flight.attack
        if attack ~= nil then
            local recon_flight = recon_reporting._flights[group_id]
            local recon_client = recon_flight and recon_flight.clients[attack.client]
            local workflow = recon_client and recon_client.workflow
            if type(workflow) ~= "table" or workflow.id ~= attack.cluster_id then
                finish_attack(flight, "Attack ended, resuming mission", false)
            else
                local targets_complete = attack_targets_complete(workflow)
                if targets_complete == true then
                    finish_attack(flight, "Attack complete, resuming mission", true)
                elseif targets_complete == nil then
                    finish_attack(flight, "Attack ended, resuming mission", false)
                elseif not stop_missing_wingmen(attack) then
                    finish_attack(flight, "Attack ended, resuming mission", false)
                elseif attack_is_winchester(attack) then
                    finish_attack(flight, "Winchester, resuming mission", false)
                end
            end
        end
        refresh_menus(group_id)
    end
end

local function should_skip_ai_detection(unit_name)
    if type(unit_name) ~= "string" then return false end
    for _, group_id in ipairs(sorted_keys(state._flights)) do
        local flight = state._flights[group_id]
        if flight.attack ~= nil and flight.attack.pushed[unit_name] then return true end
    end
    return false
end

if type(recon_reporting) == "table"
    and type(recon_reporting.register_callbacks) == "function" then
    recon_reporting.register_callbacks({
        on_cluster_reported = on_cluster_reported,
        on_flight_abandoned = on_flight_abandoned,
        on_client_abandoned = on_client_abandoned,
        on_client_resumed = on_client_resumed,
        on_tick = kicas.tick,
        should_skip_ai_detection = should_skip_ai_detection,
        is_reporting_blocked = is_reporting_blocked,
        client_menu_entries = client_menu_entries,
    })
end

if type(recon_kicas_audio) == "table"
    and type(recon_kicas_audio.exchange) == "function" then
    kicas.register_audio(recon_kicas_audio.exchange)
end

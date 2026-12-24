-- Per-client Recon contact reporting and site-UUID campaign export.
--
-- DCS group commands do not identify the human who selected them. Each flight
-- therefore has one persistent "Warden Intel" root with an explicitly labeled
-- submenu for every occupied client slot. Contacts, submitted units, check-in,
-- and workflow state belong to that selected client, never to the whole flight.
-- AI-wingman detections are attributed only when exactly one client is occupied;
-- with multiple occupants their owner is ambiguous, so they are not copied.

if not dcsRetribution or type(dcsRetribution.ReconReporting) ~= "table" then
    if env and env.info then
        env.info("DCSRetribution|Recon reporting metadata absent; feature idle this mission")
    end
    return
end

RECON_POLL_IN_SECONDS = 10
RECON_VISUAL_RANGE_IN_METERS = 10 * 1852
RECON_REPORT_RANGE_IN_METERS = 10 * 1852
RECON_CLUSTER_RADIUS_IN_METERS = 5 * 1852
RECON_WAYPOINT2_PROMPT_RADIUS_IN_METERS = 3 * 1852

recon_reporting = {
    _flights = {},
    _flights_by_name = {},
    _target_flights = {},
    _site_index = {},
    _unit_sites = {},
    _unit_sam = {},
    _dead_seen = { dead_events = 0, crash_events = 0, unit_lost_events = 0, kill_events = 0 },
    _dead_names = {},
    _reports = {},
    _sorties = nil,
    _finalized = false,
    _callbacks = {},
    _next_cluster_id = 0,
}

local state = recon_reporting
local unpack_args = table.unpack or unpack

local function sorted_keys(values)
    local keys = {}
    for key in pairs(values or {}) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b)
        if type(a) == "number" and type(b) == "number" then return a < b end
        return tostring(a) < tostring(b)
    end)
    return keys
end

local function sorted_metadata(values, key)
    local result = {}
    for _, value in pairs(values or {}) do
        if type(value) == "table" then result[#result + 1] = value end
    end
    table.sort(result, function(a, b)
        return tostring(a[key] or a.name or a.uuid or "") < tostring(b[key] or b.name or b.uuid or "")
    end)
    return result
end

for _, site in ipairs(sorted_metadata(dcsRetribution.ReconReporting.Sites, "uuid")) do
    if type(site.uuid) == "string" and tonumber(site.x) and tonumber(site.z) then
        site.x = tonumber(site.x)
        site.z = tonumber(site.z)
        state._site_index[site.uuid] = site
        for _, unit in ipairs(sorted_metadata(site.units, "name")) do
            if type(unit.name) == "string" then
                unit.id = tonumber(unit.id)
                state._unit_sites[unit.name] = site.uuid
                if unit.sam == "true" or unit.sam == true then
                    state._unit_sam[unit.name] = true
                end
            end
        end
    end
end

local warden_radio_available = false
if recon_kicas_audio and type(recon_kicas_audio.configure) == "function" then
    local metadata = dcsRetribution.ReconReporting
    local frequency = tonumber(metadata.audioFrequency)
    local sender = metadata.audioUnitName
    if frequency and type(sender) == "string" then
        local ok, configured = pcall(recon_kicas_audio.configure, frequency, sender)
        warden_radio_available = ok and configured == true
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

local function reportable_object_by_name(name)
    -- Static theater objects are not returned by Unit.getByName. Aircraft
    -- occupancy and tasking deliberately continue to use unit_by_name only.
    return unit_by_name(name)
        or existing_object(StaticObject and StaticObject.getByName, name)
end

local function unit_point(unit)
    local ok, point = pcall(function() return unit:getPoint() end)
    if ok and type(point) == "table" and type(point.x) == "number"
        and type(point.z) == "number" then
        return point
    end
    return nil
end

local function distance_in_meters(a, b)
    local dx = a.x - b.x
    local dz = a.z - b.z
    return math.sqrt(dx * dx + dz * dz)
end

local function los_between(from_point, to_point)
    local from = { x = from_point.x, y = (from_point.y or 0) + 2, z = from_point.z }
    local to = { x = to_point.x, y = (to_point.y or 0) + 2.5, z = to_point.z }
    local ok, visible = pcall(land.isVisible, from, to)
    return ok and visible == true
end

local function player_name_of(unit)
    local ok, name = pcall(function() return unit:getPlayerName() end)
    if ok then return name end
    return nil
end

local function occupied_members(flight)
    local occupied = {}
    for _, member in ipairs(flight.units) do
        if member.client then
            local unit = unit_by_name(member.name)
            if unit and player_name_of(unit) ~= nil then
                occupied[#occupied + 1] = member
            end
        end
    end
    table.sort(occupied, function(a, b) return a.name < b.name end)
    return occupied
end

local function client_label(client)
    local callsign = client.member.callsign
    if type(callsign) == "string" and callsign ~= "" then
        return callsign .. " (" .. client.unit_name .. ")"
    end
    return client.unit_name
end

local function valid_client(flight, unit_name)
    local client = flight.clients[unit_name]
    if not client or not client.active or not client.member.client then return nil end
    local unit = unit_by_name(unit_name)
    if not unit or player_name_of(unit) == nil then return nil end
    return client, unit
end

local function health_fraction_of(unit)
    local ok_life, life = pcall(function() return unit:getLife() end)
    local ok_life0, life0 = pcall(function() return unit:getLife0() end)
    if not ok_life or not ok_life0 or type(life) ~= "number"
        or type(life0) ~= "number" or life0 <= 0 then
        return nil
    end
    local fraction = life / life0
    if fraction < 0 then return 0 end
    if fraction > 1 then return 1 end
    return fraction
end

-- Death evidence ---------------------------------------------------------------

local event_arrays = { "dead_events", "crash_events", "unit_lost_events", "kill_events" }

local function refresh_dead_names()
    for _, array_name in ipairs(event_arrays) do
        local events = rawget(_G, array_name)
        if type(events) == "table" then
            local seen = state._dead_seen[array_name]
            for index = seen + 1, #events do
                local name = events[index]
                if type(name) == "string" then state._dead_names[name] = true end
            end
            state._dead_seen[array_name] = #events
        end
    end
end

-- The second return value distinguishes confirmed death from an unresolved or
-- despawned object, whose last offered position may still be reportable.
local function living_unit(unit_name)
    if state._dead_names[unit_name] then return nil, true end
    local unit = reportable_object_by_name(unit_name)
    if not unit then return nil, false end
    local ok, life = pcall(function() return unit:getLife() end)
    if ok and type(life) == "number" and life <= 0 then return nil, true end
    return unit, false
end

-- Contact detection ------------------------------------------------------------

local function record_contact(client, unit_name, identified, point)
    if state._dead_names[unit_name] or not state._unit_sites[unit_name] or not point then
        return
    end
    client.contacts[unit_name] = true
    client.contact_positions[unit_name] = { x = point.x, z = point.z }
    if identified then client.identified[unit_name] = true end
end

local function visual_contacts(client, player_unit)
    local point = unit_point(player_unit)
    if not point then return end
    for _, unit_name in ipairs(sorted_keys(state._unit_sites)) do
        local contact = living_unit(unit_name)
        local contact_point = contact and unit_point(contact) or nil
        if contact_point
            and distance_in_meters(point, contact_point) <= RECON_VISUAL_RANGE_IN_METERS
            and los_between(point, contact_point) then
            record_contact(client, unit_name, true, contact_point)
        end
    end
end

local function sam_tracking_contacts(client, player_unit)
    local ok_name, player_unit_name = pcall(function() return player_unit:getName() end)
    if not ok_name then return end
    for _, unit_name in ipairs(sorted_keys(state._unit_sam)) do
        local sam = living_unit(unit_name)
        if sam then
            local ok, _, tracked = pcall(function() return sam:getRadar() end)
            if ok and type(tracked) == "table" then
                local ok_tracked, tracked_name = pcall(function() return tracked:getName() end)
                if ok_tracked and tracked_name == player_unit_name then
                    record_contact(client, unit_name, true,
                        unit_point(sam) or unit_point(player_unit))
                end
            end
        end
    end
end

local function skip_ai_detection(unit_name)
    local callback = state._callbacks.should_skip_ai_detection
    if not callback then return false end
    local ok, skip = pcall(callback, unit_name)
    return ok and skip == true
end

local function ai_detection_contacts(client, flight)
    for _, member in ipairs(flight.units) do
        -- With one occupied client, every currently AI-controlled member can
        -- supply that client's wingman picture, including a vacated client slot.
        local ai_unit = unit_by_name(member.name)
        if ai_unit and player_name_of(ai_unit) == nil
            and not skip_ai_detection(member.name) then
                local ok_controller, controller = pcall(function() return ai_unit:getController() end)
                if ok_controller and controller then
                    local ok_targets, targets = pcall(function()
                        return controller:getDetectedTargets(
                            Controller.Detection.VISUAL,
                            Controller.Detection.OPTIC,
                            Controller.Detection.RADAR,
                            Controller.Detection.IRST)
                    end)
                    if ok_targets and type(targets) == "table" then
                        local detected = {}
                        for _, target in pairs(targets) do
                            if type(target) == "table" and target.object ~= nil and target.distance then
                                local ok_name, object_name = pcall(function() return target.object:getName() end)
                                if ok_name and living_unit(object_name)
                                    and state._unit_sites[object_name] then
                                    detected[#detected + 1] = {
                                        name = object_name,
                                        identified = target.type == true,
                                    }
                                end
                            end
                        end
                        table.sort(detected, function(a, b) return a.name < b.name end)
                        for _, target in ipairs(detected) do
                            local contact = living_unit(target.name)
                            record_contact(client, target.name, target.identified,
                                contact and unit_point(contact) or nil)
                        end
                    end
                end
            end
    end
end

local function detect_contacts(flight, client, unit, sole_occupied_client)
    visual_contacts(client, unit)
    sam_tracking_contacts(client, unit)
    if sole_occupied_client then ai_detection_contacts(client, flight) end
end

-- Nearest-cluster selection ----------------------------------------------------

local function unreported_units(client, captured_units)
    local captured = {}
    for _, unit in ipairs(captured_units or {}) do captured[unit.name] = unit end
    local units = {}
    for _, unit_name in ipairs(sorted_keys(client.contacts)) do
        if not client.submitted[unit_name] and not state._dead_names[unit_name] then
            local unit, confirmed_dead = living_unit(unit_name)
            if confirmed_dead then
                state._dead_names[unit_name] = true
            else
                local point = unit and unit_point(unit) or nil
                -- A captured offer remains submittable if its observed DCS object
                -- disappears before the click. Confirmed death never uses this
                -- fallback, and no liveness or health is invented for despawn.
                if not unit and captured[unit_name] then point = captured[unit_name].point end
                if point then
                    units[#units + 1] = {
                        name = unit_name,
                        site = state._unit_sites[unit_name],
                        point = { x = point.x, z = point.z },
                    }
                end
            end
        end
    end
    return units
end

local function nearest_cluster(client, aircraft_point, captured_units)
    if not aircraft_point then return nil end
    local candidates = {}
    for _, unit in ipairs(unreported_units(client, captured_units)) do
        unit.distance = distance_in_meters(aircraft_point, unit.point)
        if unit.distance <= RECON_REPORT_RANGE_IN_METERS then
            candidates[#candidates + 1] = unit
        end
    end
    table.sort(candidates, function(a, b)
        if a.distance ~= b.distance then return a.distance < b.distance end
        return a.name < b.name
    end)
    local seed = candidates[1]
    if not seed then return nil end

    local members = {}
    for _, unit in ipairs(unreported_units(client, captured_units)) do
        -- Membership is measured only from the seed, never chained through
        -- another member. It may cross site boundaries and the 10 NM seed range.
        if distance_in_meters(seed.point, unit.point) <= RECON_CLUSTER_RADIUS_IN_METERS then
            members[#members + 1] = unit
        end
    end
    table.sort(members, function(a, b) return a.name < b.name end)
    return { seed = seed.name, distance = seed.distance, units = members }
end

local function cluster_key(cluster)
    local names = { cluster.seed }
    for _, unit in ipairs(cluster.units) do names[#names + 1] = unit.name end
    table.sort(names)
    return table.concat(names, "\31")
end

-- Persistent shared menu tree --------------------------------------------------

local menu_roots = {}       -- group id -> root token
local menu_clients = {}     -- group id -> unit name -> menu record

local function remove_commands(client_menu)
    for _, token in ipairs(client_menu.commands or {}) do
        pcall(missionCommands.removeItemForGroup, client_menu.group_id, token)
    end
    client_menu.commands = {}
end

local function remove_client_menu(group_id, unit_name)
    local by_client = menu_clients[group_id]
    local client_menu = by_client and by_client[unit_name]
    if not client_menu then return end
    remove_commands(client_menu)
    pcall(missionCommands.removeItemForGroup, group_id, client_menu.token)
    by_client[unit_name] = nil
end

local function remove_flight_menu(group_id)
    for _, unit_name in ipairs(sorted_keys(menu_clients[group_id])) do
        remove_client_menu(group_id, unit_name)
    end
    menu_clients[group_id] = nil
    local root = menu_roots[group_id]
    if root ~= nil then
        pcall(missionCommands.removeItemForGroup, group_id, root)
        menu_roots[group_id] = nil
    end
end

local function ensure_flight_root(flight)
    if menu_roots[flight.group_id] ~= nil then return menu_roots[flight.group_id] end
    local ok, root = pcall(missionCommands.addSubMenuForGroup,
        flight.group_id, "Warden Intel")
    if not ok or root == nil then return nil end
    menu_roots[flight.group_id] = root
    menu_clients[flight.group_id] = {}
    return root
end

local function ensure_client_menu(flight, client)
    local root = ensure_flight_root(flight)
    if not root then return nil end
    menu_clients[flight.group_id] = menu_clients[flight.group_id] or {}
    local by_client = menu_clients[flight.group_id]
    local existing = by_client[client.unit_name]
    local label = client_label(client)
    if existing and existing.label == label then return existing end
    if existing then remove_client_menu(flight.group_id, client.unit_name) end
    local ok, token = pcall(missionCommands.addSubMenuForGroup,
        flight.group_id, label, root)
    if not ok or token == nil then return nil end
    local client_menu = {
        group_id = flight.group_id,
        token = token,
        label = label,
        signature = nil,
        commands = {},
    }
    by_client[client.unit_name] = client_menu
    return client_menu
end

local function menu_signature(entries)
    local parts = {}
    for _, entry in ipairs(entries) do
        parts[#parts + 1] = tostring(entry.order) .. ":" .. entry.key .. "#" .. entry.label
    end
    return table.concat(parts, "|")
end

local function rebuild_client_menu(flight, client, entries)
    local client_menu = ensure_client_menu(flight, client)
    if not client_menu then
        client.menu_signature = nil
        return
    end
    table.sort(entries, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        if a.key ~= b.key then return a.key < b.key end
        return a.label < b.label
    end)
    local signature = menu_signature(entries)
    if client.menu_signature == signature and client_menu.signature == signature then
        return
    end
    remove_commands(client_menu)
    local commands = {}
    local complete = true
    for _, entry in ipairs(entries) do
        local captured = entry
        -- Client state persists across rejoin, but callbacks do not: every menu
        -- action belongs only to the occupancy generation that installed it.
        local captured_generation = client.occupancy_generation
        local ok, token = pcall(missionCommands.addCommandForGroup,
            flight.group_id, captured.label, client_menu.token, function()
                if client.occupancy_generation ~= captured_generation then return end
                captured.handler(unpack_args(captured.args))
            end)
        if ok and token ~= nil then
            commands[#commands + 1] = token
        else
            complete = false
        end
    end
    client_menu.commands = commands
    client_menu.signature = complete and signature or nil
    client.menu_signature = client_menu.signature
end

local function reporting_blocked(client)
    local callback = state._callbacks.is_reporting_blocked
    if not callback then return false end
    local ok, blocked = pcall(callback, client.flight.group_id, client.unit_name)
    return ok and blocked == true
end

local function client_menu_entries(flight, client, aircraft_point)
    local entries = {}
    if reporting_blocked(client) then
        local callback = state._callbacks.client_menu_entries
        if callback then
            local ok, kicas_entries = pcall(callback, flight.group_id, client.unit_name)
            if ok and type(kicas_entries) == "table" then
                for _, entry in ipairs(kicas_entries) do entries[#entries + 1] = entry end
            end
        end
        return entries
    end

    if warden_radio_available and not client.checked_in
        and (client.prompted or next(client.contacts) ~= nil) then
        entries[#entries + 1] = {
            order = 10,
            key = "checkin",
            label = "Check in with Warden",
            handler = recon_reporting.check_in,
            args = { flight.group_id, client.unit_name },
        }
    end

    -- Keep the current offer's captured positions available while rebuilding
    -- menus. Otherwise a poll after an offered object disappears clears or
    -- changes the offer before its existing callback can be selected.
    local captured_units = client.offered_cluster and client.offered_cluster.units or nil
    local cluster = nearest_cluster(client, aircraft_point, captured_units)
    if cluster then
        local key = cluster_key(cluster)
        local previous = client.offered_cluster
        local generation = previous and previous.key == key and previous.generation
            or (client.offer_generation or 0) + 1
        client.offer_generation = generation
        client.offered_cluster = {
            key = key,
            generation = generation,
            seed = cluster.seed,
            units = cluster.units,
        }
        entries[#entries + 1] = {
            order = 20,
            key = "report:" .. generation .. ":" .. key,
            label = "Report nearest enemy units (" .. tostring(#cluster.units) .. ")",
            handler = recon_reporting.submit_report,
            args = { flight.group_id, client.unit_name, key, generation },
        }
    else
        client.offered_cluster = nil
    end
    return entries
end

local function rebuild_flight_menus_unlocked(flight)
    local occupied = occupied_members(flight)
    local occupied_names = {}
    for _, member in ipairs(occupied) do occupied_names[member.name] = true end
    local departed = {}

    -- Invalidate every departed slot before invoking callbacks, even when menu
    -- creation previously failed. Stale clicks therefore always become no-ops.
    for _, unit_name in ipairs(sorted_keys(flight.clients)) do
        local client = flight.clients[unit_name]
        if not occupied_names[unit_name] then
            remove_client_menu(flight.group_id, unit_name)
            if client.active then
                client.active = false
                client.occupancy_generation = client.occupancy_generation + 1
                client.offered_cluster = nil
                client.offer_generation = (client.offer_generation or 0) + 1
                departed[#departed + 1] = unit_name
            end
        end
    end

    for _, member in ipairs(occupied) do
        local client = flight.clients[member.name]
        local unit = unit_by_name(member.name)
        if client and client.active and unit then
            client.last_position = unit_point(unit) or client.last_position
            local entries = client_menu_entries(flight, client, client.last_position)
            rebuild_client_menu(flight, client, entries)
        end
    end
    return departed
end

local function rebuild_flight_menus(flight)
    if flight.rebuilding_menus then return end
    flight.rebuilding_menus = true
    local departed = {}
    local ok, err = pcall(function()
        departed = rebuild_flight_menus_unlocked(flight)
    end)
    flight.rebuilding_menus = nil
    if not ok then error(err) end
    for _, unit_name in ipairs(departed) do
        if state._callbacks.on_client_abandoned then
            pcall(state._callbacks.on_client_abandoned, flight.group_id, unit_name)
        end
    end
end

-- Check-in ---------------------------------------------------------------------

function recon_reporting.check_in(group_id, unit_name)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    local client = valid_client(flight, unit_name)
    if not client or client.checked_in or not warden_radio_available then return end
    if not (recon_kicas_audio and type(recon_kicas_audio.exchange) == "function"
        and type(recon_kicas_audio.checkin_lines) == "function") then
        return
    end

    local sector = flight.target or ""
    if flight.search_center_x and flight.search_center_z and COORDINATE
        and type(COORDINATE.NewFromVec2) == "function" then
        local ok, coordinate = pcall(COORDINATE.NewFromVec2, COORDINATE,
            { x = flight.search_center_x, y = flight.search_center_z })
        if ok and coordinate and type(coordinate.ToStringMGRS) == "function" then
            local ok_mgrs, text = pcall(coordinate.ToStringMGRS, coordinate, { MGRS_Accuracy = 5 })
            if ok_mgrs and type(text) == "string" then
                local _, square = string.match(text, "MGRS%s+(%S+)%s+(%S+)")
                sector = square or sector
            end
        end
    end
    local callsign = client.member.callsign or flight.aircraft_callsign
    local first, second = recon_kicas_audio.checkin_lines(callsign, flight.name, sector)
    local ok, accepted = pcall(recon_kicas_audio.exchange, first, second)
    if not ok or accepted ~= true then return end
    client.checked_in = true
    rebuild_flight_menus(flight)
end

local function prompt_check_in(flight, client)
    if not warden_radio_available or client.prompted or client.checked_in then return end
    client.prompted = true
    if not (trigger and trigger.action and trigger.action.outTextForUnit) then return end
    local unit = unit_by_name(client.unit_name)
    local unit_id = unit and unit.getID and unit:getID()
    if unit_id then
        pcall(trigger.action.outTextForUnit, unit_id,
            "Tune your radio to Warden on " .. tostring(flight.frequency or "")
                .. " MHz AM. To check in, select F10 → Warden Intel → "
                .. client_label(client) .. " → Check in with Warden.",
            20, false)
    end
end

local function update_waypoint2_presence(flight, client, point)
    if not point or flight.waypoint2_x == nil or flight.waypoint2_z == nil
        or client.prompted or client.checked_in then
        return
    end
    if distance_in_meters(point,
        { x = flight.waypoint2_x, z = flight.waypoint2_z })
        <= RECON_WAYPOINT2_PROMPT_RADIUS_IN_METERS then
        prompt_check_in(flight, client)
    end
end

-- Reporting and export ---------------------------------------------------------

local function site_position(site_uuid, fallback)
    local site = state._site_index[site_uuid]
    if site and type(site.x) == "number" and type(site.z) == "number" then
        return site.x, site.z
    end
    return fallback.x, fallback.z
end

local function mgrs_fields(point)
    if not point or not COORDINATE or type(COORDINATE.NewFromVec2) ~= "function" then
        return nil
    end
    local ok, coordinate = pcall(COORDINATE.NewFromVec2, COORDINATE,
        { x = point.x, y = point.z })
    if not ok or not coordinate or type(coordinate.ToStringMGRS) ~= "function" then
        return nil
    end
    local ok_mgrs, text = pcall(coordinate.ToStringMGRS, coordinate, { MGRS_Accuracy = 5 })
    if not ok_mgrs or type(text) ~= "string" then return nil end
    local zone, square, easting = string.match(text, "MGRS%s+(%S+)%s+(%S+)%s+(%d+)")
    if not square or not easting then return nil end
    return square, string.sub(easting .. "00", 1, 2), zone
end

local function observed_report_text(flight, client, site_uuid, observed, identified)
    local site = state._site_index[site_uuid]
    local report_unit
    for _, pass_identified in ipairs({ true, false }) do
        if report_unit then break end
        for _, unit in ipairs(site and site.units or {}) do
            if observed[unit.name] and (not pass_identified or identified[unit.name]) then
                report_unit = unit
                break
            end
        end
    end
    local observed_name = report_unit and report_unit.name or "unidentified unit"
    local x, z = site_position(site_uuid, client.last_position or { x = 0, z = 0 })
    local sector = mgrs_fields({ x = x, z = z }) or ""
    local observed_position = report_unit and client.contact_positions[report_unit.name]
    local location_square, easting = mgrs_fields(observed_position)
    local location = location_square and (location_square .. easting) or ""
    return "Warden – " .. (client.member.callsign or flight.aircraft_callsign)
        .. " – Contact " .. observed_name .. " at " .. location .. ".",
        sector, observed_name, location
end

local function snapshot_site_units(site_uuid, identified, observed)
    identified = identified or {}
    local site = state._site_index[site_uuid]
    local units = {}
    for _, unit in ipairs(site and site.units or {}) do
        if type(unit.name) == "string" and (observed == nil or observed[unit.name]) then
            local entry = {
                name = unit.name,
                id = unit.id,
                type = identified[unit.name] and unit.type or "unknown",
            }
            local live, confirmed_dead = living_unit(unit.name)
            if confirmed_dead then
                state._dead_names[unit.name] = true
                entry.alive = false
            elseif live then
                entry.alive = true
                entry.health = health_fraction_of(live)
            end
            units[#units + 1] = entry
        end
    end
    return units
end

local function update_site_report(flight, client, site_uuid, observed, identified,
    cluster_id, eligible_threats)
    local report = state._reports[site_uuid]
    if not report then
        local x, z = site_position(site_uuid, client.last_position or { x = 0, z = 0 })
        report = {
            site = site_uuid,
            x = x,
            z = z,
            time = timer.getTime(),
            flights = {},
            units = {},
            observed = {},
            identified = {},
        }
        state._reports[site_uuid] = report
    end
    report.flights[flight.name] = true
    report.observed = report.observed or {}
    report.identified = report.identified or {}
    for _, unit_name in ipairs(sorted_keys(observed)) do
        report.observed[unit_name] = true
        if identified[unit_name] then report.identified[unit_name] = true end
    end
    report.units = snapshot_site_units(site_uuid, report.identified, report.observed)

    if state._callbacks.on_report_submitted then
        pcall(state._callbacks.on_report_submitted,
            flight.group_id, flight.name, site_uuid, observed, identified,
            client.unit_name, cluster_id)
    end
    local callsign = client.member.callsign or flight.aircraft_callsign
    local warden_line, sector, observed_name, location = observed_report_text(
        flight, client, site_uuid, observed, identified)
    if state._callbacks.on_report_response then
        local reply = callsign .. " – Warden – "
            .. (eligible_threats and "Copy. Are you able to engage the target?" or "Report received.")
        pcall(state._callbacks.on_report_response, flight.group_id, site_uuid,
            sector, warden_line, reply, client.unit_name, cluster_id)
    end
    if recon_kicas_audio and type(recon_kicas_audio.exchange) == "function"
        and type(recon_kicas_audio.report_lines) == "function" then
        local first_line, second_line = recon_kicas_audio.report_lines(
            callsign, flight.name, observed_name, location, eligible_threats == true)
        pcall(recon_kicas_audio.exchange, first_line, second_line)
    end
end

function recon_reporting.submit_report(group_id, unit_name, offered_key, offered_generation)
    local flight = state._flights[tonumber(group_id)]
    if not flight then return end
    local client, live_unit = valid_client(flight, unit_name)
    if not client or reporting_blocked(client) or type(offered_key) ~= "string"
        or type(offered_generation) ~= "number" then
        return
    end
    local offered = client.offered_cluster
    if not offered or offered.key ~= offered_key
        or offered.generation ~= offered_generation or #offered.units == 0 then
        return
    end

    -- Revalidate against the live aircraft and current death evidence. Never
    -- fall back to a polled position: an old offer is invalid if the aircraft
    -- has moved. Captured positions are used only for offered units whose DCS
    -- object disappeared without confirmed death.
    refresh_dead_names()
    local aircraft_point = unit_point(live_unit)
    if not aircraft_point then return end
    client.last_position = aircraft_point
    local cluster = nearest_cluster(client, aircraft_point, offered.units)
    if not cluster or cluster_key(cluster) ~= offered_key or #cluster.units == 0 then
        return
    end
    local by_site = {}
    for _, member in ipairs(cluster.units) do
        if client.submitted[member.name] then return end
        by_site[member.site] = by_site[member.site] or { observed = {}, identified = {} }
        by_site[member.site].observed[member.name] = true
        by_site[member.site].identified[member.name] = client.identified[member.name] == true
    end

    -- No export or workflow mutation occurs until the whole click validates.
    state._next_cluster_id = state._next_cluster_id + 1
    local cluster_id = state._next_cluster_id
    local eligible = false
    client.offered_cluster = nil
    local observed_units, identified_units = {}, {}
    for _, member in ipairs(cluster.units) do
        client.submitted[member.name] = true
        observed_units[member.name] = true
        if client.identified[member.name] then identified_units[member.name] = true end
    end

    if state._callbacks.on_cluster_reported then
        local ok, decision = pcall(state._callbacks.on_cluster_reported,
            flight.group_id, client.unit_name, cluster_id, cluster.units,
            observed_units, identified_units)
        eligible = ok and decision == true
    end
    if state._callbacks.on_cluster_response then
        pcall(state._callbacks.on_cluster_response,
            flight.group_id, client.unit_name, cluster_id, eligible)
    end
    for _, site_uuid in ipairs(sorted_keys(by_site)) do
        update_site_report(flight, client, site_uuid,
            by_site[site_uuid].observed, by_site[site_uuid].identified,
            cluster_id, eligible)
    end
    dirty_state = true
    rebuild_flight_menus(flight)
end

-- Occupancy and polling --------------------------------------------------------

local function invalidate_client(client)
    client.active = false
    client.occupancy_generation = client.occupancy_generation + 1
    client.offered_cluster = nil
    client.offer_generation = (client.offer_generation or 0) + 1
end

local function refresh_reported_sites()
    for _, site_uuid in ipairs(sorted_keys(state._reports)) do
        local report = state._reports[site_uuid]
        local units = snapshot_site_units(site_uuid, report.identified, report.observed)
        local changed = #units ~= #report.units
        if not changed then
            for index, unit in ipairs(units) do
                local previous = report.units[index]
                if not previous or previous.name ~= unit.name or previous.id ~= unit.id
                    or previous.type ~= unit.type or previous.alive ~= unit.alive
                    or previous.health ~= unit.health then
                    changed = true
                    break
                end
            end
        end
        if changed then
            report.units = units
            dirty_state = true
        end
    end
end

function recon_reporting.refresh_menus(group_id)
    local flight = state._flights[tonumber(group_id)]
    if flight then rebuild_flight_menus(flight) end
end

function recon_reporting.poll()
    refresh_dead_names()
    refresh_reported_sites()

    for _, group_id in ipairs(sorted_keys(state._flights)) do
        local flight = state._flights[group_id]
        local occupied = occupied_members(flight)
        if #occupied > 0 then
            flight.occupied_seen = true
            local flight_resumed = not flight.active
            flight.active = true
            for _, member in ipairs(flight.units) do
                local unit = unit_by_name(member.name)
                if unit then
                    local ok_air, in_air = pcall(function() return unit:inAir() end)
                    if ok_air and in_air == true then flight.executed = true end
                end
            end

            local resumed_clients = {}
            for _, member in ipairs(occupied) do
                local client = flight.clients[member.name]
                local unit = unit_by_name(member.name)
                if client and unit then
                    if not client.active then
                        client.active = true
                        resumed_clients[#resumed_clients + 1] = member.name
                    end
                    local point = unit_point(unit)
                    client.last_position = point or client.last_position
                    detect_contacts(flight, client, unit, #occupied == 1)
                    update_waypoint2_presence(flight, client, point)
                end
            end
            rebuild_flight_menus(flight)
            if flight_resumed and state._callbacks.on_flight_resumed then
                pcall(state._callbacks.on_flight_resumed, flight.group_id, flight.name)
            end
            if state._callbacks.on_client_resumed then
                for _, unit_name in ipairs(resumed_clients) do
                    pcall(state._callbacks.on_client_resumed, flight.group_id, unit_name)
                end
            end
        else
            local flight_abandoned = flight.active
            local abandoned_clients = {}
            for _, unit_name in ipairs(sorted_keys(flight.clients)) do
                local client = flight.clients[unit_name]
                if client.active then
                    abandoned_clients[#abandoned_clients + 1] = unit_name
                    invalidate_client(client)
                end
            end
            flight.active = false
            remove_flight_menu(flight.group_id)
            if state._callbacks.on_client_abandoned then
                for _, unit_name in ipairs(abandoned_clients) do
                    pcall(state._callbacks.on_client_abandoned, flight.group_id, unit_name)
                end
            end
            if flight_abandoned and state._callbacks.on_flight_abandoned then
                pcall(state._callbacks.on_flight_abandoned, flight.group_id, flight.name)
            end
        end
    end

    for _, group_id in ipairs(sorted_keys(state._target_flights)) do
        local flight = state._target_flights[group_id]
        if #occupied_members(flight) > 0 then flight.occupied_seen = true end
        for _, member in ipairs(flight.units) do
            local unit = unit_by_name(member.name)
            if unit then
                local ok_air, in_air = pcall(function() return unit:inAir() end)
                if ok_air and in_air == true then flight.executed = true end
            end
        end
    end

    if state._callbacks.on_tick then pcall(state._callbacks.on_tick) end
    if state._callbacks.on_poll then pcall(state._callbacks.on_poll) end
    if rawget(_G, "mission_ended") then recon_reporting.finalize() end
    return timer.getTime() + RECON_POLL_IN_SECONDS
end

-- Final telemetry and targeted-sortie participation ---------------------------

local function participated(flight, require_occupancy)
    if require_occupancy and not flight.occupied_seen then return false end
    return flight.executed == true
end

function recon_reporting.finalize()
    if state._finalized then return end
    state._finalized = true
    refresh_dead_names()
    for _, site_uuid in ipairs(sorted_keys(state._reports)) do
        local report = state._reports[site_uuid]
        report.units = snapshot_site_units(site_uuid, report.identified, report.observed)
    end

    local sorties = {}
    local sortie_groups = {}
    local function record_sortie(flight)
        if sortie_groups[flight.group_id] then return end
        sortie_groups[flight.group_id] = true
        local record = { group = flight.name, site = flight.target }
        local site = state._site_index[flight.target]
        if site and type(site.x) == "number" and type(site.z) == "number" then
            record.x = site.x
            record.z = site.z
        end
        local identified = {}
        for _, unit_name in ipairs(sorted_keys(flight.clients)) do
            local client = flight.clients[unit_name]
            for _, contact_name in ipairs(sorted_keys(client.identified)) do
                identified[contact_name] = true
            end
        end
        record.units = snapshot_site_units(flight.target, identified)
        sorties[#sorties + 1] = record
    end
    for _, group_id in ipairs(sorted_keys(state._flights)) do
        local flight = state._flights[group_id]
        if flight.target and participated(flight, true) then record_sortie(flight) end
    end
    for _, group_id in ipairs(sorted_keys(state._target_flights)) do
        local flight = state._target_flights[group_id]
        if flight.target and participated(flight, false) then record_sortie(flight) end
    end
    table.sort(sorties, function(a, b)
        if a.group ~= b.group then return a.group < b.group end
        return tostring(a.site) < tostring(b.site)
    end)
    state._sorties = sorties
    dirty_state = true
end

-- Callback composition and payload --------------------------------------------

function recon_reporting.register_callbacks(callbacks)
    if type(callbacks) ~= "table" then return end
    for _, key in ipairs({
        "on_report_submitted", "on_report_response", "on_cluster_reported",
        "on_cluster_response", "on_flight_abandoned", "on_flight_resumed",
        "on_client_abandoned", "on_client_resumed", "on_tick",
        "should_skip_ai_detection", "on_poll", "on_collateral",
        "is_reporting_blocked", "client_menu_entries",
    }) do
        if type(callbacks[key]) == "function" then
            local previous = state._callbacks[key]
            local added = callbacks[key]
            if type(previous) ~= "function" then
                state._callbacks[key] = added
            elseif key == "should_skip_ai_detection" or key == "is_reporting_blocked"
                or key == "on_cluster_reported" then
                state._callbacks[key] = function(...)
                    local ok_previous, value_previous = pcall(previous, ...)
                    local ok_added, value_added = pcall(added, ...)
                    return (ok_previous and value_previous == true)
                        or (ok_added and value_added == true)
                end
            elseif key == "client_menu_entries" then
                state._callbacks[key] = function(...)
                    local combined = {}
                    local ok_previous, previous_entries = pcall(previous, ...)
                    local ok_added, added_entries = pcall(added, ...)
                    if ok_previous and type(previous_entries) == "table" then
                        for _, entry in ipairs(previous_entries) do
                            combined[#combined + 1] = entry
                        end
                    end
                    if ok_added and type(added_entries) == "table" then
                        for _, entry in ipairs(added_entries) do
                            combined[#combined + 1] = entry
                        end
                    end
                    return combined
                end
            else
                state._callbacks[key] = function(...)
                    local results = { pcall(previous, ...) }
                    pcall(added, ...)
                    return unpack_args(results, 2)
                end
            end
        end
    end
end

function recon_reporting.export()
    local reports = {}
    for _, site_uuid in ipairs(sorted_keys(state._reports)) do
        local report = state._reports[site_uuid]
        local flights = {}
        for _, flight_name in ipairs(sorted_keys(report.flights)) do
            flights[#flights + 1] = flight_name
        end
        reports[#reports + 1] = {
            site = report.site,
            x = report.x,
            z = report.z,
            time = report.time,
            flights = flights,
            units = report.units,
        }
    end
    return { reports = reports, targeted_sorties = state._sorties or {} }
end

-- Metadata registration --------------------------------------------------------

local function read_members(flight_meta)
    local members = {}
    local has_client = false
    for _, unit in ipairs(sorted_metadata(flight_meta.units, "name")) do
        if type(unit.name) == "string" then
            local member = {
                name = unit.name,
                client = unit.client == "true" or unit.client == true,
                callsign = unit.callsign,
            }
            members[#members + 1] = member
            if member.client then has_client = true end
        end
    end
    return members, has_client
end

for _, flight_meta in ipairs(sorted_metadata(dcsRetribution.ReconReporting.Flights, "groupId")) do
    local group_id = tonumber(flight_meta.groupId)
    if group_id then
        local members, has_client = read_members(flight_meta)
        if has_client then
            local flight = {
                group_id = group_id,
                name = flight_meta.name or tostring(group_id),
                aircraft_callsign = flight_meta.aircraftCallsign
                    or flight_meta.name or tostring(group_id),
                role = flight_meta.role,
                target = type(flight_meta.target) == "string" and flight_meta.target or nil,
                waypoint2_x = tonumber(flight_meta.waypoint2X),
                waypoint2_z = tonumber(flight_meta.waypoint2Z),
                search_center_x = tonumber(flight_meta.searchCenterX),
                search_center_z = tonumber(flight_meta.searchCenterZ),
                frequency = tonumber(dcsRetribution.ReconReporting.audioFrequency),
                units = members,
                clients = {},
                active = false,
                occupied_seen = false,
                executed = false,
            }
            for _, member in ipairs(members) do
                if member.client then
                    flight.clients[member.name] = {
                        flight = flight,
                        member = member,
                        unit_name = member.name,
                        identified = {},
                        contacts = {},
                        contact_positions = {},
                        submitted = {},
                        active = false,
                        occupancy_generation = 0,
                        last_position = { x = 0, z = 0 },
                        prompted = false,
                        checked_in = false,
                        menu_signature = nil,
                        offer_generation = 0,
                        offered_cluster = nil,
                        workflow = nil,
                    }
                end
            end
            state._flights[group_id] = flight
            state._flights_by_name[flight.name] = flight
        end
    end
end

for _, flight_meta in ipairs(sorted_metadata(
    dcsRetribution.ReconReporting.TargetedFlights, "groupId")) do
    local group_id = tonumber(flight_meta.groupId)
    if group_id and not state._flights[group_id]
        and type(flight_meta.target) == "string" then
        local members = read_members(flight_meta)
        state._target_flights[group_id] = {
            group_id = group_id,
            name = flight_meta.name or tostring(group_id),
            target = flight_meta.target,
            units = members,
            occupied_seen = false,
            executed = false,
        }
    end
end

-- DCS's native scheduler is one-shot: returning the next due time from the
-- callback keeps the poll recurring at the same 10 s cadence. The pcall keeps
-- one failed poll from ending all polling.
local function scheduled_poll()
    local ok, err = pcall(recon_reporting.poll)
    if not ok and env and env.warning then
        env.warning("DCSRetribution|Recon reporting poll failed: " .. tostring(err))
    end
    return timer.getTime() + RECON_POLL_IN_SECONDS
end
timer.scheduleFunction(scheduled_poll, nil, timer.getTime() + RECON_POLL_IN_SECONDS)

if world and world.addEventHandler and world.event and world.event.S_EVENT_TAKEOFF then
    world.addEventHandler({
        onEvent = function(_, event)
            if type(event) ~= "table" or event.id ~= world.event.S_EVENT_TAKEOFF
                or not event.initiator then return end
            local ok_name, unit_name = pcall(function() return event.initiator:getName() end)
            if not ok_name then return end
            for _, group_id in ipairs(sorted_keys(state._flights)) do
                local flight = state._flights[group_id]
                for _, member in ipairs(flight.units) do
                    if member.name == unit_name then flight.executed = true end
                end
            end
            for _, group_id in ipairs(sorted_keys(state._target_flights)) do
                local flight = state._target_flights[group_id]
                for _, member in ipairs(flight.units) do
                    if member.name == unit_name then flight.executed = true end
                end
            end
        end,
    })
end

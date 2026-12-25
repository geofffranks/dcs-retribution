-- Per-client Recon reporting harness. Usage:
-- lua recon_reporting_harness.lua <recon_reporting.lua> <json.lua>
local reporting_path = assert(arg[1])
local json_path = assert(arg[2])
local fixture = dofile("tests/resources/lua/recon_kicas_test_env.lua")

local SITE_A = "site-a"
local SITE_B = "site-b"
local NM = 1852

local function load_runtime(extra_flights, targeted_flights)
    dcsRetribution = {
        ReconReporting = {
            Sites = {
                { uuid = SITE_A, x = "1000", z = "2000", units = {
                    { name = "Alpha", id = "1", unitId = "101", type = "SA-8", threatClass = "sam", sam = "true" },
                    { name = "Beta", id = "2", unitId = "102", type = "ZSU", threatClass = "aaa", sam = "false" },
                    { name = "Chain", id = "3", unitId = "103", type = "T-72", threatClass = "armor", sam = "false" },
                    { name = "Far", id = "4", unitId = "104", type = "SA-8", threatClass = "sam", sam = "true" },
                    { name = "Never Seen", id = "6", unitId = "106", type = "T-72", threatClass = "armor", sam = "false" },
                    { name = "Static SAM", id = "7", unitId = "107", type = "SA-8", threatClass = "sam", sam = "false" },
                } },
                { uuid = SITE_B, x = "9000", z = "8000", units = {
                    { name = "Cross", id = "5", unitId = "105", type = "SA-10", threatClass = "sam", sam = "false" },
                } },
            },
            Flights = {
                { groupId = "41", name = "Recon 1", target = SITE_A, role = "Recon",
                    waypoint2X = "0", waypoint2Z = "0", units = {
                        { name = "Pilot One", client = "true", callsign = "Red One" },
                        { name = "Pilot Two", client = "true", callsign = "Red Two" },
                        { name = "AI Wingman", client = "false" },
                    } },
                { groupId = "42", name = "Recon 2", target = SITE_B, role = "Recon", units = {
                    { name = "Other Pilot", client = "true", callsign = "Blue One" },
                } },
            },
            TargetedFlights = {},
        },
    }
    for _, flight in ipairs(extra_flights or {}) do
        table.insert(dcsRetribution.ReconReporting.Flights, flight)
    end
    for _, flight in ipairs(targeted_flights or {}) do
        table.insert(dcsRetribution.ReconReporting.TargetedFlights, flight)
    end
    local env = fixture.create_environment()
    env.unit("Pilot One", { id = 1, player = "One", point = { x = 0, y = 0, z = 0 }, in_air = true })
    env.unit("Pilot Two", { id = 2, player = "Two", point = { x = 40000, y = 0, z = 40000 }, in_air = true })
    env.unit("Other Pilot", { id = 3, player = "Other", point = { x = 60000, y = 0, z = 60000 } })
    env.unit("AI Wingman", { id = 4, point = { x = 0, y = 0, z = 0 } })
    env.unit("Alpha", { id = 101, point = { x = 100, y = 0, z = 0 }, life = 50 })
    env.unit("Beta", { id = 102, point = { x = 200, y = 0, z = 0 } })
    env.unit("Chain", { id = 103, point = { x = 5 * NM + 200, y = 0, z = 0 } })
    env.unit("Cross", { id = 105, point = { x = 5 * NM, y = 0, z = 0 } })
    env.unit("Far", { id = 104, point = { x = 10 * NM + 1, y = 0, z = 0 } })
    env.static_object("Static SAM", {
        id = 107, point = { x = 60000, y = 0, z = 60000 }, life = 50,
    })
    dofile(reporting_path)
    return env
end

local function only_player(env)
    env.units["Pilot Two"]._player = nil
    env.units["Other Pilot"]._player = nil
end

local function report_for(env, group_id, slot)
    local command = assert(env.find_command(group_id, slot, "Report nearest"),
        "report offer missing for " .. tostring(slot))
    command.fn()
    return command
end

local function export_report(export, site_uuid)
    for _, report in ipairs(export.reports) do
        if report.site == site_uuid then return report end
    end
    return nil
end

local function exported_unit(report, unit_name)
    for _, unit in ipairs(report.units) do
        if unit.name == unit_name then return unit end
    end
    return nil
end

local env = load_runtime()
local client_one = recon_reporting._flights[41].clients["Pilot One"]
local client_two = recon_reporting._flights[41].clients["Pilot Two"]
recon_reporting.poll()

-- One persistent root per flight and callsign-only occupied client-slot labels.
assert(#env.roots(41) == 1 and env.roots(41)[1].label == "Warden Intel")
assert(#env.roots(42) == 1, "each flight owns exactly one Warden root")
local slots = env.submenus(41, "Warden Intel")
assert(#slots == 2 and slots[1].label == "Red One"
    and slots[2].label == "Red Two", "client labels must contain callsigns only")
env.assert_message("To check in, select F10 → Warden Intel → Red One → Check in with Warden.",
    { "Pilot One" })
env.assert_no_message("To check in, select F10 → Warden Intel → Red Two")
env.assert_no_radio_instructions()
assert(env.find_command(41, "Red One", "Check in with Warden"), "check-in prompt missing")
assert(env.find_command(41, "Red One", "Report nearest enemy units (3)"),
    "nearest seed must include units within 5 NM of the seed, including another site")
assert(not env.find_command(41, "Red One", "SA-8")
    and not env.find_command(41, "Red One", "ZSU"), "generic labels leaked unit types")
assert(not env.find_command(41, "Red Two", "Report nearest"), "contacts leaked between clients")
assert(client_one.contacts["Alpha"] and not client_two.contacts["Alpha"])
assert(client_one.submitted["Alpha"] == nil and client_two.submitted["Alpha"] == nil)

-- AI detections are ambiguous with two occupants and must not be attributed.
env.units["AI Wingman"]._detected = {
    { object = env.units["Far"], distance = 1000, type = false },
}
recon_reporting.poll()
assert(not client_one.contacts["Far"] and not client_two.contacts["Far"])

-- Unchanged polls preserve every menu token and addition/removal count.
local additions_before, removals_before = #env.additions, #env.removals
local tokens_before = env.find_command(41, "Red One", "Report nearest").token
recon_reporting.poll()
assert(#env.additions == additions_before and #env.removals == removals_before,
    "unchanged poll rebuilt menus")
assert(env.find_command(41, "Red One", "Report nearest").token == tokens_before)

-- Radar tracking belongs only to the exact tracked client, even at long range.
env.units["Far"]._tracked = env.units["Pilot Two"]
env.units["Far"]._radar_on = true
recon_reporting.poll()
assert(client_two.contacts["Far"] and client_two.identified["Far"])
assert(not client_one.contacts["Far"])

-- A captured click validates generation and membership; double/stale clicks no-op.
local stale_report = env.find_command(41, "Red One", "Report nearest")
local report_callback = stale_report.fn
local callback_sites = {}
local callback_replies = {}
recon_reporting.register_callbacks({
    on_report_submitted = function(group_id, _, site_uuid, observed, identified, unit_name)
        callback_sites[#callback_sites + 1] = {
            group = group_id, site = site_uuid, unit = unit_name,
            observed = observed, identified = identified,
        }
    end,
    on_report_response = function(_, site_uuid, _, _, reply, unit_name)
        callback_replies[#callback_replies + 1] = {
            site = site_uuid, unit = unit_name, reply = reply,
        }
    end,
})
local report_message_start = #env.messages + 1
report_callback()
local alpha_report_message = env.assert_message("Warden – Red One – Contact Alpha at",
    { "Pilot One" }, report_message_start)
assert(string.find(alpha_report_message.text, "\nRed One – Warden – Report received.", 1, true),
    "report reply was not included in the targeted text")
env.assert_message("Warden – Red One – Contact Cross at", { "Pilot One" }, report_message_start)
assert(#env.find_messages("Red One – Warden –", report_message_start) == 2,
    "each submitted site should emit one targeted report/reply message")
env.assert_no_message("Red Two – Warden", report_message_start)
env.assert_no_radio_instructions(report_message_start)
assert(client_one.submitted["Alpha"] and client_one.submitted["Beta"]
    and client_one.submitted["Cross"] and not client_one.submitted["Chain"],
    "cluster chained beyond 5 NM from its seed")
assert(not client_two.submitted["Alpha"], "submission leaked to another client")
assert(#callback_replies == 2, "report response callback count incorrect")
local report_messages = env.find_messages("Warden – Red One – Contact", report_message_start)
assert(#report_messages == 2, "expected two targeted report messages")
for index, callback_reply in ipairs(callback_replies) do
    assert(callback_reply.unit == "Pilot One", "report reply targeted wrong callback client")
    local displayed_reply = callback_reply.reply
    assert(string.find(report_messages[index].text, "\n" .. displayed_reply, 1, true),
        "callback and displayed report replies differ")
end
assert(#callback_sites == 2 and callback_sites[1].site == SITE_A
    and callback_sites[2].site == SITE_B, "cross-site callback count/order incorrect")
assert(callback_sites[1].observed["Alpha"] and callback_sites[1].observed["Beta"]
    and not callback_sites[1].observed["Cross"])
assert(callback_sites[2].observed["Cross"] and not callback_sites[2].observed["Alpha"])
report_callback()
assert(#callback_sites == 2, "stale/double report click exported twice")

local export = recon_reporting.export()
local cross_site_export = export
assert(#export.reports == 2)
assert(export.reports[1].site == SITE_A and export.reports[2].site == SITE_B)
assert(#export.reports[1].units == 2 and #export.reports[2].units == 1)
assert(export.reports[1].flights[1] == "Recon 1"
    and export.reports[2].flights[1] == "Recon 1")
assert(export.reports[1].units[1].health == 0.5)

-- The next nearest cluster is offered only after the previous submission.
local next_report = env.find_command(41, "Red One", "Report nearest")
assert(next_report and string.find(next_report.label, "(1)", 1, true),
    "next nearest cluster was not offered after submission")

-- Moving after an offer invalidates its captured callback. A fresh offer must
-- use the live aircraft position and cannot submit the old nearest cluster.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
env.units["Beta"]._point = { x = 30000, y = 0, z = 0 }
env.units["Cross"]._point = { x = 30000, y = 0, z = 0 }
env.units["Chain"]._point = { x = 60000, y = 0, z = 0 }
env.units["AI Wingman"]._detected = {
    { object = env.units["Beta"], distance = 1000, type = true },
    { object = env.units["Cross"], distance = 1000, type = true },
}
recon_reporting.poll()
local movement_client = recon_reporting._flights[41].clients["Pilot One"]
local movement_submitted = {}
local old_offer = assert(movement_client.offered_cluster)
local old_movement_key = old_offer.key
local old_movement_generation = old_offer.generation
assert(old_offer.seed == "Alpha")
local old_movement_callback = assert(env.find_command(41, "Red One", "Report nearest")).fn
env.units["Pilot One"]._point = { x = 30000, y = 0, z = 0 }
old_movement_callback()
local movement_stale_rejected = not movement_client.submitted["Alpha"]
    and not movement_client.submitted["Beta"] and not movement_client.submitted["Cross"]
assert(movement_stale_rejected, "moved aircraft submitted a stale offer")
recon_reporting.poll()
local new_offer = assert(movement_client.offered_cluster)
local movement_generation_increased = new_offer.generation > old_movement_generation
assert(new_offer.seed == "Beta" and new_offer.key ~= old_movement_key
    and movement_generation_increased,
    "fresh offer did not recluster from the live aircraft position")
assert(env.find_command(41, "Red One", "Report nearest")).fn()
assert(movement_client.submitted["Beta"] and not movement_client.submitted["Alpha"],
    "fresh click did not submit only the new nearest cluster")
for name in pairs(movement_client.submitted) do movement_submitted[#movement_submitted + 1] = name end
table.sort(movement_submitted)

-- Static theater objects use a separate DCS registry. They must be visible,
-- reportable, and exported with live health without becoming aircraft.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
for _, name in ipairs({ "Alpha", "Beta", "Cross", "Chain", "Far" }) do
    env.units[name]._point = { x = 60000, y = 0, z = 60000 }
end
env.static_objects["Static SAM"]._point = { x = 100, y = 0, z = 0 }
recon_reporting.poll()
local static_client = recon_reporting._flights[41].clients["Pilot One"]
local static_detected = static_client.contacts["Static SAM"] == true
    and static_client.identified["Static SAM"] == true
    and env.units["Static SAM"] == nil
assert(static_detected, "static-only DCS object was not visually detected")
assert(env.find_command(41, "Red One", "Report nearest enemy units (1)")).fn()
local static_export = recon_reporting.export()
local static_unit = static_export.reports[1] and static_export.reports[1].units[1]
local static_reported = static_client.submitted["Static SAM"] == true
    and static_unit and static_unit.name == "Static SAM"
    and static_unit.alive == true and static_unit.health == nil
assert(static_reported, "live static report incorrectly invented health")

-- Exact 10 NM inclusion and 5 NM non-chaining are tested in a fresh runtime.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
env.units["Alpha"]._point = { x = 10 * NM, y = 0, z = 0 }
env.units["Beta"]._point = { x = 15 * NM, y = 0, z = 0 }
env.units["Cross"]._point = { x = 15 * NM, y = 0, z = 0 }
env.units["Chain"]._point = { x = 20 * NM, y = 0, z = 0 }
env.units["Far"]._point = { x = 10 * NM + 1, y = 0, z = 0 }
-- Beyond-visual cluster members are observed by the sole client's AI wingman.
env.units["AI Wingman"]._detected = {
    { object = env.units["Beta"], distance = 1000, type = true },
    { object = env.units["Cross"], distance = 1000, type = true },
    { object = env.units["Chain"], distance = 1000, type = true },
}
recon_reporting.poll()
local boundary = env.find_command(41, "Red One", "Report nearest")
assert(boundary and string.find(boundary.label, "(3)", 1, true),
    "10 NM seed or 5 NM members were excluded")
assert(not recon_reporting._flights[41].clients["Pilot One"].contacts["Far"])
boundary.fn()
local boundary_client = recon_reporting._flights[41].clients["Pilot One"]
assert(boundary_client.submitted["Alpha"] and boundary_client.submitted["Beta"]
    and boundary_client.submitted["Cross"] and not boundary_client.submitted["Chain"])

-- Equal-distance seeds use stable unit name, not metadata/hash iteration order.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
env.units["Alpha"]._point = { x = 1000, y = 0, z = 0 }
env.units["Beta"]._point = { x = -1000, y = 0, z = 0 }
env.units["Cross"]._point = { x = 50000, y = 0, z = 0 }
env.units["Chain"]._point = { x = 60000, y = 0, z = 0 }
recon_reporting.poll()
local offered = recon_reporting._flights[41].clients["Pilot One"].offered_cluster
assert(offered.seed == "Alpha", "equal-distance seed did not use stable unit name")

-- Sole occupancy attributes observations from every current AI member,
-- including a vacated client slot, while preserving unknown identification.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
env.units["Pilot Two"]._detected = {
    { object = env.units["Far"], distance = 1000, type = false },
}
recon_reporting.poll()
local sole = recon_reporting._flights[41].clients["Pilot One"]
assert(sole.contacts["Far"] and not sole.identified["Far"],
    "sole-client AI detection lost or incorrectly identified an unknown contact")

-- Departure removes only that slot, invalidates stale callbacks, and rejoin does
-- not replay submitted state or another client's contacts.
env = load_runtime()
recon_reporting.poll()
local one = recon_reporting._flights[41].clients["Pilot One"]
local two = recon_reporting._flights[41].clients["Pilot Two"]
local departed_callback = env.find_command(41, "Red One", "Report nearest").fn
env.units["Pilot One"]._player = nil
recon_reporting.poll()
assert(not one.active and two.active and #env.submenus(41, "Warden Intel") == 1)
assert(#env.roots(41) == 1, "one client's departure removed the flight root")
departed_callback()
assert(not one.submitted["Alpha"])
env.units["Pilot One"]._player = "One"
env.units["Chain"]._point = { x = 60000, y = 0, z = 0 }
recon_reporting.poll()
assert(one.active and #env.submenus(41, "Warden Intel") == 2)
departed_callback()
assert(not one.submitted["Alpha"], "pre-departure report fired after rejoin")

-- Finalization retains targeted-sortie schema and unions per-client knowledge.
-- Make the identification sets disjoint so this fails if either client is omitted.
recon_reporting._flights[41].executed = true
recon_reporting._flights[41].occupied_seen = true
one.identified = { Alpha = true }
two.identified = { Beta = true }
assert(not one.identified["Beta"] and not two.identified["Alpha"])
recon_reporting.finalize()
export = recon_reporting.export()
assert(#export.targeted_sorties == 1 and export.targeted_sorties[1].site == SITE_A)
local sortie_units = {}
for _, unit in ipairs(export.targeted_sorties[1].units) do sortie_units[unit.name] = unit end
assert(sortie_units["Alpha"].type == "SA-8" and sortie_units["Beta"].type == "ZSU")
assert(sortie_units["Never Seen"].type == "unknown")
assert(sortie_units["Static SAM"].type == "unknown")

-- Check-in callbacks are likewise bound to one occupancy generation. Client
-- knowledge and check-in state persist, but the old click cannot mutate rejoin.
env = load_runtime()
recon_reporting.poll()
local rejoin_client = recon_reporting._flights[41].clients["Pilot One"]
local stale_checkin = assert(env.find_command(41, "Red One", "Check in with Warden")).fn
env.units["Pilot One"]._player = nil
recon_reporting.poll()
env.units["Pilot One"]._player = "One"
recon_reporting.poll()
local checkin_message_start = #env.messages + 1
stale_checkin()
assert(not rejoin_client.checked_in, "pre-departure check-in fired after rejoin")
env.assert_no_message("Checking in for recon mission", checkin_message_start)
assert(env.find_command(41, "Red One", "Check in with Warden")).fn()
assert(rejoin_client.checked_in, "current-occupancy check-in was rejected")
env.assert_message("Warden – Red One – Checking in for recon mission site-a.",
    { "Pilot One" }, checkin_message_start)
env.assert_message("Red One – Warden – Cleared to proceed with mission as fragged. Happy hunting.",
    { "Pilot One" }, checkin_message_start)
assert(#env.find_messages("Checking in for recon mission", checkin_message_start) == 1,
    "current check-in should emit exactly one targeted exchange")
env.assert_no_radio_instructions(checkin_message_start)

-- A previously offered contact remains submittable after its object disappears;
-- export uses the captured position without inventing alive or health values.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
recon_reporting.poll()
local disappeared_client = recon_reporting._flights[41].clients["Pilot One"]
local disappeared_offer = assert(disappeared_client.offered_cluster)
local disappeared_units = {}
for _, member in ipairs(disappeared_offer.units) do disappeared_units[member.name] = true end
assert(disappeared_units["Alpha"])
local disappeared_callback = assert(env.find_command(41, "Red One", "Report nearest")).fn
env.units["Alpha"] = nil
recon_reporting.poll()
assert(disappeared_client.offered_cluster
    and disappeared_client.offered_cluster.key == disappeared_offer.key
    and disappeared_client.offered_cluster.generation == disappeared_offer.generation,
    "polling cleared or replaced an offer whose object disappeared")
disappeared_callback()
assert(disappeared_client.submitted["Alpha"], "captured disappeared offer was rejected")
local disappeared_export = recon_reporting.export()
local disappeared_reported
for _, report_record in ipairs(disappeared_export.reports) do
    for _, unit_record in ipairs(report_record.units) do
        if unit_record.name == "Alpha" then disappeared_reported = unit_record end
    end
end
assert(disappeared_reported and disappeared_reported.alive == nil
    and disappeared_reported.health == nil,
    "disappeared offer invented liveness or health")

-- A resolvable zero-life object is confirmed dead even before its death event.
-- It cannot seed a cluster or be exported as alive with zero health.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
env.units["Alpha"]._life = 0
recon_reporting.poll()
local zero_life_client = recon_reporting._flights[41].clients["Pilot One"]
assert(zero_life_client.contacts["Alpha"] == nil
    and zero_life_client.offered_cluster
    and zero_life_client.offered_cluster.seed == "Beta",
    "zero-life object was detected or seeded a report cluster")
assert(env.find_command(41, "Red One", "Report nearest")).fn()
local zero_life_export = recon_reporting.export()
local zero_life_alpha
for _, report_record in ipairs(zero_life_export.reports) do
    for _, unit_record in ipairs(report_record.units) do
        if unit_record.name == "Alpha" then zero_life_alpha = unit_record end
    end
end
assert(zero_life_alpha == nil, "unsubmitted zero-life object entered a report")
assert(zero_life_client.submitted["Beta"] and not zero_life_client.submitted["Alpha"])

-- Death after an offer must not reuse that offer's captured position. The old
-- callback becomes stale when polling replaces or withdraws the dead cluster.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
recon_reporting.poll()
local dying_client = recon_reporting._flights[41].clients["Pilot One"]
local dying_offer = assert(dying_client.offered_cluster)
local dying_callback = assert(env.find_command(41, "Red One", "Report nearest")).fn
env.units["Alpha"]._life = 0
recon_reporting.poll()
dying_callback()
assert(not dying_client.submitted["Alpha"],
    "confirmed death reused a captured offer position")
assert(recon_reporting._dead_names["Alpha"],
    "zero-life object was not recorded as confirmed dead")

-- Death evidence can arrive after the last poll and immediately before a click.
-- Callback revalidation must consume it before considering captured positions.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
recon_reporting.poll()
local event_death_client = recon_reporting._flights[41].clients["Pilot One"]
local event_death_callback = assert(env.find_command(41, "Red One", "Report nearest")).fn
dead_events[#dead_events + 1] = "Alpha"
env.units["Alpha"] = nil
event_death_callback()
assert(not event_death_client.submitted["Alpha"],
    "callback ignored a death event received after the last poll")
assert(recon_reporting._dead_names["Alpha"],
    "callback did not refresh death-event evidence")

-- An unresolved object may use its captured position, but a resolved live
-- object with a temporarily unavailable point must not use stale coordinates.
env = load_runtime()
env.units["Pilot Two"]._player = nil
env.units["Other Pilot"]._player = nil
recon_reporting.poll()
local unavailable_point_client = recon_reporting._flights[41].clients["Pilot One"]
local unavailable_point_callback = assert(
    env.find_command(41, "Red One", "Report nearest")).fn
env.units["Alpha"].getPoint = function() return nil end
recon_reporting.poll()
unavailable_point_callback()
assert(not unavailable_point_client.submitted["Alpha"],
    "resolved object with no current point reused stale captured coordinates")

-- A callback that refreshes menus reenters the guarded builder without
-- duplicating roots/commands or recursively overflowing the stack.
env = load_runtime()
local reentered = false
recon_reporting.register_callbacks({
    on_report_response = function()
        if not reentered then
            reentered = true
            recon_reporting.refresh_menus(41)
        end
    end,
})
recon_reporting.poll()
assert(env.find_command(41, "Red One", "Report nearest")).fn()
assert(reentered and #env.roots(41) == 1 and #env.submenus(41, "Warden Intel") == 2,
    "reentrant menu refresh corrupted the persistent menu tree")
assert(env.find_command(41, "Red One", "Report nearest"),
    "reentrant refresh lost the next report offer")

-- Native text prompts address only the client at waypoint 2 and are not repeated.
env = load_runtime()
env.units["Pilot Two"]._point = { x = 40000, y = 0, z = 40000 }
recon_reporting.poll()
assert(#env.messages == 1 and env.messages[1].unit_id == 1
    and env.messages[1].text == "To check in, select F10 → Warden Intel → Red One → Check in with Warden.",
    "waypoint prompt was not addressed to the occupying client with callsign-only copy")
local text_prompt_count = #env.messages
recon_reporting.poll()
assert(#env.messages == text_prompt_count, "waypoint prompt repeated on an unchanged poll")

-- The native one-shot scheduler reschedules after normal and failed polls.
env = load_runtime()
assert(#env.scheduled == 1 and env.scheduled[1].time == env.now + 10,
    "native poll was not scheduled at the expected cadence")
local scheduled_poll = env.scheduled[1].fn
env.now = 110
assert(scheduled_poll() == 120, "successful native poll did not return its next due time")
local original_poll = recon_reporting.poll
recon_reporting.poll = function() error("simulated poll failure") end
env.now = 120
assert(scheduled_poll() == 130 and #env.warnings == 1,
    "failed native poll stopped recurrence or was not logged")
recon_reporting.poll = original_poll

-- Boolean callback composition preserves true from either registered consumer.
recon_reporting.register_callbacks({ on_cluster_reported = function() return false end })
recon_reporting.register_callbacks({ on_cluster_reported = function() return true end })
assert(recon_reporting._callbacks.on_cluster_reported() == true)

-- Targeted-sortie participation requires evidence of flight, not merely a
-- parked or occupied slot. Takeoff remains valid after landing; airstart and
-- AI-only flight are valid without a human occupant.
env = load_runtime({}, {
    { groupId = "50", name = "Parked AI", target = SITE_A,
        units = { { name = "Target AI parked", client = "false" } } },
    { groupId = "51", name = "Parked occupied", target = SITE_B,
        units = { { name = "Target human parked", client = "true" } } },
    { groupId = "52", name = "Ground loss only", target = SITE_B,
        units = { { name = "Target ground lost AI", client = "false" },
            { name = "Target ground lost human", client = "true" } } },
    { groupId = "53", name = "Flown landed", target = SITE_A,
        units = { { name = "Target AI flown", client = "false" },
            { name = "Target human flown", client = "true" } } },
    { groupId = "54", name = "Airstart", target = SITE_B,
        units = { { name = "Target AI airstart", client = "false" },
            { name = "Target human airstart", client = "true" } } },
    { groupId = "55", name = "AI only air", target = SITE_A,
        units = { { name = "Target AI only air", client = "false" } } },
    { groupId = "56", name = "AI only parked", target = SITE_B,
        units = { { name = "Target AI only parked", client = "false" } } },
})
for _, name in ipairs({ "Pilot One", "Pilot Two" }) do
    env.units[name]._in_air = false
end
env.unit("Target AI parked", { id = 500 })
env.unit("Target human parked", { id = 501, player = "Parked" })
env.unit("Target ground lost AI", { id = 502 })
env.unit("Target ground lost human", { id = 503, player = "Ground lost" })
env.unit("Target AI flown", { id = 504 })
env.unit("Target human flown", { id = 505 })
env.unit("Target AI airstart", { id = 506, in_air = true })
env.unit("Target human airstart", { id = 507 })
env.unit("Target AI only air", { id = 508, in_air = true })
env.unit("Target AI only parked", { id = 509 })
env.takeoff(env.units["Target AI flown"])
dead_events[#dead_events + 1] = "Target ground lost AI"
dead_events[#dead_events + 1] = "Target ground lost human"
recon_reporting.poll()
recon_reporting.finalize()
local participation = recon_reporting.export()
local participation_groups = {}
for _, sortie in ipairs(participation.targeted_sorties) do
    participation_groups[sortie.group] = sortie.site
end
assert(participation_groups["Flown landed"] == SITE_A
    and participation_groups["Airstart"] == SITE_B
    and participation_groups["AI only air"] == SITE_A,
    "flown/landed, airstart, or AI-only-air participation was omitted")
assert(participation_groups["Parked AI"] == nil
    and participation_groups["Parked occupied"] == nil
    and participation_groups["Ground loss only"] == nil
    and participation_groups["AI only parked"] == nil
    and participation_groups["Recon 1"] == nil and participation_groups["Recon 2"] == nil,
    "parked, ground-loss-only, or non-participating flight entered targeted sorties")
assert(#participation.targeted_sorties == 3 and #participation.reports == 0,
    "targeted flights created reports or unexpected sortie records")

-- Two clients in different flights may submit the same site independently.
-- Submission state survives rejoin, periodic health refreshes dirty the writer
-- without menu churn, and finalization refreshes liveness without new callbacks.
env = load_runtime()
only_player(env)
env.units["Other Pilot"]._player = "Other"
env.units["Other Pilot"]._point = { x = 0, y = 0, z = 0 }
env.units["Cross"]._point = { x = 60000, y = 0, z = 60000 }
env.units["Chain"]._point = { x = 60000, y = 0, z = 60000 }
local lifecycle_callbacks = {}
local lifecycle_responses = 0
recon_reporting.register_callbacks({
    on_report_submitted = function(group_id, _, site_uuid)
        lifecycle_callbacks[#lifecycle_callbacks + 1] = {
            group = group_id, site = site_uuid,
        }
    end,
    on_report_response = function() lifecycle_responses = lifecycle_responses + 1 end,
})
recon_reporting.poll()
local lifecycle_client = recon_reporting._flights[41].clients["Pilot One"]
local lifecycle_stale_report = assert(env.find_command(41, "Red One", "Report nearest")).fn
report_for(env, 41, "Red One")
report_for(env, 42, "Blue One")
local lifecycle_initial = recon_reporting.export()
local lifecycle_initial_report = assert(export_report(lifecycle_initial, SITE_A))
assert(#lifecycle_callbacks == 2 and lifecycle_callbacks[1].site == SITE_A
    and lifecycle_callbacks[2].site == SITE_A and lifecycle_responses == 2,
    "same-site submissions did not fire one callback/response per flight")
assert(#lifecycle_initial_report.flights == 2
    and lifecycle_initial_report.flights[1] == "Recon 1"
    and lifecycle_initial_report.flights[2] == "Recon 2",
    "same-site report did not aggregate both submitting flights")
assert(lifecycle_initial_report.x == 1000 and lifecycle_initial_report.z == 2000
    and lifecycle_initial_report.time == 100,
    "report wire coordinates or creation time are incorrect")
assert(exported_unit(lifecycle_initial_report, "Alpha").type == "SA-8"
    and exported_unit(lifecycle_initial_report, "Beta").type == "ZSU",
    "visual report did not preserve exact identified types")

env.units["Pilot One"]._player = nil
recon_reporting.poll()
assert(#env.roots(41) == 0, "last client's departure did not remove the flight root")
env.units["Pilot One"]._player = "One"
recon_reporting.poll()
local lifecycle_rejoin_report = env.find_command(41, "Red One", "Report nearest") ~= nil
local lifecycle_callbacks_before_stale = #lifecycle_callbacks
lifecycle_stale_report()
assert(not lifecycle_rejoin_report and lifecycle_client.submitted["Alpha"]
    and lifecycle_client.submitted["Beta"] and #lifecycle_callbacks == lifecycle_callbacks_before_stale,
    "rejoin replayed submitted state or accepted a pre-departure callback")

env.units["Alpha"]._life = 25
dirty_state = false
local lifecycle_additions_before = #env.additions
local lifecycle_removals_before = #env.removals
recon_reporting.poll()
local lifecycle_refreshed = recon_reporting.export()
local lifecycle_refresh_dirty = dirty_state
local lifecycle_menu_churn = (#env.additions - lifecycle_additions_before)
    + (#env.removals - lifecycle_removals_before)
assert(lifecycle_refresh_dirty and lifecycle_menu_churn == 0,
    "health-only refresh did not dirty state or rebuilt unchanged menus")
assert(exported_unit(assert(export_report(lifecycle_refreshed, SITE_A)), "Alpha").health == 0.25,
    "periodic poll did not refresh an existing report's health")

env.units["Beta"]._life = 0
env.now = 120
mission_ended = true
recon_reporting.poll()
local lifecycle_final = recon_reporting.export()
local lifecycle_final_report = assert(export_report(lifecycle_final, SITE_A))
local lifecycle_final_beta = exported_unit(lifecycle_final_report, "Beta")
assert(#lifecycle_callbacks == 2 and lifecycle_responses == 2
    and #lifecycle_final.reports == 1 and lifecycle_final_report.time == 100,
    "finalization duplicated callbacks or changed report identity/time")
assert(lifecycle_final_beta.alive == false and lifecycle_final_beta.health == nil
    and exported_unit(lifecycle_final_report, "Alpha").health == 0.25,
    "finalization did not refresh submitted-unit liveness and health")
assert(#lifecycle_final.targeted_sorties == 1
    and lifecycle_final.targeted_sorties[1].group == "Recon 1",
    "finalization changed targeted-sortie participation")
local lifecycle = {
    callback_sites = { lifecycle_callbacks[1].site, lifecycle_callbacks[2].site },
    responses = lifecycle_responses,
    initial = lifecycle_initial,
    rejoin_report_offer = lifecycle_rejoin_report,
    stale_callback_delta = #lifecycle_callbacks - lifecycle_callbacks_before_stale,
    refresh_dirty = lifecycle_refresh_dirty,
    menu_churn = lifecycle_menu_churn,
    refreshed = lifecycle_refreshed,
    final = lifecycle_final,
}

-- Response locations come from the observed unit, not the site or aircraft.
-- An AI-only unknown report stays unknown; a later visual poll upgrades exact
-- types before submission. Both use the production per-client response callback.
local function response_coordinate_stub()
    COORDINATE.NewFromVec2 = function(_, point)
        return { ToStringMGRS = function()
            if point.x == 70000 and point.y == 80000 then
                return "MGRS 38T AB 04000 00000"
            elseif point.x == 52000 and point.y == 62000 then
                return "MGRS 38T CZ 43000 00000"
            end
            return "MGRS 38T ZZ 99000 00000"
        end }
    end
end

local function move_contacts_far(env)
    for _, name in ipairs({ "Alpha", "Beta", "Chain", "Cross", "Far" }) do
        env.units[name]._point = { x = 200000, y = 0, z = 200000 }
    end
    env.static_objects["Static SAM"]._point = { x = 200000, y = 0, z = 200000 }
end

env = load_runtime()
only_player(env)
response_coordinate_stub()
move_contacts_far(env)
env.units["Cross"]._point = { x = 70000, y = 0, z = 80000 }
env.units["Pilot One"]._point = { x = 70000, y = 0, z = 80000 }
env.visible_filter = function() return false end
env.units["AI Wingman"]._detected = {
    { object = env.units["Cross"], distance = 100, type = false },
}
local unknown_response
recon_reporting.register_callbacks({
    on_report_response = function(_, site_uuid, sector, line, reply, unit_name)
        unknown_response = {
            site = site_uuid, sector = sector, line = line, reply = reply, unit = unit_name,
        }
    end,
})
recon_reporting.poll()
local unknown_client = recon_reporting._flights[41].clients["Pilot One"]
assert(unknown_client.contacts["Cross"] and not unknown_client.identified["Cross"],
    "AI-only contact did not remain unidentified")
local unknown_message_start = #env.messages + 1
report_for(env, 41, "Red One")
local unknown_message = env.assert_message("Warden – Red One – Contact Cross at AB04.",
    { "Pilot One" }, unknown_message_start)
local unknown_export = recon_reporting.export()
local unknown_report = assert(export_report(unknown_export, SITE_B))
assert(unknown_response and string.find(unknown_response.line, "Cross at AB04.", 1, true)
    and unknown_response.unit == "Pilot One" and #env.messages == unknown_message_start
    and unknown_message.text == "Warden – Red One – Contact Cross at AB04.\n"
        .. "Red One – Warden – Report received.",
    "unknown per-client response did not emit the exact targeted AB04 text")
assert(exported_unit(unknown_report, "Cross").type == "unknown"
    and unknown_report.x == 9000 and unknown_report.z == 8000 and unknown_report.time == 100,
    "AI-unknown wire report gained an identity or incorrect coordinates/time")
local wire_unknown = { export = unknown_export, response = unknown_response }

env = load_runtime()
only_player(env)
response_coordinate_stub()
move_contacts_far(env)
for _, name in ipairs({ "Alpha", "Beta" }) do
    env.units[name]._point = { x = 52000, y = 0, z = 62000 }
end
env.units["Pilot One"]._point = { x = 52000, y = 0, z = 62000 }
env.visible_filter = function() return false end
env.units["AI Wingman"]._detected = {
    { object = env.units["Alpha"], distance = 100, type = false },
    { object = env.units["Beta"], distance = 100, type = false },
}
local upgraded_response
recon_reporting.register_callbacks({
    on_report_response = function(_, site_uuid, sector, line, reply, unit_name)
        upgraded_response = {
            site = site_uuid, sector = sector, line = line, reply = reply, unit = unit_name,
        }
    end,
})
recon_reporting.poll()
local upgraded_client = recon_reporting._flights[41].clients["Pilot One"]
local identified_before_visual = upgraded_client.identified["Alpha"] == true
env.visible_filter = nil
env.units["AI Wingman"]._detected = {}
env.now = 110
recon_reporting.poll()
local identified_after_visual = upgraded_client.identified["Alpha"] == true
    and upgraded_client.identified["Beta"] == true
assert(not identified_before_visual and identified_after_visual,
    "visual identification did not upgrade earlier AI-unknown contacts")
report_for(env, 41, "Red One")
local upgraded_export = recon_reporting.export()
local upgraded_report = assert(export_report(upgraded_export, SITE_A))
assert(upgraded_response and string.find(upgraded_response.line, "Alpha at CZ43.", 1, true)
    and upgraded_response.unit == "Pilot One",
    "identified per-client response did not use CZ43")
assert(exported_unit(upgraded_report, "Alpha").type == "SA-8"
    and exported_unit(upgraded_report, "Beta").type == "ZSU"
    and upgraded_report.x == 1000 and upgraded_report.z == 2000
    and upgraded_report.time == 110,
    "upgraded wire report lost exact types, coordinates, or time")
local wire_upgraded = {
    identified_before_visual = identified_before_visual,
    identified_after_visual = identified_after_visual,
    export = upgraded_export,
    response = upgraded_response,
}

-- Check-in is per occupied client: one targeted two-line text exchange, and a
-- duplicate current click is a no-op. The root survives an empty command list.
env = load_runtime()
only_player(env)
move_contacts_far(env)
env.units["Alpha"]._point = { x = 100, y = 0, z = 0 }
env.units["Beta"]._point = { x = 200, y = 0, z = 0 }
recon_reporting.poll()
local checkin_client = recon_reporting._flights[41].clients["Pilot One"]
local checkin_command = assert(env.find_command(41, "Red One", "Check in with Warden"))
local checkin_root_after_contacts = #env.roots(41) == 1
local checkin_text_after_prompt = #env.messages
local checkin_message_start = checkin_text_after_prompt + 1
checkin_command.fn()
local checkin_labels_after = env.labels(41, "Red One")
local checkin_root_after = #env.roots(41) == 1
local checkin_text_after = #env.messages
local checkin_message = env.assert_message("Warden – Red One – Checking in for recon mission site-a.",
    { "Pilot One" }, checkin_message_start, 20)
assert(checkin_client.checked_in and checkin_text_after == checkin_text_after_prompt + 1
    and checkin_message.text == "Warden – Red One – Checking in for recon mission site-a.\n"
        .. "Red One – Warden – Cleared to proceed with mission as fragged. Happy hunting."
    and not env.find_command(41, "Red One", "Check in with Warden")
    and #checkin_labels_after == 1
    and string.find(checkin_labels_after[1], "Report nearest", 1, true),
    "check-in did not emit one targeted exchange and remove only its own command")
checkin_command.fn()
local checkin_duplicate_text_delta = #env.messages - checkin_text_after
assert(checkin_duplicate_text_delta == 0, "duplicate check-in emitted text")
report_for(env, 41, "Red One")
local checkin_labels_after_submit = env.labels(41, "Red One")
local checkin_root_after_submit = #env.roots(41) == 1
local checkin_additions_before = #env.additions
local checkin_removals_before = #env.removals
local checkin_text_before_repoll = #env.messages
recon_reporting.poll()
local checkin_poll_churn = (#env.additions - checkin_additions_before)
    + (#env.removals - checkin_removals_before)
assert(#checkin_labels_after_submit == 0 and checkin_root_after_contacts
    and checkin_root_after and checkin_root_after_submit and #env.roots(41) == 1
    and checkin_poll_churn == 0 and #env.messages == checkin_text_before_repoll,
    "occupied empty client menu did not persist without poll churn or repeated text")
local checkin = {
    root_after_contacts = checkin_root_after_contacts,
    root_after_checkin = checkin_root_after,
    root_after_submit = checkin_root_after_submit,
    root_after_repoll = #env.roots(41) == 1,
    labels_after_checkin = checkin_labels_after,
    labels_after_submit = checkin_labels_after_submit,
    text = checkin_message.text,
    unit_name = checkin_message.unit_name,
    display_time = checkin_message.display_time,
    text_delta = checkin_text_after - checkin_text_after_prompt,
    duplicate_text_delta = checkin_duplicate_text_delta,
    text_after_prompt = checkin_text_after_prompt,
    text_after_checkin = checkin_text_after,
    text_before_repoll = checkin_text_before_repoll,
    text_after_repoll = #env.messages,
    poll_churn = checkin_poll_churn,
}

-- Waypoint 2 includes the exact 3 NM boundary, addresses only the current
-- client, uses callsign-only F10 copy, and displays for 20 s.
env = load_runtime()
only_player(env)
move_contacts_far(env)
env.units["Pilot One"]._point = { x = 3 * NM + 1, y = 0, z = 0 }
recon_reporting.poll()
local waypoint_outside_messages = #env.messages
env.units["Pilot One"]._point = { x = 3 * NM, y = 0, z = 0 }
recon_reporting.poll()
local waypoint_boundary_message = env.messages[#env.messages]
local waypoint_boundary_labels = env.labels(41, "Red One")
local waypoint_boundary_slots = env.submenus(41, "Warden Intel")
local waypoint_boundary_messages = #env.messages
assert(waypoint_outside_messages == 0 and waypoint_boundary_messages == 1
    and waypoint_boundary_message.unit_id == 1 and waypoint_boundary_message.display_time == 20,
    "waypoint prompt missed the exact 3 NM boundary, client, or duration")
assert(waypoint_boundary_message.text == "To check in, select F10 → Warden Intel → Red One → Check in with Warden.",
    "waypoint prompt copy did not use the exact callsign-only F10 path")
assert(#waypoint_boundary_labels == 1 and waypoint_boundary_labels[1] == "Check in with Warden"
    and #waypoint_boundary_slots == 1 and waypoint_boundary_slots[1].label == "Red One",
    "waypoint prompt did not preserve callsign-only labels and check-in in F10")
env.assert_no_radio_instructions()
for _, x in ipairs({ 3 * NM - 1, 3 * NM + 1, 3 * NM - 1, 3 * NM + 1 }) do
    env.units["Pilot One"]._point = { x = x, y = 0, z = 0 }
    recon_reporting.poll()
end
local waypoint_repeated_messages = #env.messages
local waypoint_checkin_start = #env.messages + 1
assert(env.find_command(41, "Red One", "Check in with Warden")).fn()
local waypoint_checkin_message = env.assert_message(
    "Warden – Red One – Checking in for recon mission site-a.",
    { "Pilot One" }, waypoint_checkin_start, 20)
local waypoint_checked_in_labels = env.labels(41, "Red One")
assert(waypoint_repeated_messages == 1 and #waypoint_checked_in_labels == 0
    and #env.messages == waypoint_repeated_messages + 1
    and waypoint_checkin_message.text == "Warden – Red One – Checking in for recon mission site-a.\n"
        .. "Red One – Warden – Cleared to proceed with mission as fragged. Happy hunting.",
    "waypoint prompt repeated or check-in did not emit one exchange and remove its command")
local waypoint = {
    outside_messages = waypoint_outside_messages,
    boundary_messages = waypoint_boundary_messages,
    boundary_text = waypoint_boundary_message.text,
    boundary_labels = waypoint_boundary_labels,
    boundary_slot_label = waypoint_boundary_slots[1].label,
    boundary_unit_id = waypoint_boundary_message.unit_id,
    prompt_player_unit_id = env.units["Pilot One"]:getID(),
    boundary_display_time = waypoint_boundary_message.display_time,
    repeated_messages = waypoint_repeated_messages,
    checked_in_messages = #env.messages,
    checkin_text = waypoint_checkin_message.text,
    checked_in_labels = waypoint_checked_in_labels,
}

dofile(json_path)
print(json:encode({
    ok = true,
    cross_site = cross_site_export,
    movement = {
        stale_rejected = movement_stale_rejected,
        old_seed = old_offer.seed,
        new_seed = new_offer.seed,
        generation_increased = movement_generation_increased,
        submitted = movement_submitted,
    },
    static = {
        detected = static_detected,
        reported = static_reported,
        alive = static_unit and static_unit.alive,
        health = static_unit and static_unit.health,
    },
    final = export,
    participation = participation,
    lifecycle = lifecycle,
    wire_unknown = wire_unknown,
    wire_upgraded = wire_upgraded,
    checkin = checkin,
    waypoint = waypoint,
}))

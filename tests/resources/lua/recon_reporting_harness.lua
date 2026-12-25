-- Per-client Recon reporting harness. Usage:
-- lua recon_reporting_harness.lua <recon_reporting.lua> <json.lua>
local reporting_path = assert(arg[1])
local json_path = assert(arg[2])
local fixture = dofile("tests/resources/lua/recon_kicas_test_env.lua")

local SITE_A = "site-a"
local SITE_B = "site-b"
local NM = 1852

local function load_runtime()
    dcsRetribution = {
        ReconReporting = {
            Sites = {
                { uuid = SITE_A, x = "0", z = "0", units = {
                    { name = "Alpha", id = "1", unitId = "101", type = "SA-8", threatClass = "sam", sam = "true" },
                    { name = "Beta", id = "2", unitId = "102", type = "ZSU", threatClass = "aaa", sam = "false" },
                    { name = "Chain", id = "3", unitId = "103", type = "T-72", threatClass = "armor", sam = "false" },
                    { name = "Far", id = "4", unitId = "104", type = "SA-8", threatClass = "sam", sam = "true" },
                    { name = "Never Seen", id = "6", unitId = "106", type = "T-72", threatClass = "armor", sam = "false" },
                    { name = "Static SAM", id = "7", unitId = "107", type = "SA-8", threatClass = "sam", sam = "false" },
                } },
                { uuid = SITE_B, x = "9000", z = "0", units = {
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
env.assert_message("Warden – Red One – Contact Alpha at", { "Pilot One" }, report_message_start)
env.assert_message("Red One – Warden – Report received.", { "Pilot One" }, report_message_start)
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
recon_reporting._flights[41].executed = true
recon_reporting._flights[41].occupied_seen = true
one.identified["Alpha"] = true
two.identified["Beta"] = true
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

-- Boolean callback composition preserves true from either registered consumer.
recon_reporting.register_callbacks({ on_cluster_reported = function() return false end })
recon_reporting.register_callbacks({ on_cluster_reported = function() return true end })
assert(recon_reporting._callbacks.on_cluster_reported() == true)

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
}))

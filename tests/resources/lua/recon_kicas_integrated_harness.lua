-- Integrated generated-metadata -> Recon -> KICAS harness.
-- Usage: lua recon_kicas_integrated_harness.lua <metadata.lua> <reporting.lua> <kicas.lua>
local metadata_path = assert(arg[1])
local reporting_path = assert(arg[2])
local kicas_path = assert(arg[3])
local fixture = dofile("tests/resources/lua/recon_kicas_test_env.lua")

-- LuaData's generated operation stream uses this existing serialization env.
env = { info = function() end }
dofile(metadata_path)
local root = assert(dcsRetribution.ReconReporting)
local known_site_uuid = "11111111-1111-1111-1111-111111111111"
local unknown_site_uuid = "22222222-2222-2222-2222-222222222222"
local sites = {}
for _, site in ipairs(root.Sites) do sites[site.uuid] = site end
local known_site = assert(sites[known_site_uuid])
local unknown_site = assert(sites[unknown_site_uuid])
local flight = assert(root.Flights[1])
assert(flight.groupId == "41" and flight.name == "KICAS 1" and flight.role == "KICAS")
assert(flight.units[1].name == "Recon KICAS-1" and flight.units[1].client == "true")
assert(known_site.x == "1000" and known_site.z == "1000")

local function metadata_for(site, name)
    for _, unit in ipairs(site.units) do
        if unit.name == name then return unit end
    end
    return nil
end
assert(metadata_for(known_site, "AAA observed").id == "1101")
assert(metadata_for(known_site, "AAA observed").unitId == "101")
assert(metadata_for(known_site, "AAA sibling unseen").threatClass == "aaa")
assert(metadata_for(unknown_site, "Unknown contact").type == "AAA-hidden-type")

local env = fixture.create_environment()
local player = env.unit("Recon KICAS-1", {
    id = 1, player = "Pilot", point = { x = 1100, y = 100, z = 1000 },
})
local wingman = env.unit("Recon KICAS-2", {
    id = 2, point = { x = 1200, y = 100, z = 1000 },
    ammo = { { count = 2, desc = { category = 2 } } },
})
for _, name in ipairs({ "AAA observed", "SAM observed", "Armor observed", "Building observed" }) do
    local metadata = metadata_for(known_site, name)
    env.unit(name, {
        id = tonumber(metadata.unitId), point = { x = 1100, y = 0, z = 1000 },
    })
end
env.unit("AAA sibling unseen", {
    id = tonumber(metadata_for(known_site, "AAA sibling unseen").unitId),
    point = { x = 40000, y = 0, z = 40000 },
})
local unknown = env.unit("Unknown contact", {
    id = tonumber(metadata_for(unknown_site, "Unknown contact").unitId),
    point = { x = 1500, y = 0, z = 1000 },
})
-- The unknown contact is within report/cluster range but is not visually
-- identified by the player. The AI wingman supplies an unidentified detection.
env.visible_filter = function(from, to)
    -- Exclude only the player's view of the deliberately unknown contact.
    return not (from.x == 1100 and from.z == 1000 and to.x == 1500 and to.z == 1000)
end
wingman._detected = { { object = unknown, distance = 300, type = false } }

dofile(reporting_path)
dofile(kicas_path)
assert(type(recon_reporting) == "table" and type(kicas) == "table")
assert(kicas._unit_threat["AAA observed"] == "AAA")
assert(kicas._unit_threat["SAM observed"] == "SAM")
assert(kicas._unit_threat["Armor observed"] == "ARMOR")
assert(kicas._unit_threat["Building observed"] == nil)
assert(kicas._unit_ids["AAA observed"] == 101)

recon_reporting.poll()
assert(#env.roots(41) == 1 and env.roots(41)[1].label == "Warden Intel")
assert(#env.submenus(41, "Warden Intel") == 1)
local report = assert(env.find_command(41, "Recon KICAS-1", "Report nearest"),
    "integrated report missing")
assert(string.find(report.label, "(5)", 1, true), "unexpected integrated cluster: " .. report.label)
assert(not env.find_command(41, "Recon KICAS-1", "AAA-type"), "typed legacy menu remains")
report.fn()

local client = recon_reporting._flights[41].clients["Recon KICAS-1"]
local workflow = assert(client.workflow)
assert(workflow.phase == "clearance" and #workflow.targets == 3)
local targets = {}
for _, name in ipairs(workflow.targets) do targets[name] = true end
assert(targets["AAA observed"] and targets["SAM observed"] and targets["Armor observed"])
assert(not targets["Building observed"] and not targets["Unknown contact"]
    and not targets["AAA sibling unseen"])
assert(#env.labels(41, "Recon KICAS-1") == 2)
assert(env.find_command(41, "Recon KICAS-1", "SAFE"))
assert(env.find_command(41, "Recon KICAS-1", "UNSAFE"))

local exported = recon_reporting.export()
assert(#exported.reports == 2, "generated cross-site cluster did not export per site")
local reports = {}
for _, record in ipairs(exported.reports) do reports[record.site] = record end
assert(#reports[known_site_uuid].units == 4)
assert(#reports[unknown_site_uuid].units == 1)
assert(reports[unknown_site_uuid].units[1].name == "Unknown contact")
assert(reports[unknown_site_uuid].units[1].type == "unknown")
assert(reports[known_site_uuid].flights[1] == "KICAS 1")
assert(reports[unknown_site_uuid].flights[1] == "KICAS 1")

env.click(41, "Recon KICAS-1", "SAFE")
local engage = assert(env.find_command(41, "Recon KICAS-1", "Engage wingmen on reported cluster"))
assert(not env.find_command(41, "Recon KICAS-1", "Engage AAA"))
engage.fn()
assert(#env.tasks == 3, "one current AI wingman should task three eligible threats")
local expected_ids = { [101] = true, [102] = true, [103] = true }
for _, pushed in ipairs(env.tasks) do
    assert(pushed.unit == "Recon KICAS-2")
    assert(pushed.task.id == "ControlledTask")
    assert(pushed.task.params.task.id == "AttackUnit")
    assert(expected_ids[pushed.task.params.task.params.unitId])
end
local recall = assert(env.find_command(41, "Recon KICAS-1", "Recall wingmen"))
recall.fn()
assert(kicas._flights[41].attack == nil)
assert(client.workflow.phase == "complete")
assert(env.find_command(41, "Recon KICAS-1", "Attack ended, resuming mission"))
assert(not env.find_command(41, "Recon KICAS-1", "Report nearest"),
    "completion automatically offered another report")
env.click(41, "Recon KICAS-1", "Attack ended")
assert(client.workflow == nil)

-- A later contact becomes reportable only after explicit resume and a new poll.
env.units["AAA sibling unseen"]._point = { x = 1600, y = 0, z = 1000 }
recon_reporting.poll()
assert(env.find_command(41, "Recon KICAS-1", "Report nearest enemy units (1)"))
print("RECON-KICAS-INTEGRATED-OK")

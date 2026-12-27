-- Sequential per-client KICAS workflow harness. Usage:
-- lua kicas_harness.lua <recon_reporting.lua> <kicas.lua>
local reporting_path = assert(arg[1])
local kicas_path = assert(arg[2])
local fixture = dofile("tests/resources/lua/recon_kicas_test_env.lua")
local NM = 1852

local function load_runtime(include_isolation_flights)
    local flights = {
        { groupId = "41", name = "KICAS Flight Name",
            aircraftCallsign = "Different Flight Callsign", role = "KICAS", units = {
            { name = "Client One", client = "true", callsign = "Red One" },
            { name = "Client Two", client = "true", callsign = "Red Two" },
            { name = "AI One", client = "false" },
            { name = "AI Two", client = "false" },
        } },
    }
    if include_isolation_flights then
        table.insert(flights, { groupId = "42", name = "KICAS 2", role = "KICAS", units = {
            { name = "Other Client", client = "true", callsign = "Blue One" },
            { name = "Other AI", client = "false" },
        } })
        table.insert(flights, { groupId = "43", name = "Recon role", role = "Recon", units = {
            { name = "Recon Client", client = "true", callsign = "Recon One" },
        } })
        table.insert(flights, { groupId = "44", name = "KICAS Identity Flight",
            aircraftCallsign = "Flight Callsign", role = "KICAS", units = {
                { name = "Identity One", client = "true", callsign = "Slot One Callsign" },
                { name = "Identity Two", client = "true", callsign = "Slot Two Callsign" },
                { name = "Identity AI", client = "false" },
            } })
    end
    dcsRetribution = {
        ReconReporting = {
            Sites = {
                { uuid = "site-a", x = "0", z = "0", units = {
                    { name = "AAA One", id = "1", unitId = "101", type = "ZSU", threatClass = "aaa", sam = "false" },
                    { name = "SAM Two", id = "2", unitId = "102", type = "SA-8", threatClass = "sam", sam = "false" },
                    { name = "Unknown", id = "3", unitId = "103", type = "SA-10", threatClass = "sam", sam = "false" },
                    { name = "Building", id = "4", unitId = "104", type = "Building", threatClass = "other", sam = "false" },
                    { name = "Next Target", id = "5", unitId = "105", type = "T-72", threatClass = "armor", sam = "false" },
                    { name = "Static Threat", id = "6", unitId = "106", type = "ZSU", threatClass = "aaa", sam = "false" },
                } },
            },
            Flights = flights,
            TargetedFlights = {},
        },
    }
    local env = fixture.create_environment()
    env.unit("Client One", { id = 1, player = "One", point = { x = 0, y = 0, z = 0 } })
    env.unit("Client Two", { id = 2, player = "Two", point = { x = 30000, y = 0, z = 0 } })
    env.unit("AI One", { id = 3, point = { x = 0, y = 0, z = 0 }, ammo = {
        { count = 2, desc = { category = Weapon and Weapon.Category and Weapon.Category.ROCKET or 2 } },
    } })
    env.unit("AI Two", { id = 4, point = { x = 0, y = 0, z = 0 }, ammo = {
        { count = 2, desc = { category = 2 } },
    } })
    env.unit("AAA One", { id = 101, point = { x = 100, y = 0, z = 0 } })
    env.unit("SAM Two", { id = 102, point = { x = 200, y = 0, z = 0 } })
    env.unit("Unknown", { id = 103, point = { x = 40000, y = 0, z = 0 } })
    env.unit("Building", { id = 104, point = { x = 300, y = 0, z = 0 } })
    env.unit("Next Target", { id = 105, point = { x = 8 * NM, y = 0, z = 0 } })
    env.static_object("Static Threat", {
        id = 106, point = { x = 60000, y = 0, z = 60000 },
    })
    if include_isolation_flights then
        env.unit("Other Client", {
            id = 5, player = "Other", point = { x = 60000, y = 0, z = 60000 },
        })
        env.unit("Other AI", {
            id = 6, point = { x = 60000, y = 0, z = 60000 },
            ammo = { { count = 2, desc = { category = 2 } } },
        })
        env.unit("Recon Client", {
            id = 7, player = "Recon", point = { x = 60000, y = 0, z = 60000 },
        })
        env.unit("Identity One", { id = 8, point = { x = 60000, y = 0, z = 60000 } })
        env.unit("Identity Two", {
            id = 9, player = "Identity Two", point = { x = 60000, y = 0, z = 60000 },
        })
        env.unit("Identity AI", {
            id = 10, point = { x = 60000, y = 0, z = 60000 },
            ammo = { { count = 2, desc = { category = 2 } } },
        })
    end
    dofile(reporting_path)
    dofile(kicas_path)
    -- Keep tasked aircraft supplied so termination tests do not accidentally
    -- take the Winchester path before the behavior under test.
    for _, name in ipairs({ "AI One", "AI Two", "Client Two" }) do
        env.units[name]._ammo = { { count = 2, desc = { category = 2 } } }
    end
    return env
end

local function report(env, slot, group_id)
    group_id = group_id or 41
    local command = assert(env.find_command(group_id, slot, "Report nearest"), "report offer missing")
    command.fn()
    return command
end

local function workflow(unit_name, group_id)
    group_id = group_id or 41
    return recon_reporting._flights[group_id].clients[unit_name].workflow
end

local function assert_only(env, slot, expected)
    local labels = env.labels(41, slot)
    assert(#labels == #expected, slot .. " labels: " .. table.concat(labels, " | "))
    for index, label in ipairs(expected) do
        assert(labels[index] == label, slot .. " label " .. index .. ": " .. tostring(labels[index]))
    end
end

-- UNSAFE records no engagement, hides every other action, and requires resume.
local env = load_runtime()
recon_reporting.poll()
local slots = env.roots(41)
assert(#slots == 2 and slots[1].label == "Warden Intel - Red One"
    and slots[2].label == "Warden Intel - Red Two", "KICAS client roots must include callsigns")
local first_report_message_start = #env.messages + 1
local client_one_stale_report = report(env, "Red One")
env.assert_message("Warden – Red One – Contact AAA One at", { "Client One" },
    first_report_message_start)
env.assert_message("Red One – Warden – Copy. Are you able to engage the target?",
    { "Client One" }, first_report_message_start)
env.assert_no_message("Red Two – Warden", first_report_message_start)
env.assert_no_radio_instructions(first_report_message_start)
assert(workflow("Client One").phase == "clearance")
assert(#workflow("Client One").targets == 2, "identified eligible threats missing")
assert_only(env, "Red One", { "SAFE", "UNSAFE" })
assert(not env.find_command(41, "Red One", "Report nearest"))
local stale_safe = env.find_command(41, "Red One", "SAFE").fn
local unsafe_message_start = #env.messages + 1
env.click(41, "Red One", "UNSAFE")
local unsafe_message = env.assert_message("Negative, Warden.", { "Client One" },
    unsafe_message_start)
assert(unsafe_message.text == "Negative, Warden.\n"
    .. "Copy that, we will follow up later.")
assert(workflow("Client One").clearance == "unsafe"
    and workflow("Client One").engagement == "none")
assert(#env.tasks == 0)
assert_only(env, "Red One", { "Resume mission" })
local stale_safe_message_start = #env.messages + 1
stale_safe()
assert(workflow("Client One").phase == "resume", "stale SAFE changed UNSAFE workflow")
env.assert_no_message("Affirmative, Warden.", stale_safe_message_start)
env.assert_no_message("Cleared to engage", stale_safe_message_start)
env.click(41, "Red One", "Resume mission")
assert(workflow("Client One") == nil)
assert(env.find_command(41, "Red One", "Report nearest"), "resume did not offer next cluster")

-- No eligible identified threats means no clearance workflow and no deadlock.
env = load_runtime()
env.units["AI One"]._detected = {
    { object = env.units["Unknown"], distance = 100, type = false },
}
env.units["Unknown"]._point = { x = 1000, y = 0, z = 0 }
env.units["Client Two"]._player = nil
env.units["Client Two"]._exists = false
env.units["AI Two"]._exists = false
env.units["AI One"]._point = { x = 0, y = 0, z = 0 }
-- The player has no visual contacts; only the explicit AI detection below.
env.visible_filter = function() return false end
env.units["AAA One"]._point = { x = 50000, y = 0, z = 0 }
env.units["SAM Two"]._point = { x = 50000, y = 0, z = 0 }
env.units["Building"]._point = { x = 50000, y = 0, z = 0 }
env.units["Next Target"]._point = { x = 60000, y = 0, z = 0 }
recon_reporting.poll()
report(env, "Red One")
assert(workflow("Client One") == nil, "unknown contact created KICAS targets")
assert(#env.tasks == 0)
local exported = recon_reporting.export()
assert(exported.reports[1].units[1].type == "unknown")

-- SAFE with no current AI wingmen provides resume and never tasks a human.
env = load_runtime()
env.units["AI One"]._exists = false
env.units["AI Two"]._exists = false
-- Client Two remains human-controlled; a vacated slot would be AI-eligible.
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
assert(workflow("Client One").phase == "resume")
assert_only(env, "Red One", { "Resume mission (no AI wingmen)" })
assert(#env.tasks == 0)
env.click(41, "Red One", "Resume mission")
assert(workflow("Client One") == nil)

-- A generic engage tasks every current AI member against every identified
-- eligible target, never humans, unknown contacts, buildings, or unseen units.
env = load_runtime()
env.units["Client Two"]._player = nil -- vacated client slot is currently AI
recon_reporting.poll()
report(env, "Red One")
local safe_message_start = #env.messages + 1
env.click(41, "Red One", "SAFE")
local safe_message = env.assert_message("Affirmative, Warden.", { "Client One" },
    safe_message_start)
assert(safe_message.text == "Affirmative, Warden.\n"
    .. "Cleared to engage threats at your discretion.")
env.assert_no_message("Red Two – Warden", safe_message_start)
env.assert_no_radio_instructions(safe_message_start)
assert_only(env, "Red One", { "Engage wingmen on reported cluster" })
local stale_engage = env.find_command(41, "Red One", "Engage wingmen").fn
env.click(41, "Red One", "Engage wingmen")
assert(workflow("Client One").phase == "active")
assert(kicas._flights[41].attack.client == "Client One")
assert(#env.tasks == 6, "expected three current AI members x two eligible targets")
local tasked = {}
local flags = {}
for _, pushed in ipairs(env.tasks) do
    tasked[pushed.unit] = true
    local task = pushed.task
    assert(task.id == "ControlledTask" and task.params.task.id == "AttackUnit")
    local target_id = task.params.task.params.unitId
    assert(target_id == 101 or target_id == 102, "ineligible target was tasked")
    assert(target_id ~= 103 and target_id ~= 104 and target_id ~= 105)
    local flag = task.params.stopCondition.userFlag
    assert(type(flag) == "string" and flag ~= "" and not flags[flag])
    assert(task.params.stopCondition.userFlagValue == true)
    flags[flag] = true
end
assert(tasked["AI One"] and tasked["AI Two"] and tasked["Client Two"])
assert(not tasked["Client One"], "human client was tasked")
assert_only(env, "Red One", { "Recall wingmen" })
assert(recon_reporting._callbacks.should_skip_ai_detection("AI One") == true)
assert(recon_reporting._callbacks.should_skip_ai_detection("Client One") == false)

-- Another client can report and choose clearance, but cannot engage or recall
-- the shared AI. Its busy workflow has an explicit resume path.
env.units["Client Two"]._player = "Two"
env.units["Client Two"]._point = { x = 0, y = 0, z = 0 }
env.units["Next Target"]._point = { x = 300, y = 0, z = 0 }
recon_reporting.poll()
-- Client One's submitted units are independent; Client Two sees its own cluster.
report(env, "Red Two")
assert(workflow("Client Two") and workflow("Client One"))
assert_only(env, "Red Two", { "SAFE", "UNSAFE" })
local other_recall = kicas.on_recall_pressed
other_recall(41, "Client Two", workflow("Client Two").id)
assert(kicas._flights[41].attack ~= nil, "other client recalled active attack")
env.click(41, "Red Two", "SAFE")
assert(workflow("Client Two").phase == "resume")
assert_only(env, "Red Two", { "Resume mission (wingmen busy)" })
local task_count = #env.tasks
stale_engage()
assert(#env.tasks == task_count, "stale engage replayed an attack")
env.click(41, "Red Two", "Resume mission")
assert(workflow("Client Two") == nil and kicas._flights[41].attack ~= nil)

-- Recall sets every fresh stop flag, produces a clear non-combat resume label,
-- and stale engage/recall callbacks cannot restart or alter a later workflow.
local attack_flags = {}
for flag in pairs(flags) do attack_flags[#attack_flags + 1] = flag end
local stale_recall = env.find_command(41, "Red One", "Recall wingmen").fn
local recall_message_start = #env.messages + 1
env.click(41, "Red One", "Recall wingmen")
env.assert_no_message("Targets destroyed", recall_message_start)
assert(kicas._flights[41].attack == nil)
assert(workflow("Client One").phase == "complete"
    and workflow("Client One").engagement == "ended")
assert_only(env, "Red One", { "Attack ended, resuming mission" })
for _, flag in ipairs(attack_flags) do assert(env.flags[flag] == true) end
stale_engage()
stale_recall()
assert(#env.tasks == task_count and kicas._flights[41].attack == nil)
env.click(41, "Red One", "Attack ended")
assert(workflow("Client One") == nil)

-- Completion requires every original eligible target to be gone; an empty task
-- queue is irrelevant. Completion then waits for explicit resume.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
assert(#env.tasks == 4, "expected two AI members x two targets")
local active_flags = {}
for _, pushed in ipairs(env.tasks) do
    active_flags[pushed.task.params.stopCondition.userFlag] = true
end
env.units["AI One"]._controller.has_task = false
env.units["Client Two"]._controller.has_task = false
kicas.tick()
assert(kicas._flights[41].attack ~= nil, "empty task queue falsely completed attack")
dead_events[#dead_events + 1] = "AAA One"
kicas.tick()
assert(kicas._flights[41].attack ~= nil, "partial target loss falsely completed cluster")
dead_events[#dead_events + 1] = "SAM Two"
local completion_message_start = #env.messages + 1
kicas.tick()
assert(kicas._flights[41].attack == nil)
assert(workflow("Client One").phase == "complete"
    and workflow("Client One").engagement == "complete")
assert_only(env, "Red One", { "Attack complete, resuming mission" })
for flag in pairs(active_flags) do assert(env.flags[flag] == true) end
local destruction_message = env.assert_message("Targets destroyed, resuming search.",
    { "Client One" }, completion_message_start)
assert(destruction_message.text == "Warden – Red One – Targets destroyed, resuming search.\n"
    .. "Red One – Warden – Copy, good work KICAS Flight Name.")
assert(#env.find_messages("Targets destroyed", completion_message_start) == 1,
    "confirmed destruction should emit one targeted exchange")
env.assert_no_radio_instructions(completion_message_start)
local idle_message_start = #env.messages + 1
kicas.tick()
env.assert_no_message("Targets destroyed", idle_message_start)
env.click(41, "Red One", "Attack complete")
assert(workflow("Client One") == nil)

-- Winchester ends with a clear resume path and does not auto-engage again.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
local winchester_flags = {}
for _, pushed in ipairs(env.tasks) do
    winchester_flags[#winchester_flags + 1] = pushed.task.params.stopCondition.userFlag
end
for _, name in ipairs({ "AI One", "AI Two", "Client Two" }) do
    env.units[name]._ammo = {
        { count = 100, desc = { category = 1 } }, -- guns excluded
        { count = 2, desc = { category = 4, missileCategory = 10 } }, -- AAM excluded
    }
end
local winchester_message_start = #env.messages + 1
kicas.tick()
env.assert_no_message("Targets destroyed", winchester_message_start)
assert(kicas._flights[41].attack == nil)
assert_only(env, "Red One", { "Winchester, resuming mission" })
for _, flag in ipairs(winchester_flags) do assert(env.flags[flag] == true) end
assert(#env.tasks == 4, "Winchester automatically re-engaged")

-- Loss/human conversion of all tasked wingmen stops their own tasks and ends
-- the attack without touching native task queues or another client's workflow.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
local loss_flags = {}
for _, pushed in ipairs(env.tasks) do
    loss_flags[pushed.task.params.stopCondition.userFlag] = pushed.unit
end
local native_tasks = #env.units["AI One"]._controller.tasks
env.units["AI One"]._player = "Human took control"
env.units["Client Two"]._exists = false
local loss_message_start = #env.messages + 1
kicas.tick()
env.assert_no_message("Targets destroyed", loss_message_start)
assert(kicas._flights[41].attack == nil)
assert(#env.units["AI One"]._controller.tasks == native_tasks, "native task stack mutated")
for flag in pairs(loss_flags) do assert(env.flags[flag] == true) end
assert_only(env, "Red One", { "Attack ended, resuming mission" })

-- Partial push failure is transactional: all previously issued tasks receive
-- stop flags, no active attack remains, and the workflow can be resumed.
env = load_runtime()
env.units["Client Two"]._player = nil
local original_push = env.units["AI Two"]._controller.pushTask
env.units["AI Two"]._controller.pushTask = function()
    error("simulated DCS push failure")
end
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
local task_failure_message_start = #env.messages + 1
env.click(41, "Red One", "Engage wingmen")
env.assert_no_message("Targets destroyed", task_failure_message_start)
assert(#env.tasks == 2, "fixture should fail on second AI member after two pushes")
assert(kicas._flights[41].attack == nil)
assert(workflow("Client One").phase == "resume")
assert_only(env, "Red One", { "Attack could not be tasked, resuming mission" })
for _, pushed in ipairs(env.tasks) do
    assert(env.flags[pushed.task.params.stopCondition.userFlag] == true,
        "partial push left an active task without stop flag")
end
env.units["AI Two"]._controller.pushTask = original_push
env.click(41, "Red One", "Attack could not be tasked")
assert(workflow("Client One") == nil)

-- Losing one of several tasked wingmen stops only that member's tasks. The
-- surviving AI keeps attacking and targets still determine completion.
env = load_runtime()
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
local partial_loss_flags = {}
for _, pushed in ipairs(env.tasks) do
    if pushed.unit == "AI Two" then
        partial_loss_flags[pushed.task.params.stopCondition.userFlag] = true
    end
end
env.units["AI Two"]._exists = false
kicas.tick()
assert(kicas._flights[41].attack ~= nil
    and kicas._flights[41].attack.pushed["AI One"]
    and not kicas._flights[41].attack.pushed["AI Two"],
    "partial wingman loss incorrectly ended the surviving attack")
assert(workflow("Client One").phase == "active")
for flag in pairs(partial_loss_flags) do assert(env.flags[flag] == true) end

-- Departure during clearance preserves an explicit resume path on rejoin;
-- departure during attack stops it rather than leaving shared AI tasked.
env = load_runtime()
recon_reporting.poll()
report(env, "Red One")
local departed_safe = env.find_command(41, "Red One", "SAFE").fn
env.units["Client One"]._player = nil
recon_reporting.poll()
assert(workflow("Client One").phase == "resume"
    and workflow("Client One").resume_label == "Client left, resuming mission")
departed_safe()
assert(workflow("Client One").phase == "resume", "departed client accepted stale SAFE")
env.units["Client One"]._player = "One"
recon_reporting.poll()
assert_only(env, "Red One", { "Client left, resuming mission" })
env.click(41, "Red One", "Client left")
assert(workflow("Client One") == nil)

env = load_runtime()
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
local departure_flags = {}
for _, pushed in ipairs(env.tasks) do
    departure_flags[pushed.task.params.stopCondition.userFlag] = true
end
local departure_message_start = #env.messages + 1
env.units["Client One"]._player = nil
recon_reporting.poll()
env.assert_no_message("Targets destroyed", departure_message_start)
assert(kicas._flights[41].attack == nil
    and workflow("Client One").phase == "complete",
    "client departure left an active shared attack")
for flag in pairs(departure_flags) do assert(env.flags[flag] == true) end
env.units["Client One"]._player = "One"
recon_reporting.poll()
assert_only(env, "Red One", { "Attack ended, resuming mission" })

-- A live static-only target remains eligible and taskable, and cannot be
-- mistaken for a disappeared target that completes the attack prematurely.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._exists = false
env.units["AAA One"]._point = { x = 60000, y = 0, z = 60000 }
env.units["SAM Two"]._point = { x = 60000, y = 0, z = 60000 }
env.units["Building"]._point = { x = 60000, y = 0, z = 60000 }
env.units["Next Target"]._point = { x = 60000, y = 0, z = 60000 }
env.static_objects["Static Threat"]._point = { x = 100, y = 0, z = 0 }
recon_reporting.poll()
report(env, "Red One")
assert(#workflow("Client One").targets == 1
    and workflow("Client One").targets[1] == "Static Threat",
    "live static target was omitted or treated as dead")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
assert(#env.tasks == 1 and env.tasks[1].task.params.task.params.unitId == 106,
    "static target was not tasked by its metadata ID")
kicas.tick()
assert(kicas._flights[41].attack ~= nil, "live static falsely completed attack")
assert(workflow("Client One").phase == "active")
-- Losing every target handle without death evidence ends safely, not as a kill.
env.static_objects["Static Threat"]._exists = false
local unresolved_message_start = #env.messages + 1
kicas.tick()
assert(kicas._flights[41].attack == nil
    and workflow("Client One").engagement == "ended"
    and workflow("Client One").resume_label == "Attack ended, resuming mission",
    "unresolved static did not end safely")
env.assert_no_message("Targets destroyed", unresolved_message_start)

-- All ordinary Unit handles can disappear without any death event as well.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
env.units["AAA One"]._exists = false
env.units["SAM Two"]._exists = false
local removed_message_start = #env.messages + 1
kicas.tick()
assert(#dead_events == 0 and kicas._flights[41].attack == nil
    and workflow("Client One").engagement == "ended",
    "all handles removed without death events did not end safely")
env.assert_no_message("Targets destroyed", removed_message_start)

-- A verified zero-life state is authoritative even if the event stream is absent.
env = load_runtime()
env.units["AI Two"]._exists = false
env.units["Client Two"]._player = nil
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
env.click(41, "Red One", "Engage wingmen")
env.units["AAA One"]._life = 0
env.units["SAM Two"]._life = 0
local zero_life_message_start = #env.messages + 1
kicas.tick()
assert(kicas._flights[41].attack == nil
    and workflow("Client One").engagement == "complete",
    "verified zero-life targets did not complete the attack")
env.assert_message("Targets destroyed, resuming search.", { "Client One" },
    zero_life_message_start)

-- Every captured KICAS action is invalid across departure/rejoin, while the
-- client's persisted workflow remains available to the new occupancy generation.
env = load_runtime()
recon_reporting.poll()
report(env, "Red One")
local rejoin_safe = env.find_command(41, "Red One", "SAFE").fn
local rejoin_unsafe = env.find_command(41, "Red One", "UNSAFE").fn
env.click(41, "Red One", "SAFE")
local rejoin_engage = env.find_command(41, "Red One", "Engage wingmen").fn
env.click(41, "Red One", "Engage wingmen")
local rejoin_recall = env.find_command(41, "Red One", "Recall wingmen").fn
env.click(41, "Red One", "Recall wingmen")
local rejoin_resume = env.find_command(41, "Red One", "Attack ended").fn
local persisted_workflow = workflow("Client One")
local rejoin_task_count = #env.tasks
env.units["Client One"]._player = nil
recon_reporting.poll()
env.units["Client One"]._player = "One"
recon_reporting.poll()
-- Put the persisted workflow into each action's valid phase before replaying
-- its old callback; phase checks alone must not be what rejects the stale click.
persisted_workflow.phase = "clearance"
persisted_workflow.clearance = nil
local stale_safe_message_start = #env.messages + 1
rejoin_safe()
assert(persisted_workflow.phase == "clearance" and persisted_workflow.clearance == nil,
    "stale SAFE fired after rejoin")
env.assert_no_message("Affirmative, Warden.", stale_safe_message_start)
local stale_unsafe_message_start = #env.messages + 1
rejoin_unsafe()
assert(persisted_workflow.phase == "clearance" and persisted_workflow.clearance == nil,
    "stale UNSAFE fired after rejoin")
env.assert_no_message("Negative, Warden.", stale_unsafe_message_start)
persisted_workflow.phase = "safe"
rejoin_engage()
assert(persisted_workflow.phase == "safe" and kicas._flights[41].attack == nil
    and #env.tasks == rejoin_task_count, "stale engage fired after rejoin")

-- A current-generation attack gives stale recall and resume live state to target.
recon_reporting.refresh_menus(41)
env.click(41, "Red One", "Engage wingmen")
assert(persisted_workflow.phase == "active" and kicas._flights[41].attack ~= nil)
rejoin_task_count = #env.tasks
rejoin_recall()
assert(persisted_workflow.phase == "active" and kicas._flights[41].attack ~= nil
    and #env.tasks == rejoin_task_count, "stale recall fired after rejoin")
local current_recall_message_start = #env.messages + 1
env.click(41, "Red One", "Recall wingmen")
env.assert_no_message("Targets destroyed", current_recall_message_start)
assert(persisted_workflow.phase == "complete" and kicas._flights[41].attack == nil)
rejoin_resume()
assert(workflow("Client One") == persisted_workflow
    and persisted_workflow.phase == "complete"
    and persisted_workflow.engagement == "ended"
    and #env.tasks == rejoin_task_count,
    "stale resume cleared the post-rejoin workflow")

-- SAFE confirms through native text only for the answering client.
env = load_runtime()
recon_reporting.poll()
report(env, "Red One")
local safe_message_count = #env.messages
env.click(41, "Red One", "SAFE")
local safe_confirmation = env.assert_message("Affirmative, Warden.", { "Client One" },
    safe_message_count + 1, 20)
assert(#env.messages == safe_message_count + 1
    and safe_confirmation.text == "Affirmative, Warden.\n"
        .. "Cleared to engage threats at your discretion.",
    "SAFE confirmation was not sent only to the answering client")

-- Store classification retains rockets/bombs/non-AAM missiles and excludes
-- guns/AAMs; unsampleable stores never declare Winchester.
local ammo_unit = env.unit("Ammo Tester", { id = 900 })
ammo_unit._ammo = {
    { count = 200, desc = { category = 1 } },
    { count = 2, desc = { category = 4, missileCategory = 10 } },
    { count = 3, desc = { category = 2 } },
    { count = 1, desc = { category = 3 } },
    { count = 1, desc = { category = 4, missileCategory = 11 } },
}
assert(kicas._test_relevant_ground_stores(ammo_unit) == 5)

-- Collateral is a once-only targeted exchange; reprimand remains separate.
local collateral_message_start = #env.messages + 1
kicas.on_collateral(41)
kicas.on_collateral(41)
local collateral_messages = env.find_messages("Collateral damage incurred.",
    collateral_message_start)
assert(#collateral_messages == 2, "collateral text was not emitted once per client")
local collateral_message = env.assert_message("Collateral damage incurred.",
    { "Client One", "Client Two" }, collateral_message_start)
for _, message in ipairs(collateral_messages) do
    assert(message.text == "KICAS Flight Name – Warden – Abort! Abort! "
        .. "Collateral damage incurred.\nWarden – Red One – Copy – aborting targets.")
end
assert(collateral_message.unit_name == "Client Two")
env.assert_no_radio_instructions(collateral_message_start)
local reprimand_message_start = #env.messages + 1
kicas.reprimand(41)
local reprimand_messages = env.find_messages("Your coalition forfeits all income for this turn.",
    reprimand_message_start)
env.assert_message("Your coalition forfeits all income for this turn.",
    { "Client One", "Client Two" }, reprimand_message_start, 10)
assert(#reprimand_messages == 2, "reprimand was not emitted once per client")
for _, message in ipairs(reprimand_messages) do
    assert(message.text == "Your coalition forfeits all income for this turn.")
end
assert(#env.find_messages("Collateral damage incurred.", reprimand_message_start) == 0,
    "reprimand repeated collateral text")

-- Full-flight and cross-flight isolation use two simultaneous attacks. A
-- wrong-flight/wrong-client order cannot task or recall either attack, and
-- abandoning one flight stops only its own flags and workflows.
env = load_runtime(true)
assert(kicas._flights[41] and kicas._flights[42] and kicas._flights[44])
assert(kicas._flights[43] == nil, "Recon role received KICAS state")
env.units["Other Client"]._point = { x = 0, y = 0, z = 0 }
env.units["Other AI"]._point = { x = 0, y = 0, z = 0 }
recon_reporting.poll()
report(env, "Red One")
env.click(41, "Red One", "SAFE")
local isolation_id_41 = workflow("Client One").id
local isolation_tasks_before_wrong_flight = #env.tasks
kicas.on_engage_pressed(42, "Client One", isolation_id_41)
kicas.on_engage_pressed(41, "Other Client", isolation_id_41)
assert(#env.tasks == isolation_tasks_before_wrong_flight
    and kicas._flights[41].attack == nil and kicas._flights[42].attack == nil,
    "wrong-flight tasking created an attack or task")
env.click(41, "Red One", "Engage wingmen")
report(env, "Blue One", 42)
env.click(42, "Blue One", "SAFE")
local isolation_id_42 = workflow("Other Client", 42).id
env.click(42, "Blue One", "Engage wingmen")
assert(kicas._flights[41].attack and kicas._flights[42].attack,
    "isolation fixture did not create two active attacks")
local isolation_flags_41 = {}
local isolation_flags_42 = {}
for _, flag in ipairs(kicas._flights[41].attack.flags) do
    isolation_flags_41[flag] = true
end
for _, flag in ipairs(kicas._flights[42].attack.flags) do
    isolation_flags_42[flag] = true
    assert(not isolation_flags_41[flag], "cross-flight task stop flag was shared")
end
local isolation_task_units = {}
for _, pushed in ipairs(env.tasks) do
    isolation_task_units[pushed.unit] = true
    assert(pushed.unit ~= "Other AI" or kicas._flights[42].attack.pushed["Other AI"],
        "wrong-flight AI was tasked")
    assert(pushed.unit ~= "Recon Client" and pushed.unit ~= "Identity AI",
        "Recon or unrelated flight member was tasked")
end
assert(isolation_task_units["AI One"] and isolation_task_units["AI Two"]
    and isolation_task_units["Other AI"] and not isolation_task_units["Client One"]
    and not isolation_task_units["Other Client"],
    "tasking did not stay within each flight's current AI members")
local isolation_task_count = #env.tasks
kicas.on_recall_pressed(42, "Other Client", isolation_id_41)
kicas.on_recall_pressed(41, "Client Two", isolation_id_41)
assert(#env.tasks == isolation_task_count and kicas._flights[41].attack
    and kicas._flights[42].attack,
    "wrong-flight or wrong-client recall aborted an attack")

-- Group 41 has two occupied clients; losing the whole flight must not touch
-- group 42's active attack or stop flags.
env.units["Client One"]._player = nil
env.units["Client Two"]._player = nil
recon_reporting.poll()
assert(kicas._flights[41].attack == nil and kicas._flights[42].attack,
    "full-flight abandonment crossed into another flight")
for flag in pairs(isolation_flags_41) do
    assert(env.flags[flag] == true, "abandoned flight's task flag was not stopped")
end
for flag in pairs(isolation_flags_42) do
    assert(env.flags[flag] ~= true, "full-flight abandonment stopped another flight's task")
end
assert(workflow("Other Client", 42).phase == "active",
    "full-flight abandonment changed another client's workflow")
env.units["Client One"]._player = "One"
env.units["Client Two"]._player = "Two"
recon_reporting.poll()
assert(kicas._flights[41].attack == nil and kicas._flights[42].attack,
    "rejoin replayed an abandoned attack or stopped the other flight")
assert(workflow("Client One").phase == "complete"
    and env.find_command(41, "Red One", "Attack ended"),
    "rejoin did not preserve an explicit resume path")

-- Group 42 has one occupied client. Its last-client departure removes the root,
-- stops only group 42's flags, and resumption never replays the attack.
local isolation_root_42_before = #env.roots(42) == 1
env.units["Other Client"]._player = nil
recon_reporting.poll()
assert(isolation_root_42_before and #env.roots(42) == 0
    and kicas._flights[42].attack == nil,
    "last-client abandonment did not remove the root and stop its attack")
for flag in pairs(isolation_flags_42) do
    assert(env.flags[flag] == true, "last-client abandonment left a task flag active")
end
env.units["Other Client"]._player = "Other"
recon_reporting.poll()
assert(#env.roots(42) == 1 and kicas._flights[42].attack == nil
    and workflow("Other Client", 42).phase == "complete"
    and env.find_command(42, "Blue One", "Attack ended"),
    "last-client resumption replayed attack or lost its resume path")
env.click(42, "Blue One", "Attack ended")
assert(workflow("Other Client", 42) == nil and kicas._flights[42].attack == nil,
    "resume after last-client rejoin did not clear only the persisted workflow")
print("KICAS-ISOLATION-OK")

-- Completion text retains the callsign captured at attack creation, while
-- collateral uses the flight and the currently first occupied client slot.
-- Adding an occupant must not cancel the attacking client's active workflow.
env = load_runtime(true)
env.units["Identity Two"]._point = { x = 0, y = 0, z = 0 }
env.units["Identity AI"]._point = { x = 0, y = 0, z = 0 }
recon_reporting.poll()
report(env, "Slot Two Callsign", 44)
env.click(44, "Slot Two Callsign", "SAFE")
env.click(44, "Slot Two Callsign", "Engage wingmen")
local identity_attack = assert(kicas._flights[44].attack)
assert(identity_attack.aircraft_callsign == "Slot Two Callsign",
    "attack did not capture the occupying client's callsign")
env.units["Identity One"]._player = "Identity One"
recon_reporting.poll()
assert(kicas._flights[44].attack == identity_attack,
    "adding a non-attacking occupant canceled the active attack")
local identity_collateral_start = #env.messages + 1
kicas.on_collateral(44)
local identity_collateral_messages = env.find_messages("Collateral damage incurred.",
    identity_collateral_start)
env.assert_message("Collateral damage incurred.", { "Identity One", "Identity Two" },
    identity_collateral_start)
assert(#identity_collateral_messages == 2, "identity collateral was not sent once per client")
for _, message in ipairs(identity_collateral_messages) do
    assert(message.text == "KICAS Identity Flight – Warden – Abort! Abort! "
        .. "Collateral damage incurred.\nWarden – Slot One Callsign – Copy – aborting targets.",
        "collateral did not use flight plus current occupied client callsign")
end
local identity_completion_start = #env.messages + 1
dead_events[#dead_events + 1] = "AAA One"
dead_events[#dead_events + 1] = "SAM Two"
kicas.tick()
local identity_completion_messages = env.find_messages("Targets destroyed, resuming search.",
    identity_completion_start)
env.assert_message("Targets destroyed, resuming search.", { "Identity One", "Identity Two" },
    identity_completion_start)
assert(kicas._flights[44].attack == nil and #identity_completion_messages == 2,
    "completion did not finish the attack and notify each client once")
for _, message in ipairs(identity_completion_messages) do
    assert(message.text == "Warden – Slot Two Callsign – Targets destroyed, resuming search.\n"
        .. "Slot Two Callsign – Warden – Copy, good work KICAS Identity Flight.",
        "completion did not retain the callsign captured at attack creation")
end
local identity_text_after = #env.messages
kicas.tick()
assert(#env.messages == identity_text_after, "idle completion duplicated text")
print("KICAS-TEXT-IDENTITY-OK")

print("KICAS-HARNESS-OK")

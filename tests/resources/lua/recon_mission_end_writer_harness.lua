-- End-to-end ordering regression for the base state writer and recon runtime.
-- Usage: lua harness.lua <base.lua> <recon_reporting.lua> <json.lua> <output-dir>
local base_path = assert(arg[1])
local reporting_path = assert(arg[2])
local json_path = assert(arg[3])
local output_dir = assert(arg[4])

dofile(json_path)
local native_open = io.open
io.open = function(path, mode)
    -- The production DCS path discovery uses Windows separators. Translate only
    -- at this filesystem boundary so the real writer can run on POSIX too.
    return native_open((path:gsub("\\", "/")), mode)
end
local native_getenv = os.getenv
os.getenv = function(name)
    if name == "RETRIBUTION_EXPORT_DIR" then return output_dir end
    if name == "RETRIBUTION_EXPORT_STAMPED_STATE" then return nil end
    return native_getenv(name)
end

local SITE = "11111111-1111-1111-1111-111111111111"
local units = {}
local function unit(name, x)
    local value = {
        _name = name,
        _life = 100,
        _life0 = 100,
        _point = { x = x or 1000, y = 0, z = 1000 },
        _player = nil,
        _in_air = false,
    }
    function value:isExist() return true end
    function value:getName() return self._name end
    function value:getPoint() return self._point end
    function value:getLife() return self._life end
    function value:getLife0() return self._life0 end
    function value:getPlayerName() return self._player end
    function value:inAir() return self._in_air end
    units[name] = value
    return value
end

local recon_player = unit("Recon 1-1")
local recon_wingman = unit("Recon 1-2", 1100)
local radar = unit("SAM radar A")
local launcher = unit("SAM launcher A", 1200)
-- Assigned to this site, but too far from the reporting flight to be spotted.
unit("SAM unseen A", 20000)
recon_player._player = "Pilot"

Unit = { getByName = function(name) return units[name] end }
local handlers = {}
world = {
    event = {
        S_EVENT_TAKEOFF = 3,
        S_EVENT_CRASH = 5,
        S_EVENT_DEAD = 8,
        S_EVENT_KILL = 28,
        S_EVENT_UNIT_LOST = 31,
        S_EVENT_MISSION_END = 9,
    },
    addEventHandler = function(handler) handlers[#handlers + 1] = handler end,
}
land = { isVisible = function() return true end }
UTILS = { GetDirectionRadians = function() return 0 end }
timer = {
    getTime = function() return 100 end,
    scheduleFunction = function() end,
}
-- Record every armed one-shot so the harness can drive the recurring state
-- timer through real ticks; each fired callback re-arms itself.
local armed_timers = {}
TIMER = {
    New = function(_, callback)
        return {
            Start = function(_, delay)
                armed_timers[#armed_timers + 1] = { callback = callback, delay = delay }
            end,
            callback = callback,
        }
    end,
}

-- Fire the most recently armed state-timer callback, as DCS does when the
-- scheduled time arrives. The production cadence constant is 15 seconds, and
-- every run must re-arm the next tick itself.
local function fire_timer_tick()
    local pending = armed_timers[#armed_timers]
    assert(pending ~= nil, "the state timer must stay armed")
    pending.callback()
    local rearmed = armed_timers[#armed_timers]
    assert(rearmed ~= nil and rearmed ~= pending and rearmed.delay == 15,
        "the state timer must re-arm itself at the 15 s cadence, got: "
            .. tostring(rearmed and rearmed.delay))
end
local report_command
local menu_adds = 0
missionCommands = {
    addSubMenuForGroup = function(group, label)
        menu_adds = menu_adds + 1
        return "root-" .. group .. label
    end,
    addCommandForGroup = function(group, label, _, callback)
        menu_adds = menu_adds + 1
        local command = { group = group, label = label, callback = callback }
        if string.find(label, "Report contact", 1, true) then
            report_command = command
        end
        return command
    end,
    removeItemForGroup = function() end,
}
local runtime_logs = {}
env = {
    info = function(message) runtime_logs[#runtime_logs + 1] = message end,
}

crash_events, dead_events, unit_lost_events, kill_events = {}, {}, {}, {}
mission_ended = false
if arg[5] == "idle" then
    -- No ReconReporting metadata: the recon feature must idle this mission.
    dcsRetribution = { installPath = output_dir }
else
dcsRetribution = {
    installPath = output_dir,
    ReconReporting = {
        Sites = {{
            uuid = SITE, x = "1000", z = "1000", units = {
                { name = "SAM radar A", id = "101", type = "SA-10", sam = "true" },
                { name = "SAM launcher A", id = "102", type = "SA-10 TEL", sam = "false" },
                { name = "SAM unseen A", id = "103", type = "SA-10 TEL", sam = "false" },
            },
        }},
        Flights = {{
            groupId = "42", name = "Recon 1", target = SITE,
            units = {
                { name = "Recon 1-1", client = "true" },
                { name = "Recon 1-2", client = "false" },
            },
        }},
        TargetedFlights = {},
    },
}
end

-- Load reporting first, then the real base script and its existing writer.
dofile(reporting_path)
dofile(base_path)

-- Immediately after the load-time write the state is clean: a tick of the
-- registered state timer must not rewrite unchanged state. Reporting polls
-- and submissions legitimately re-dirty the state later, so this is the only
-- clean window.
local state_writes = 0
local native_write_state = write_state
write_state = function()
    state_writes = state_writes + 1
    native_write_state()
end
fire_timer_tick()
assert(state_writes == 0, "a clean tick must not rewrite unchanged state")

if arg[5] == "idle" then
    -- Without ReconReporting metadata the recon feature idles this mission:
    -- nothing installs and no F10 entry is ever created, while the base
    -- state writer keeps its load write and normal cadence.
    assert(recon_reporting == nil, "recon reporting must stay idle without metadata")
    assert(menu_adds == 0, "idle missions must not create any F10 entries")
    local idle_file = assert(native_open(output_dir .. "/state.json", "r"))
    local idle_text = idle_file:read("*a")
    idle_file:close()
    assert(json:decode(idle_text).mission_ended == false,
        "the idle mission must still write valid state")
    print(idle_text)
    return
end

assert(type(recon_reporting) == "table", "reporting runtime did not load")

local function send(event)
    for _, handler in ipairs(handlers) do
        if type(handler) == "function" then
            handler(event)
        else
            handler:onEvent(event)
        end
    end
end

-- This real event marks the targeted reporting flight as executed.
recon_player._in_air = true
send({ id = world.event.S_EVENT_TAKEOFF, initiator = recon_player })
recon_reporting.poll()
assert(report_command, "report menu command was not offered")
-- The alternate scenario preserves the spotted identity even when the DCS
-- object vanishes before the player acknowledges the contact.
if arg[5] == "disappeared" then
    units[radar._name] = nil
end
report_command.callback()

-- End-state changes happen after submission, with no intervening runtime poll.
radar._life = 31
local dead_event_unit = launcher
send({
    id = world.event.S_EVENT_DEAD,
    initiator = {
        getName = function() return dead_event_unit._name end,
        getPosition = function() return { p = { x = 1, y = 2, z = 3 } } end,
        getTypeName = function() return "SA-10 TEL" end,
    },
})

-- The DEAD event only marks the state dirty; the next tick writes it exactly
-- once, while the mission is still running.
fire_timer_tick()
assert(state_writes == 1,
    "the tick after a non-terminal event must write exactly once, got: "
        .. tostring(state_writes))
local midflight_file = assert(native_open(output_dir .. "/state.json", "r"))
local midflight_text = midflight_file:read("*a")
midflight_file:close()
assert(json:decode(midflight_text).mission_ended == false,
    "the recurring write must record mission_ended as false")

-- Exercise the actual base event-handler-to-write_state path synchronously.
send({ id = world.event.S_EVENT_MISSION_END })

-- The mission-end handler writes synchronously, so the ledger is now two
-- writes; a further tick on the ended mission must stay clean before the
-- final state is read below.
fire_timer_tick()
assert(state_writes == 2, "the post-mission-end tick must not rewrite clean state")
local state_file = assert(native_open(output_dir .. "/state.json", "r"))
local state_text = state_file:read("*a")
state_file:close()
print(state_text)

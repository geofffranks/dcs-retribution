-- Regression for native DCS timer scheduling and populated intercept lifecycle.
local SCRIPT = "resources/plugins/intercept/intercept-config.lua"
local clock = 100
local scheduled = {}
local function schedule(fn, arg, at)
    scheduled[#scheduled + 1] = { fn = fn, arg = arg, at = at }
end

local dispatcher_calls = { survivor_queries = 0, defender_queries = 0, size_queries = 0 }
local dispatcher = {
    EvaluateGCI = function() return "gci", "friendlies" end,
    EvaluateENGAGE = function() return "friendlies" end,
    SetDefaultTakeoffInAir = function() dispatcher_calls.takeoff = true end,
    SetDefaultTakeoffInAirAltitude = function(_, altitude) dispatcher_calls.altitude = altitude end,
    SetDefaultLandingAtEngineShutdown = function() dispatcher_calls.landing = true end,
    SetIntercept = function(_, value) dispatcher_calls.intercept = value end,
    SetEngageRadius = function(_, value) dispatcher_calls.engage = value end,
    SetTacticalDisplay = function(_, value) dispatcher_calls.display = value end,
    SetGciRadius = function(_, value) dispatcher_calls.gci = value end,
    SetDisengageRadius = function(_, value) dispatcher_calls.disengage = value end,
    SetSendMessages = function(_, value) dispatcher_calls.messages = value end,
    SetSquadron = function(_, name, airbase, templates, count)
        dispatcher_calls.squadron = { name = name, airbase = airbase, templates = templates, count = count }
    end,
    SetSquadronGci = function() end,
    SetSquadronGrouping = function(_, _, grouping) dispatcher_calls.grouping = grouping end,
    SetSquadronLanguage = function() end,
    GetSquadron = function(_, name)
        assert(name == dispatcher_calls.squadron.name)
        dispatcher_calls.survivor_queries = dispatcher_calls.survivor_queries + 1
        return { ResourceCount = 2 }
    end,
    GetDefenderTasks = function()
        dispatcher_calls.defender_queries = dispatcher_calls.defender_queries + 1
        return { [defender] = true }
    end,
    GetDefenderTaskSquadronName = function(_, group)
        assert(group == defender)
        return dispatcher_calls.squadron.name
    end,
}
defender = { GetSize = function()
    dispatcher_calls.size_queries = dispatcher_calls.size_queries + 1
    return 1
end }

local detection_prefixes
local detection_set = {
    FilterCoalitions = function(self, coalition_name)
        assert(coalition_name == "blue")
        return self
    end,
    FilterPrefixes = function(self, prefixes)
        detection_prefixes = prefixes
        return self
    end,
    FilterStart = function(self) return self end,
}
SET_GROUP = { New = function() return detection_set end }
DETECTION_AREAS = {
    New = function(_, set, grouping)
        assert(set == detection_set)
        assert(grouping == 30000)
        return { detection_set = set }
    end,
}
AI_A2A_DISPATCHER = {
    New = function(_, detection)
        assert(detection.detection_set == detection_set)
        return dispatcher
    end,
}
AIRBASE = { FindByName = function() return nil end }

local blue_record = {
    squadronId = "blue-1",
    squadronName = "Blue QRA",
    airbaseName = "Test Airbase",
    templatePrefix = "QRA Template",
    resourceCount = "4",
    commsEnabled = "true",
    gciMaxRadiusNm = "100",
    engagementRangeNm = "60",
}
dcsRetribution = {
    Intercept = { BLUE = { blue_record }, RED = {} },
    IADS = { BLUE = { Ewr = { { dcsGroupName = "0041 | LION (EWR)" } } }, RED = {} },
}
timer = {
    getTime = function() return clock end,
    scheduleFunction = schedule,
}
env = { info = function() end, warning = function() end }
BASE = { CreateEventTakeoff = function() end }
GROUP = { FindByName = function() return {} end }
UNIT = { FindByName = function() return nil end }
mist = nil

assert(loadfile(SCRIPT))()
assert(#scheduled == 2, "dispatcher and initial survivor timers scheduled")
assert(scheduled[1].at == 105, "dispatcher build retains 5-second delay")
assert(scheduled[2].at == 115, "initial survivor refresh retains 15-second delay")
assert(type(scheduled[1].arg) == "table" and type(scheduled[2].arg) == "table",
    "native timers preserve their argument tables")

clock = 105
scheduled[1].fn(scheduled[1].arg, clock)
assert(detection_prefixes[1] == "0041 | LION %(EWR%)",
    "detection names escape Lua pattern metacharacters")
assert(dispatcher_calls.takeoff and dispatcher_calls.landing and dispatcher_calls.messages,
    "populated dispatcher receives expected mode and communications setup")
assert(dispatcher_calls.altitude == 2000 and dispatcher_calls.intercept == 0,
    "dispatcher retains default takeoff altitude and intercept settings")
assert(dispatcher_calls.engage == 60 * 1852 and dispatcher_calls.gci == 100 * 1852,
    "configured engagement and GCI radii are converted from nautical miles")
assert(dispatcher_calls.disengage == 180 * 1852,
    "disengage radius includes configured GCI and engagement ranges")
assert(dispatcher_calls.squadron.name == "Blue QRA #blue-1",
    "dispatcher registers the configured squadron")

clock = 115
scheduled[2].fn(scheduled[2].arg, clock)
assert(dispatcher_calls.survivor_queries == 1 and dispatcher_calls.defender_queries == 1,
    "survivor refresh counts parked squadron resources and defender tasks")
assert(dispatcher_calls.size_queries == 1,
    "survivor refresh includes the matching airborne defender size")
assert(#scheduled == 3, "survivor refresh self-schedules")
assert(scheduled[3].at == 145, "survivor refresh cadence remains 30 seconds")
assert(type(scheduled[3].arg) == "table", "recurring DCS timer preserves its argument table")

print("intercept_timer_test: populated dispatcher and survivor lifecycle passed")

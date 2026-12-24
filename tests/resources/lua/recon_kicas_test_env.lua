-- Shared stub-DCS environment for Recon/KICAS runtime harnesses.
-- The caller supplies dcsRetribution metadata before calling create_environment.

local M = {}

function M.create_environment()
    local env = {
        units = {},
        static_objects = {},
        nodes = {},
        additions = {},
        removals = {},
        tasks = {},
        flags = {},
        messages = {},
        audio = {},
        scheduled = {},
        now = 100,
        visible = true,
        menu_serial = 0,
        visible_filter = nil,
    }

    function env.unit(name, opts)
        opts = opts or {}
        local unit = {
            _name = name,
            _id = opts.id or 1,
            _point = opts.point or { x = 0, y = 0, z = 0 },
            _player = opts.player,
            _exists = opts.exists ~= false,
            _in_air = opts.in_air == true,
            _life = opts.life or 100,
            _life0 = opts.life0 or 100,
            _ammo = opts.ammo or {},
            _detected = opts.detected or {},
            _tracked = opts.tracked,
            _radar_on = opts.radar_on == true,
            _controller = { tasks = {}, has_task = false },
        }
        function unit:isExist() return self._exists end
        function unit:getName() return self._name end
        function unit:getID() return self._id end
        function unit:getPoint() return self._point end
        function unit:getPlayerName() return self._player end
        function unit:getLife() return self._life end
        function unit:getLife0() return self._life0 end
        function unit:getAmmo() return self._ammo end
        function unit:inAir() return self._in_air end
        function unit:getRadar() return self._radar_on, self._tracked end
        function unit:getController() return self._controller end
        function unit._controller:pushTask(task)
            self.tasks[#self.tasks + 1] = task
            self.has_task = true
            env.tasks[#env.tasks + 1] = { unit = name, task = task }
        end
        function unit._controller:getHasTask() return self.has_task end
        function unit._controller:getDetectedTargets()
            return unit._detected
        end
        env.units[name] = unit
        return unit
    end

    function env.static_object(name, opts)
        opts = opts or {}
        local object = {
            _name = name,
            _id = opts.id or 1,
            _point = opts.point or { x = 0, y = 0, z = 0 },
            _exists = opts.exists ~= false,
            _life = opts.life or 100,
            _life0 = opts.life0 or 100,
        }
        function object:isExist() return self._exists end
        function object:getName() return self._name end
        function object:getID() return self._id end
        function object:getPoint() return self._point end
        function object:getLife() return self._life end
        env.static_objects[name] = object
        return object
    end

    Unit = { getByName = function(name) return env.units[name] end }
    StaticObject = { getByName = function(name) return env.static_objects[name] end }
    Controller = { Detection = { VISUAL = 1, OPTIC = 2, RADAR = 3, IRST = 4, RWR = 5, DATALINK = 6 } }
    Weapon = {
        Category = { SHELL = 1, ROCKET = 2, BOMB = 3, MISSILE = 4 },
        MissileCategory = { AAM = 10, AGM = 11 },
    }
    land = {
        isVisible = function(from, to)
            if env.visible_filter then
                return env.visible_filter(from, to)
            end
            return env.visible
        end,
    }
    timer = {
        getTime = function() return env.now end,
        scheduleFunction = function(fn, args, time)
            env.scheduled[#env.scheduled + 1] = { fn = fn, args = args, time = time }
        end,
    }
    trigger = { action = {
        setUserFlag = function(name, value) env.flags[name] = value end,
        outTextForUnit = function(unit_id, text, display_time)
            env.messages[#env.messages + 1] = {
                unit_id = unit_id, text = text, display_time = display_time,
            }
        end,
    } }
    _G.env = {
        info = function() end,
        warning = function(message)
            env.warnings = env.warnings or {}
            env.warnings[#env.warnings + 1] = message
        end,
    }
    dead_events, crash_events, unit_lost_events, kill_events = {}, {}, {}, {}
    mission_ended = false
    dirty_state = false

    local world_handler
    world = {
        event = { S_EVENT_TAKEOFF = 3 },
        addEventHandler = function(handler) world_handler = handler end,
    }
    env.takeoff = function(unit)
        assert(world_handler, "world event handler not registered")
        world_handler:onEvent({ id = world.event.S_EVENT_TAKEOFF, initiator = unit })
    end

    local function token()
        env.menu_serial = env.menu_serial + 1
        return "menu-" .. tostring(env.menu_serial)
    end

    local function remove_node(group, path)
        local node = env.nodes[path]
        if not node or node.group ~= group then return end
        for _, child in ipairs(node.children) do remove_node(group, child) end
        env.nodes[path] = nil
        env.removals[#env.removals + 1] = path
    end

    missionCommands = {
        addSubMenuForGroup = function(group, label, parent)
            local path = token()
            env.nodes[path] = {
                group = group, label = label, parent = parent,
                kind = "submenu", children = {},
            }
            if parent and env.nodes[parent] then
                local siblings = env.nodes[parent].children
                siblings[#siblings + 1] = path
            end
            env.additions[#env.additions + 1] = {
                kind = "submenu", token = path, parent = parent, label = label, group = group,
            }
            return path
        end,
        addCommandForGroup = function(group, label, parent, fn)
            local path = token()
            env.nodes[path] = {
                group = group, label = label, parent = parent,
                kind = "command", fn = fn, children = {},
            }
            if parent and env.nodes[parent] then
                local siblings = env.nodes[parent].children
                siblings[#siblings + 1] = path
            end
            env.additions[#env.additions + 1] = {
                kind = "command", token = path, parent = parent, label = label, group = group,
            }
            return path
        end,
        removeItemForGroup = remove_node,
    }

    function env.path_labels(path)
        local labels = {}
        local node = env.nodes[path]
        while node do
            labels[#labels + 1] = node.label
            node = node.parent and env.nodes[node.parent] or nil
        end
        return labels
    end

    function env.roots(group)
        local result = {}
        for path, node in pairs(env.nodes) do
            if node.group == group and node.kind == "submenu" and node.parent == nil then
                result[#result + 1] = { token = path, label = node.label }
            end
        end
        table.sort(result, function(a, b) return a.label < b.label end)
        return result
    end

    function env.submenus(group, root_label)
        local result = {}
        for path, node in pairs(env.nodes) do
            if node.group == group and node.kind == "submenu" and node.parent then
                local parent = env.nodes[node.parent]
                if parent and (root_label == nil or parent.label == root_label) then
                    result[#result + 1] = { token = path, label = node.label }
                end
            end
        end
        table.sort(result, function(a, b) return a.label < b.label end)
        return result
    end

    function env.commands(group, slot_name)
        local result = {}
        for path, node in pairs(env.nodes) do
            if node.group == group and node.kind == "command" then
                local parent = node.parent and env.nodes[node.parent]
                if parent and (slot_name == nil
                    or string.find(parent.label, slot_name, 1, true) ~= nil) then
                    result[#result + 1] = {
                        token = path, label = node.label, fn = node.fn, parent = parent.token or path,
                    }
                end
            end
        end
        table.sort(result, function(a, b)
            if a.label ~= b.label then return a.label < b.label end
            return a.token < b.token
        end)
        return result
    end

    function env.labels(group, slot_name)
        local result = {}
        for _, command in ipairs(env.commands(group, slot_name)) do
            result[#result + 1] = command.label
        end
        return result
    end

    function env.find_command(group, slot_name, fragment)
        for _, command in ipairs(env.commands(group, slot_name)) do
            if string.find(command.label, fragment, 1, true) then return command end
        end
        return nil
    end

    function env.click(group, slot_name, fragment)
        local command = env.find_command(group, slot_name, fragment)
        if not command then return nil end
        local callback = command.fn
        callback()
        return command.label
    end

    function env.assert_labels(group, slot_name, expected)
        local actual = env.labels(group, slot_name)
        assert(#actual == #expected, "label count for " .. tostring(slot_name) .. ": "
            .. table.concat(actual, " | "))
        for index, label in ipairs(expected) do
            assert(actual[index] == label, "label " .. tostring(index) .. " for "
                .. tostring(slot_name) .. ": expected " .. label .. ", got " .. tostring(actual[index]))
        end
    end

    radio = { modulation = { AM = "AM" } }
    COORDINATE = {
        NewFromVec2 = function(_, point)
            return { ToStringMGRS = function()
                return "MGRS 38T AB " .. string.format("%05d", math.floor(point.x)) .. " 00000"
            end }
        end,
    }
    recon_kicas_audio = {
        configure = function() return true end,
        exchange = function(first, second)
            env.audio[#env.audio + 1] = { first = first, second = second }
            return true
        end,
        checkin_lines = function(callsign)
            return { role = "aircraft", text = "checkin " .. callsign, fragments = { "checkin" } },
                { role = "warden", text = "copy", fragments = { "copy" } }
        end,
        report_lines = function(callsign, _, unit_name, _, decision)
            return { role = "aircraft", text = unit_name, fragments = { "contact" } },
                { role = "warden", text = decision and "clearance?" or "received",
                    fragments = { "copy" } }
        end,
        clearance_lines = function(callsign, affirmative)
            return { role = "aircraft", text = callsign, fragments = { affirmative and "yes" or "no" } },
                { role = "warden", text = "clearance", fragments = { "copy" } }
        end,
        destruction_lines = function(callsign)
            return { role = "aircraft", text = "destroyed " .. callsign, fragments = { "destroyed" } },
                { role = "warden", text = "good work", fragments = { "copy" } }
        end,
        collateral_lines = function(flight, callsign)
            return { role = "aircraft", text = flight .. callsign, fragments = { "abort" } },
                { role = "warden", text = "copy", fragments = { "copy" } }
        end,
    }
    return env
end

return M

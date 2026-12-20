local values = require("driverforge.harness.values")

local Interaction = {}
Interaction.__index = Interaction

function Interaction.new(harness)
  return setmetatable({ harness = harness, pending = {}, replies = {}, nextID = 0 }, Interaction)
end

function Interaction:requests()
  local requests = {}
  for i = 1, self.nextID do
    local request = self.pending[i]
    if request then
      requests[#requests + 1] = values.copy(request.data)
    end
  end
  return requests
end

function Interaction:resolve(id, response)
  local request = assert(self.pending[id], "unknown AddDevice request")
  assert(not request.scheduled, "AddDevice request already has a reply")
  local result = values.copy(response)
  request.scheduled = true
  local timer = self.harness.clock:schedule(request.driver, 0, function()
    self.pending[id] = nil
    local deviceID = 0
    if result then
      local harness = self.harness
      deviceID = result.id or harness:nextDeviceID()
      harness.project:addDevice(deviceID, {
        fileName = request.data.fileName,
        name = result.name or request.data.name,
        room = request.data.room,
        bindings = result.bindings,
        proxies = result.proxies,
        variables = result.variables,
      })
    end
    if result and result.info then
      request.driver:invoke("AddDevice", request.callback, deviceID, result.info)
    else
      request.driver:invoke("AddDevice", request.callback, deviceID)
    end
  end)
  timer.internal = true
end

function Interaction:reset(driver)
  for id, request in pairs(self.pending) do
    if request.driver == driver then
      self.pending[id] = nil
    end
  end
end

function Interaction:reply(device, command, result)
  self.replies[device] = self.replies[device] or {}
  self.replies[device][command] = { data = values.copy(result) }
end

local function deliverDevice(harness, source, target, command, parameters, allowEmptyValues)
  local device = harness.project:find(target, source.id)
  if not device then
    return
  end
  local params = values.copy(parameters or {})
  if not allowEmptyValues then
    for key, value in pairs(params) do
      if value == "" then
        params[key] = nil
      end
    end
  end
  device.messages = device.messages or {}
  device.messages[#device.messages + 1] = {
    device = source.id, command = command, params = values.copy(params), time = harness:Now(),
  }
  local driver = device.driver or device.owner
  if driver then
    harness.clock:schedule(driver, 0, function()
      driver:ExecuteCommand(command, params)
    end)
  end
end

local comparisons = {
  EQUAL = function(a, b) return a == b end,
  NOT_EQUAL = function(a, b) return a ~= b end,
  LESS_THAN = function(a, b) return a < b end,
  LESS_THAN_OR_EQUAL = function(a, b) return a <= b end,
  GREATER_THAN = function(a, b) return a > b end,
  GREATER_THAN_OR_EQUAL = function(a, b) return a >= b end,
}

function Interaction.register(mock)
  -- DriverWorks #serial-and-network-interface-sendtodevice
  mock("C4:SendToDevice", deliverDevice, "1.6.0")
  -- DriverWorks #miscellaneous-interface-senduirequest
  mock("C4:SendUIRequest", function(harness, source, target, command, params)
    local device = harness.project:find(target, source.id)
    if not device then
      return
    end
    local reply = (harness.interaction.replies[device.id] or {})[command]
    if reply then
      return values.copy(reply.data)
    end
    local driver = device.driver or device.owner
    if driver then
      return driver:UIRequest(command, values.copy(params or {}))
    end
    error("configure a response for UI request " .. tostring(command), 2)
  end, "2.9.0")
  -- DriverWorks #miscellaneous-interface-senddatatoui
  mock("C4:SendDataToUI", function(_, driver, command, params)
    local entry = params and { command = command, params = values.copy(params) } or { xml = command }
    driver.uiWrites[#driver.uiWrites + 1] = entry
  end, "1.6.0")
  -- DriverWorks #helper-interface-adddevice
  mock("C4:AddDevice", function(harness, driver, fileName, room, name, callback)
    if type(room) == "function" then
      room, callback = driver.device.room, room
    elseif type(name) == "function" then
      name, callback = nil, name
    end
    assert(type(fileName) == "string" and type(callback) == "function", "AddDevice requires a file name and callback")
    local interaction = harness.interaction
    local ticket = interaction.nextID + 1
    interaction.nextID = ticket
    interaction.pending[ticket] = {
      driver = driver, callback = callback,
      data = { kind = "AddDevice", ticket = ticket, fileName = fileName, room = room, name = name, device = driver.id },
    }
  end, "3.2.0")
  -- DriverWorks #helper-interface-addlocation
  mock("C4:AddLocation", function(harness, _, parent, name, kind, image)
    return harness.project:addLocation(harness, parent, name, kind, image)
  end, "3.2.0")
  -- DriverWorks #helper-interface-evaluateexpression
  mock("C4:EvaluateExpression", function(_, _, logic, left, right)
    local compare = assert(comparisons[logic], "unsupported comparison " .. tostring(logic))
    local a, b = tonumber(left), tonumber(right)
    if a and b and (type(left) == "number" or type(right) == "number") then
      return compare(a, b)
    end
    return compare(left, right)
  end, "2.10.0")
end

return Interaction

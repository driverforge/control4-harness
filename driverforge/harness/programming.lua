local values = require("driverforge.harness.values")
local xml = require("driverforge.harness.xml")
local encoding = require("driverforge.harness.encoding")

local programming = {}

local function itemByID(items, identifier)
  if type(identifier) == "number" then
    return items[identifier]
  end
  for _, item in pairs(items) do
    if item.name == identifier then
      return item
    end
  end
end

local function variableValue(value)
  if type(value) == "boolean" then
    return value and "1" or "0"
  end
  assert(type(value) == "number" or type(value) == "string", "variable values must be strings, numbers or booleans")
  return tostring(value)
end

function programming.variables(device)
  local result = {}
  for id, variable in pairs(device.variables or {}) do
    result[variable.name or tostring(id)] = variable.value
  end
  return result
end

function programming.load(driver, scenario, node)
  if scenario ~= "update" or not driver.device.variables then
    driver.device.variables = {}
    driver.nextVariableID = 1001
  end
  local definitions = {}
  local config = xml.child(node, "config")
  local events = xml.child(config, "events") or xml.child(node, "events")
  for _, entry in ipairs(events and events.ChildNodes or {}) do
    local id = tonumber(xml.text(entry, "id") or entry.Attributes.id)
    local name = xml.text(entry, "name")
    if entry.Name == "event" and id and name then
      definitions[id] = { id = id, name = name, description = xml.text(entry, "description"), static = true }
    end
  end
  for id, event in pairs(driver.options.events or {}) do
    definitions[id] = values.copy(event)
    definitions[id].id = id
    definitions[id].static = true
  end
  driver.device.eventDefinitions = definitions
  driver.variableListeners, driver.deviceEvents, driver.systemEvents = {}, {}, {}
end

local function register(list, device, id)
  list[device] = list[device] or {}
  list[device][id] = true
end

local function unregister(list, device, id)
  if list[device] then
    list[device][id] = nil
  end
end

local function registered(list, device, id)
  return list and list[device] and list[device][id]
end

local function publish(harness, matches, callback, ...)
  local recipients = {}
  for _, driver in ipairs(harness:drivers()) do
    if driver.state ~= "destroyed" and matches(driver) then
      recipients[#recipients + 1] = driver
    end
  end
  local arguments = values.pack(...)
  for _, driver in ipairs(recipients) do
    local copy = values.copy(arguments)
    driver:handler(callback, unpack(copy, 1, copy.n))
  end
end

local function deviceVariable(device, id)
  local variables = device and device.variables or {}
  local variable = variables[id]
  if type(variable) == "table" then
    return variable
  end
  if variable ~= nil then
    local record = { id = id, value = variableValue(variable), type = "STRING" }
    variables[id] = record
    return record
  end
end

function programming.setVariable(harness, device, id, value, external)
  local variable = deviceVariable(device, id)
  if not variable then
    return
  end
  local updated = variableValue(value)
  if variable.value == updated then
    return
  end
  variable.value = updated
  if device.driver then
    device.driver.env.Variables[variable.name or tostring(id)] = updated
    if external then
      -- DriverWorks #variable-interface-onvariablechanged
      device.driver:handler("OnVariableChanged", variable.name or tostring(id))
    end
  end
  -- DriverWorks #variable-interface-onwatchedvariablechanged
  publish(harness, function(driver)
    return registered(driver.variableListeners, device.id, id)
  end, "OnWatchedVariableChanged", device.id, id, updated)
end

function programming.fireDevice(harness, device, id, name)
  local definition = (device.eventDefinitions or {})[id]
  if device.driver then
    local history = device.driver.events
    history[#history + 1] = { id = id, name = name or (definition and definition.name), time = harness:Now() }
  end
  -- DriverWorks #event-interface-ondeviceevent
  publish(harness, function(driver)
    return registered(driver.deviceEvents, device.id, id)
  end, "OnDeviceEvent", device.id, id)
end

function programming.fireSystem(harness, id, device, data)
  -- DriverWorks #event-interface-onsystemevent
  publish(harness, function(driver)
    return registered(driver.systemEvents, device, id) or registered(driver.systemEvents, 0, id)
  end, "OnSystemEvent", data)
end

local function addVariable(driver, identifier, value, kind, readOnly, hidden)
  local variables = driver.device.variables
  if type(identifier) ~= "string" and (type(identifier) ~= "number" or identifier < 1 or identifier % 1 ~= 0) then
    return false
  end
  if itemByID(variables, identifier) or
      (type(identifier) == "number" and itemByID(variables, tostring(identifier))) then
    return false
  end
  local id = identifier
  local name
  if type(identifier) == "string" then
    id, name = driver.nextVariableID, identifier
    while variables[id] do
      id = id + 1
    end
    driver.nextVariableID = id + 1
  else
    name = tostring(id)
  end
  local stored = variableValue(value)
  variables[id] = { id = id, name = name, value = stored, type = kind, readOnly = not not readOnly, hidden = not not hidden }
  driver.env.Variables[name] = stored
  return true, id
end

function programming.register(mock)
  -- DriverWorks #event-interface-registerevents
  mock("C4:RegisterEvents", function(harness, _, registration)
    return harness.project.options.historyAgent == true and type(registration) == "string" and registration ~= ""
  end, "3.4.0")
  -- DriverWorks #helper-interface-recordhistory and #tcpserver-interface-recordhistory
  mock("C4:RecordHistory", function(harness)
    if harness.project.options.historyAgent ~= true or values.older(harness.osVersion, { 3, 4, 0 }) then
      return nil
    end
    return encoding.uuid(harness, "RANDOM")
  end, "1.6.0")
  -- DriverWorks #variable-interface-addvariable
  mock("C4:AddVariable", function(_, driver, ...) return addVariable(driver, ...) end, "1.6.0")
  -- DriverWorks #variable-interface-setvariable
  mock("C4:SetVariable", function(harness, driver, identifier, value)
    local device = driver.device
    local variable = itemByID(device.variables, identifier)
    if variable then
      programming.setVariable(harness, device, variable.id, value)
    end
  end, "1.6.0")
  -- DriverWorks #variable-interface-deletevariable
  mock("C4:DeleteVariable", function(harness, driver, identifier)
    local variable = itemByID(driver.device.variables, identifier)
    if variable then
      driver.env.Variables[variable.name] = nil
      driver.device.variables[variable.id] = nil
      for _, watcher in ipairs(harness:drivers()) do
        unregister(watcher.variableListeners, driver.id, variable.id)
      end
    end
  end, "1.6.0")
  -- SetVariableName follows the identifier conventions in DriverWorks #variable-interface-setvariable.
  mock("C4:SetVariableName", function(_, driver, identifier, name)
    assert(type(name) == "string" and name ~= "", "variable name must be a nonempty string")
    local variable = itemByID(driver.device.variables, identifier)
    if variable and not itemByID(driver.device.variables, name) then
      driver.env.Variables[variable.name] = nil
      variable.name = name
      driver.env.Variables[name] = variable.value
    end
  end)
  -- DriverWorks #variable-interface-getvariable and #variable-interface-getdevicevariable
  local function getVariable(harness, driver, deviceID, id)
    local variable = deviceVariable(harness.project:find(deviceID, driver.id), id)
    return variable and variable.value
  end
  mock("C4:GetVariable", getVariable, "1.6.0")
  mock("C4:GetDeviceVariable", getVariable, "1.6.0")
  -- DriverWorks #variable-interface-setdevicevariable
  mock("C4:SetDeviceVariable", function(harness, driver, deviceID, id, value)
    local device = harness.project:find(deviceID, driver.id)
    if device then
      programming.setVariable(harness, device, id, value, device.driver ~= driver)
    end
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-getdevicevariables
  mock("C4:GetDeviceVariables", function(harness, driver, deviceID)
    local device = harness.project:find(deviceID, driver.id)
    local result = {}
    for id in pairs(device and device.variables or {}) do
      result[id] = values.copy(deviceVariable(device, id))
    end
    return result
  end, "2.8.0")
  -- DriverWorks #variable-interface-registervariablelistener
  mock("C4:RegisterVariableListener", function(harness, driver, deviceID, id)
    local device = harness.project:find(deviceID, driver.id)
    local variable = deviceVariable(device, id)
    if not variable then
      error(string.format("C4:RegisterVariableListener: variable %s doesn't exist on device %s",
        tostring(id), tostring(deviceID)))
    end
    register(driver.variableListeners, device.id, id)
    driver:handler("OnWatchedVariableChanged", device.id, id, variable.value)
  end, "1.6.0")
  -- DriverWorks #variable-interface-unregistervariablelistener
  mock("C4:UnregisterVariableListener", function(_, driver, deviceID, id)
    unregister(driver.variableListeners, deviceID == 0 and driver.id or deviceID, id)
  end, "1.6.0")
  -- DriverWorks #variable-interface-unregisterallvariablelisteners
  mock("C4:UnRegisterAllVariableListeners", function(_, driver)
    driver.variableListeners = {}
  end, "3.3.0")

  -- DriverWorks #event-interface-addevent
  mock("C4:AddEvent", function(_, driver, id, name, description, order)
    if type(id) ~= "number" or type(name) ~= "string" then
      return false
    end
    local definitions = driver.device.eventDefinitions
    definitions[id] = { id = id, name = name, description = description, order = order,
      static = definitions[id] and definitions[id].static }
    return true
  end, "2.8.0")
  -- DriverWorks #event-interface-deleteevent
  mock("C4:DeleteEvent", function(_, driver, id)
    local definitions = driver.device.eventDefinitions
    if definitions[id] and not definitions[id].static then
      definitions[id] = nil
    end
  end, "2.8.0")
  -- DriverWorks #event-interface-fireevent
  mock("C4:FireEvent", function(harness, driver, name)
    local definition = itemByID(driver.device.eventDefinitions, name)
    if definition then
      programming.fireDevice(harness, driver.device, definition.id)
    end
  end, "2.8.0")
  -- DriverWorks #event-interface-fireeventbyid
  mock("C4:FireEventByID", function(harness, driver, id)
    if driver.device.eventDefinitions[id] then
      programming.fireDevice(harness, driver.device, id)
    end
  end, "2.8.0")
  -- DriverWorks #event-interface-registerdeviceevent
  mock("C4:RegisterDeviceEvent", function(_, driver, deviceID, eventID)
    register(driver.deviceEvents, deviceID, eventID)
  end, "2.9.0")
  -- DriverWorks #event-interface-unregisterdeviceevent
  local function unregisterDevice(_, driver, deviceID, eventID)
    unregister(driver.deviceEvents, deviceID, eventID)
  end
  mock("C4:UnregisterDeviceEvent", unregisterDevice, "2.9.0")
  mock("C4:UnRegisterDeviceEvent", unregisterDevice, "2.9.0")
  -- DriverWorks #event-interface-unregisteralldeviceevents
  local function unregisterAllDevices(_, driver) driver.deviceEvents = {} end
  mock("C4:UnregisterAllDeviceEvents", unregisterAllDevices, "2.9.0")
  mock("C4:UnRegisterAllDeviceEvents", unregisterAllDevices, "2.9.0")
  -- DriverWorks #event-interface-registersystemevent
  mock("C4:RegisterSystemEvent", function(_, driver, eventID, deviceID)
    register(driver.systemEvents, deviceID or 0, eventID)
  end)
  -- DriverWorks #event-interface-unregistersystemevent
  local function unregisterSystem(_, driver, eventID, deviceID)
    unregister(driver.systemEvents, deviceID or 0, eventID)
  end
  mock("C4:UnregisterSystemEvent", unregisterSystem)
  mock("C4:UnRegisterSystemEvent", unregisterSystem)
  -- DriverWorks #event-interface-unregisterallsystemevents
  local function unregisterAllSystem(_, driver) driver.systemEvents = {} end
  mock("C4:UnregisterAllSystemEvents", unregisterAllSystem)
  mock("C4:UnRegisterAllSystemEvents", unregisterAllSystem)
end

return programming

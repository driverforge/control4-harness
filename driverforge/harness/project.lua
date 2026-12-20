local values = require("driverforge.harness.values")
local xml = require("driverforge.harness.xml")

local Project = {}
Project.__index = Project

local Device = {}
Device.__index = Device

local function eachID(data)
  local ids = {}
  for id in pairs(data) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  return ipairs(ids)
end

function Device:Hide()
  self.hidden = true
end

function Device:Show()
  self.hidden = false
end

function Device:Received()
  return values.copy(self.messages or {})
end

function Project.new(options)
  local project = setmetatable({ options = options or {}, devices = {} }, Project)
  for id, device in pairs(project.options.devices or {}) do
    project:addDevice(id, device)
  end
  return project
end

function Project:addDevice(id, device)
  assert(type(id) == "number" and id > 0 and id % 1 == 0 and not self:hasID(id), "device ID must be unique")
  local record = values.copy(device)
  record.id = id
  record.bindings = record.bindings or {}
  self.devices[id] = setmetatable(record, Device)
  return record
end

function Project:addDriver(driver)
  local options = driver.options
  local device = setmetatable({
    id = driver.id,
    driver = driver,
    bindings = {},
    proxies = {},
    generatedProxies = {},
  }, Device)
  self.devices[device.id] = device
  return device
end

function Project:configureDriver(driver, node, bindings)
  local device = driver.device
  local options = driver.options
  device.node = node
  device.name = device.name or options.name or xml.text(node, "name")
  device.fileName = options.fileName
  device.room = options.room
  device.capabilities = options.capabilities
  device.bindings = bindings
  for id, definition in pairs(options.bindings or {}) do
    device.bindings[id] = values.copy(definition)
  end
  local previous, generated = device.generatedProxies, {}
  device.proxies = values.copy(options.proxies or {})
  if options.proxies == nil then
    for _, bindingID in eachID(device.bindings) do
      local definition = device.bindings[bindingID]
      if definition.proxyName then
        local proxy = previous[bindingID]
        if not proxy then
          proxy = setmetatable({ id = driver.harness:nextDeviceID(), protocol = device.id, owner = driver }, Device)
          self.devices[proxy.id] = proxy
        end
        proxy.name = proxy.name or device.name
        proxy.fileName = definition.proxyName
        proxy.room = device.room
        proxy.bindings = device.bindings
        generated[bindingID] = proxy
        device.proxies[#device.proxies + 1] = proxy.id
      end
    end
  end
  for binding, proxy in pairs(previous) do
    if not generated[binding] then
      driver.harness.bindings:removeDevice(proxy.id)
      self.devices[proxy.id] = nil
    end
  end
  device.generatedProxies = generated
end

function Project:removeDriver(driver)
  for _, proxy in pairs(driver.device.generatedProxies) do
    driver.harness.bindings:removeDevice(proxy.id)
    self.devices[proxy.id] = nil
  end
  self.devices[driver.id] = nil
end

function Project:find(id, fallback)
  if not id or id == 0 then
    id = fallback
  end
  local device = self.devices[id]
  if device and not device.hidden then
    return device
  end
end

local function capability(device, name)
  if not device then return nil end
  local configured = (device.capabilities or {})[name]
  if configured ~= nil then return configured end
  return xml.text(xml.child(device.node, "capabilities"), name)
end

local function roomName(project, id)
  local room = (project.options.rooms or {})[id]
  return type(room) == "table" and room.name or room
end

local function findLocation(entries, location)
  for id, entry in pairs(entries) do
    if tostring(id) == tostring(location) or entry.name == location then
      return id, entry
    end
    local childID, child = findLocation(entry.children or {}, location)
    if childID then
      return childID, child
    end
  end
end

function Project:hasID(id)
  return self.devices[id] ~= nil or (self.options.rooms or {})[id] ~= nil or
    findLocation(self.options.hierarchy or {}, id) ~= nil
end

function Project:addLocation(harness, parentID, name, kind, image)
  if type(name) ~= "string" or (kind ~= "SITE" and kind ~= "BUILDING" and kind ~= "FLOOR" and kind ~= "ROOM") then
    return 0
  end
  local hierarchy = self.options.hierarchy or {}
  self.options.hierarchy = hierarchy
  local _, parent = findLocation(hierarchy, parentID)
  local children = hierarchy
  if parent then
    parent.children = parent.children or {}
    children = parent.children
  elseif parentID ~= 1 then
    return 0
  end
  local id = harness:nextDeviceID()
  children[id] = { name = name, type = kind, image = image }
  if kind == "ROOM" then
    self.options.rooms = self.options.rooms or {}
    self.options.rooms[id] = name
  end
  return id
end

local function csv(filter)
  if not filter or filter == "" then
    return
  end
  filter = tostring(filter) -- Director takes a number as well as a string
  local result = {}
  for part in filter:gmatch("[^,]+") do
    result[part:match("^%s*(.-)%s*$")] = true
  end
  return result
end

function Project:lookup(filter, locations)
  filter = type(filter) == "string" and { C4iNames = filter } or (filter or {})
  local files = csv(filter.C4iNames or filter.c4iNames)
  local ids, rooms = csv(filter.DeviceIds), csv(locations)
  local found = {}
  for id, device in pairs(self.devices) do
    if not device.hidden and (not files or files[device.fileName]) and
      (not ids or ids[tostring(id)]) and (not rooms or rooms[tostring(device.room)] or rooms[tostring(id)]) then
      local entry = {
        driverFileName = device.fileName, deviceName = device.name,
        roomId = device.room and tostring(device.room), roomName = roomName(self, device.room),
      }
      local proxies = {}
      for _, proxyID in ipairs(device.proxies or {}) do
        local proxy = self:find(proxyID)
        if proxy then
          proxies[proxyID] = { driverFileName = proxy.fileName, deviceName = proxy.name }
        end
      end
      if next(proxies) then
        entry.proxies = proxies
      end
      local protocol = self:find(device.protocol)
      if protocol then
        entry.protocol = {
          [protocol.id] = { driverFileName = protocol.fileName, deviceName = protocol.name },
        }
      end
      found[id] = entry
    end
  end
  return found
end

local function getConfig(device, tag)
  if not device then
    return ""
  end
  local node = xml.child(device.node, tag)
  return node and node.inner or (device.config or {})[tag] or ""
end

local function proxyIDs(project, device)
  local ids = {}
  for _, id in ipairs(device and device.proxies or {}) do
    if project:find(id) then
      ids[#ids + 1] = id
    end
  end
  return unpack(ids)
end

local function namedDevices(project, filename, onlyProxies)
  local found = {}
  for id, device in pairs(project.devices) do
    if not device.hidden and device.fileName == filename and (not onlyProxies or device.protocol or device.proxy) then
      found[id] = device.name or ""
    end
  end
  return next(found) and found or nil
end

function Project.register(mock)
  -- DriverWorks #miscellaneous-interface-getdriverconfiginfo
  mock("C4:GetDriverConfigInfo", function(_, driver, tag)
    return getConfig(driver.device, tag)
  end, "2.8.0")
  -- DriverWorks #miscellaneous-interface-getdriverconfiginfobyid
  mock("C4:GetDriverConfigInfoById", function(harness, driver, id, tag)
    return getConfig(harness.project:find(id, driver.id), tag)
  end, "4.2.0")
  -- DriverWorks #miscellaneous-interface-getdevicedata
  mock("C4:GetDeviceData", function(harness, driver, id, tag)
    local device = harness.project:find(id, driver.id)
    if tag then
      return getConfig(device, tag)
    end
    return device and ((device.node and device.node.outer) or device.data) or ""
  end, "2.10.0")
  -- DriverWorks #miscellaneous-interface-getdevices
  mock("C4:GetDevices", function(harness, _, filter, locations)
    return harness.project:lookup(filter, locations)
  end, "2.10.0")
  -- DriverWorks #miscellaneous-interface-getdevicesbyname
  mock("C4:GetDevicesByName", function(harness, _, name, room)
    local matches = {}
    local project = harness.project
    for id, device in pairs(project.devices) do
      if not device.hidden and device.name == name and (not room or roomName(project, device.room) == room) then
        matches[id] = device.room
      end
    end
    return matches
  end, "2.8.0")
  -- DriverWorks #proxy-interface-getdevicesbyc4iname
  mock("C4:GetDevicesByC4iName", function(harness, _, filename)
    return namedDevices(harness.project, filename, false)
  end, "1.6.0")
  -- DriverWorks #serial-and-network-interface-getdevicedisplayname
  mock("C4:GetDeviceDisplayName", function(harness, driver, id)
    local device = harness.project:find(id, driver.id)
    return device and device.name
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-renamedevice
  mock("C4:RenameDevice", function(harness, driver, id, name)
    local device = harness.project:find(id, driver.id)
    if device then
      device.name = name
    end
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-roomgetid
  local function roomOfDriver(_, driver) return driver.device.room end
  mock("C4:RoomGetId", roomOfDriver, "1.6.0")
  mock("C4:RoomGetID", roomOfDriver, "1.6.0")
  -- DriverWorks #helper-interface-getroomid
  mock("C4:GetRoomID", function(harness, driver, id)
    local device = harness.project:find(id, driver.id)
    return device and device.room
  end, "4.1.0")
  -- DriverWorks #miscellaneous-interface-getprojectitems
  mock("C4:GetProjectItems", function(harness, _, ...)
    local project = harness.project
    local args = { ... }
    local key = table.concat(args, ",")
    local fixtures = project.options.items or {}
    if fixtures[key] then
      return fixtures[key]
    end
    assert(key == "" or key == "ALL", "configure project.items for GetProjectItems filters: " .. key)
    local entries = { "<project>" }
    for _, id in eachID(project.devices) do
      local device = project:find(id)
      if device and (device.node or device.data) then
        entries[#entries + 1] = device.node and device.node.outer or device.data
      end
    end
    entries[#entries + 1] = "</project>"
    return table.concat(entries)
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-getprojecthierarchy
  mock("C4:GetProjectHierarchy", function(harness, _, location)
    local hierarchy = harness.project.options.hierarchy or {}
    if location then
      local id, entry = findLocation(hierarchy, location)
      return id and { [id] = values.copy(entry) } or {}
    end
    return values.copy(hierarchy)
  end, "2.10.0")
  -- DriverWorks #miscellaneous-interface-getlocale
  mock("C4:GetLocale", function(harness) return harness.project.options.locale or "C" end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-getsystemtype
  mock("C4:GetSystemType", function(harness) return harness.project.options.systemType end, "2.9.0")
  -- DriverWorks #miscellaneous-interface-getcapability
  mock("C4:GetCapability", function(_, driver, name)
    return capability(driver.device, name)
  end, "1.6.0")
  -- DriverWorks #helper-interface-getcapabilitybyid
  mock("C4:GetCapabilityById", function(harness, driver, id, name)
    return capability(harness.project:find(id, driver.id), name)
  end, "4.0.0")
  -- DriverWorks #helper-interface-getprotocoldevicebyid
  mock("C4:GetProtocolDeviceById", function(harness, driver, id)
    local proxy = harness.project:find(id, driver.id)
    return proxy and proxy.protocol
  end, "4.0.0")
  -- DriverWorks #helper-interface-getpushsettings
  mock("C4:getPushSettings", function(harness)
    return harness.project.options.pushSettings == true
  end, "2.7.0")
  -- DriverWorks #helper-interface-getallcodeitems
  mock("C4:GetAllCodeItems", function(harness)
    return values.copy(harness.project.options.codeItems or { event_mgr = {} })
  end, "3.3.0")
  -- DriverWorks #helper-interface-getcodeitems
  mock("C4:GetCodeItems", function(harness, _, deviceID, eventID)
    local items = {}
    local all = harness.project.options.codeItems or {}
    for _, entry in ipairs(all.event_mgr or {}) do
      if entry.deviceid == deviceID and entry.eventid == eventID then
        items[#items + 1] = values.copy(entry.codeitem)
      end
    end
    return { codeitems = items }
  end, "3.3.0")
  -- DriverWorks #geolocation-interface-getgeosettings
  mock("C4:GetGeoSettings", function(harness)
    local geo = harness.project.options.geo or {}
    return geo.countryCode, geo.countryName
  end, "1.6.0")
  -- DriverWorks #properties-interface-getprojectproperty documents TemperatureScale.
  mock("C4:GetTemperatureScale", function(harness)
    local properties = harness.project.options.properties or {}
    return properties.TemperatureScale
  end)
  -- DriverWorks #proxy-interface-getproxydevices
  mock("C4:GetProxyDevices", function(harness, driver)
    return proxyIDs(harness.project, driver.device)
  end, "1.6.0")
  -- DriverWorks #proxy-interface-getproxydevicesbyid
  mock("C4:GetProxyDevicesById", function(harness, driver, id)
    return proxyIDs(harness.project, harness.project:find(id, driver.id))
  end, "1.6.0")
  -- DriverWorks #proxy-interface-getproxydevicesbyname
  mock("C4:GetProxyDevicesByName", function(harness, _, name)
    return namedDevices(harness.project, name, true)
  end, "1.6.0")
end

return Project

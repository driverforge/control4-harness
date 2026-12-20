local values = require("driverforge.harness.values")

local Network = {}
Network.__index = Network

local Endpoint = {}
Endpoint.__index = Endpoint

local addressTypes = {
  UUID = 1, IP = 2, ZIGBEE = 3, HOSTNAME = 4, SSL = 5, SSL_HOSTNAME = 6, UNIX = 7, ZWAVE = 8,
}

function Network.isBinding(bindingID, definition)
  return definition and (definition.kind == "NETWORK" or (bindingID >= 6000 and bindingID < 7000))
end

local function bindingOf(driver, id)
  local binding = driver.device.bindings[id]
  assert(Network.isBinding(id, binding), "unknown network binding " .. tostring(id))
  return binding
end

function Network.new()
  return setmetatable({ endpoints = {}, broadcasts = {} }, Network)
end

function Network:endpoint(driver, binding, port)
  assert(type(port) == "number" and port >= 0 and port <= 65535 and port % 1 == 0, "invalid network port")
  local byDriver = self.endpoints[driver.id] or {}
  self.endpoints[driver.id] = byDriver
  local byBinding = byDriver[binding] or {}
  byDriver[binding] = byBinding
  if not byBinding[port] then
    byBinding[port] = setmetatable({
      driver = driver, binding = binding, port = port, sent = {}, config = {}, received = "",
    }, Endpoint)
  end
  return byBinding[port]
end

function Network:reset(driver)
  for _, ports in pairs(self.endpoints[driver.id] or {}) do
    for _, endpoint in pairs(ports) do
      endpoint.online = false
      endpoint.requested = false
      endpoint.config = {}
      endpoint.configured = false
      endpoint.received = ""
    end
  end
end

function Network:remove(driver)
  self.endpoints[driver.id] = nil
end

function Endpoint:setOnline(online)
  assert(self.driver.state ~= "destroyed", "network endpoint's driver was removed")
  bindingOf(self.driver, self.binding)
  if (self.online or false) ~= online then
    if online and tostring(self.config.PROTECTED):lower() == "true" then
      self.driver:GetPrivateKeyPassword(self.binding, self.port)
    end
    self.online = online
    if not online then
      self.received = ""
    end
    -- DriverWorks #serial-and-network-interface-onconnectionstatuschanged
    self.driver:handler("OnConnectionStatusChanged", self.binding, self.port, online and "ONLINE" or "OFFLINE")
  end
end

function Endpoint:Connect() self:setOnline(true) end
function Endpoint:Disconnect() self:setOnline(false) end
function Endpoint:ConnectRequested() return not not self.requested end
function Endpoint:Options() return values.copy(self.config) end
function Endpoint:Received() return values.copy(self.sent) end

function Endpoint:SetAddress(address)
  local definition = bindingOf(self.driver, self.binding)
  if definition.address ~= address then
    definition.address = address
    definition.ip = nil
    -- DriverWorks #serial-and-network-interface-onnetworkbindingchanged
    self.driver:handler("OnNetworkBindingChanged", self.binding, address ~= nil and address ~= "")
  end
end

function Endpoint:deliver(data, source)
  local driver = self.driver
  -- DriverWorks #serial-and-network-interface-receivedfromnetwork
  if values.older(driver.harness.osVersion, { 4, 0, 0 }) then
    driver:handler("ReceivedFromNetwork", self.binding, self.port, data)
  else
    driver:handler("ReceivedFromNetwork", self.binding, self.port, data, source)
  end
end

function Endpoint:Send(data, source)
  assert(self.online, "connect the network endpoint before sending data")
  assert(type(data) == "string", "network data must be a string")
  local delimiter = self.config.DELIMITER
  if not delimiter or delimiter == "" then
    self:deliver(data, source)
    return
  end
  self.received = self.received .. data
  while self.online do
    local first, last = self.received:find(delimiter, 1, true)
    if not first then
      break
    end
    local message = self.received:sub(1, first - 1)
    self.received = self.received:sub(last + 1)
    self:deliver(message, source)
  end
end

local function bindingIDs(device)
  local ids = {}
  for id, binding in pairs(device.bindings) do
    if Network.isBinding(id, binding) then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  return ids
end

function Network:connections(device)
  local result = {}
  local endpointDriver = device.protocol or device.id
  for _, id in ipairs(bindingIDs(device)) do
    local binding = device.bindings[id]
    local ports = (self.endpoints[endpointDriver] or {})[id] or {}
    local selected
    for port, endpoint in pairs(ports) do
      if endpoint.online and (not selected or port < selected) then
        selected = port
      end
    end
    result[#result + 1] = {
      bindingid = id, deviceid = device.id, address = binding.address or "",
      name = device.name or "", type = binding.addressType or 0, port = selected,
      firmware = binding.firmware or "", gateway = binding.gateway or "",
      state = selected and 1 or 0,
    }
  end
  return result
end

function Network.register(mock)
  -- DriverWorks #serial-and-network-interface-createnetworkconnection
  mock("C4:CreateNetworkConnection", function(_, driver, id, address, addressType)
    local kind = type(addressType) == "string" and addressType:upper() or "IP"
    assert(type(id) == "number" and type(address) == "string", "invalid network binding definition")
    local binding = driver.device.bindings[id]
    assert(not binding or Network.isBinding(id, binding), "binding is not a network connection")
    driver.device.bindings[id] = binding or { kind = "NETWORK", classes = {} }
    binding = driver.device.bindings[id]
    binding.address, binding.addressType = address, addressTypes[kind] or 0
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-netportoptions
  mock("C4:NetPortOptions", function(harness, driver, id, port, ipType, options)
    bindingOf(driver, id)
    local endpoint = harness.network:endpoint(driver, id, port)
    endpoint.config = values.copy(options or {})
    endpoint.config.ipType = ipType
    endpoint.configured = true
  end, "2.8.0")

  -- DriverWorks #serial-and-network-interface-netconnect
  mock("C4:NetConnect", function(harness, driver, id, port, ipType, suppress)
    bindingOf(driver, id)
    local endpoint = harness.network:endpoint(driver, id, port)
    if not endpoint.configured then
      endpoint.config.ipType = ipType or "TCP"
      endpoint.config.SUPPRESS_CONNECTION_EVENTS = suppress ~= false
    end
    endpoint.requested = true
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-netdisconnect
  mock("C4:NetDisconnect", function(harness, driver, id, port)
    bindingOf(driver, id)
    harness.network:endpoint(driver, id, port).requested = false
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-sendtonetwork
  mock("C4:SendToNetwork", function(harness, driver, id, port, data)
    bindingOf(driver, id)
    assert(type(data) == "string", "network data must be a string")
    local endpoint = harness.network:endpoint(driver, id, port)
    if endpoint.online then
      endpoint.sent[#endpoint.sent + 1] = data
    end
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-getnetworkconnections
  mock("C4:GetNetworkConnections", function(harness, driver)
    return harness.network:connections(driver.device)
  end, "3.0.0")

  -- DriverWorks #serial-and-network-interface-getnetworkbindingsbydevice
  mock("C4:GetNetworkBindingsByDevice", function(harness, driver, deviceID)
    local device = harness.project:find(deviceID, driver.id)
    local result = {}
    if device then
      for _, id in ipairs(bindingIDs(device)) do
        local binding = device.bindings[id]
        result[#result + 1] = {
          deviceid = device.id, bindingid = id, type = binding.type or 1,
          autobind = not not binding.autoBind, class = (binding.classes or {})[1],
          flags = binding.flags or 0, rank = binding.rank or 0, binding_info = binding.info or "",
          isbound = not not binding.address and binding.address ~= "", name = binding.name or "",
          provider = not binding.consumer,
        }
      end
    end
    return result
  end, "3.0.0")

  -- DriverWorks #serial-and-network-interface-sendbroadcast
  mock("C4:SendBroadcast", function(harness, driver, data, port, sourcePort)
    local recorded = harness.network.broadcasts
    recorded[#recorded + 1] = {
      device = driver.id, data = data, port = port, kind = "broadcast",
      sourcePort = not values.older(harness.osVersion, { 4, 0, 0 }) and sourcePort or nil,
    }
  end, "2.10.0")

  -- DriverWorks #serial-and-network-interface-sendwol
  mock("C4:SendWOL", function(harness, driver, mac, port)
    local recorded = harness.network.broadcasts
    recorded[#recorded + 1] = { device = driver.id, mac = mac, port = port or 9, kind = "wol" }
  end, "2.10.0")

  -- DriverWorks #serial-and-network-interface-getmynetworkaddress
  mock("C4:GetMyNetworkAddress", function(_, driver)
    local id = bindingIDs(driver.device)[1]
    return id and driver.device.bindings[id].address
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-getcontrollernetworkaddress
  mock("C4:GetControllerNetworkAddress", function(harness)
    return harness.project.options.controllerAddress
  end, "1.6.0")

  -- DriverWorks #serial-and-network-interface-getdevicemac
  mock("C4:GetDeviceMAC", function(_, driver, id)
    local binding = driver.device.bindings[id]
    return binding and binding.mac
  end, "2.10.0")

  -- DriverWorks #serial-and-network-interface-getdiscoveryinfo
  mock("C4:GetDiscoveryInfo", function(_, driver, id)
    local binding = driver.device.bindings[id]
    return binding and values.copy(binding.discovery)
  end, "2.10.0")
end

return Network

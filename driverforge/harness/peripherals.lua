local values = require("driverforge.harness.values")
local xml = require("driverforge.harness.xml")

local Peripherals = {}
Peripherals.__index = Peripherals

local Serial = {}
Serial.__index = Serial

local Ping = {}
Ping.__index = Ping

local PingClient = {}
PingClient.__index = PingClient

function Peripherals.new(harness)
  local ping = setmetatable({ harness = harness, requests = {}, replies = {} }, Ping)
  return setmetatable({ serial = {}, infrared = {}, ping = ping }, Peripherals)
end

function Peripherals:serialEndpoint(driver, binding)
  local ports = self.serial[driver] or {}
  self.serial[driver] = ports
  ports[binding] = ports[binding] or setmetatable({ driver = driver, binding = binding, sent = {} }, Serial)
  return ports[binding]
end

-- DriverWorks #serial-and-network-interface-receivedfromserial
function Serial:Send(data)
  assert(self.driver.state ~= "destroyed", "serial binding's driver is unavailable")
  assert(type(data) == "string", "serial data must be a string")
  self.driver:handler("ReceivedFromSerial", self.binding, data)
end

function Serial:Received() return values.copy(self.sent) end

local function infrared(peripherals, driver, kind, binding, code, proxy)
  local log = peripherals.infrared
  log[#log + 1] = { device = driver.id, kind = kind, binding = binding, code = code, proxy = proxy,
    time = driver.harness:Now() }
end

function Ping:complete(request, success, message)
  local client = request.client
  if client.request ~= request then
    return
  end
  client.request = nil
  request.response = nil
  request.timeout:Cancel()
  if client.callback then
    -- DriverWorks #ping-interface-c4ping-callbacks
    client.driver:invoke("Ping:OnResult", client.callback, client, not not success, message)
  end
end

function Ping:queue(request, success, message, delay)
  assert(type(delay) == "number" and delay >= 0 and delay < math.huge, "invalid ping delay")
  request.response = self.harness.clock:schedule(request.client.driver, delay, function()
    self:complete(request, success, message)
  end)
  request.response.internal = true
end

function Ping:Respond(endpoint, success, message, delay)
  for _, request in ipairs(self.requests) do
    if request.client.request == request and request.endpoint == endpoint and not request.response then
      self:queue(request, success, message, delay or 0)
      return
    end
  end
  self.replies[#self.replies + 1] = { endpoint = endpoint, success = success, message = message, delay = delay or 0 }
end

function Ping:Requests()
  local result = {}
  for _, request in ipairs(self.requests) do
    result[#result + 1] = { endpoint = request.endpoint, rounds = request.rounds, device = request.client.driver.id }
  end
  return result
end

function Ping:pending()
  local result = {}
  for _, request in ipairs(self.requests) do
    if request.client.request == request then
      result[#result + 1] = { kind = "Ping", endpoint = request.endpoint, device = request.client.driver.id }
    end
  end
  return result
end

function Ping:reset(driver)
  for _, request in ipairs(self.requests) do
    if request.client.driver == driver and request.client.request == request then
      request.client.request = nil
      request.response = nil
    end
  end
end

-- DriverWorks #ping-interface-setonresult
function PingClient:SetOnResult(callback)
  assert(type(callback) == "function", "SetOnResult requires a callback")
  self.callback = callback
  return self
end

-- DriverWorks #ping-interface-c4ping
function PingClient:Ping(endpoint, rounds)
  if self.request or type(endpoint) ~= "string" or endpoint == "" or
    type(rounds) ~= "number" or rounds < 1 or rounds >= math.huge or rounds % 1 ~= 0 then
    return nil, "invalid or already pending ping"
  end
  local ping = self.ping
  local request = { client = self, endpoint = endpoint, rounds = rounds }
  self.request = request
  ping.requests[#ping.requests + 1] = request
  request.timeout = ping.harness.clock:schedule(self.driver, rounds * 5000, function()
    if request.response then request.response:Cancel() end
    ping:complete(request, false, "ping timed out")
  end)
  request.timeout.internal = true
  for i, reply in ipairs(ping.replies) do
    if reply.endpoint == endpoint then
      table.remove(ping.replies, i)
      ping:queue(request, reply.success, reply.message, reply.delay)
      break
    end
  end
  return self
end

function Peripherals.register(mock)
  -- DriverWorks #serial-and-network-interface-sendtoserial
  mock("C4:SendToSerial", function(harness, driver, binding, data)
    assert(type(data) == "string", "serial data must be a string")
    local endpoint = harness.peripherals:serialEndpoint(driver, tonumber(binding) or binding)
    endpoint.sent[#endpoint.sent + 1] = data
  end, "1.6.0")
  -- DriverWorks #serial-and-network-interface-getserialsettings
  mock("C4:GetSerialSettings", function(_, driver)
    local settings = xml.child(driver.device.node, "serialsettings")
    return settings and settings.outer or ""
  end, "1.6.0")
  -- DriverWorks #ir-interface-sendir
  mock("C4:SendIR", function(harness, driver, binding, code, proxy)
    infrared(harness.peripherals, driver, "send", binding, code, proxy)
  end, "1.6.0")
  -- DriverWorks #ir-interface-sendirstart
  mock("C4:SendIRStart", function(harness, driver, first, second, third)
    if third then
      infrared(harness.peripherals, driver, "start", second, third, first)
    else
      infrared(harness.peripherals, driver, "start", first, second)
    end
  end, "1.6.0")
  -- DriverWorks #ir-interface-sendirstop
  mock("C4:SendIRStop", function(harness, driver, first, second, third)
    if third then
      infrared(harness.peripherals, driver, "stop", second, third, first)
    else
      infrared(harness.peripherals, driver, "stop", first, second)
    end
  end, "1.6.0")
  -- DriverWorks #ping-interface-createpingclient
  mock("C4:CreatePingClient", function(harness, driver)
    return setmetatable({ ping = harness.peripherals.ping, driver = driver }, PingClient)
  end, "3.3.1")
end

return Peripherals

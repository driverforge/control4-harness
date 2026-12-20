local values = require("driverforge.harness.values")

local MQTT = {}
MQTT.__index = MQTT

local Client = {}
Client.__index = Client

local Broker = {}
Broker.__index = Broker

local errors = { [0] = "Success", [3] = "Invalid arguments", [4] = "Not connected" }
local reasons = { [0] = "Success", [1] = "Unacceptable protocol version", [2] = "Identifier rejected",
  [3] = "Server unavailable", [4] = "Bad username or password", [5] = "Not authorized",
  [128] = "Unspecified error", [135] = "Not authorized" }

function MQTT.new(harness)
  return setmetatable({ harness = harness, clients = {}, nextClient = 0 }, MQTT)
end

function MQTT:broker(id)
  local client = self.clients[id]
  if not id then
    local _, first = next(self.clients)
    if first and not next(self.clients, first.id) then client = first end
  end
  return setmetatable({ client = assert(client, "specify the MQTT client ID") }, Broker)
end

function MQTT:pending()
  local pending = {}
  for _, client in pairs(self.clients) do
    if client.state == "connecting" then
      pending[#pending + 1] = { kind = "MQTTConnect", client = client.id, host = client.connection.host }
    end
  end
  table.sort(pending, function(a, b) return a.client < b.client end)
  return pending
end

function MQTT:reset(driver)
  for id, client in pairs(self.clients) do
    if client.driver == driver then
      client.state = "closed"
      self.clients[id] = nil
    end
  end
end

local function operation(client, name, ...)
  client.driver:recordCall("MQTT:" .. name, ...)
end

local function emit(client, name, ...)
  local fn = client.callbacks[name]
  if fn then return client.driver:invoke("MQTT:" .. name, fn, client, ...) end
end

local function queue(client, name, ...)
  local args = values.copy(values.pack(...))
  local scheduled = client.mqtt.harness.clock:schedule(client.driver, 0, function()
    if client.state ~= "closed" then emit(client, name, unpack(args, 1, args.n)) end
  end)
  scheduled.internal = true
end

-- DriverWorks #mqtt-interface-callback-handlers and individual handler sections.
for _, kind in ipairs({ "Connect", "Disconnect", "Publish", "Subscribe", "Unsubscribe", "Message", "Log" }) do
  local name = "On" .. kind
  Client[name] = function(self, fn)
    assert(type(fn) == "function", "expected a MQTT callback")
    self.callbacks[name] = fn
    return self
  end
end

-- DriverWorks MQTT option sections. The option arguments are retained for
-- inspection; the mock does not open a connection or inspect TLS files.
for _, name in ipairs({
  "SetUsernameAndPassword", "SetMaxInflightMessages", "SetMessageRetries",
  "SetWill", "SetTlsPsk", "SetTlsCertificates", "SetTlsInsecure",
}) do
  Client[name] = function(self, ...)
    operation(self, name, ...)
    self.options[name] = values.copy(values.pack(...))
    return 0
  end
end

-- DriverWorks #mqtt-interface-clearwill
function Client:ClearWill()
  operation(self, "ClearWill")
  self.options.SetWill = nil
  return 0
end

-- DriverWorks #mqtt-interface-forcemqttversion
function Client:ForceMqttVersion(version)
  operation(self, "ForceMqttVersion", version)
  if self.connection or (version ~= 3 and version ~= 311 and version ~= 5) then
    return 3, errors[3]
  end
  self.options.version = version
  return 0
end

-- DriverWorks #mqtt-interface-connect
function Client:Connect(host, port, keepalive, properties)
  operation(self, "Connect", host, port, keepalive, properties)
  if self.state ~= "idle" or type(host) ~= "string" or host == "" then return 3, errors[3] end
  self.connection = { host = host, port = port or 1883, keepalive = keepalive, properties = values.copy(properties) }
  self.state = "connecting"
  return 0
end

-- DriverWorks #mqtt-interface-reconnect
function Client:Reconnect()
  operation(self, "Reconnect")
  if self.state ~= "idle" or not self.connection then return 3, errors[3] end
  self.state = "connecting"
  return 0
end

-- DriverWorks #mqtt-interface-disconnect
function Client:Disconnect(properties)
  operation(self, "Disconnect", properties)
  if self.state == "idle" then return 4, errors[4] end
  self.state = "idle"
  queue(self, "OnDisconnect", 0, nil, properties)
  return 0
end

local function nextMessage(client)
  client.messageID = client.messageID % 65535 + 1
  return client.messageID
end

-- DriverWorks #mqtt-interface-publish
function Client:Publish(topic, payload, qos, retain, properties)
  operation(self, "Publish", topic, payload, qos, retain, properties)
  if self.state ~= "connected" then return 4, nil, errors[4] end
  local id = nextMessage(self)
  self.publishes[#self.publishes + 1] = { id = id, topic = topic, payload = payload, qos = qos or 0,
    retain = not not retain, properties = values.copy(properties) }
  queue(self, "OnPublish", id, 0)
  return 0, id
end

-- DriverWorks #mqtt-interface-subscribe
function Client:Subscribe(topic, qos, properties)
  operation(self, "Subscribe", topic, qos, properties)
  if self.state ~= "connected" then return 4, nil, errors[4] end
  local id = nextMessage(self)
  self.subscriptions[topic] = qos or 0
  queue(self, "OnSubscribe", id, { qos or 0 }, properties)
  return 0, id
end

-- DriverWorks #mqtt-interface-unsubscribe
function Client:Unsubscribe(topic, properties)
  operation(self, "Unsubscribe", topic, properties)
  if self.state ~= "connected" then return 4, nil, errors[4] end
  local id = nextMessage(self)
  self.subscriptions[topic] = nil
  queue(self, "OnUnsubscribe", id, properties)
  return 0, id
end

-- DriverWorks #mqtt-interface-errorcodetostring and #mqtt-interface-reasoncodetostring
function Client:ErrorCodeToString(code) return errors[code] or "Unknown error" end
function Client:ReasonCodeToString(code) return reasons[code] or "Unknown reason code" end

function Broker:Connect(reason, flags, message, properties)
  local client = self.client
  assert(client.state == "connecting", "the MQTT driver has not requested a connection")
  reason = reason or 0
  client.state = reason == 0 and "connected" or "idle"
  if reason == 0 and client.clean then client.subscriptions = {} end
  queue(client, "OnConnect", reason, flags or 0, message or reasons[reason], properties)
end

function Broker:Drop(reason, message, properties)
  local client = self.client
  assert(client.state == "connected" or client.state == "connecting", "MQTT client is idle")
  client.state = "idle"
  queue(client, "OnDisconnect", reason or 0, message, properties)
end

local function topicMatches(filter, topic)
  local expression = "^" .. filter:gsub("([%(%)%.%%%-%?%[%]%^%$%*])", "%%%1"):gsub("%+", "[^/]*")
  if expression:sub(-2) == "/#" and topic:match(expression:sub(1, -3) .. "$") then return true end
  return topic:match(expression:gsub("#$", ".*") .. "$") ~= nil
end

function Broker:Send(topic, payload, qos, retain, properties)
  local client = self.client
  assert(client.state == "connected", "connect the MQTT client before sending data")
  for filter in pairs(client.subscriptions) do
    if topicMatches(filter, topic) then
      queue(client, "OnMessage", nextMessage(client), topic, payload, qos or 0, not not retain, properties)
      return true
    end
  end
  return false
end

function Broker:Log(level, message) queue(self.client, "OnLog", level, message) end
function Broker:Received() return values.copy(self.client.publishes) end
function Broker:Subscriptions() return values.copy(self.client.subscriptions) end
function Broker:Connection() return values.copy(self.client.connection) end
function Broker:Options() return values.copy(self.client.options) end

function MQTT.register(mock)
  -- DriverWorks #mqtt-interface-create-an-mqtt-object. Firmware exposes MQTT from 3.3.1.
  mock("C4:MQTT", function(harness, driver, id, clean)
    local mqtt = harness.mqtt
    mqtt.nextClient = mqtt.nextClient + 1
    id = id or ("harness-client-" .. tostring(mqtt.nextClient))
    assert(not mqtt.clients[id], "duplicate MQTT client ID")
    local client = setmetatable({
      id = id, clean = clean ~= false, state = "idle", messageID = 0,
      mqtt = mqtt, driver = driver, callbacks = {}, options = {}, publishes = {}, subscriptions = {},
    }, Client)
    mqtt.clients[id] = client
    return client
  end, "3.3.1")
end

return MQTT

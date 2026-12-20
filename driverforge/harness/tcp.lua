local values = require("driverforge.harness.values")

local TCP = {}
TCP.__index = TCP

local Client = {}
Client.__index = Client

local Server = {}
Server.__index = Server

local ClientPeer = {}
ClientPeer.__index = ClientPeer

local ServerPeer = {}
ServerPeer.__index = ServerPeer

local LegacyPeer = {}
LegacyPeer.__index = LegacyPeer

function TCP.new(harness)
  return setmetatable({
    harness = harness, clients = {}, listeners = {}, legacy = {}, handles = {}, nextHandle = 100000, nextPort = 40000,
  }, TCP)
end

local function callback(object, label, ...)
  local handler = object.callbacks[label]
  if handler then
    return object.driver:invoke(label, handler, object, ...)
  end
end

local function register(object, label, handler)
  assert(type(handler) == "function", "expected a socket callback")
  object.callbacks[label] = handler
  return object
end

local function option(object, name, ...)
  object.options[name] = values.copy(values.pack(...))
  return object
end

local function after(object, action)
  object.manager.harness.clock:schedule(object.driver, 0, action)
end

function TCP:client(driver)
  local object = setmetatable({
    manager = self, driver = driver, state = "idle", callbacks = {}, options = {},
    buffer = "", writes = {},
  }, Client)
  self.clients[#self.clients + 1] = object
  return object
end

function TCP:server(driver)
  local object = setmetatable({
    manager = self, driver = driver, state = "idle", callbacks = {}, options = {},
  }, Server)
  self.listeners[#self.listeners + 1] = object
  return object
end

function TCP:pending()
  local pending = {}
  for _, client in ipairs(self.clients) do
    if client.state == "resolving" or client.reader then
      pending[#pending + 1] = { kind = client.reader and "TCPRead" or "TCPConnect",
        device = client.driver.id, host = client.host, port = client.service }
    end
  end
  for _, server in ipairs(self.listeners) do
    if server.state == "resolving" then
      pending[#pending + 1] = { kind = "TCPListen", device = server.driver.id, host = server.host, port = server.service }
    end
  end
  return pending
end

function TCP:clientPeer(host, service, device)
  local result
  for _, object in ipairs(self.clients) do
    if object.host == host and tostring(object.service) == tostring(service) and (not device or object.driver.id == device) then
      result = object
    end
  end
  return setmetatable({ client = assert(result, "no client requested this host and port") }, ClientPeer)
end

function TCP:serverPeer(port, device)
  local result
  local function matchServer(listener)
    if (listener.port == port or listener.requested == port or tonumber(listener.service) == port) and
      (not device or listener.driver.id == device) then
      assert(not result, "multiple servers match this port; specify a device ID")
      result = listener
    end
  end
  for _, listener in ipairs(self.listeners) do
    if listener.state ~= "idle" then matchServer(listener) end
  end
  for _, listeners in pairs(self.legacy) do
    for _, listener in pairs(listeners) do matchServer(listener) end
  end
  return setmetatable({ server = assert(result, "no server requested this port") }, ServerPeer)
end

local function start(object, host, service)
  if object.state ~= "idle" or type(host) ~= "string" or (type(service) ~= "number" and type(service) ~= "string") then
    return
  end
  object.host, object.service = host, service
  object.state, object.selected = "resolving", nil
  object.request = (object.request or 0) + 1
  return object
end

local function resolve(object, endpoints)
  assert(object.state == "resolving", "socket has no pending resolution")
  endpoints = values.copy(endpoints)
  local generation = object.request
  local selected, chosen = false, false
  local function selectEndpoint(index)
    if generation ~= object.request or object.state ~= "resolving" then
      return
    end
    chosen = true
    selected = endpoints[index or 1]
    object.selected = selected and values.copy(selected)
    if not selected then
      object.state = "idle"
      callback(object, "OnError", 22, "invalid endpoint")
    end
  end
  local choice = callback(object, "OnResolve", values.copy(endpoints), selectEndpoint)
  if not chosen then
    selectEndpoint(choice)
  end
  return selected
end

-- DriverWorks TCP client and server interface work without real sockets.
-- DriverWorks #tcpclient-interface-connect
function Client:Connect(host, service) return start(self, host, service) end
-- DriverWorks #tcpclient-interface-option
function Client:Option(name, ...) return option(self, name, ...) end
-- DriverWorks #tcpclient-interface-onresolve
function Client:OnResolve(fn) return register(self, "OnResolve", fn) end
-- DriverWorks #tcpclient-interface-onconnect
function Client:OnConnect(fn) return register(self, "OnConnect", fn) end
-- DriverWorks #tcpclient-interface-ondisconnect
function Client:OnDisconnect(fn) return register(self, "OnDisconnect", fn) end
-- DriverWorks #tcpclient-interface-onerror
function Client:OnError(fn) return register(self, "OnError", fn) end
-- DriverWorks #tcpclient-interface-onread
function Client:OnRead(fn) return register(self, "OnRead", fn) end
-- DriverWorks #tcpclient-interface-createtcpclient documents the OnWrite callback.
function Client:OnWrite(fn) return register(self, "OnWrite", fn) end
-- DriverWorks #tcpclient-interface-getlocaladdress
function Client:GetLocalAddress() return values.copy(self.localAddress) end
-- DriverWorks #tcpclient-interface-getremoteaddress
function Client:GetRemoteAddress() return values.copy(self.remote) end

-- DriverWorks #tcpclient-interface-createtcpclient, Write example
function Client:Write(data)
  if self.state ~= "connected" or type(data) ~= "string" then
    return
  end
  self.writes[#self.writes + 1] = data
  if self.callbacks.OnWrite then
    local request = self.request
    after(self, function()
      if self.state == "connected" and request == self.request then
        callback(self, "OnWrite", #data)
      end
    end)
  end
  return self
end

local function stop(client)
  client.state, client.buffer, client.reader = "idle", "", nil
  client.remote, client.localAddress = nil, nil
end

-- DriverWorks #tcpclient-interface-close
function Client:Close()
  local state = self.state
  stop(self)
  if state == "resolving" then
    after(self, function() callback(self, "OnError", 125, "connection cancelled") end)
  end
end

function Client:flush()
  if self.reading then
    return
  end
  self.reading = true
  local ok, failure = pcall(function()
    while self.state == "connected" and self.reader and #self.buffer > 0 do
      local reader = self.reader
      local ready, count, alternate = reader(self.buffer)
      count = count or (ready and #self.buffer or 0)
      assert(type(count) == "number" and count % 1 == 0 and count >= 0 and count <= #self.buffer,
        "invalid TCP read buffer length")
      assert(not ready or count > 0, "a successful TCP read must consume data")
      local consumed = self.buffer:sub(1, count)
      self.buffer = self.buffer:sub(count + 1)
      if not ready then
        break
      end
      self.reader = nil
      if alternate ~= nil then
        consumed = alternate
      end
      callback(self, "OnRead", consumed)
    end
  end)
  self.reading = nil
  if not ok then
    error(failure, 0)
  end
end

local function read(client, reader)
  if client.state ~= "connected" or client.reader then
    return
  end
  client.reader = reader
  if not client.reading and #client.buffer > 0 then
    after(client, function() client:flush() end)
  end
  return client
end

local function validSize(size, upper)
  return type(size) == "number" and size > 0 and size <= upper and size % 1 == 0
end

-- DriverWorks #tcpclient-interface-readupto
function Client:ReadUpTo(limit)
  if validSize(limit, 4096 * 1024) then
    return read(self, function(data) return true, math.min(#data, limit) end)
  end
end

-- DriverWorks #tcpclient-interface-readatleast
function Client:ReadAtLeast(limit)
  if validSize(limit, 1024 * 1024) then
    return read(self, function(data) return #data >= limit end)
  end
end

-- DriverWorks #tcpclient-interface-readuntil
function Client:ReadUntil(match)
  if type(match) == "function" then
    return read(self, function(data) return self.driver:invoke("ReadUntil", match, data) end)
  end
  if type(match) == "string" and match ~= "" then
    return read(self, function(data)
      local _, last = data:find(match, 1, true)
      return last ~= nil, last
    end)
  end
end

local function readAny(client, bytes, invert)
  if type(bytes) == "string" and bytes ~= "" then
    return read(client, function(data)
      for i = 1, #data do
        local found = bytes:find(data:sub(i, i), 1, true) ~= nil
        if found ~= invert then
          return true, i
        end
      end
      return false
    end)
  end
end

-- DriverWorks #tcpclient-interface-readuntiloneof
function Client:ReadUntilOneOf(bytes) return readAny(self, bytes, false) end
-- DriverWorks #tcpclient-interface-readuntilonenotof
function Client:ReadUntilOneNotOf(bytes) return readAny(self, bytes, true) end

function ClientPeer:Resolve(endpoints) return resolve(self.client, endpoints) end

function ClientPeer:Connect(remote, localAddress)
  local client = self.client
  assert(client.state == "resolving", "client has not requested a connection")
  client.remote = values.copy(remote or client.selected or { ip = client.host, port = tonumber(client.service) })
  client.localAddress = values.copy(localAddress or { ip = "127.0.0.1", port = client.manager:port(0) })
  client.state = "connected"
  callback(client, "OnConnect")
end

function ClientPeer:Refuse(code, message)
  local client = self.client
  assert(client.state == "resolving", "client has not requested a connection")
  stop(client)
  callback(client, "OnError", code or 111, message or "connection refused")
end

function ClientPeer:Send(data)
  local client = self.client
  assert(client.state == "connected", "connect the TCP peer before sending data")
  assert(type(data) == "string", "TCP data must be a string")
  client.buffer = client.buffer .. data
  client:flush()
end

function ClientPeer:Drop(code, message)
  local client = self.client
  if client.state == "connected" then
    stop(client)
    callback(client, "OnDisconnect", code or 0, message)
  end
end

function ClientPeer:Received() return values.copy(self.client.writes) end
function ClientPeer:Options() return values.copy(self.client.options) end

function TCP:port(requested)
  if requested == 0 then
    self.nextPort = self.nextPort + 1
    return self.nextPort
  end
  return requested
end

-- DriverWorks #tcpserver-interface-listen
function Server:Listen(host, port, backlog)
  if start(self, host, port) then
    self.backlog = backlog
    return self
  end
end

-- DriverWorks #tcpserver-interface-close
function Server:Close()
  local state = self.state
  self.state, self.port, self.address = "idle", nil, nil
  if state == "resolving" then
    after(self, function() callback(self, "OnError", 125, "listen cancelled") end)
  end
  return self
end

-- DriverWorks #tcpserver-interface-option
function Server:Option(name, ...) return option(self, name, ...) end
-- DriverWorks #tcpserver-interface-onresolve
function Server:OnResolve(fn) return register(self, "OnResolve", fn) end
-- DriverWorks #tcpserver-interface-onlisten
function Server:OnListen(fn) return register(self, "OnListen", fn) end
-- DriverWorks #tcpserver-interface-onaccept
function Server:OnAccept(fn) return register(self, "OnAccept", fn) end
-- DriverWorks #tcpserver-interface-onerror
function Server:OnError(fn) return register(self, "OnError", fn) end
-- DriverWorks #tcpserver-interface-getlocaladdress
function Server:GetLocalAddress() return values.copy(self.address) end

function ServerPeer:Resolve(endpoints) return resolve(self.server, endpoints) end

function ServerPeer:Listen(address)
  local server = self.server
  assert(server.state == "resolving", "server has not requested a listener")
  server.address = values.copy(address or server.selected or { ip = server.host, port = tonumber(server.service) })
  server.address.port = server.manager:port(server.address.port)
  server.port, server.state = server.address.port, "listening"
  callback(server, "OnListen", values.copy(server.address))
end

function ServerPeer:Refuse(code, message)
  local server = self.server
  assert(server.state == "resolving", "server has not requested a listener")
  server.state = "idle"
  callback(server, "OnError", code or 98, message or "address already in use")
end

local function legacyCallback(server, name, ...)
  local args = values.pack(...)
  if not values.older(server.manager.harness.osVersion, { 3, 3, 1 }) then
    args.n = args.n + 1
    args[args.n] = server.identifier
  end
  return server.driver:handler(name, unpack(args, 1, args.n))
end

function ServerPeer:Accept(address, port)
  local server = self.server
  assert(server.state == "listening", "start the TCP listener before accepting a client")
  if server.old then
    assert(not server.udp, "UDP listeners receive datagrams")
    local manager = server.manager
    manager.nextHandle = manager.nextHandle + 1
    local peer = setmetatable({
      server = server, handle = manager.nextHandle, address = address, port = port, buffer = "", writes = {},
    }, LegacyPeer)
    manager.handles[peer.handle] = peer
    -- DriverWorks #server-socket-interface-onserverconnectionstatuschanged
    legacyCallback(server, "OnServerConnectionStatusChanged", peer.handle, server.port, "ONLINE", address)
    return peer
  end
  local client = server.manager:client(server.driver)
  client.state, client.remote = "connected", { ip = address, port = port }
  client.localAddress = values.copy(server.address)
  callback(server, "OnAccept", client)
  return setmetatable({ client = client }, ClientPeer)
end

function ServerPeer:Datagram(data, address, port)
  local server = self.server
  assert(server.old and server.udp and server.state == "listening", "expected an open UDP listener")
  legacyCallback(server, "OnServerDataIn", server.port, data, address, port)
end

function ServerPeer:Received()
  return values.copy(self.server.datagrams or {})
end

function LegacyPeer:Send(data)
  local server = self.server
  assert(server.manager.handles[self.handle], "server client is closed")
  -- DriverWorks #server-socket-interface-onserverdatain
  if not server.delimiter or server.delimiter == "" then
    legacyCallback(server, "OnServerDataIn", self.handle, data, self.address, self.port)
    return
  end
  self.buffer = self.buffer .. data
  while server.manager.handles[self.handle] do
    local _, last = self.buffer:find(server.delimiter, 1, true)
    if not last then break end
    local part = self.buffer:sub(1, last)
    self.buffer = self.buffer:sub(last + 1)
    legacyCallback(server, "OnServerDataIn", self.handle, part, self.address, self.port)
  end
end

function LegacyPeer:Drop()
  local server = self.server
  if server.manager.handles[self.handle] then
    server.manager.handles[self.handle] = nil
    legacyCallback(server, "OnServerConnectionStatusChanged", self.handle, server.port, "OFFLINE", self.address)
  end
end

function LegacyPeer:Received() return values.copy(self.writes) end

function TCP:reset(driver)
  for i = #self.clients, 1, -1 do
    if self.clients[i].driver == driver then
      stop(self.clients[i])
      table.remove(self.clients, i)
    end
  end
  for i = #self.listeners, 1, -1 do
    if self.listeners[i].driver == driver then
      self.listeners[i].state = "idle"
      table.remove(self.listeners, i)
    end
  end
  for _, listener in pairs(self.legacy[driver] or {}) do
    listener.state = "idle"
  end
  self.legacy[driver] = nil
  for handle, peer in pairs(self.handles) do
    if peer.server.driver == driver then self.handles[handle] = nil end
  end
end

function TCP:portInUse(port)
  if (self.harness.options.occupiedPorts or {})[port] then return true end
  for _, listener in ipairs(self.listeners) do
    if listener.port == port and listener.state == "listening" then return true end
  end
  for _, listeners in pairs(self.legacy) do
    if listeners[port] then return true end
  end
  return false
end

local function createLegacyServer(harness, driver, requested, delimiter, udp, identifier)
  local tcp = harness.tcp
  local port = tcp:port(requested)
  if type(port) ~= "number" or port < 1 or port > 65535 then
    return false, "invalid port"
  end
  if tcp:portInUse(port) then
    return false, "port already open"
  end
  local listeners = tcp.legacy[driver] or {}
  tcp.legacy[driver] = listeners
  local server = {
    manager = tcp, driver = driver, old = true, port = port, requested = requested,
    state = "listening", delimiter = delimiter, udp = udp, identifier = identifier, datagrams = {},
  }
  listeners[port] = server
  after(server, function()
    if server.state == "listening" then legacyCallback(server, "OnServerStatusChanged", port, "ONLINE") end
  end)
  return true
end

function TCP.register(mock)
  -- DriverWorks #tcpclient-interface-createtcpclient
  mock("C4:CreateTCPClient", function(harness, driver) return harness.tcp:client(driver) end, "1.6.0")
  -- DriverWorks #tcpserver-interface-createtcpserver
  mock("C4:CreateTCPServer", function(harness, driver) return harness.tcp:server(driver) end, "1.6.0")
  -- DriverWorks #server-socket-interface-createserver
  mock("C4:CreateServer", createLegacyServer, "2.10.0")
  -- DriverWorks #helper-interface-portinuse
  mock("C4:PortInUse", function(harness, _, port)
    return harness.tcp:portInUse(port)
  end, "3.3.1")
  -- DriverWorks #server-socket-interface-createtlsserver
  mock("C4:CreateTLSServer", function(harness, driver, port, delimiter, _, _, _, certificate, _, _, _, identifier)
    if type(certificate) ~= "string" or certificate == "" then
      return false, "a server certificate is required"
    end
    return createLegacyServer(harness, driver, port, delimiter, false, identifier)
  end, "3.3.0")
  -- DriverWorks #server-socket-interface-destroyserver
  mock("C4:DestroyServer", function(harness, driver, port)
    local tcp = harness.tcp
    local listeners = tcp.legacy[driver] or {}
    local server = listeners[port]
    if server then
      listeners[port], server.state = nil, "idle"
      local peers = {}
      for _, peer in pairs(tcp.handles) do
        if peer.server == server then peers[#peers + 1] = peer end
      end
      table.sort(peers, function(a, b) return a.handle < b.handle end)
      for _, peer in ipairs(peers) do peer:Drop() end
      after(server, function() legacyCallback(server, "OnServerStatusChanged", port, "OFFLINE") end)
    end
  end, "2.10.0")
  -- DriverWorks #server-socket-interface-serversend
  mock("C4:ServerSend", function(harness, driver, handle, data, address)
    local tcp = harness.tcp
    local peer = tcp.handles[handle]
    if peer and peer.server.driver == driver then
      peer.writes[#peer.writes + 1] = data
    else
      local server = (tcp.legacy[driver] or {})[handle]
      if server and server.udp then
        server.datagrams[#server.datagrams + 1] = { data = data, address = address, port = handle }
      end
    end
  end, "2.10.0")
  -- DriverWorks #server-socket-interface-servercloseclient
  mock("C4:ServerCloseClient", function(harness, driver, handle)
    local peer = harness.tcp.handles[handle]
    if peer and peer.server.driver == driver then peer:Drop() end
  end, "2.10.0")
end

return TCP

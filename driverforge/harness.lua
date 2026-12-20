local Clock = require("driverforge.harness.clock")
local Bindings = require("driverforge.harness.bindings")
local Files = require("driverforge.harness.files")
local HTTP = require("driverforge.harness.http")
local MQTT = require("driverforge.harness.mqtt")
local Interaction = require("driverforge.harness.interaction")
local Network = require("driverforge.harness.network")
local Peripherals = require("driverforge.harness.peripherals")
local Scheduler = require("driverforge.harness.scheduler")
local TCP = require("driverforge.harness.tcp")
local Project = require("driverforge.harness.project")
local datetime = require("driverforge.harness.datetime")
local crypto = require("driverforge.harness.crypto")
local color = require("driverforge.harness.color")
local certificates = require("driverforge.harness.certificates")
local defaults = require("driverforge.harness.mocks")
local encoding = require("driverforge.harness.encoding")
local media = require("driverforge.harness.media")
local values = require("driverforge.harness.values")
local xml = require("driverforge.harness.xml")
local programming = require("driverforge.harness.programming")
local apiVersions = require("driverforge.harness.api_versions").versions

local Harness = {}
Harness.__index = Harness

-- mockingDocs explains spec/harness_ext.lua, for calls Harness has no
-- built-in mock for.
local mockingDocs = "https://docs.driverforge.com/cli/harness#mocking-a-call"

-- distance is the edit distance between two names, ignoring case.
local function distance(a, b)
  a, b = a:lower(), b:lower()
  local previous = {}
  for j = 0, #b do previous[j] = j end
  for i = 1, #a do
    local current = { [0] = i }
    for j = 1, #b do
      local cost = a:sub(i, i) == b:sub(j, j) and 0 or 1
      current[j] = math.min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
    end
    previous = current
  end
  return previous[#b]
end

-- closestMethod is the documented or mocked method nearest to name, when
-- one is close enough to be a likely typo.
local function closestMethod(harness, name)
  local best, bestDistance = nil, math.max(1, math.floor(#name / 3))
  local function consider(candidate)
    local d = distance(name, candidate)
    if d <= bestDistance and (d < bestDistance or not best or candidate < best) then
      best, bestDistance = candidate, d
    end
  end
  for candidate in pairs(apiVersions) do consider(candidate:sub(4)) end
  for candidate in pairs(harness.mocks) do consider(candidate) end
  return best
end

-- noBuiltInMock says why a call Harness has no mock for failed, and what to
-- do: a documented method only needs mocking; anything else may be a typo
-- or a method that exists without documentation.
local function noBuiltInMock(harness, method)
  local name = "C4:" .. method
  if apiVersions[name] then
    return name .. " is in the DriverWorks reference, but Harness doesn't have a built-in mock for it yet. " ..
      "Mock it in spec/harness_ext.lua with Harness.Mock: " .. mockingDocs
  end
  local message = "Harness can't find " .. name .. ": it isn't in the DriverWorks reference, and Harness " ..
    "has no built-in mock for it. Either the name is wrong, or the method exists on controllers without being documented. "
  local closest = closestMethod(harness, method)
  if closest then
    message = message .. "Did you mean C4:" .. closest .. "? "
  else
    message = message .. "Check the name. "
  end
  return message .. "If it does exist on a real controller, mock it in spec/harness_ext.lua with " ..
    "Harness.Mock: " .. mockingDocs
end

local Driver = {}
Driver.__index = Driver

local Proxy = {}
Proxy.__index = Proxy

local function randomStep(state)
  return (state * 48271) % 2147483647
end

local function seedState(seed)
  assert(type(seed) == "number" and math.abs(seed) < math.huge and seed % 1 == 0, "seed must be an integer")
  return seed % 2147483646 + 1
end

-- projectOS is the oldest Control4 OS the driver runs on: driver.xml's
-- top-level <minimum_os_version>.
local function projectOS(path)
  local contents = values.read(path)
  if not contents then
    return
  end
  local node, message = xml.parse(contents)
  assert(node, path .. ": " .. (message or "missing root"))
  local minimum = xml.text(node, "minimum_os_version")
  if minimum and minimum:match("%S") then
    minimum = minimum:match("^%s*(.-)%s*$")
    values.version(minimum)
    return minimum
  end
end

function Harness:Mock(name, mock, since)
  local method = name:match("^C4:([%a_][%w_]*)$")
  assert(method and type(mock) == "function", "expected Harness.Mock('C4:Method', function)")
  -- Without an explicit version, a call is missing on an OS older than the one
  -- the DriverWorks reference gives for it (the CLI's API version table).
  since = since or apiVersions[name]
  self.mocks[method] = { run = mock, version = since and values.version(since) }
end

function Harness.new(options)
  options = values.copy(options or {})
  options.osVersion = options.osVersion or projectOS(options.driverXml or "src/driver.xml") or "4.3.2"
  local project = Project.new(options.project)
  local self = setmetatable({
    options = options,
    osVersion = values.version(options.osVersion),
    clock = Clock.new(options.startTime or 946684800),
    records = {},
    nextID = 0,
    registry = {},
    proxies = {},
    mocks = {},
    project = project,
    bindings = Bindings.new(project),
    files = Files.new(),
    network = Network.new(),
    media = { libraries = {}, nextID = 0 },
    randomState = seedState(options.seed or 1),
  }, Harness)
  self.http = HTTP.new(self)
  self.mqtt = MQTT.new(self)
  self.interaction = Interaction.new(self)
  self.peripherals = Peripherals.new(self)
  self.tcp = TCP.new(self)
  self.scheduler = Scheduler.new()
  local function register(name, mock, since)
    self:Mock(name, mock, since)
  end
  defaults(register)
  Project.register(register)
  Bindings.register(register)
  Files.register(register)
  Network.register(register)
  programming.register(register)
  HTTP.register(register)
  MQTT.register(register)
  Interaction.register(register)
  TCP.register(register)
  crypto.register(register)
  color.register(register)
  Peripherals.register(register)
  certificates.register(register)
  media.register(register)

  local extensionPath = options.extension or "spec/harness_ext.lua"
  if options.extension ~= false and (options.extension or values.read(extensionPath)) then
    local extension = assert(loadfile(extensionPath))()
    assert(type(extension) == "function", "expected an extension function in " .. extensionPath)
    extension({ Mock = register })
  end
  return self
end

function Harness:random()
  self.randomState = randomStep(self.randomState)
  return (self.randomState - 1) / 2147483646
end

function Driver:recordCall(name, ...)
  self.calls[#self.calls + 1] = { name = name, arguments = values.copy(values.pack(...)), time = self.harness:Now() }
end

local function newC4(driver)
  local harness = driver.harness
  local object = newproxy(true)
  local metatable = getmetatable(object)
  local wrappers = {}
  metatable.__metatable = false
  metatable.__index = function(_, method)
    local mock = harness.mocks[method]
    if harness.options.methods and not harness.options.methods[method] then
      return nil
    end
    if mock and mock.version and values.older(harness.osVersion, mock.version) then
      return nil
    end
    local wrapper = wrappers[method]
    if not wrapper or wrapper.mock ~= mock then
      wrapper = { mock = mock }
      wrapper.call = function(receiver, ...)
        local name = "C4:" .. tostring(method)
        assert(receiver == object, "use method syntax for " .. name)
        driver:recordCall(name, ...)
        if not mock then
          error(noBuiltInMock(harness, method), 2)
        end
        return mock.run(harness, driver, ...)
      end
      wrappers[method] = wrapper
    end
    return wrapper.call
  end
  metatable.__newindex = function()
    error("C4 is read-only", 2)
  end
  return object
end

local baseGlobals = {
  "_VERSION", "assert", "error", "ipairs", "next", "pairs", "pcall",
  "rawequal", "rawget", "rawset", "select", "setmetatable", "tonumber", "tostring",
  "type", "unpack", "xpcall",
}

-- systemEvents is Director's C4SystemEvents: the IDs the DriverWorks API
-- reference documents, and a stable ID above them for any other name, so a
-- driver registering an undocumented event still loads.
-- https://snap-one.github.io/docs-driverworks-api/#event-interface-registersystemevent
local function systemEvents()
  local events = {
    OnPIP = 6,
    OnNetworkBindingAdded = 17, OnNetworkBindingRemoved = 18,
    OnNetworkBindingRegistered = 19, OnNetworkBindingUnregistered = 20,
    OnDeviceOnline = 48, OnDeviceOffline = 49,
    OnZipcodeChanged = 52, OnLatitudeChanged = 53, OnLongitudeChanged = 54,
    OnLocaleChanged = 58, OnSDDPDeviceStatus = 78, OnDirectorIPAddressChanged = 90,
  }
  local nextID = 1000
  return setmetatable(events, {
    __index = function(t, name)
      if type(name) ~= "string" then
        return nil
      end
      nextID = nextID + 1
      rawset(t, name, nextID)
      return nextID
    end,
  })
end

-- squishyModules reads the Module lines of the squishy file beside the
-- driver: the names the build bundles and the files they come from.
local function squishyModules(dir)
  local modules = {}
  local text = values.read(dir .. "squishy")
  for name, path in (text or ""):gmatch('Module%s+"([^"]+)"%s+"([^"]+)"') do
    modules[name] = dir .. path
  end
  return modules
end

local function environment(driver, files)
  local harness = driver.harness
  local env = {}
  for _, name in ipairs(baseGlobals) do
    env[name] = _G[name]
  end
  env._G = env
  env.getmetatable = function(object)
    if type(object) ~= "string" then
      return getmetatable(object)
    end
  end
  env.C4 = newC4(driver)
  if not values.older(harness.osVersion, { 3, 0, 0 }) then
    env.C4Scheduler = harness.scheduler:namespace(driver)
  end
  -- DriverWorks #json-interface-json-null
  env.c4json = { null = encoding.null }
  env.Properties = values.copy(driver.properties)
  env.C4SystemEvents = systemEvents()
  env.Variables = programming.variables(driver.device)
  env.PersistData = values.copy(driver.saved)
  env.string = values.copy(string)
  env.table = values.copy(table)
  -- Busted's compatibility layer can add this Lua 5.2 alias to the host table.
  env.table.unpack = nil
  env.coroutine = values.copy(coroutine)
  env.math = values.copy(math)
  local driverSeed = seedState(harness.options.seed or 1)
  env.math.randomseed = function(seed) driverSeed = seedState(seed) end
  env.math.random = function(first, last)
    driverSeed = randomStep(driverSeed)
    local fraction = (driverSeed - 1) / 2147483646
    if first == nil then
      return fraction
    end
    if last == nil then
      first, last = 1, first
    end
    assert(first % 1 == 0 and last % 1 == 0 and first <= last, "invalid random interval")
    return first + math.floor(fraction * (last - first + 1))
  end
  env.os = {
    clock = function() return harness.clock.tick / 1000 end,
    difftime = os.difftime,
    time = function(date)
      if date then
        return datetime.timestamp(date) - (harness.options.utcOffset or 0)
      end
      return math.floor(harness:Now())
    end,
    date = function(format, time)
      format = format or "%c"
      time = time or math.floor(harness:Now())
      if format:sub(1, 1) ~= "!" then
        time = time + (harness.options.utcOffset or 0)
        format = "!" .. format
      end
      return os.date(format, time)
    end,
  }
  env.print = function(...) env.C4:print(...) end
  env.hexdump = function(...) env.C4:hexdump(...) end
  env.tohex = function(...) return env.C4:tohex(...) end
  env.tonumber_loc = function(...) return env.C4:tonumber_loc(...) end

  local loaded, loading = {}, {}
  local root = driver.options.moduleRoot or files[1]:match("^(.*[/])") or "./"
  root = root:gsub("/?$", "/")
  local modules = driver.options.modules or squishyModules(files[1]:match("^(.*[/])") or "./")
  -- preload holds modules a bundled file registers itself, as squish and the
  -- Driverforge SDK do.
  local preload = {}
  env.package = { loaded = loaded, preload = preload, path = root .. "?.lua;" .. root .. "?/init.lua" }
  env.require = function(name)
    assert(type(name) == "string" and name:match("^[%w_.%-]+$") and
      name:sub(1, 1) ~= "." and name:sub(-1) ~= "." and not name:find("%.%."),
      "invalid driver module name")
    if loaded[name] then
      return loaded[name]
    end
    assert(not loading[name], "circular driver require: " .. name)
    local relative = name:gsub("%.", "/")
    local filename, loader
    -- A squishy Module line maps a name to any file, as the build does.
    local mapped = modules[name]
    if type(preload[name]) == "function" then
      filename, loader = name, preload[name]
    elseif mapped and values.read(mapped) then
      filename, loader = mapped, assert(loadfile(mapped))
    end
    if not loader then
      for template in env.package.path:gmatch("[^;]+") do
        filename = template:gsub("%?", relative)
        if values.read(filename) then
          loader = assert(loadfile(filename))
          break
        end
      end
    end
    assert(loader, "driver module not found: " .. name)
    loading[name] = true
    local ok, result = pcall(setfenv(loader, env), name)
    loading[name] = nil
    if not ok then
      error(result, 2)
    end
    if result ~= nil then
      loaded[name] = result
    elseif loaded[name] == nil then
      loaded[name] = true
    end
    return loaded[name]
  end
  return env
end

function Driver:invoke(name, callback, ...)
  local result = values.pack(pcall(callback, ...))
  if result[1] then
    return unpack(result, 2, result.n)
  end
  local message = tostring(result[2])
  self.errors[#self.errors + 1] = { callback = name, message = message, time = self.harness:Now() }
  for i, pattern in ipairs(self.expectedErrors) do
    if message:match(pattern) then
      table.remove(self.expectedErrors, i)
      return
    end
  end
  error(result[2], 0)
end

function Driver:handler(name, ...)
  local callback = self.env[name]
  if callback then
    return self:invoke(name, callback, ...)
  end
end

local initTypes = { add = "DIT_ADDING", startup = "DIT_STARTUP", update = "DIT_UPDATING" }
function Driver:lifecycle(name, argument)
  if values.older(self.harness.osVersion, { 3, 2, 0 }) then
    return self:handler(name)
  end
  return self:handler(name, argument)
end

function Driver:Init()
  assert(self.state == "loaded", "driver must be loaded before Init")
  self.state = "initializing"
  -- DriverWorks #miscellaneous-interface-ondriverinit
  self:lifecycle("OnDriverInit", self.initType)
  self.state = "initialized"
end

function Driver:LateInit()
  assert(self.state == "initialized", "driver must be initialized before LateInit")
  self.state = "started"
  -- DriverWorks #miscellaneous-interface-ondriverlateinit
  self:lifecycle("OnDriverLateInit", self.initType)
end

function Driver:load(scenario)
  self.mediaContext = nil
  self.initType = assert(initTypes[scenario], "invalid driver load scenario")
  local files = self.options.driver
  if type(files) == "string" then
    files = { files }
  end
  assert(type(files) == "table" and #files > 0, "Load requires a driver file or list of files")
  local node, properties, bindings = xml.driver(self.options.xml)
  for key, value in pairs(self.properties) do
    properties[key] = value
  end
  self.properties = properties
  self.harness.project:configureDriver(self, node, bindings)
  programming.load(self, scenario, node)
  self.harness.files:prepare(self)
  self.env = environment(self, files)
  for _, filename in ipairs(files) do
    local chunk = assert(loadfile(filename))
    self:invoke(filename, setfenv(chunk, self.env))
  end
  self.state = "loaded"
  if self.options.init ~= false then
    self:Init()
    self:LateInit()
  end
end

function Harness:nextDeviceID()
  local id = self.nextID + 1
  while self.project:hasID(id) do
    id = id + 1
  end
  self.nextID = id
  return id
end

function Harness:Load(options)
  assert(type(options) == "table", "Load requires driver options")
  local id = options.id or self:nextDeviceID()
  assert(type(id) == "number" and id > 0 and id < math.huge and id % 1 == 0 and not self.project:hasID(id),
    "device ID must be a unique positive integer")
  local driver = setmetatable({
    harness = self, id = id, options = values.copy(options),
    properties = values.copy(options.properties or {}),
    saved = {}, persisted = {}, encrypted = {}, propertyLists = {}, propertyAttribs = {},
    calls = {}, logs = {}, errors = {}, events = {}, uiWrites = {}, expectedErrors = {}, httpOptions = {},
  }, Driver)
  self.nextID = math.max(self.nextID, id)
  self.records[id] = driver
  driver.device = self.project:addDriver(driver)
  local ok, failure = pcall(driver.load, driver, options.as or "add")
  if not ok then
    self.clock:cancelDriver(driver)
    self.files:reset(driver)
    self.http:reset(driver)
    self.mqtt:reset(driver)
    self.interaction:reset(driver)
    self.tcp:reset(driver)
    self.peripherals.ping:reset(driver)
    self.network:remove(driver)
    self.records[id] = nil
    self.proxies[id] = nil
    self.project:removeDriver(driver)
    self.bindings:disconnect(function(link)
      return link.provider == driver.device or link.consumer == driver.device
    end)
    error(failure, 0)
  end
  return driver
end

local function byDeviceID(a, b)
  return a.id < b.id
end

function Harness:drivers()
  local result = {}
  for _, driver in pairs(self.records) do
    result[#result + 1] = driver
  end
  table.sort(result, byDeviceID)
  return result
end

function Harness:SaveState()
  for _, driver in ipairs(self:drivers()) do
    driver.saved = values.copy(driver.env.PersistData)
    driver.properties = values.copy(driver.env.Properties)
  end
end

function Driver:destroy(argument)
  -- DriverWorks #miscellaneous-interface-ondriverdestroyed
  self:lifecycle("OnDriverDestroyed", argument)
  self.harness.clock:cancelDriver(self)
  self.harness.files:reset(self)
  self.harness.http:reset(self)
  self.harness.mqtt:reset(self)
  self.harness.interaction:reset(self)
  self.harness.tcp:reset(self)
  self.harness.peripherals.ping:reset(self)
  self.harness.network:reset(self)
  self.propertyLists, self.propertyAttribs = {}, {}
  self.state = "destroyed"
end

function Harness:RestartHost()
  local drivers = self:drivers()
  for _, driver in ipairs(drivers) do
    driver:destroy("DIT_LOADED")
    driver.properties = values.copy(driver.env.Properties)
  end
  for _, driver in ipairs(drivers) do
    driver:load("startup")
  end
  self.bindings:prune()
end

function Driver:Update(options)
  self:destroy("DIT_UPDATING")
  for key, value in pairs(options or {}) do
    self.options[key] = values.copy(value)
  end
  self:load("update")
  self.harness.bindings:prune()
  return self
end

function Driver:Remove()
  -- DriverWorks #miscellaneous-interface-ondriver-removedfromproject
  self:handler("OnDriverRemovedFromProject")
  self:destroy("DIT_LOADED")
  self.harness.bindings:removeDevice(self.id)
  self.harness.project:removeDriver(self)
  self.harness.scheduler:remove(self)
  self.harness.network:remove(self)
  self.harness.proxies[self.id] = nil
  self.harness.records[self.id] = nil
end

function Driver:SetProperty(name, value)
  self.properties[name] = value
  self.env.Properties[name] = value
  -- DriverWorks #properties-interface-onpropertychanged
  self:handler("OnPropertyChanged", name)
end

-- DriverWorks #director-command-interface-executecommand
function Driver:ExecuteCommand(command, params)
  return self:handler("ExecuteCommand", command, params or {})
end

-- DriverWorks #inbound-driver-interface-inbound-driver-interface
function Driver:UIRequest(command, params) return self:handler("UIRequest", command, params or {}) end
-- DriverWorks Fundamentals #conditionals-using-the-test-condition-function
function Driver:TestCondition(name, params) return self:handler("TestCondition", name, params or {}) end
-- DriverWorks #helper-interface-getcommands
function Driver:GetCommands() return self:handler("GetCommands") end
-- DriverWorks #helper-interface-getconditionals
function Driver:GetConditionals() return self:handler("GetConditionals") end
-- DriverWorks #miscellaneous-interface-getprivatekeypassword
function Driver:GetPrivateKeyPassword(binding, port) return self:handler("GetPrivateKeyPassword", binding, port) end
function Driver:NotificationAttachment(...) return certificates.attachment(self, ...) end
-- DriverWorks #notification-interface-finishedwithnotificationattachment
function Driver:FinishNotificationAttachment() return self:handler("FinishedWithNotificationAttachment") end

function Driver:Calls() return values.copy(self.calls) end
function Driver:Properties() return values.copy(self.env.Properties) end
function Driver:Persisted() return values.copy(self.persisted) end
function Driver:Errors() return values.copy(self.errors) end
function Driver:Events() return values.copy(self.events) end
function Driver:UIWrites() return values.copy(self.uiWrites) end
function Driver:Variables() return programming.variables(self.device) end

function Driver:WriteFile(alias, path, contents)
  return self.harness.files:write(self, alias, path, contents)
end

function Driver:ReadFile(alias, path)
  return self.harness.files:read(self, alias, path)
end

function Driver:SetVariable(id, value)
  programming.setVariable(self.harness, self.device, id, value, true)
end

function Driver:Logs(level)
  local result = {}
  for _, log in ipairs(self.logs) do
    if not level or log.level == level then
      result[#result + 1] = values.copy(log)
    end
  end
  return result
end

function Driver:Global(name) return self.env[name] end

function Driver:ExpectError(pattern)
  self.expectedErrors[#self.expectedErrors + 1] = pattern
end

function Driver:Verify()
  assert(#self.expectedErrors == 0, "expected driver error did not occur: " .. tostring(self.expectedErrors[1]))
end

function Harness:AdvanceClock(ms)
  assert(type(ms) == "number" and ms >= 0 and ms < math.huge, "expected a finite nonnegative duration")
  self.clock:advance(ms)
end

function Harness:SetDateTime(time)
  assert(type(time) == "number" and math.abs(time) < math.huge, "expected a finite Unix timestamp")
  self.clock:SetDateTime(time)
end

function Harness:Now() return self.clock:Now() end
function Harness:Timers() return self.clock:pending(true) end
function Harness:Http() return self.http end
function Harness:Ping() return self.peripherals.ping end
function Harness:MQTT(client) return self.mqtt:broker(client) end

function Harness:Pending()
  local pending = self.http:pending()
  for _, request in ipairs(self.mqtt:pending()) do
    pending[#pending + 1] = request
  end
  for _, request in ipairs(self.tcp:pending()) do
    pending[#pending + 1] = request
  end
  for _, request in ipairs(self.peripherals.ping:pending()) do
    pending[#pending + 1] = request
  end
  for _, request in ipairs(self.interaction:requests()) do
    pending[#pending + 1] = request
  end
  for _, entry in ipairs(self.clock:pending(false)) do
    if not entry.internal then
      pending[#pending + 1] = entry
    end
  end
  return pending
end

function Harness:DeviceRequests() return self.interaction:requests() end
function Harness:ResolveDeviceRequest(id, response) self.interaction:resolve(id, response) end
function Harness:RespondToUIRequest(id, command, result) self.interaction:reply(id, command, result) end

local function isProxy(_, definition) return definition and definition.kind == "PROXY" end

local function isSerial(_, definition)
  for _, class in ipairs(definition and definition.classes or {}) do
    if class == "RS_232" then return true end
  end
end

function Harness:Bind(...) return self.bindings:bind(...) end
function Harness:Unbind(...) return self.bindings:unbind(...) end

function Harness:Device(id)
  return assert(self.project.devices[id], "unknown device " .. tostring(id))
end

function Harness:SetDeviceVariable(device, id, value)
  programming.setVariable(self, self:Device(device), id, value, true)
end

function Harness:FireDeviceEvent(device, id)
  programming.fireDevice(self, self:Device(device), id)
end

function Harness:FireSystemEvent(id, device, data)
  programming.fireSystem(self, id, device or 0, data)
end

function Harness:FireScheduleEntry(device, entry)
  local driver = assert(self.records[device], "unknown driver")
  return self.scheduler:fire(driver, entry)
end

function Harness:bindingDriver(binding, id, matches)
  if not id then
    local drivers = self:drivers()
    if #drivers == 1 then
      id = drivers[1].id
    else
      for _, driver in ipairs(drivers) do
        local definition = driver.device.bindings[binding]
        if matches(binding, definition) then
          assert(not id, "multiple drivers use this binding, specify a device ID")
          id = driver.id
        end
      end
    end
  end
  return assert(id and self.records[id], "no driver for binding " .. tostring(binding))
end

function Harness:Network(binding, port, id)
  local driver = self:bindingDriver(binding, id, Network.isBinding)
  return self.network:endpoint(driver, binding, port)
end

function Harness:TCPClient(host, service, device) return self.tcp:clientPeer(host, service, device) end
function Harness:TCPServer(port, device) return self.tcp:serverPeer(port, device) end

function Harness:Serial(binding, device)
  return self.peripherals:serialEndpoint(self:bindingDriver(binding, device, isSerial), binding)
end

function Harness:IRCommands() return values.copy(self.peripherals.infrared) end

function Harness:Broadcasts() return values.copy(self.network.broadcasts) end

function Harness:Proxy(binding, id)
  local driver = self:bindingDriver(binding, id, isProxy)
  id = driver.id
  local endpoints = self.proxies[id] or {}
  self.proxies[id] = endpoints
  if not endpoints[binding] then
    endpoints[binding] = setmetatable({ driver = driver, binding = binding, received = {} }, Proxy)
  end
  return endpoints[binding]
end

-- DriverWorks #proxy-interface-receivedfromproxy
function Proxy:Send(command, params)
  assert(self.driver.state ~= "destroyed", "proxy driver was removed")
  return self.driver:handler("ReceivedFromProxy", self.binding, command, params or {})
end

function Proxy:Received()
  return values.copy(self.received)
end

function Proxy:ReceivedCommands()
  local commands = {}
  for i, entry in ipairs(self.received) do
    commands[i] = entry.command
  end
  return commands
end

return Harness

local values = require("driverforge.harness.values")

local Bindings = {}
Bindings.__index = Bindings

function Bindings.new(project)
  return setmetatable({ project = project, links = {} }, Bindings)
end

local function supports(definition, class)
  local classes = definition.classes or {}
  for _, item in ipairs(classes) do
    if item == class then
      return true
    end
  end
  return #classes == 0
end

-- DriverWorks #serial-and-network-interface-onbindingvalidate
local function owner(device)
  return device.driver or device.owner
end

local function validate(device, binding, class)
  local driver = owner(device)
  return not driver or driver:handler("OnBindingValidate", binding, class) ~= false
end

-- DriverWorks #helper-interface-onbindingchanged
local function notify(device, binding, class, bound, peer, peerBinding)
  local driver = owner(device)
  local definition = device.bindings[binding]
  if driver and driver.state == "started" and
    (binding < 1000 or (definition and definition.kind == "CONTROL")) then
    driver:handler("OnBindingChanged", binding, class, bound, peer.id, peerBinding)
  end
end

local function notifyBoth(link, bound)
  notify(link.provider, link.output, link.class, bound, link.consumer, link.input)
  notify(link.consumer, link.input, link.class, bound, link.provider, link.output)
end

function Bindings:find(id, binding, class)
  local found = {}
  for _, link in ipairs(self.links) do
    if (not class or link.class == class) and
      ((link.provider.id == id and link.output == binding) or (link.consumer.id == id and link.input == binding)) then
      found[#found + 1] = link
    end
  end
  return found
end

function Bindings:disconnect(predicate, announce)
  local retained, removed = {}, {}
  for _, link in ipairs(self.links) do
    local list = predicate(link) and removed or retained
    list[#list + 1] = link
  end
  self.links = retained
  if announce then
    for _, link in ipairs(removed) do
      notifyBoth(link, false)
    end
  end
end

function Bindings:unbind(consumerID, input)
  self:disconnect(function(link) return link.consumer.id == consumerID and link.input == input end, true)
end

function Bindings:bind(providerID, output, consumerID, input, class)
  assert(type(class) == "string" and class ~= "", "Bind requires a binding class")
  local provider = assert(self.project:find(providerID), "unknown provider device")
  local consumer = assert(self.project:find(consumerID), "unknown consumer device")
  local source = assert(provider.bindings[output], "unknown provider binding")
  local target = assert(consumer.bindings[input], "unknown consumer binding")
  assert(not source.consumer and target.consumer, "Bind requires a provider output and consumer input")
  assert(supports(source, class) and supports(target, class), "binding class is incompatible")
  for _, link in ipairs(self:find(consumerID, input, class)) do
    if link.provider == provider and link.output == output and link.consumer == consumer then
      return
    end
  end
  if not validate(provider, output, class) or not validate(consumer, input, class) then
    return
  end
  self:disconnect(function(link)
    return link.consumer == consumer and link.input == input and link.class == class
  end, true)
  local link = { provider = provider, output = output, consumer = consumer, input = input, class = class }
  self.links[#self.links + 1] = link
  notifyBoth(link, true)
end

function Bindings:removeDevice(id)
  self:disconnect(function(link) return link.provider.id == id or link.consumer.id == id end, true)
end

function Bindings:prune()
  self:disconnect(function(link)
    local provider, consumer = link.provider.bindings[link.output], link.consumer.bindings[link.input]
    return not provider or not consumer or provider.consumer or not consumer.consumer or
      not supports(provider, link.class) or not supports(consumer, link.class)
  end)
end

local function resolve(driver, id)
  if id == 0 or id == nil then
    return driver.id
  end
  return id
end

local function bindingOf(driver, id)
  return assert(driver.device.bindings[id], "unknown binding " .. tostring(id))
end

function Bindings.register(mock)
  -- DriverWorks #miscellaneous-interface-adddynamicbinding
  mock("C4:AddDynamicBinding", function(_, driver, id, kind, provider, name, class, hidden, autoBind)
    assert(not driver.device.bindings[id] or driver.device.bindings[id].dynamic, "binding ID is static")
    assert(kind == "CONTROL" or kind == "PROXY", "unknown dynamic binding type")
    driver.device.bindings[id] = {
      kind = kind, consumer = not provider, name = name, classes = { class },
      hidden = not not hidden, autoBind = not not autoBind, dynamic = true,
    }
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-removedynamicbinding
  mock("C4:RemoveDynamicBinding", function(harness, driver, id)
    if driver.device.bindings[id] and driver.device.bindings[id].dynamic then
      driver.device.bindings[id] = nil
      harness.bindings:disconnect(function(link)
        return (link.provider.bindings == driver.device.bindings and link.output == id) or
          (link.consumer.bindings == driver.device.bindings and link.input == id)
      end, driver.state == "started")
    end
  end, "1.6.0")
  -- DriverWorks #helper-interface-bind
  mock("C4:Bind", function(harness, driver, provider, output, consumer, input, class)
    harness:Bind(resolve(driver, provider), output, resolve(driver, consumer), input, class)
  end, "2.9.0")
  -- DriverWorks #helper-interface-unbind
  mock("C4:Unbind", function(harness, driver, consumer, binding)
    harness:Unbind(resolve(driver, consumer), binding)
  end, "2.9.0")
  -- DriverWorks #serial-and-network-interface-getbindingsbydevice
  mock("C4:GetBindingsByDevice", function(harness, driver, deviceID)
    local device = harness.project:find(deviceID, driver.id)
    local result = {}
    for id, binding in pairs(device and device.bindings or {}) do
      result[id] = {
        networkbindingid = id, addr = binding.address, status = binding.status or "unknown",
        uuid = binding.uuid, ssdptype = binding.ssdpType, addresstype = binding.addressType,
        deviceid = device.id,
      }
    end
    return result
  end, "3.0.0")
  -- DriverWorks #serial-and-network-interface-getboundproviderdevice (numeric ID in the example)
  mock("C4:GetBoundProviderDevice", function(harness, driver, deviceID, id)
    local device = resolve(driver, deviceID)
    for _, link in ipairs(harness.bindings:find(device, id)) do
      if link.consumer.id == device and not link.provider.hidden then
        return link.provider.id
      end
    end
  end, "1.6.0")
  -- DriverWorks #serial-and-network-interface-getboundconsumerdevices
  mock("C4:GetBoundConsumerDevices", function(harness, driver, deviceID, id)
    local device = resolve(driver, deviceID)
    local result = {}
    for _, link in ipairs(harness.bindings:find(device, id)) do
      if link.provider.id == device and not link.consumer.hidden then
        result[link.consumer.id] = link.consumer.name or ""
      end
    end
    return next(result) and result or nil
  end, "1.6.0")
  -- DriverWorks #helper-interface-getboundpartner
  mock("C4:GetBoundPartner", function(harness, driver, deviceID, id, class)
    local device = resolve(driver, deviceID)
    for _, link in ipairs(harness.bindings:find(device, id, class)) do
      if link.provider.id == device and not link.consumer.hidden then
        return link.consumer.id, link.input
      elseif link.consumer.id == device and not link.provider.hidden then
        return link.provider.id, link.output
      end
    end
  end, "4.0.0")
  -- DriverWorks #helper-interface-getnonproviderconsumerdevices
  mock("C4:GetNonBindingProviderDevices", function(harness, driver, deviceID, id)
    local device = harness.project:find(deviceID, driver.id)
    local providers = device and device.nonBindingProviders
    return unpack(values.copy(providers and providers[id] or {}))
  end, "4.1.0")
  -- DriverWorks #helper-interface-getnonbindingconsumerdevices
  mock("C4:GetNonBindingConsumerDevices", function(harness, driver, deviceID, id)
    local device = harness.project:find(deviceID, driver.id)
    local consumers = device and device.nonBindingConsumers
    return unpack(values.copy(consumers and consumers[id] or {}))
  end, "4.1.0")
  -- DriverWorks #serial-and-network-interface-getbindingaddress
  mock("C4:GetBindingAddress", function(_, driver, id)
    local binding = bindingOf(driver, id)
    return binding.address, binding.ip
  end, "1.6.0")
  -- DriverWorks #serial-and-network-interface-setbindingaddress
  mock("C4:SetBindingAddress", function(_, driver, id, address)
    local binding = bindingOf(driver, id)
    binding.address, binding.ip = address, nil
  end, "2.8.0")
  -- DriverWorks #serial-and-network-interface-setbindingstatus
  mock("C4:SetBindingStatus", function(_, driver, id, status)
    local binding = bindingOf(driver, id)
    binding.status = (status == "online" or status == "offline") and status or "unknown"
  end, "2.10.0")
end

return Bindings

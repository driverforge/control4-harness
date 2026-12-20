local values = require("driverforge.harness.values")
local encoding = require("driverforge.harness.encoding")

local timeUnits = {
  us = 0.001, ns = 0.000001, s = 1000, min = 60000, h = 3600000,
  d = 86400000, w = 604800000, y = 31536000000, dec = 315360000000,
}
local timerUnits = { MILLISECONDS = 1, SECONDS = 1000, MINUTES = 60000, HOURS = 3600000 }

local function log(driver, level, ...)
  local pieces = {}
  for i = 1, select("#", ...) do
    pieces[i] = tostring(select(i, ...))
  end
  driver.logs[#driver.logs + 1] = {
    level = level,
    message = table.concat(pieces, "\t"),
    time = driver.harness:Now(),
  }
end

local function checkedDelay(delay)
  assert(type(delay) == "number" and delay > 0 and delay < math.huge, "timer delay must be positive and finite")
  return delay
end

local function persistedValue(value, seen)
  local kind = type(value)
  if kind == "number" or kind == "boolean" or kind == "string" then
    return value
  end
  assert(kind == "table", "saved values must be numbers, booleans, strings or tables")
  seen = seen or {}
  assert(not seen[value], "saved tables cannot contain cycles")
  seen[value] = true
  local result = {}
  for key, item in pairs(value) do
    assert(type(key) == "string" or type(key) == "number", "saved table keys must be strings or numbers")
    result[key] = persistedValue(item, seen)
  end
  seen[value] = nil
  return result
end

return function(mock)
  encoding.register(mock, log)
  -- DriverWorks #timer-interface-settimer
  mock("C4:SetTimer", function(harness, driver, delay, callback, repeatTimer)
    checkedDelay(delay)
    assert(type(callback) == "function", "SetTimer requires a callback")
    if driver.state == "initializing" then
      log(driver, "warning", "C4:SetTimer called during OnDriverInit")
    end
    local timer = harness.clock:schedule(driver, delay, function(entry)
      if repeatTimer then
        driver:invoke("SetTimer", callback, entry:handle(), 0)
      else
        driver:invoke("SetTimer", callback, entry:handle())
      end
    end, repeatTimer, true)
    return timer:handle()
  end, "2.7.0")

  -- DriverWorks #timer-interface-settimer (legacy timer example)
  mock("C4:AddTimer", function(harness, driver, delay, unit, repeatTimer)
    local multiplier = assert(timerUnits[unit], "unknown AddTimer unit")
    local timer = harness.clock:schedule(driver, checkedDelay(checkedDelay(delay) * multiplier), function(entry)
      driver:handler("OnTimerExpired", entry.id)
    end, repeatTimer, true)
    timer.legacy = true
    return timer.id
  end, "1.6.0")

  -- DriverWorks #timer-interface-settimer (legacy timer example)
  mock("C4:KillTimer", function(harness, driver, id)
    local timer = harness.clock.entries[id]
    if timer and timer.legacy and timer.driver == driver then
      timer:Cancel()
    end
    return 0
  end, "1.6.0")

  -- DriverWorks #helper-interface-callasync
  mock("C4:CallAsync", function(harness, driver, callback)
    assert(type(callback) == "function", "CallAsync requires a callback")
    harness.clock:schedule(driver, 0, function()
      driver:invoke("CallAsync", callback)
    end)
  end, "1.6.0")

  -- DriverWorks #timer-interface-gettime
  mock("C4:GetTime", function(harness, _, unit, fractional)
    local ms = harness.clock.epoch + harness.clock.tick
    if values.older(harness.osVersion, { 4, 0, 0 }) then
      return math.floor(ms)
    end
    local result = ms / (timeUnits[unit] or 1)
    return fractional and result or math.floor(result)
  end, "3.2.3")

  -- DriverWorks #helper-interface-gettickcount
  mock("C4:GetTickCount", function(harness)
    return harness.clock.tick
  end, "2.4.0")

  -- DriverWorks #helper-interface-gettimezone
  mock("C4:GetTimeZone", function(harness)
    return harness.options.timeZone or ""
  end, "3.0.0")

  -- DriverWorks #persistence-interface-persistsetvalue
  mock("C4:PersistSetValue", function(_, driver, name, value, encrypted)
    assert(type(name) == "string", "PersistSetValue requires a string key")
    driver.persisted[name] = persistedValue(value)
    driver.encrypted[name] = encrypted or nil
  end, "2.10.0")

  -- DriverWorks #persistence-interface-persistgetvalue
  mock("C4:PersistGetValue", function(_, driver, name, encrypted)
    if (driver.encrypted[name] or false) == (encrypted or false) then
      return values.copy(driver.persisted[name])
    end
  end, "2.10.0")

  -- DriverWorks #persistence-interface-persistdeletevalue
  mock("C4:PersistDeleteValue", function(_, driver, name)
    driver.persisted[name], driver.encrypted[name] = nil, nil
  end, "2.10.0")

  -- DriverWorks #persistence-interface-persistdeleteall
  mock("C4:PersistDeleteAll", function(_, driver)
    driver.persisted, driver.encrypted = {}, {}
  end, "2.10.0")

  -- DriverWorks #controller-registry-interface-registrysetvalue
  mock("C4:RegistrySetValue", function(harness, _, key, value)
    harness.registry[key] = persistedValue(value)
    return values.copy(harness.registry[key])
  end, "2.10.4")

  -- DriverWorks #controller-registry-interface-registrygetvalue
  mock("C4:RegistryGetValue", function(harness, _, key)
    return values.copy(harness.registry[key])
  end, "2.10.4")

  -- DriverWorks #controller-registry-interface-registrydeletevalue
  mock("C4:RegistryDeleteValue", function(harness, _, key)
    harness.registry[key] = nil
  end, "2.10.4")

  -- DriverWorks #properties-interface-updateproperty
  mock("C4:UpdateProperty", function(_, driver, name, value)
    driver.env.Properties[name] = value
  end, "1.6.0")

  -- DriverWorks #properties-interface-updatepropertylist
  mock("C4:UpdatePropertyList", function(harness, driver, name, list, default)
    driver.propertyLists[name] = list
    if default ~= nil and not values.older(harness.osVersion, { 3, 0, 0 }) then
      driver.env.Properties[name] = default
    end
  end, "2.7.0")

  -- DriverWorks #properties-interface-setpropertyattribs
  mock("C4:SetPropertyAttribs", function(_, driver, name, attributes)
    driver.propertyAttribs[name] = attributes
  end, "1.6.0")

  -- DriverWorks #properties-interface-getprojectproperty
  mock("C4:GetProjectProperty", function(harness, _, name)
    local project = harness.options.project or {}
    return values.copy((project.properties or {})[name])
  end, "3.0.0")

  -- DriverWorks #director-command-interface-invalidatestate
  mock("C4:InvalidateState", function() end)

  -- DriverWorks #miscellaneous-interface-allowexecute
  mock("C4:AllowExecute", function(_, driver, allow)
    driver.allowExecute = allow == true
  end, "2.6.0")

  -- DriverWorks #miscellaneous-interface-getdeviceid
  mock("C4:GetDeviceID", function(_, driver)
    return driver.id
  end)

  -- DriverWorks #miscellaneous-interface-getuniquemac
  mock("C4:GetUniqueMAC", function(harness)
    return harness.options.uniqueMAC or "000FFF000001"
  end, "1.6.0")

  -- DriverWorks #helper-interface-gethostname
  mock("C4:GetHostname", function(harness)
    return harness.options.hostname or "control4-harness"
  end, "3.3.1")

  -- DriverWorks #helper-interface-getbootid
  mock("C4:GetBootID", function(harness)
    return harness.options.bootID or "00000000-0000-4000-8000-000000000001"
  end, "3.3.0")

  -- DriverWorks #url-interface-getuname
  mock("C4:GetUname", function(harness)
    return harness.options.uname or "Linux"
  end, "3.3.1")

  -- DriverWorks #url-interface-getuptime
  mock("C4:GetUptime", function(harness)
    return (harness.options.uptime or 0) + harness.clock.tick / 1000
  end, "3.3.1")

  -- DriverWorks #miscellaneous-interface-getdriverfilename
  mock("C4:GetDriverFileName", function(_, driver)
    return assert(driver.options.fileName, "set the packaged driver fileName in Load")
  end, "3.3.0")

  -- DriverWorks #director-command-interface-getversioninfo
  mock("C4:GetVersionInfo", function(harness)
    local version = values.copy(harness.options.versionInfo or {})
    version.version = version.version or harness.options.osVersion
    return version
  end, "1.6.0")

  -- DriverWorks #proxy-interface-sendtoproxy
  mock("C4:SendToProxy", function(harness, driver, binding, command, params, message, allowEmptyValues)
    local received = harness:Proxy(binding, driver.id).received
    params = values.copy(params)
    if type(params) == "table" and not allowEmptyValues then
      for key, value in pairs(params) do
        if value == "" then
          params[key] = nil
        end
      end
    end
    received[#received + 1] = {
      device = driver.id, command = command, params = params,
      message = message or (binding >= 1000 and "NOTIFY" or "COMMAND"),
      time = harness:Now(),
    }
  end, "1.6.0")

  -- DriverWorks #helper-interface-print
  mock("C4:print", function(_, driver, ...)
    log(driver, "print", ...)
  end, "1.6.0")

  -- DriverWorks #log-interface-debuglog
  mock("C4:DebugLog", function(_, driver, message)
    log(driver, "debug", message)
  end, "1.6.0")

  -- DriverWorks #log-interface-errorlog
  mock("C4:ErrorLog", function(_, driver, message)
    log(driver, "error", message)
  end, "1.6.0")

  -- Undocumented. Snap One's drivers-common-public metrics module reports
  -- through these, after checking each exists. Where a controller sends the
  -- metrics isn't documented, so Harness only records the calls:
  -- driver:Calls() shows what a driver reported.
  for _, name in ipairs({
    "StatsdCounter", "StatsdGauge", "StatsdAdjustGauge", "StatsdTimer",
    "StatsdString", "StatsdJSONObject", "StatsdIncrementMeter",
  }) do
    mock("C4:" .. name, function() end)
  end
end

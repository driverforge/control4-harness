local values = require("driverforge.harness.values")
local programming = require("driverforge.harness.programming")
local xml = require("driverforge.harness.xml")

local Scheduler = {}
Scheduler.__index = Scheduler

-- DriverWorks Schedule Agent Add and Modify Event Interfaces. Each variant
-- takes these fields between the entry name and its options table.
local signatures = {
  SingleDay = { "start_time" },
  DailyRepeat = { "start_time", "end_date" },
  DailyRepeatRandomOffset = { "random_range_minutes", "start_time", "end_date" },
  DailyRepeatXDays = { "every_num_days", "start_time", "end_date" },
  DailySunrise = { "start_time", "end_date" },
  DailySunriseOffset = { "offset_minutes", "start_time", "end_date" },
  DailySunriseRandomOffset = { "random_range_minutes", "start_time", "end_date" },
  DailySunset = { "start_time", "end_date" },
  DailySunsetOffset = { "offset_minutes", "start_time", "end_date" },
  DailySunsetRandomOffset = { "random_range_minutes", "start_time", "end_date" },
  EndOfMonth = { "start_time" },
  EndOfMonthRepeat = { "start_time", "end_date" },
  NthWeekdayOfMonth = { "period", "weekday", "start_time" },
  NthWeekdayOfMonthRepeat = { "period", "weekday", "start_time", "end_date" },
  DaysOfTheWeek = { "days_of_the_week", "start_time", "end_date" },
  EveryXMonths = { "num_months", "start_time", "end_date" },
  SetDaysEveryXWeeks = { "days_of_the_week", "num_weeks", "start_time", "end_date" },
  EveryXYears = { "num_years", "start_time", "end_date" },
}

local function applyOptions(entry, options)
  for _, key in ipairs({ "enabled", "hidden", "user_hidden", "locked", "category" }) do
    if options and options[key] ~= nil then
      entry[key] = options[key]
    end
  end
end

local function configure(entry, variant, name, ...)
  local args = values.pack(...)
  local fields = signatures[variant]
  entry.variant, entry.description = variant, name
  entry.parameters = {}
  for index, field in ipairs(fields) do
    entry.parameters[field] = values.copy(args[index])
  end
  applyOptions(entry, args[#fields + 1])
end

local function entryXML(entry)
  local output = { "<entry>" }
  for _, field in ipairs({ "eventid", "description", "category", "enabled", "locked", "creatorid", "hidden", "user_hidden" }) do
    local v = entry[field]
    if type(v) == "boolean" then v = v and "True" or "False" end
    output[#output + 1] = "<" .. field .. ">" .. xml.escape(tostring(v)) .. "</" .. field .. ">"
  end
  output[#output + 1] = "</entry>"
  return table.concat(output)
end

function Scheduler.new()
  return setmetatable({ entries = {}, nextID = 0 }, Scheduler)
end

function Scheduler:owned(driver, id)
  local entry = self.entries[id]
  return entry and entry.creatorid == driver.id and entry or nil
end

function Scheduler:remove(driver)
  for id, entry in pairs(self.entries) do
    if entry.creatorid == driver.id then self.entries[id] = nil end
  end
end

function Scheduler:fire(driver, id)
  local entry = self:owned(driver, id)
  if not entry or not entry.enabled then return false end
  programming.fireDevice(driver.harness, driver.device, id, entry.description)
  return true
end

local methods = {}

for variant in pairs(signatures) do
  methods["Add" .. variant .. "Entry"] = function(scheduler, driver, name, ...)
    if type(name) ~= "string" or name == "" then return end
    scheduler.nextID = scheduler.nextID + 1
    local id = scheduler.nextID
    local entry = {
      eventid = id, creatorid = driver.id, creator_state = "", enabled = true, hidden = false,
      locked = false, category = "", user_hidden = false,
    }
    configure(entry, variant, name, ...)
    scheduler.entries[id] = entry
    return id
  end
  methods["Modify" .. variant .. "Entry"] = function(scheduler, driver, id, name, ...)
    local entry = scheduler:owned(driver, id)
    if not entry or type(name) ~= "string" or name == "" then return false end
    configure(entry, variant, name, ...)
    return true
  end
end

methods.AddRepeatXDaysEntry = methods.AddDailyRepeatXDaysEntry
methods.AddSetDaysEveryXYearsEntry = methods.AddEveryXYearsEntry

-- DriverWorks #schedule-agent-get-event-interface-getentries
function methods.GetEntries(scheduler, driver)
  local entries = {}
  for id, entry in pairs(scheduler.entries) do
    if entry.creatorid == driver.id then entries[id] = entry.description end
  end
  return entries
end

-- DriverWorks #schedule-agent-get-event-interface-getentry
function methods.GetEntry(scheduler, driver, id)
  local entry = scheduler:owned(driver, id)
  if entry then
    local result = values.copy(entry)
    result.xml = entryXML(entry)
    return result
  end
end

-- DriverWorks Schedule Agent Delete and Modify Event Interfaces.
function methods.DeleteEntryByID(scheduler, driver, id)
  if scheduler:owned(driver, id) then scheduler.entries[id] = nil end
end

function methods.DeleteEntryByName(scheduler, driver, name)
  for id, entry in pairs(scheduler.entries) do
    if entry.creatorid == driver.id and entry.description == name then scheduler.entries[id] = nil end
  end
end

function methods.ModifyName(scheduler, driver, id, name)
  local entry = scheduler:owned(driver, id)
  if not entry or type(name) ~= "string" or name == "" then return false end
  entry.description = name
  return true
end

function methods.ModifyOptions(scheduler, driver, id, options)
  local entry = scheduler:owned(driver, id)
  if not entry then return false end
  applyOptions(entry, options)
  return true
end

local function startOf(entry)
  entry.parameters.start_time = entry.parameters.start_time or {}
  return entry.parameters.start_time
end

function methods.ModifyStartDate(scheduler, driver, id, year, month, day)
  local entry = scheduler:owned(driver, id)
  if not entry then return false end
  local start = startOf(entry)
  start.year, start.month, start.day = year, month, day
  return true
end

function methods.ModifyStartTime(scheduler, driver, id, hour, minute)
  local entry = scheduler:owned(driver, id)
  if not entry then return false end
  local start = startOf(entry)
  start.hour, start.minute = hour, minute
  return true
end

function Scheduler.supports(name) return methods[name] ~= nil end

function Scheduler:namespace(driver)
  local object = newproxy(true)
  local metatable = getmetatable(object)
  metatable.__metatable = false
  metatable.__newindex = function() error("C4Scheduler is read-only", 2) end
  metatable.__index = function(_, name)
    return function(receiver, ...)
      local qualified = "C4Scheduler:" .. tostring(name)
      assert(receiver == object, "use method syntax for " .. qualified)
      driver:recordCall(qualified, ...)
      local method = assert(methods[name], qualified .. " isn't a C4Scheduler method Harness knows. " ..
        "Check the name against the DriverWorks reference.")
      return method(self, driver, ...)
    end
  end
  return object
end

return Scheduler

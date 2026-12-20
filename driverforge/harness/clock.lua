local Clock = {}
Clock.__index = Clock

local Timer = {}
Timer.__index = Timer

function Timer:handle()
  if not self.object then
    local object = newproxy(true)
    local metatable = getmetatable(object)
    metatable.__index = { Cancel = function() self:Cancel() end }
    metatable.__metatable = false
    self.object = object
  end
  return self.object
end

function Timer:Cancel()
  self.clock.entries[self.id] = nil
end

function Timer:Hold()
  if self.clock.entries[self.id] and not self.remaining then
    self.remaining = self.due - self.clock.tick
  end
end

function Timer:Release()
  if self.remaining then
    self.due = self.clock.tick + self.remaining
    self.remaining = nil
  end
end

function Clock.new(startTime)
  return setmetatable({
    tick = 0,
    epoch = startTime * 1000,
    nextID = 0,
    entries = {},
  }, Clock)
end

function Clock:Now()
  return (self.epoch + self.tick) / 1000
end

function Clock:SetDateTime(time)
  self.epoch = time * 1000 - self.tick
end

function Clock:schedule(driver, delay, callback, repeating, isTimer)
  self.nextID = self.nextID + 1
  local timer = setmetatable({
    clock = self,
    driver = driver,
    id = self.nextID,
    delay = delay,
    due = self.tick + delay,
    callback = callback,
    repeating = repeating,
    isTimer = isTimer,
    source = debug.getinfo(4, "Sl"),
  }, Timer)
  self.entries[timer.id] = timer
  return timer
end

function Clock:cancelDriver(driver)
  for _, timer in pairs(self.entries) do
    if timer.driver == driver then
      timer:Cancel()
    end
  end
end

local function earlier(a, b)
  return a.due < b.due or (a.due == b.due and a.id < b.id)
end

function Clock:pending(timersOnly)
  local pending = {}
  for _, timer in pairs(self.entries) do
    if not timersOnly or timer.isTimer then
      pending[#pending + 1] = timer
    end
  end
  table.sort(pending, earlier)
  return pending
end

function Clock:advance(ms)
  assert(not self.advancing, "cannot advance the clock from a callback")
  local target, initialID = self.tick + ms, self.nextID
  self.advancing = true
  local ok, failure = pcall(function()
    while true do
      local nextTimer
      for _, timer in pairs(self.entries) do
        local ready = not timer.remaining and timer.due <= target
        local scheduledAsync = not timer.isTimer and timer.id > initialID
        if ready and not scheduledAsync and (not nextTimer or earlier(timer, nextTimer)) then
          nextTimer = timer
        end
      end
      if not nextTimer then
        break
      end
      self.tick = math.max(self.tick, nextTimer.due)
      if nextTimer.repeating then
        nextTimer.due = self.tick + nextTimer.delay
      else
        nextTimer:Cancel()
      end
      nextTimer.callback(nextTimer)
    end
    self.tick = target
  end)
  self.advancing = false
  if not ok then
    error(failure, 0)
  end
end

return Clock

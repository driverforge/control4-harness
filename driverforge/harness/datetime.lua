local datetime = {}
local monthDays = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function leap(year)
  return year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
end

local function leapDaysBefore(year)
  local previous = year - 1
  return math.floor(previous / 4) - math.floor(previous / 100) + math.floor(previous / 400)
end

function datetime.timestamp(date)
  local year = assert(tonumber(date.year), "date requires year")
  local month = assert(tonumber(date.month), "date requires month")
  local day = assert(tonumber(date.day), "date requires day")
  year = year + math.floor((month - 1) / 12)
  month = (month - 1) % 12 + 1
  local days = (year - 1970) * 365 + leapDaysBefore(year) - leapDaysBefore(1970) + day - 1
  for i = 1, month - 1 do
    days = days + monthDays[i]
  end
  if month > 2 and leap(year) then
    days = days + 1
  end
  return days * 86400 + (date.hour or 12) * 3600 + (date.min or 0) * 60 + (date.sec or 0)
end

function datetime.parseISO8601(input, strict)
  if type(input) ~= "string" then
    return
  end
  if not strict then
    input = input:match("^%s*(.-)%s*$")
  end
  local year, month, day, hour, minute, second, fraction, zone =
    input:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt](%d%d):(%d%d):(%d%d)([.,]?%d*)(.*)$")
  if not year then
    return
  end
  year, month, day = tonumber(year), tonumber(month), tonumber(day)
  hour, minute, second = tonumber(hour), tonumber(minute), tonumber(second)
  local lastDay = monthDays[month]
  if not lastDay then
    return
  end
  if month == 2 and leap(year) then
    lastDay = 29
  end
  if day < 1 or day > lastDay or hour > 23 or minute > 59 or second > 59 or
    (fraction ~= "" and not fraction:match("^[.,]%d+$")) then
    return
  end
  local offset = 0
  if zone ~= "" and zone ~= "Z" and zone ~= "z" then
    local sign, hours, minutes = zone:match("^([+-])(%d%d):?(%d%d)$")
    hours, minutes = tonumber(hours), tonumber(minutes)
    if not hours or hours > 23 or minutes > 59 then
      return
    end
    offset = (hours * 3600 + minutes * 60) * (sign == "-" and -1 or 1)
  end
  local epoch = datetime.timestamp({
    year = year, month = month, day = day, hour = hour, min = minute, sec = second,
  }) - offset
  local date = os.date("!*t", epoch)
  if not date then
    return
  end
  date.isdst = nil
  local micros = fraction:sub(2, 7)
  return date, epoch, tonumber(micros .. string.rep("0", 6 - #micros))
end

return datetime

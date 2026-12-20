local values = {}

function values.copy(value, seen)
  if type(value) ~= "table" then
    return value
  end
  seen = seen or {}
  if seen[value] then
    return seen[value]
  end
  local result = {}
  seen[value] = result
  for key, item in pairs(value) do
    result[values.copy(key, seen)] = values.copy(item, seen)
  end
  return result
end

function values.pack(...)
  return { n = select("#", ...), ... }
end

function values.read(path)
  local file, message = io.open(path, "rb")
  if not file then
    return nil, message
  end
  local contents, readError = file:read("*a")
  file:close()
  return contents, readError
end

function values.version(version)
  assert(type(version) == "string" and version:match("^%d+%.%d+[%d.]*$") and
    not version:find("%.%.") and version:sub(-1) ~= ".", "invalid Control4 OS version")
  local parts = {}
  for part in version:gmatch("%d+") do
    parts[#parts + 1] = tonumber(part)
  end
  return parts
end

function values.older(first, second)
  for i = 1, math.max(#first, #second) do
    local a, b = first[i] or 0, second[i] or 0
    if a ~= b then
      return a < b
    end
  end
  return false
end

return values

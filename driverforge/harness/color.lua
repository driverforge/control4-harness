local color = {}

local function rgbToHSV(r, g, b, scale)
  local max, min = math.max(r, g, b), math.min(r, g, b)
  local difference = max - min
  local hue = 0
  if difference > 0 then
    if max == r then hue = (g - b) / difference
    elseif max == g then hue = 2 + (b - r) / difference
    else hue = 4 + (r - g) / difference end
  end
  return (hue * 60) % 360, max > 0 and 100 * difference / max or 0, 100 * max / (scale or 255)
end

local function hsvToRGB(h, s, v, scale)
  local chroma = v * s / 10000
  local sector = (h % 360) / 60
  local secondary = chroma * (1 - math.abs(sector % 2 - 1))
  local offset = v / 100 - chroma
  local segments = {
    { chroma, secondary, 0 }, { secondary, chroma, 0 }, { 0, chroma, secondary },
    { 0, secondary, chroma }, { secondary, 0, chroma }, { chroma, 0, secondary },
  }
  local rgb = segments[math.floor(sector) + 1]
  scale = scale or 255
  return (rgb[1] + offset) * scale, (rgb[2] + offset) * scale, (rgb[3] + offset) * scale
end

local function triple(x, y)
  assert(y > 0, "chromaticity y must be positive")
  return { x / y, 1, (1 - x - y) / y }
end

local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function cross(a, b)
  return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end

local function solve(a, b, c, target)
  local bc, ca, ab = cross(b, c), cross(c, a), cross(a, b)
  local determinant = dot(a, bc)
  assert(math.abs(determinant) > 1e-12, "invalid color primaries")
  return dot(target, bc) / determinant, dot(target, ca) / determinant, dot(target, ab) / determinant
end

local function list(text, count)
  local data = {}
  for part in (text or ""):gmatch("[^,]+") do data[#data + 1] = assert(tonumber(part), "invalid gamut coordinate") end
  assert(#data == count, "invalid gamut coordinate count")
  return data
end

local function primaries(gamut, custom, white)
  local values
  if gamut == "custom" then values = list(custom, 6)
  elseif gamut == "rec2020" then values = { .708, .292, .170, .797, .131, .046 }
  else
    assert(gamut == nil or gamut == "srgb", "unknown color gamut")
    values = { .64, .33, .30, .60, .15, .06 }
  end
  local a, b, c = triple(values[1], values[2]), triple(values[3], values[4]), triple(values[5], values[6])
  local point = white and list(white, 2) or { .3127, .3290 }
  local r, g, blue = solve(a, b, c, triple(point[1], point[2]))
  for i = 1, 3 do a[i], b[i], c[i] = a[i] * r, b[i] * g, c[i] * blue end
  return a, b, c
end

local function linear(value)
  return value <= .04045 and value / 12.92 or ((value + .055) / 1.055) ^ 2.4
end

local function gamma(value)
  value = math.max(0, value)
  return value <= .0031308 and value * 12.92 or 1.055 * value ^ (1 / 2.4) - .055
end

local function rgbToXY(r, g, b, scale, gamut, custom, white)
  if type(scale) == "string" then scale, gamut, custom, white = nil, scale, gamut, custom end
  scale = scale or 255
  local a, green, c = primaries(gamut, custom, white)
  r, g, b = linear(r / scale), linear(g / scale), linear(b / scale)
  local xyz = {}
  for i = 1, 3 do xyz[i] = r * a[i] + g * green[i] + b * c[i] end
  local sum = xyz[1] + xyz[2] + xyz[3]
  if sum == 0 then return 0, 0 end
  return xyz[1] / sum, xyz[2] / sum
end

local function xyToRGB(x, y, scale, gamut, custom, white)
  if type(scale) == "string" then scale, gamut, custom, white = nil, scale, gamut, custom end
  if y == 0 then return 0, 0, 0 end
  local a, b, c = primaries(gamut, custom, white)
  local r, g, blue = solve(a, b, c, triple(x, y))
  local max = math.max(r, g, blue, 1)
  scale = scale or 255
  return scale * gamma(r / max), scale * gamma(g / max), scale * gamma(blue / max)
end

-- Planckian locus approximation for lamps in the usual lighting range.
local function cctToXY(k)
  assert(type(k) == "number" and k >= 1667 and k <= 25000, "color temperature outside approximation range")
  local x
  if k <= 4000 then
    x = -.2661239e9 / k^3 - .2343580e6 / k^2 + .8776956e3 / k + .179910
  else
    x = -3.0258469e9 / k^3 + 2.1070379e6 / k^2 + .2226347e3 / k + .240390
  end
  local y
  if k <= 2222 then y = -1.1063814 * x^3 - 1.34811020 * x^2 + 2.18555832 * x - .20219683
  elseif k <= 4000 then y = -.9549476 * x^3 - 1.37418593 * x^2 + 2.09137015 * x - .16748867
  else y = 3.0817580 * x^3 - 5.87338670 * x^2 + 3.75112997 * x - .37001483 end
  return x, y
end

local function xyToCCT(x, y)
  local n = (x - .3320) / (.1858 - y)
  return 449 * n^3 + 3525 * n^2 + 6823.3 * n + 5520.33
end

function color.register(mock)
  -- DriverWorks Light V2 Conversion Commands (Color* methods).
  local conversions = {
    ColorCCTtoXY = cctToXY, ColorXYtoCCT = xyToCCT,
    ColorRGBtoHSV = rgbToHSV, ColorHSVtoRGB = hsvToRGB,
    ColorRGBtoXY = rgbToXY, ColorXYtoRGB = xyToRGB,
    ColorHSVtoXY = function(h, s, v, gamut, custom, white)
      local r, g, b = hsvToRGB(h, s, v, 1)
      return rgbToXY(r, g, b, 1, gamut, custom, white)
    end,
    ColorXYtoHSV = function(x, y, gamut, custom, white)
      local r, g, b = xyToRGB(x, y, 1, gamut, custom, white)
      return rgbToHSV(r, g, b, 1)
    end,
  }
  for name, convert in pairs(conversions) do
    local handler = convert
    mock("C4:" .. name, function(_, _, ...) return handler(...) end, "3.3.0")
  end
end

return color

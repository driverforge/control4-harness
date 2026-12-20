local lfs = require("lfs")
local values = require("driverforge.harness.values")
local zip = require("brimworks.zip")

local Files = {}
Files.__index = Files

local fixed = {
  C4Z = "/opt/control4/var/drivers/c4z",
  C4I = "/opt/control4/var/drivers/c4i",
  LOGGING = "/var/log/debug",
  MEDIA = "/media",
}

local function folder(driver, alias)
  if alias == "SANDBOX" then
    return "/lua/sandbox/" .. tostring(driver.id)
  end
  return fixed[alias]
end

local function fileType(path)
  return lfs.symlinkattributes(path, "mode")
end

function Files:mkdirs(path)
  local mode = fileType(path)
  if mode then
    return mode == "directory"
  end
  local parent = path:match("^(.+)/[^/]+$")
  if (not parent or self:mkdirs(parent)) and lfs.mkdir(path) then
    self.directories[#self.directories + 1] = path
    return true
  end
  return false
end

local function normalize(path)
  if type(path) ~= "string" or path:find("[%z\\]") then
    return
  end
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      return
    end
    if part ~= "." then
      parts[#parts + 1] = part
    end
  end
  return table.concat(parts, "/")
end

local function inside(path, base)
  return path == base or path:sub(1, #base + 1) == base .. "/"
end

function Files.new()
  return setmetatable({ nextID = 0, handles = {}, working = {}, files = {}, directories = {} }, Files)
end

function Files:rootDir()
  if not self.root then
    local path = os.tmpname()
    os.remove(path)
    assert(lfs.mkdir(path))
    local lifetime = newproxy(true)
    local files, directories = self.files, self.directories
    getmetatable(lifetime).__gc = function()
      -- lfs.dir creates a userdata and can crash when called during LuaJIT shutdown.
      for name in pairs(files) do os.remove(name) end
      for index = #directories, 1, -1 do lfs.rmdir(directories[index]) end
      lfs.rmdir(path)
    end
    self.root, self.lifetime = path, lifetime
  end
  return self.root
end

function Files:path(driver, path, relative)
  if type(path) ~= "string" then
    return
  end
  local candidate
  if relative ~= nil or folder(driver, path) then
    local base = folder(driver, path)
    if not base or (relative ~= nil and type(relative) ~= "string") then
      return
    end
    candidate = base .. "/" .. (relative or "")
  elseif path:sub(1, 1) == "/" then
    candidate = path
  else
    candidate = (self.working[driver] or folder(driver, "SANDBOX")) .. "/" .. path
  end
  local clean = normalize(candidate)
  if not clean then
    return
  end
  local virtual = "/" .. clean
  local allowed = inside(virtual, folder(driver, "SANDBOX"))
  for _, base in pairs(fixed) do
    allowed = allowed or inside(virtual, base)
  end
  if not allowed then
    return
  end
  local host = self:rootDir()
  for part in clean:gmatch("[^/]+") do
    host = host .. "/" .. part
    if fileType(host) == "link" then
      return
    end
  end
  return host, virtual
end

function Files:write(driver, alias, path, contents)
  local name = self:path(driver, alias, path)
  if not name or not self:mkdirs(name:match("^(.+)/[^/]+$")) then
    return nil, "invalid file path"
  end
  local file, message = io.open(name, "wb")
  if not file then
    return nil, message
  end
  self.files[name] = true
  local result, writeError = file:write(contents)
  local finished, closeError = file:close()
  if not result or not finished then
    return nil, writeError or closeError
  end
  return true
end

function Files:read(driver, alias, path)
  local host = self:path(driver, alias, path)
  if host and fileType(host) == "file" then
    return values.read(host)
  end
end

function Files:prepare(driver)
  if not driver.seededFiles then
    for alias, entries in pairs(driver.options.files or {}) do
      for path, contents in pairs(entries) do
        assert(self:write(driver, alias, path, contents))
      end
    end
    driver.seededFiles = true
  end
end

function Files:reset(driver)
  for id, entry in pairs(self.handles) do
    if entry.driver == driver then
      entry.file:close()
      self.handles[id] = nil
    end
  end
  self.working[driver] = nil
end

function Files:download(driver, destination, data)
  if type(destination.filename) ~= "string" or destination.filename:find("[/\\]") then
    return nil, "DownloadFile requires a file name without a path"
  end
  return self:write(driver, destination.subdir or "SANDBOX", destination.filename, data)
end

function Files:open(driver, name)
  local path = self:path(driver, name)
  if not path then
    return -1
  end
  local mode = fileType(path)
  if mode and mode ~= "file" then
    return -1
  end
  local file = io.open(path, mode and "r+b" or "w+b")
  if not file and not mode then
    local parent = path:match("^(.+)/[^/]+$")
    if parent == self:path(driver, "SANDBOX") and self:mkdirs(parent) then
      file = io.open(path, "w+b")
    end
  end
  if not file then
    return -1
  end
  self.files[path] = true
  self.nextID = self.nextID + 1
  self.handles[self.nextID] = { driver = driver, file = file, path = path, name = name }
  return self.nextID
end

function Files:handle(driver, id)
  local entry = self.handles[id]
  if entry and entry.driver == driver then
    return entry
  end
end

local function writeBytes(entry, data)
  if not entry or not entry.file:write(data) or not entry.file:flush() then
    return -1
  end
  entry.exhausted = false
  return #data
end

local function wildcard(pattern)
  local parts = { "^" }
  for char in pattern:gmatch(".") do
    if char == "*" then
      parts[#parts + 1] = ".*"
    elseif char == "?" then
      parts[#parts + 1] = "."
    else
      parts[#parts + 1] = char:match("[%w/]") and char or "%" .. char
    end
  end
  parts[#parts + 1] = "$"
  return table.concat(parts)
end

function Files:unzip(driver, zipfile, spec, destination)
  local archivePath = self:path(driver, zipfile)
  local _, output = self:path(driver, destination)
  if not archivePath or not output then
    return false, {}, { [zipfile] = "invalid archive or output path" }
  end
  local archive, message = zip.open(archivePath, zip.CHECKCONS)
  if not archive then
    return false, {}, { [zipfile] = message }
  end
  local extracted, errors = {}, {}
  local filter = wildcard(spec or "*")
  for index = 1, archive:get_num_files() do
    local info = archive:stat(index)
    local name = info.name
    if name:sub(-1) ~= "/" and name:match(filter) then
      local relative = normalize(name)
      if not relative or relative == "" or name:sub(1, 1) == "/" then
        errors[name] = "invalid archive entry path"
      else
        local entry, err = archive:open(index)
        if entry then
          local bytes, readError
          if info.size == 0 then
            bytes = ""
          else
            bytes, readError = entry:read(info.size)
          end
          entry:close()
          if bytes then
            local success, writeError = self:write(driver, output .. "/" .. relative, nil, bytes)
            if success then
              extracted[#extracted + 1] = name
            else
              errors[name] = writeError
            end
          else
            errors[name] = readError or "could not read archive entry"
          end
        else
          errors[name] = err
        end
      end
    end
  end
  archive:close()
  return not next(errors), extracted, errors
end

function Files.register(mock)
  -- DriverWorks #file-interface-fileopen
  mock("C4:FileOpen", function(harness, driver, name) return harness.files:open(driver, name) end, "1.6.0")
  -- DriverWorks #file-interface-fileread
  mock("C4:FileRead", function(harness, driver, id, count)
    local entry = harness.files:handle(driver, id)
    if not entry or entry.exhausted then
      return ""
    end
    assert(type(count) == "number" and count >= 0 and count % 1 == 0, "invalid byte count")
    local content = entry.file:read(count) or ""
    entry.exhausted = #content < count
    return content
  end, "1.6.0")
  -- DriverWorks #file-interface-filewrite
  mock("C4:FileWrite", function(harness, driver, id, count, data)
    assert(type(count) == "number" and count >= 0 and count % 1 == 0, "invalid byte count")
    return writeBytes(harness.files:handle(driver, id), data:sub(1, count))
  end, "1.6.0")
  -- DriverWorks #file-interface-filewritestring
  mock("C4:FileWriteString", function(harness, driver, id, data)
    return writeBytes(harness.files:handle(driver, id), data)
  end, "1.6.0")
  -- DriverWorks #file-interface-fileclose
  mock("C4:FileClose", function(harness, driver, id)
    local entry = harness.files:handle(driver, id)
    if entry then
      entry.file:close()
      harness.files.handles[id] = nil
    end
  end, "1.6.0")
  -- DriverWorks #file-interface-filesetpos
  mock("C4:FileSetPos", function(harness, driver, id, position)
    local entry = harness.files:handle(driver, id)
    if entry and entry.file:seek("set", position) then
      entry.exhausted = false
    end
  end, "1.6.0")
  -- DriverWorks #file-interface-filegetpos
  mock("C4:FileGetPos", function(harness, driver, id)
    local entry = harness.files:handle(driver, id)
    return entry and entry.file:seek() or -1
  end, "1.6.0")
  -- DriverWorks #file-interface-filegetsize
  mock("C4:FileGetSize", function(harness, driver, id)
    local entry = harness.files:handle(driver, id)
    return entry and lfs.attributes(entry.path, "size") or -1
  end, "1.6.0")
  -- DriverWorks #file-interface-filegetname
  mock("C4:FileGetName", function(harness, driver, id)
    local entry = harness.files:handle(driver, id)
    return entry and entry.name or ""
  end, "1.6.0")
  -- DriverWorks #file-interface-fileexists
  mock("C4:FileExists", function(harness, driver, name)
    local path = harness.files:path(driver, name)
    return path ~= nil and fileType(path) == "file"
  end, "1.6.0")
  -- DriverWorks #file-interface-fileisvalid
  mock("C4:FileIsValid", function(harness, driver, id)
    local entry = harness.files:handle(driver, id)
    return entry ~= nil and not entry.exhausted
  end, "1.6.0")
  -- DriverWorks #file-interface-filedelete
  mock("C4:FileDelete", function(harness, driver, alias, path)
    local files = harness.files
    local name = files:path(driver, alias, path)
    if name and fileType(name) == "file" and os.remove(name) then
      files.files[name] = nil
      return true
    end
    return false
  end)
  -- DriverWorks #file-interface-filelist
  mock("C4:FileList", function(harness, driver)
    local path = harness.files:path(driver, ".")
    local result = {}
    if path and fileType(path) == "directory" then
      for entry in lfs.dir(path) do
        if entry ~= "." and entry ~= ".." and fileType(path .. "/" .. entry) == "file" then
          result[#result + 1] = entry
        end
      end
    end
    table.sort(result)
    return #result > 0 and result or nil
  end, "1.6.0")
  -- DriverWorks #file-interface-filefreespace
  mock("C4:FileFreeSpace", function(harness) return harness.options.fileFreeSpace or 1073741824 end, "1.6.0")
  -- DriverWorks #file-interface-filegetopenedhandles
  mock("C4:FileGetOpenedHandles", function(harness, driver)
    local result = {}
    for id, entry in pairs(harness.files.handles) do
      if entry.driver == driver then result[id] = entry.name end
    end
    return next(result) and result or nil
  end, "1.6.0")
  -- DriverWorks #file-interface-filesetdir
  mock("C4:FileSetDir", function(harness, driver, alias, subdir)
    local host, virtual = harness.files:path(driver, alias, subdir)
    if host and not subdir and folder(driver, alias) then
      harness.files:mkdirs(host)
    end
    if host and fileType(host) == "directory" then
      harness.files.working[driver] = virtual
      return true
    end
    return false
  end)
  -- DriverWorks #file-interface-filecreatedir
  mock("C4:FileCreateDir", function(harness, driver, alias, subdir)
    local path = folder(driver, alias) and harness.files:path(driver, alias, subdir)
    return not not (path and harness.files:mkdirs(path))
  end, "3.3.0")
  -- DriverWorks #file-interface-filemove
  mock("C4:FileMove", function(harness, driver, firstAlias, source, secondAlias, destination)
    local files = harness.files
    local from, to = files:path(driver, firstAlias, source), files:path(driver, secondAlias, destination)
    if not from or not to or fileType(from) ~= "file" then
      return false
    end
    if fileType(to) == "directory" then
      to = to .. "/" .. from:match("([^/]+)$")
    end
    if not os.rename(from, to) then return false end
    files.files[from], files.files[to] = nil, true
    return true
  end, "3.3.0")
  -- DriverWorks #file-interface-unzip
  mock("C4:Unzip", function(harness, driver, ...) return harness.files:unzip(driver, ...) end, "3.3.0")
  -- DriverWorks #helper-interface-getsandboxdir
  mock("C4:GetSandboxDir", function(_, driver) return folder(driver, "SANDBOX") end, "2.9.0")
  -- DriverWorks #helper-interface-getc4zdir
  mock("C4:GetC4zDir", function() return fixed.C4Z end, "2.10.0")
  -- DriverWorks #helper-interface-getc4idir
  mock("C4:GetC4iDir", function() return fixed.C4I end, "2.10.0")
  -- DriverWorks #helper-interface-getlogdir
  mock("C4:GetLogDir", function() return fixed.LOGGING end, "2.10.0")
end

return Files

local values = require("driverforge.harness.values")

local media = {}

local function library(harness, driver)
  local id = driver.mediaContext or driver.id
  local libraries = harness.media.libraries
  libraries[id] = libraries[id] or { Album = {}, BroadcastVideo = {}, Movie = {}, Song = {} }
  return libraries[id]
end

local function makeRecord(kind, location, title, details)
  local record = values.copy(details or {})
  record.location, record.title = location, title
  if kind == "BroadcastVideo" or kind == "Song" or kind == "Album" then
    record.name = title
  end
  return record
end

local function add(harness, entries, record)
  harness.media.nextID = harness.media.nextID + 1
  local id = harness.media.nextID
  entries[id] = record
  return id
end

local function configureAlbum(harness, store, album)
  album.tracks = {}
  for index, track in ipairs(album.songs or {}) do
    local id = add(harness, store.Song, makeRecord("Song", track.location, track.title or track.name, track))
    album.tracks[track.track_no or index] = id
  end
end

local function locations(entries)
  local result = {}
  for id, item in pairs(entries) do result[id] = item.location end
  return result
end

function media.register(mock)
  -- DriverWorks media management Album, Broadcast Video, Movie and Song interfaces.
  for _, name in ipairs({ "Album", "BroadcastVideo", "Movie", "Song" }) do
    local kind = name
    mock("C4:MediaAdd" .. kind .. "Info", function(harness, driver, location, title, details)
      local store = library(harness, driver)
      local record = makeRecord(kind, location, title, details)
      if kind == "Album" then configureAlbum(harness, store, record) end
      return add(harness, store[kind], record)
    end, "1.6.0")
    mock("C4:MediaModify" .. kind .. "Info", function(harness, driver, id, location, title, details)
      local store = library(harness, driver)
      local entry = store[kind][id]
      if not entry then return end
      for key, value in pairs(details or {}) do entry[key] = values.copy(value) end
      if location ~= nil then entry.location = location end
      if title ~= nil then
        entry.title = title
        if kind ~= "Movie" then entry.name = title end
      end
      if kind == "Album" and details and details.songs then configureAlbum(harness, store, entry) end
    end, "1.6.0")
    mock("C4:MediaGet" .. kind .. "Info", function(harness, driver, id)
      local entry = values.copy(library(harness, driver)[kind][id])
      if entry then entry.tracks = nil end
      return entry
    end, "1.6.0")
    mock("C4:MediaRemove" .. kind, function(harness, driver, id)
      library(harness, driver)[kind][id] = nil
    end, "1.6.0")
    if kind ~= "BroadcastVideo" then
      local function getLocation(harness, driver, id)
        local entry = library(harness, driver)[kind][id]
        return entry and entry.location
      end
      mock("C4:MediaGet" .. kind .. "Location", getLocation, "1.6.0")
      if kind ~= "Song" then mock("C4:MediaGet" .. kind .. "Locations", getLocation, "1.6.0") end
    end
    if kind ~= "Song" then
      local namePlural = kind == "BroadcastVideo" and kind or kind .. "s"
      mock("C4:MediaGetAll" .. namePlural, function(harness, driver)
        return locations(library(harness, driver)[kind])
      end, "1.6.0")
    end
    if kind == "Album" or kind == "Movie" then
      mock("C4:MediaRemoveAll" .. kind .. "s", function(harness, driver)
        library(harness, driver)[kind] = {}
      end, "1.6.0")
    end
  end
  -- DriverWorks #media-management-songs-interface-medialinksongtoalbum
  mock("C4:MediaLinkSongToAlbum", function(harness, driver, albumID, songID, track)
    local store = library(harness, driver)
    local album = store.Album[albumID]
    if album and store.Song[songID] then album.tracks[track] = songID end
  end, "1.6.0")
  -- DriverWorks #media-management-songs-interface-mediagetsongsforalbum
  local function songsForAlbum(harness, driver, albumID)
    local store = library(harness, driver)
    local album = store.Album[albumID]
    local result = {}
    for _, songID in pairs(album and album.tracks or {}) do
      local song = store.Song[songID]
      if song then result[songID] = song.location end
    end
    return result
  end
  mock("C4:MediaGetSongsforAlbum", songsForAlbum, "1.6.0")
  mock("C4:MediaGetSongsForAlbum", songsForAlbum, "1.6.0")
  -- DriverWorks Media Management Generic Interface.
  mock("C4:MediaSetDeviceContext", function(_, driver, id)
    driver.mediaContext = id ~= 0 and id or nil
  end, "1.6.0")
  mock("C4:MediaGetDeviceContext", function(_, driver)
    return driver.mediaContext or driver.id
  end, "1.6.0")
  mock("C4:MediaRemoveAllMedia", function(harness, driver)
    harness.media.libraries[driver.mediaContext or driver.id] = nil
  end, "1.6.0")
end

return media

local values = require("driverforge.harness.values")

local HTTP = {}
HTTP.__index = HTTP

local Transfer = {}
local versions = { Post = { 3, 0, 0 }, Put = { 3, 0, 0 }, OnHeaders = { 3, 0, 0 }, DownloadFile = { 3, 3, 1 } }
Transfer.__index = function(self, method)
  if not versions[method] or not values.older(self.http.harness.osVersion, versions[method]) then
    return Transfer[method]
  end
end

function HTTP.new(harness)
  return setmetatable({ harness = harness, requests = {}, active = {}, rules = {}, nextTicket = 0 }, HTTP)
end

local function matches(match, meta)
  if type(match) == "function" then
    return match(values.copy(meta))
  elseif type(match) == "table" then
    return (not match.method or match.method == meta.method) and (not match.url or match.url == meta.url)
  end
  return match == meta.url
end

local function activeRequests(self, driver)
  local ordered = {}
  for ticket = 1, self.nextTicket do
    local request = self.active[ticket]
    if request and (not driver or request.driver == driver) then
      ordered[#ordered + 1] = request
    end
  end
  return ordered
end

function HTTP:Requests()
  return values.copy(self.requests)
end

function HTTP:pending()
  local requests = {}
  for _, request in ipairs(activeRequests(self)) do
    requests[#requests + 1] = values.copy(request.meta)
  end
  return requests
end

function HTTP:schedule(request, delay, callback)
  local timer = self.harness.clock:schedule(request.driver, delay, callback)
  timer.internal = true
  return timer
end

function HTTP:clear(request)
  self.active[request.meta.ticket] = nil
  if request.responseTimer then
    request.responseTimer:Cancel()
  end
  if request.timeout then
    request.timeout:Cancel()
  end
end

local function bodyOf(response)
  return response.body or table.concat(response.chunks or {})
end

function HTTP:finish(request, responses, errorCode, message)
  self:clear(request)
  local transfer = request.transfer
  if transfer then
    if transfer.done then
      request.driver:invoke("url:OnDone", transfer.done, transfer, responses, errorCode, message)
    end
  else
    local response = responses[#responses] or {}
    local callback = request.callback or request.driver.env.ReceivedAsync
    if callback then
      request.driver:invoke("ReceivedAsync", callback, request.meta.ticket, response.body or "",
        response.code or 0, response.headers or {}, message)
    end
  end
end

local function requestHost(url)
  local scheme, host, uri = url:match("^(https?)://([^:/?#]+):?%d*([^?#]*)")
  return host and host:lower(), uri == "" and "/" or uri, scheme == "https"
end

local function usesCookies(options)
  return options.cookies_enable and options.cookies_use_jar ~= false
end

local function domainMatches(domain, host, wildcard)
  return domain == host or (wildcard and host:sub(-(#domain + 1)) == "." .. domain)
end

local function jarCookies(http, driver, url, options)
  local host, path, ssl = requestHost(url)
  local cookies = {}
  if not host or not usesCookies(options) then
    return
  end
  for domain, bucket in pairs(driver.httpCookies or {}) do
    for name, cookie in pairs(bucket) do
      local samePath = path == cookie.path or path:sub(1, #cookie.path + 1) == cookie.path .. "/" or cookie.path == "/"
      if domainMatches(domain, host, cookie.wildcard) and samePath and (not cookie.secure or ssl) and
        (cookie.expires == 0 or cookie.expires > http.harness:Now()) then
        cookies[#cookies + 1] = name .. "=" .. cookie.value
      end
    end
  end
  table.sort(cookies)
  return #cookies > 0 and table.concat(cookies, "; ") or nil
end

local function storeCookies(http, request, headers)
  local options = request.meta.options
  if not usesCookies(options) or options.cookies_save_to_jar == false then
    return
  end
  local host, path = requestHost(request.meta.url)
  if not host then
    return
  end
  local driver = request.driver
  for header, raw in pairs(headers) do
    if header:lower() == "set-cookie" then
      for _, line in ipairs(type(raw) == "table" and raw or { raw }) do
        local name, value, attrs = line:match("^%s*([^=;]+)=([^;]*)(.*)$")
        if name then
          local directory = path:match("^(.*)/") or ""
          local cookie = {
            domain = host, path = directory ~= "" and directory or "/", name = name,
            value = value, secure = false, wildcard = false, expires = 0,
          }
          for attribute in attrs:gmatch("[^;]+") do
            local key, setting = attribute:match("^%s*([^=%s]+)%s*=?%s*(.-)%s*$")
            key = key and key:lower()
            if key == "domain" and setting ~= "" then
              local domain = setting:lower():gsub("^%.", "")
              cookie.domain, cookie.wildcard = domain, true
            elseif key == "path" and setting:sub(1, 1) == "/" then
              cookie.path = setting
            elseif key == "secure" then
              cookie.secure = true
            elseif key == "max-age" and tonumber(setting) then
              cookie.expires = http.harness:Now() + tonumber(setting)
            end
          end
          if domainMatches(cookie.domain, host, cookie.wildcard) then
            driver.httpCookies = driver.httpCookies or {}
            local bucket = driver.httpCookies[cookie.domain] or {}
            driver.httpCookies[cookie.domain] = bucket
            bucket[name] = (cookie.expires == 0 or cookie.expires > http.harness:Now()) and cookie or nil
          end
        end
      end
    end
  end
end

local function responseFixture(spec)
  if spec.responses then
    return spec.responses
  end
  return { spec }
end

function HTTP:deliver(request, spec, failure)
  local responses = {}
  if failure then
    self:finish(request, responses, failure.code, failure.message)
    return
  end
  request.delivering = true
  local transfer = request.transfer
  local function callback(name, handler, ...)
    local abort = handler and request.driver:invoke(name, handler, transfer, ...)
    return abort == true or request.cancelled
  end
  for _, item in ipairs(responseFixture(spec)) do
    local response = { code = item.code or 200, headers = values.copy(item.headers or {}) }
    responses[#responses + 1] = response
    storeCookies(self, request, response.headers)
    if request.meta.download then
      if response.code < 400 then
        local written, message = self.harness.files:download(request.driver, request.meta.download, bodyOf(item))
        if not written then
          self:finish(request, responses, 23, message)
          return
        end
      end
    elseif transfer then
      if callback("url:OnHeaders", transfer.headers, response) then
        request.cancelled = true
        break
      end
      if transfer.chunk then
        for _, chunk in ipairs(item.chunks or { item.body or "" }) do
          if callback("url:OnBodyChunk", transfer.chunk, response, chunk) then
            request.cancelled = true
            break
          end
        end
      else
        response.body = bodyOf(item)
      end
      if request.cancelled or callback("url:OnBody", transfer.body, response) then
        request.cancelled = true
        break
      end
    else
      response.body = bodyOf(item)
    end
    if request.meta.options.fail_on_error and response.code >= 400 then
      self:finish(request, responses, 22, "HTTP response code " .. tostring(response.code))
      return
    end
  end
  self:finish(request, responses, request.cancelled and -1 or 0)
end

function HTTP:queue(request, spec, failure, delay)
  request.responseTimer = self:schedule(request, delay or 0, function()
    self:deliver(request, spec, failure)
  end)
end

function HTTP:rule(match, spec, failure, delay)
  assert(type(match) == "string" or type(match) == "table" or type(match) == "function", "invalid HTTP match")
  assert(delay == nil or (type(delay) == "number" and delay >= 0 and delay < math.huge), "invalid HTTP delay")
  for _, request in ipairs(activeRequests(self)) do
    if not request.responseTimer and not request.delivering and matches(match, request.meta) then
      self:queue(request, spec, failure, delay)
      return
    end
  end
  self.rules[#self.rules + 1] = { match = match, spec = spec, failure = failure, delay = delay }
end

function HTTP:Respond(match, spec)
  assert(type(spec) == "table", "HTTP response must be a table")
  self:rule(match, values.copy(spec), nil, spec.delay)
end

function HTTP:Fail(match, failure)
  failure = type(failure) == "table" and failure or { message = failure }
  self:rule(match, nil, { code = failure.code or 7, message = failure.message or "HTTP connection failed" }, failure.delay)
end

function HTTP:start(driver, method, url, options, arguments)
  assert(type(url) == "string", "HTTP request requires a URL")
  self.nextTicket = self.nextTicket + 1
  local headers = values.copy(arguments.headers or {})
  local cookie = jarCookies(self, driver, url, options)
  if cookie and not headers.Cookie and not headers.cookie then
    headers.Cookie = cookie
  end
  local meta = {
    ticket = self.nextTicket, device = driver.id, method = method, url = url,
    headers = headers, data = arguments.data, options = values.copy(options),
    download = arguments.download,
  }
  local request = { driver = driver, meta = meta, callback = arguments.callback, transfer = arguments.transfer }
  if request.transfer then
    request.transfer.request = request
  end
  self.requests[#self.requests + 1] = meta
  self.active[meta.ticket] = request
  for i, rule in ipairs(self.rules) do
    if matches(rule.match, meta) then
      table.remove(self.rules, i)
      self:queue(request, rule.spec, rule.failure, rule.delay)
      break
    end
  end
  local seconds = options.timeout
  if seconds == nil and not values.older(self.harness.osVersion, { 2, 9, 0 }) then
    seconds = 300
  end
  if seconds and seconds > 0 then
    request.timeout = self:schedule(request, seconds * 1000, function()
      self:finish(request, {}, 28, "operation timed out")
    end)
  end
  return meta.ticket
end

function HTTP:cancel(driver, ticket)
  local request = self.active[ticket]
  if request and request.driver == driver then
    self:clear(request)
    return true
  end
  return false
end

function HTTP:reset(driver)
  for _, request in ipairs(activeRequests(self, driver)) do
    self:clear(request)
  end
  driver.httpCookies, driver.httpOptions = {}, {}
end

local function option(transfer, key, value)
  assert(not transfer.request, "cannot change options for a started HTTP transfer")
  transfer.options[key] = value
end

-- DriverWorks #url-interface-setoption
function Transfer:SetOption(key, value)
  option(self, key, value)
  return self
end

-- DriverWorks #url-interface-setoptions
function Transfer:SetOptions(options)
  for key, value in pairs(options) do
    option(self, key, value)
  end
  return self
end

local function handler(transfer, name, callback)
  assert(not transfer.request, "cannot change callbacks for a started HTTP transfer")
  assert(type(callback) == "function", "expected an HTTP callback")
  transfer[name] = callback
  return transfer
end

-- DriverWorks #url-interface-ondone
function Transfer:OnDone(callback) return handler(self, "done", callback) end
-- DriverWorks #url-interface-onheaders
function Transfer:OnHeaders(callback) return handler(self, "headers", callback) end
-- DriverWorks #url-interface-onbody
function Transfer:OnBody(callback) return handler(self, "body", callback) end
-- DriverWorks #url-interface-onbodychunk
function Transfer:OnBodyChunk(callback) return handler(self, "chunk", callback) end

function Transfer:start(method, url, data, headers, download)
  assert(not self.request, "HTTP transfers cannot be reused")
  self.http:start(self.driver, method, url, self.options,
    { data = data, headers = headers, download = download, transfer = self })
  return self
end

-- DriverWorks #url-interface-get
function Transfer:Get(url, headers) return self:start("GET", url, nil, headers) end
-- DriverWorks #url-interface-post
function Transfer:Post(url, data, headers) return self:start("POST", url, data, headers) end
-- DriverWorks #url-interface-put
function Transfer:Put(url, data, headers) return self:start("PUT", url, data, headers) end
-- DriverWorks #url-interface-delete
function Transfer:Delete(url, headers) return self:start("DELETE", url, nil, headers) end
-- DriverWorks #url-interface-custom
function Transfer:Custom(url, method, data, headers) return self:start(method, url, data, headers) end
-- DriverWorks #url-interface-downloadfile
function Transfer:DownloadFile(url, filename, subdir, headers)
  self:start("GET", url, nil, headers, { filename = filename, subdir = subdir })
end
-- DriverWorks #url-interface-ticketid
function Transfer:TicketId()
  local id = self.request and self.request.meta.ticket
  return self.http.active[id] and id or 0
end
-- DriverWorks #url-interface-cancel
function Transfer:Cancel()
  if self:TicketId() ~= 0 then
    local request = self.request
    request.cancelled = true
    if not request.delivering then
      if request.responseTimer then request.responseTimer:Cancel() end
      if request.timeout then request.timeout:Cancel() end
      self.http:queue(request, nil, { code = -1 }, 0)
    end
  end
  return self
end

local function legacy(harness, driver, method, url, data, headers, failOnHTTPError, callback)
  local options = values.copy(driver.httpOptions or {})
  options.fail_on_error = failOnHTTPError ~= false
  return harness.http:start(driver, method, url, options,
    { data = data, headers = headers, callback = callback })
end

function HTTP.register(mock)
  -- DriverWorks #url-interface
  mock("C4:url", function(harness, driver)
    return setmetatable({ http = harness.http, driver = driver, options = values.copy(driver.httpOptions or {}) }, Transfer)
  end, "2.10.5")
  -- DriverWorks legacy signatures documented by the URL Interface and #web-service-interface-urlcancel.
  mock("C4:urlGet", function(harness, driver, url, headers, failOnHTTPError, callback)
    return legacy(harness, driver, "GET", url, nil, headers, failOnHTTPError, callback)
  end, "1.6.0")
  mock("C4:urlPost", function(harness, driver, url, data, ...)
    return legacy(harness, driver, "POST", url, data, ...)
  end, "1.6.0")
  mock("C4:urlPut", function(harness, driver, url, data, ...)
    return legacy(harness, driver, "PUT", url, data, ...)
  end)
  mock("C4:urlDelete", function(harness, driver, url, headers, ...)
    return legacy(harness, driver, "DELETE", url, nil, headers, ...)
  end)
  mock("C4:urlCustom", function(harness, driver, url, method, data, ...)
    return legacy(harness, driver, method, url, data, ...)
  end)
  -- DriverWorks #web-service-interface-urlsettimeout
  mock("C4:urlSetTimeout", function(_, driver, seconds)
    driver.httpOptions.timeout = seconds
  end, "1.6.0")
  -- DriverWorks #web-service-interface-urlsetproxy
  mock("C4:urlSetProxy", function(_, driver, address, port, username, password)
    driver.httpOptions.proxy = { address = address, port = port, username = username, password = password }
  end, "1.6.0")
  -- DriverWorks #web-service-interface-urlsetoption
  mock("C4:urlSetOption", function(_, driver, key, value)
    local options = driver.httpOptions
    if key == "max_host_connections" and type(value) == "number" and value % 1 == 0 and value >= 1 and value <= 5 then
      options[key] = value
      if value ~= 1 then options.pipelining = false end
    elseif key == "pipelining" then
      options.pipelining = not not value
      if value then options.max_host_connections = 1 end
    end
  end, "2.8.1")
  -- DriverWorks #web-service-interface-urlgetoption
  mock("C4:urlGetOption", function(_, driver, key)
    return driver.httpOptions[key]
  end, "2.9.0")
  -- DriverWorks #web-service-interface-urlcancel
  mock("C4:urlCancel", function(harness, driver, ticket) return harness.http:cancel(driver, ticket) end, "2.7.0")
  -- DriverWorks #web-service-interface-urlcancelall
  mock("C4:urlCancelAll", function(harness, driver)
    local tickets = {}
    for _, request in ipairs(activeRequests(harness.http, driver)) do
      tickets[#tickets + 1] = request.meta.ticket
      harness.http:clear(request)
    end
    return tickets
  end, "2.8.1")
  -- DriverWorks #web-service-interface-urlgettickets
  mock("C4:urlGetTickets", function(harness, driver)
    local tickets = {}
    for _, request in ipairs(activeRequests(harness.http, driver)) do
      tickets[#tickets + 1] = request.meta.ticket
    end
    return tickets
  end, "2.8.1")
  -- DriverWorks #web-service-interface-urlgetcookies
  mock("C4:urlGetCookies", function(_, driver, domain)
    local cookies = driver.httpCookies or {}
    return values.copy(domain and { [domain] = cookies[domain] } or cookies)
  end, "2.9.0")
  -- DriverWorks #web-service-interface-urlgetcookiesfordomain
  mock("C4:urlGetCookiesForDomain", function(_, driver, domain)
    return values.copy((driver.httpCookies or {})[domain] or {})
  end, "2.9.0")
  -- DriverWorks #web-service-interface-urlclearcookies
  mock("C4:urlClearCookies", function(_, driver)
    local count = 0
    for _, cookies in pairs(driver.httpCookies or {}) do
      for _ in pairs(cookies) do count = count + 1 end
    end
    driver.httpCookies = {}
    return count
  end, "2.9.0")
  -- DriverWorks #web-service-interface-urlclearsessioncookies
  mock("C4:urlClearSessionCookies", function(_, driver)
    local count = 0
    for domain, cookies in pairs(driver.httpCookies or {}) do
      for name, cookie in pairs(cookies) do
        if cookie.expires == 0 then
          cookies[name] = nil
          count = count + 1
        end
      end
      if not next(cookies) then driver.httpCookies[domain] = nil end
    end
    return count
  end, "2.9.0")
end

return HTTP

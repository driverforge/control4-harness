local openssl = require("openssl")

local certificates = {}

local function reply(driver, method, ...)
  local data = (driver.options.certificateReplies or {})[method]
  if type(data) == "function" then
    return data(...)
  end
  if type(data) == "table" then
    return unpack(data, 1, data.n or #data)
  end
  return nil, "configure Load.certificateReplies." .. method .. " for this operation"
end

function certificates.register(mock)
  -- DriverWorks #encryption-interface-loadpkcs12
  mock("C4:LoadPKCS12", function(harness, driver, filename, password)
    local data = harness.files:read(driver, filename)
    if not data then
      return false, "PKCS#12 file not found"
    end
    local ok, container = pcall(openssl.pkcs12.read, data, password)
    if not ok or not container or not container.cert or not container.pkey then
      return false, "could not read certificate or key from PKCS#12 file"
    end
    return true, container.cert:export("pem"), container.pkey:export("pem")
  end, "3.1.2")
  -- DriverWorks #encryption-interface-writepkcs12
  mock("C4:WritePKCS12", function(harness, driver, filename, ...)
    local contents, message = reply(driver, "WritePKCS12", filename, ...)
    if type(contents) ~= "string" then
      return false, message or "expected PKCS#12 fixture bytes"
    end
    local success, errorMessage = harness.files:write(driver, filename, nil, contents)
    if not success then
      return false, errorMessage
    end
    return true
  end, "3.1.2")
  -- DriverWorks #encryption-interface-generatecsr_rsa
  mock("C4:GenerateCSR_RSA", function(_, driver, ...)
    return reply(driver, "GenerateCSR_RSA", ...)
  end, "3.1.2")
  -- DriverWorks #encryption-interface-generatecsr_ecc
  mock("C4:GenerateCSR_ECC", function(_, driver, ...)
    return reply(driver, "GenerateCSR_ECC", ...)
  end, "3.1.2")
end

local attachmentCallbacks = {
  bytes = "GetNotificationAttachmentBytes",
  file = "GetNotificationAttachmentFile",
  url = "GetNotificationAttachmentURL",
}

function certificates.attachment(driver, source, ...)
  -- DriverWorks Notification Interface: GetNotificationAttachment{Bytes,File,URL}.
  local name = assert(attachmentCallbacks[source], "attachment source must be bytes, file or url")
  return driver:handler(name, ...)
end

return certificates

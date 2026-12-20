local lxp = require("lxp")

local xml = {}

function xml.parse(source)
  local stack, root = {}, nil
  local parser = lxp.new({
    StartDoctypeDecl = function() error("DOCTYPE is unsupported", 0) end,
    StartElement = function(reader, name, rawAttributes)
      local attributes = {}
      for _, key in ipairs(rawAttributes) do
        attributes[key] = rawAttributes[key]
      end
      local _, _, byte = reader:pos()
      local node = {
        Name = name,
        Attributes = attributes,
        ChildNodes = {},
        fragments = {},
        start = byte,
        content = byte + reader:getcurrentbytecount(),
      }
      local parent = stack[#stack]
      if parent then
        parent.ChildNodes[#parent.ChildNodes + 1] = node
      else
        root = node
      end
      stack[#stack + 1] = node
    end,
    EndElement = function(reader)
      local _, _, byte = reader:pos()
      local node = table.remove(stack)
      node.Value = table.concat(node.fragments)
      node.inner = source:sub(node.content, byte - 1)
      node.outer = source:sub(node.start, byte + reader:getcurrentbytecount() - 1)
      node.fragments, node.start, node.content = nil, nil, nil
    end,
    CharacterData = function(_, data)
      local node = stack[#stack]
      if node then
        node.fragments[#node.fragments + 1] = data
      end
    end,
  })
  local ok, result, message, line, column = pcall(function()
    local parsed, err, row, col = parser:parse(source)
    if not parsed then
      return nil, err, row, col
    end
    return parser:parse()
  end)
  -- Expat may still be mid-document after an error. close frees the parser
  -- and can itself raise when called on an unfinished parse.
  pcall(parser.close, parser)
  if not ok then
    return nil, tostring(result)
  end
  if not result then
    return nil, string.format("%s at %d:%d", message, line, column)
  end
  return root
end

function xml.child(node, name)
  for _, child in ipairs(node and node.ChildNodes or {}) do
    if child.Name == name then
      return child
    end
  end
end

function xml.text(node, name)
  local child = xml.child(node, name)
  return child and child.Value
end

function xml.driverNode(node)
  local children = {}
  for i, child in ipairs(node.ChildNodes) do
    children[i] = xml.driverNode(child)
  end
  return { Name = node.Name, Value = node.Value, Attributes = node.Attributes, ChildNodes = children }
end

local entities = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }

function xml.escape(text)
  return (text:gsub("[&<>]", entities))
end

-- DriverWorks driver properties and connections XML.
function xml.driver(path)
  if not path then
    return nil, {}, {}
  end
  local values = require("driverforge.harness.values")
  local node, message = xml.parse(assert(values.read(path)))
  assert(node, path .. ": " .. (message or "missing root"))
  assert(node.Name == "devicedata", path .. ": expected <devicedata>")

  local properties, bindings = {}, {}
  local config = xml.child(node, "config")
  local propertyList = xml.child(config, "properties")
  for _, property in ipairs(propertyList and propertyList.ChildNodes or {}) do
    local name = xml.text(property, "name")
    if property.Name == "property" and name then
      properties[name] = xml.text(property, "default") or ""
    end
  end
  local connections = xml.child(node, "connections")
  for _, connection in ipairs(connections and connections.ChildNodes or {}) do
    local id = tonumber(xml.text(connection, "id"))
    if connection.Name == "connection" and id then
      local classes = {}
      local classList = xml.child(connection, "classes")
      for _, class in ipairs(classList and classList.ChildNodes or {}) do
        local name = xml.text(class, "classname")
        if name then
          classes[#classes + 1] = name
        end
      end
      bindings[id] = {
        name = xml.text(connection, "connectionname"),
        kind = connection.Attributes.proxybindingid and "PROXY" or xml.text(connection, "type"),
        consumer = (xml.text(connection, "consumer") or ""):lower() == "true",
        classes = classes,
        address = xml.text(connection, "address"),
      }
    end
  end
  local proxies = xml.child(node, "proxies")
  for i, proxy in ipairs(proxies and proxies.ChildNodes or {}) do
    if proxy.Name == "proxy" then
      local id = tonumber(proxy.Attributes.proxybindingid) or (5000 + i)
      bindings[id] = bindings[id] or { consumer = false, classes = {} }
      bindings[id].kind = "PROXY"
      bindings[id].proxyName = proxy.Value
    end
  end
  return node, properties, bindings
end

return xml

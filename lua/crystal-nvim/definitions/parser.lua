local M = {}

M.declaration_kinds = {
  module_def = "module",
  class_def = "class",
  struct_def = "struct",
  enum_def = "enum",
  lib_def = "lib",
  union_def = "union",
  annotation_def = "annotation",
  method_def = "method",
  macro_def = "macro",
  fun_def = "fun",
  top_level_fun_def = "fun",
  alias = "alias",
  alias_def = "alias",
  type_declaration = "variable",
  const_assign = "constant",
  assign = "variable",
}

M.scope_kinds = {
  module = true,
  class = true,
  struct = true,
  enum = true,
  lib = true,
  union = true,
  annotation = true,
}

local routine_kinds = { method = true, macro = true, fun = true }

function M.normalize(name)
  local normalized = vim.trim(name:gsub("^::", ""):gsub("%b()", ""):gsub("%.$", ""))
  if normalized:match("^[A-Z][%w_:]*%?$") then
    return normalized:sub(1, -2)
  end
  return normalized
end

function M.type_names(text)
  local names = {}
  for part in text:gsub("%b()", ""):gmatch("[^|]+") do
    part = vim.trim(part)
    local name = part == "self" and "self" or part:match("^:*([A-Z][%w_:]*)")
    if name and name ~= "Nil" then
      table.insert(names, name)
    end
  end
  return names
end

function M.join_scope(scope, name)
  if name:find("::", 1, true) then
    return name
  end
  return scope and scope ~= "" and scope .. "::" .. name or name
end

function M.new_index(with_paths)
  return { symbols = {}, by_full = {}, by_name = {}, by_path = with_paths and {} or nil }
end

local function append(map, key, value)
  map[key] = map[key] or {}
  table.insert(map[key], value)
end

local function add_to_index(index, symbol)
  table.insert(index.symbols, symbol)
  append(index.by_name, symbol.name, symbol)
  if symbol.kind ~= "parameter" then
    append(index.by_full, symbol.full_name, symbol)
  end
  if index.by_path then
    local file = index.by_path[symbol.path] or { scopes = {}, routines = {} }
    index.by_path[symbol.path] = file
    if M.scope_kinds[symbol.kind] then
      table.insert(file.scopes, symbol)
    elseif routine_kinds[symbol.kind] then
      table.insert(file.routines, symbol)
    end
  end
end

local function duplicate(index, symbol)
  local existing = symbol.kind == "parameter" and index.by_name[symbol.name] or index.by_full[symbol.full_name]
  for _, other in ipairs(existing or {}) do
    if
      other.path == symbol.path
      and other.row == symbol.row
      and other.col == symbol.col
      and other.kind == symbol.kind
    then
      return true
    end
  end
  return false
end

function M.merge(index, file_index, deduplicate)
  for _, symbol in ipairs(file_index.symbols) do
    if not (deduplicate and duplicate(index, symbol)) then
      add_to_index(index, symbol)
    end
  end
end

local function text(node, source)
  return vim.treesitter.get_node_text(node, source)
end

local function full_name_for(node, source, kind, owner, name)
  if kind == "method" then
    local receiver = node:field("class")[1]
    local receiver_name = receiver and M.normalize(text(receiver, source)) or owner
    if receiver_name == "self" then
      receiver_name = owner
    elseif receiver_name and receiver_name ~= owner and not receiver_name:find("::", 1, true) then
      receiver_name = M.join_scope(owner, receiver_name)
    end
    return receiver_name and receiver_name .. "." .. name or name
  elseif kind == "macro" or kind == "fun" then
    return owner and owner .. "." .. name or name
  end
  return M.join_scope(owner, name)
end

local function add_symbol(index, node, source, path, kind, owner, routine, visibility)
  local field = (kind == "constant" or kind == "variable") and "lhs" or "name"
  local name_node = node:field(field)[1] or (kind == "variable" and node:field("var")[1])
  local name = name_node and M.normalize(text(name_node, source)) or ""
  if name == "" then
    return nil
  end

  local sr, sc, er, ec = node:range()
  local symbol = {
    name = name,
    full_name = full_name_for(node, source, kind, owner, name),
    kind = kind,
    owner = owner,
    path = path,
    row = sr,
    col = sc,
    end_row = er,
    end_col = ec,
    routine = routine,
    preview = vim.trim(text(node, source):match("[^\r\n]+") or name),
  }
  if kind == "method" then
    symbol.visibility = visibility or "public"
    symbol.class_method = node:field("class")[1] ~= nil
    for _, type in ipairs(node:field("type")) do
      if type:named() then
        symbol.return_types = M.type_names(text(type, source))
      end
    end
  end
  local superclass = kind == "class" and node:field("superclass")[1]
  if superclass then
    symbol.superclass = M.normalize(text(superclass, source))
  end
  if kind == "variable" then
    local rhs = node:field("rhs")[1]
    local value = rhs and vim.trim(text(rhs, source):match("[^\r\n]*")) or ""
    symbol.value_type = value:match("^([A-Z][%w_:]*)%.new%f[%W]")
    symbol.value_expr = value ~= "" and value:sub(1, 200) or nil
    local type = node:field("type")[1]
    if type then
      symbol.value_types = M.type_names(text(type, source))
      symbol.value_type = symbol.value_types[1] or symbol.value_type
    end
  end
  add_to_index(index, symbol)
  return symbol
end

local function add_mixin(index, node, source, path, owner)
  local target = node:named_child(0)
  if not target then
    return
  end
  local kind = node:type()
  local name = M.normalize(text(target, source))
  local sr, sc, er, ec = node:range()
  add_to_index(index, {
    name = name,
    full_name = owner .. "::" .. kind .. ":" .. name,
    kind = kind,
    owner = owner,
    path = path,
    row = sr,
    col = sc,
    end_row = er,
    end_col = ec,
    preview = kind .. " " .. name,
  })
end

local function parameter_list_start(header, method)
  local _, keyword_end = header:find("def%s+", method.col + 1)
  if not keyword_end then
    return nil
  end
  local search = keyword_end + 1
  while true do
    local name_start, name_end = header:find(method.name, search, true)
    if not name_start then
      break
    end
    local paren = header:match("^[?!]?%s*()%(", name_end + 1)
    if paren then
      return paren
    end
    search = name_start + 1
  end
  return header:find("(", keyword_end + 1, true)
end

local opening = { ["("] = true, ["["] = true, ["{"] = true }
local closing = { [")"] = true, ["]"] = true, ["}"] = true }

local function parameter_segments(lines, row, paren)
  local segments = {}
  local current
  local depth = 0
  local quote
  local escaped = false
  for line_row = row, #lines - 1 do
    local line = lines[line_row + 1]
    for position = line_row == row and paren or 1, #line do
      local char = line:sub(position, position)
      local separator = false
      if quote then
        if escaped then
          escaped = false
        elseif char == "\\" then
          escaped = true
        elseif char == quote then
          quote = nil
        end
      elseif char == '"' or char == "'" then
        quote = char
      elseif char == "#" then
        break
      elseif opening[char] then
        depth = depth + 1
        separator = depth == 1
      elseif closing[char] then
        depth = depth - 1
        if depth == 0 then
          table.insert(segments, current)
          return segments
        end
      elseif char == "," and depth == 1 then
        table.insert(segments, current)
        separator = true
      end
      if separator then
        current = { text = "", positions = {} }
      elseif current then
        current.text = current.text .. char
        table.insert(current.positions, { line_row, position - 1 })
      end
    end
    if current then
      current.text = current.text .. " "
      table.insert(current.positions, { line_row, #line })
    end
  end
  return {}
end

local function parameter_name(segment)
  local _, prefix_end = segment:find("^%s*[*&]*%s*")
  local name_start, name_end = segment:find("^[a-z_][%w_]*", prefix_end + 1)
  if not name_start then
    return nil
  end
  local internal_start, internal_end = segment:find("^%s+[a-z_][%w_]*", name_end + 1)
  if internal_start then
    name_start = segment:find("[a-z_]", internal_start)
    name_end = internal_end
  end
  return segment:sub(name_start, name_end), name_start
end

local function add_parameters(index, method, lines)
  local header = lines[method.row + 1] or ""
  local paren = parameter_list_start(header, method)
  if not paren then
    return
  end
  for _, segment in ipairs(parameter_segments(lines, method.row, paren)) do
    local name, start = parameter_name(segment.text)
    if name then
      local row, col = unpack(segment.positions[start])
      local restriction = segment.text:sub(start + #name):match("^%s*:%s*([^=]+)")
      local value_types = restriction and M.type_names(restriction)
      add_to_index(index, {
        name = name,
        full_name = method.full_name .. "." .. name,
        kind = "parameter",
        owner = method.full_name,
        path = method.path,
        row = row,
        col = col,
        end_row = row,
        end_col = col + #name,
        routine = method,
        value_types = value_types and #value_types > 0 and value_types or nil,
        value_type = value_types and value_types[1],
        preview = vim.trim(lines[row + 1] or header),
      })
    end
  end
end

function M.available()
  return (pcall(vim.treesitter.language.inspect, "crystal"))
end

function M.parse(source, path)
  local index = M.new_index()
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "crystal")
  local tree = ok and parser:parse()[1]
  if not tree then
    return index, false
  end
  local lines = vim.split(source, "\n", { plain = true })

  local function visit(node, owner, routine, visibility)
    local node_type = node:type()
    local kind = M.declaration_kinds[node_type]
    local symbol = kind and add_symbol(index, node, source, path, kind, owner, routine, visibility)
    if (node_type == "include" or node_type == "extend") and owner then
      add_mixin(index, node, source, path, owner)
    end
    if symbol and kind == "method" then
      add_parameters(index, symbol, lines)
    end
    local child_owner = symbol and M.scope_kinds[kind] and symbol.full_name or owner
    local child_routine = symbol and routine_kinds[kind] and symbol or routine
    local modifier = node_type == "visibility_modifier" and node:field("visibility")[1]
    local child_visibility = modifier and text(modifier, source) or visibility
    for child in node:iter_children() do
      visit(child, child_owner, child_routine, child_visibility)
    end
  end

  visit(tree:root())
  return index, true
end

local function routine_id(symbol)
  return string.format("%s:%d:%d:%s", symbol.path, symbol.row, symbol.col, symbol.kind)
end

function M.store(index)
  local symbols = {}
  for _, symbol in ipairs(index.symbols) do
    local stored = vim.tbl_extend("force", {}, symbol)
    stored.routine = nil
    stored.routine_id = symbol.routine and routine_id(symbol.routine)
    table.insert(symbols, stored)
  end
  return symbols
end

function M.restore(symbols)
  local index = M.new_index()
  local routines = {}
  for _, symbol in ipairs(symbols) do
    add_to_index(index, symbol)
    if routine_kinds[symbol.kind] then
      routines[routine_id(symbol)] = symbol
    end
  end
  for _, symbol in ipairs(symbols) do
    if symbol.routine_id then
      symbol.routine = routines[symbol.routine_id]
      symbol.routine_id = nil
    end
  end
  return index
end

return M

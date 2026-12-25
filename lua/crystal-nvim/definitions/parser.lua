local M = {}

local declaration_kinds = {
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

local scope_kinds = {
  module = true,
  class = true,
  struct = true,
  enum = true,
  lib = true,
  union = true,
  annotation = true,
}

local function normalize_name(name)
  return vim.trim(name:gsub("^::", ""):gsub("%b()", ""):gsub("%?$", ""):gsub("%.$", ""))
end

local function join_scope(scope, name)
  if name:find("::", 1, true) then
    return name
  end
  return scope and scope ~= "" and scope .. "::" .. name or name
end

local function new_index(with_paths)
  return { symbols = {}, by_full = {}, by_name = {}, by_path = with_paths and {} or nil }
end

local function routine_id(symbol)
  return string.format("%s:%d:%d:%s", symbol.path, symbol.row, symbol.col, symbol.kind)
end

local function add_to_index(index, symbol, include_full_name)
  table.insert(index.symbols, symbol)
  index.by_name[symbol.name] = index.by_name[symbol.name] or {}
  table.insert(index.by_name[symbol.name], symbol)
  if include_full_name ~= false then
    index.by_full[symbol.full_name] = index.by_full[symbol.full_name] or {}
    table.insert(index.by_full[symbol.full_name], symbol)
  end
  if index.by_path then
    local path = index.by_path[symbol.path] or { scopes = {}, routines = {} }
    index.by_path[symbol.path] = path
    if scope_kinds[symbol.kind] then
      table.insert(path.scopes, symbol)
    elseif symbol.kind == "method" or symbol.kind == "macro" or symbol.kind == "fun" then
      table.insert(path.routines, symbol)
    end
  end
end

local function add_symbol(index, node, source, path, kind, owner, routine, visibility)
  local field = (kind == "constant" or kind == "variable") and "lhs" or "name"
  local name_node = node:field(field)[1] or (kind == "variable" and node:field("var")[1])
  if not name_node then
    return nil
  end

  local name = normalize_name(vim.treesitter.get_node_text(name_node, source))
  if name == "" then
    return nil
  end

  local full_name
  if kind == "method" then
    local receiver = node:field("class")[1]
    local receiver_name = receiver and normalize_name(vim.treesitter.get_node_text(receiver, source)) or owner
    if receiver_name == "self" then
      receiver_name = owner
    elseif receiver_name and receiver_name ~= owner and not receiver_name:find("::", 1, true) then
      receiver_name = join_scope(owner, receiver_name)
    end
    full_name = receiver_name and receiver_name .. "." .. name or name
  elseif kind == "macro" or kind == "fun" then
    full_name = owner and owner .. "." .. name or name
  else
    full_name = join_scope(owner, name)
  end

  local sr, sc, er, ec = node:range()
  local preview = vim.treesitter.get_node_text(node, source):match("[^\r\n]+") or name
  local symbol = {
    name = name,
    full_name = full_name,
    kind = kind,
    owner = owner,
    path = path,
    row = sr,
    col = sc,
    end_row = er,
    end_col = ec,
    routine = routine,
    preview = vim.trim(preview),
  }
  if kind == "method" then
    symbol.visibility = visibility or "public"
    symbol.class_method = node:field("class")[1] ~= nil
  end
  local superclass = kind == "class" and node:field("superclass")[1]
  if superclass then
    symbol.superclass = normalize_name(vim.treesitter.get_node_text(superclass, source))
  end
  if kind == "variable" then
    local rhs = node:field("rhs")[1]
    local value = rhs and vim.treesitter.get_node_text(rhs, source) or ""
    symbol.value_type = value:match("^%s*([A-Z][%w_:]*)%.new%f[%W]")
    local type = node:field("type")[1]
    if type then
      symbol.value_types = {}
      for value_type in vim.treesitter.get_node_text(type, source):gmatch("[A-Z][%w_:]*") do
        table.insert(symbol.value_types, normalize_name(value_type))
      end
      symbol.value_type = symbol.value_types[1] or symbol.value_type
    end
  end
  add_to_index(index, symbol)
  return symbol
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

local function parameter_segments(lines, row, paren)
  local segments = {}
  local current
  local depth = 0
  local quote
  local escaped = false
  local closing = { [")"] = true, ["]"] = true, ["}"] = true }
  local opening = { ["("] = true, ["["] = true, ["{"] = true }
  for line_row = row, #lines - 1 do
    local line = lines[line_row + 1]
    local first = line_row == row and paren or 1
    for position = first, #line do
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
      elseif char == "\"" or char == "'" then
        quote = char
      elseif char == "#" then
        break
      elseif opening[char] then
        depth = depth + 1
        if depth == 1 then
          current = { text = "", positions = {} }
          separator = true
        end
      elseif closing[char] then
        depth = depth - 1
        if depth == 0 then
          table.insert(segments, current)
          return segments
        end
      elseif char == "," and depth == 1 then
        table.insert(segments, current)
        current = { text = "", positions = {} }
        separator = true
      end
      if current and not separator then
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

local function parameter_name(text)
  local _, prefix_end = text:find("^%s*[*&]*%s*")
  local name_start, name_end = text:find("^[a-z_][%w_]*", prefix_end + 1)
  if not name_start then
    return nil
  end
  local internal_start, internal_end = text:find("^%s+[a-z_][%w_]*", name_end + 1)
  if internal_start then
    name_start = text:find("[a-z_]", internal_start)
    name_end = internal_end
  end
  return text:sub(name_start, name_end), name_start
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
      local position = segment.positions[start]
      local row, col = position[1], position[2]
      local symbol = {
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
        preview = vim.trim(lines[row + 1] or header),
      }
      add_to_index(index, symbol, false)
    end
  end
end

local function parse_source(index, source, path)
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "crystal")
  if not ok then
    return false
  end
  local lines = vim.split(source, "\n", { plain = true })
  local tree = parser:parse()[1]
  if not tree then
    return false
  end

  local function visit(node, owner, routine, visibility)
    local kind = declaration_kinds[node:type()]
    local symbol = kind and add_symbol(index, node, source, path, kind, owner, routine, visibility)
    if (node:type() == "include" or node:type() == "extend") and owner then
      local target = node:named_child(0)
      if target then
        local name = normalize_name(vim.treesitter.get_node_text(target, source))
        add_to_index(index, {
          name = name,
          full_name = owner .. "::" .. node:type() .. ":" .. name,
          kind = node:type(),
          owner = owner,
          path = path,
          row = select(1, node:range()),
          col = select(2, node:range()),
          end_row = select(3, node:range()),
          end_col = select(4, node:range()),
          preview = node:type() .. " " .. name,
        })
      end
    end
    if symbol and kind == "method" then
      add_parameters(index, symbol, lines)
    end
    local child_owner = symbol and scope_kinds[kind] and symbol.full_name or owner
    local child_routine = symbol and (kind == "method" or kind == "macro" or kind == "fun") and symbol or routine

    local modifier = node:type() == "visibility_modifier" and node:field("visibility")[1]
    local child_visibility = modifier and vim.treesitter.get_node_text(modifier, source) or visibility
    for child in node:iter_children() do
      visit(child, child_owner, child_routine, child_visibility)
    end
  end

  visit(tree:root(), nil)
  return true
end

local function parse_file(source, path)
  local index = new_index()
  return index, parse_source(index, source, path)
end

local function restore_index(symbols)
  local index = new_index()
  local routines = {}
  local pending = {}
  for _, stored in ipairs(symbols) do
    local symbol = stored
    local id = symbol.routine_id
    symbol.routine_id = nil
    add_to_index(index, symbol, symbol.kind ~= "parameter")
    if symbol.kind == "method" or symbol.kind == "macro" or symbol.kind == "fun" then
      routines[routine_id(symbol)] = symbol
    end
    if id then
      table.insert(pending, { symbol = symbol, routine_id = id })
    end
  end
  for _, item in ipairs(pending) do
    item.symbol.routine = routines[item.routine_id]
  end
  return index
end

local function stored_symbols(index)
  local symbols = {}
  for _, symbol in ipairs(index.symbols) do
    local stored = {}
    for key, value in pairs(symbol) do
      stored[key] = value
    end
    stored.routine_id = symbol.routine and routine_id(symbol.routine) or nil
    stored.routine = nil
    table.insert(symbols, stored)
  end
  return symbols
end

local function add_symbols(index, file_index, deduplicate)
  for _, symbol in ipairs(file_index.symbols) do
    local duplicate = false
    if deduplicate then
      local existing_symbols = (symbol.kind == "parameter" and index.by_name[symbol.name] or index.by_full[symbol.full_name]) or {}
      for _, existing in ipairs(existing_symbols) do
        if existing.path == symbol.path and existing.row == symbol.row and existing.col == symbol.col and existing.kind == symbol.kind then
          duplicate = true
          break
        end
      end
    end
    if not duplicate then
      add_to_index(index, symbol, symbol.kind ~= "parameter")
    end
  end
end

M.declaration_kinds = declaration_kinds
M.scope_kinds = scope_kinds
M.normalize_name = normalize_name
M.join_scope = join_scope
M.new_index = new_index
M.parse_file = parse_file
M.restore_index = restore_index
M.stored_symbols = stored_symbols
M.add_symbols = add_symbols

return M

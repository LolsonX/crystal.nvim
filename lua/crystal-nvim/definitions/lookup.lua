local M = {}
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local requires = require("crystal-nvim.definitions.requires")

local operators = {
  "[]?",
  "[]=",
  "[]",
  "<=>",
  "===",
  "&**",
  "**",
  "//",
  "<<",
  ">>",
  "<=",
  ">=",
  "==",
  "!=",
  "!~",
  "=~",
  "&+",
  "&-",
  "&*",
  "+",
  "-",
  "*",
  "/",
  "%",
  "&",
  "|",
  "^",
  "<",
  ">",
  "!",
  "~",
}

function M.one(items)
  return items and #items == 1 and items[1] or nil
end

local function index_project(root, bufnr, current_path)
  local cache = store.project(root, true)
  local buffers = paths.modified_buffers()
  local files = requires.required_paths(root, cache, current_path, paths.source(current_path, bufnr), buffers)
    or cache.paths
  local reachable = {}
  for _, path in ipairs(files) do
    reachable[path] = true
  end
  local overlays = {}
  for path, loaded in pairs(buffers) do
    if path:match("%.cr$") and (reachable[path] or paths.relative(path, root)) then
      overlays[path] = store.buffer_index(cache, loaded, path)
    end
  end
  if not cache.files[current_path] then
    overlays[current_path] = store.buffer_index(cache, bufnr, current_path)
  end

  if files == cache.paths and not next(overlays) and cache.index then
    return cache.index
  end
  store.prune_buffers(cache)

  local index = parser.new_index(true)
  for _, path in ipairs(files) do
    local file_index = overlays[path]
    overlays[path] = nil
    if not file_index and cache.files[path] and paths.relative(path, root) then
      file_index = cache.files[path].index
    elseif not file_index then
      file_index = store.file_index(cache, path)
    end
    if file_index then
      parser.merge(index, file_index)
    end
  end
  local overlay_paths = vim.tbl_keys(overlays)
  table.sort(overlay_paths)
  for _, path in ipairs(overlay_paths) do
    parser.merge(index, overlays[path])
  end
  if files == cache.paths and #overlay_paths == 0 then
    cache.index = index
  end
  return index
end

local function containing(symbols, row)
  local found = {}
  for position = #symbols, 1, -1 do
    local symbol = symbols[position]
    if symbol.row <= row and row <= symbol.end_row then
      table.insert(found, symbol)
    end
  end
  return found
end

local function scopes_at(index, path, row)
  return containing(index.by_path[path] and index.by_path[path].scopes or {}, row)
end

local function routine_at(index, path, row)
  return containing(index.by_path[path] and index.by_path[path].routines or {}, row)[1]
end

local function local_variable(index, path, row, name)
  local routine = routine_at(index, path, row)
  local nearest
  for _, symbol in ipairs(index.by_name[name] or {}) do
    if
      (symbol.kind == "variable" or symbol.kind == "parameter")
      and symbol.path == path
      and symbol.routine == routine
      and symbol.row <= row
      and (not nearest or symbol.row > nearest.row)
    then
      nearest = symbol
    end
  end
  return nearest
end

local function scoped(index, scopes, separator, name)
  for _, scope in ipairs(scopes) do
    local matches = index.by_full[scope.full_name .. separator .. name]
    if matches then
      return matches, scope.full_name .. separator .. name
    end
  end
end

local function inferred_type(index, scopes, name)
  if name:find("::", 1, true) then
    return parser.normalize(name)
  end
  return select(2, scoped(index, scopes, "::", name)) or name
end

local function qualified_token(token, start, column)
  local segment_start = 1
  while segment_start <= #token do
    local segment_end = token:find("::", segment_start, true) or (#token + 1)
    if column >= start + segment_start - 2 and column < start + segment_end - 2 then
      return token:sub(segment_start, segment_end - 1), token:sub(1, segment_end - 1)
    end
    segment_start = segment_end + 2
  end
end

local function find_at(line, column, pattern, plain)
  local start, finish = line:find(pattern, 1, plain)
  while start do
    if column >= start - 1 and column < finish then
      return start, finish
    end
    start, finish = line:find(pattern, finish + 1, plain)
  end
end

local opening = { ["("] = true, ["["] = true, ["{"] = true }
local closing = { [")"] = true, ["]"] = true, ["}"] = true }

local function receiver_before(prefix)
  local finish = prefix:match("()%s*&?%.$")
  if not finish then
    return nil
  end
  local position = finish - 1
  local depth = 0
  while position >= 1 do
    local char = prefix:sub(position, position)
    if char == '"' or char == "'" then
      local open = position - 1
      while open >= 1 and prefix:sub(open, open) ~= char do
        open = open - 1
      end
      if open < 1 then
        break
      end
      position = open
    elseif closing[char] then
      depth = depth + 1
    elseif opening[char] then
      if depth == 0 then
        break
      end
      depth = depth - 1
    elseif depth == 0 and not char:match("[%w_:@.?!]") then
      break
    end
    position = position - 1
  end
  local expression = prefix:sub(position + 1, finish - 1):gsub("^[!?.]+", "")
  return expression ~= "" and expression or nil
end

local function token_at_cursor(bufnr)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_buf_get_lines(bufnr, cursor[1] - 1, cursor[1], false)[1] or ""
  local column = cursor[2]
  for _, pattern in ipairs({ "[A-Z][%w_:]*", "[a-z_][%w_]*[!?=]?" }) do
    local start, finish = find_at(line, column, pattern)
    if start then
      local token = line:sub(start, finish)
      local receiver = receiver_before(line:sub(1, start - 1))
      if token:find("::", 1, true) then
        local name, qualified = qualified_token(token, start, column)
        if name then
          return { name = name, receiver = receiver, qualified = qualified }
        end
      end
      return { name = token, receiver = receiver }
    end
  end
  for _, operator in ipairs(operators) do
    if find_at(line, column, operator, true) then
      return { name = operator }
    end
  end
end

local function qualified_type(index, name, owner)
  if index.by_full[name] then
    return name
  end
  local namespace = owner:match("^(.*)::")
  local qualified = namespace and namespace .. "::" .. name
  return qualified and index.by_full[qualified] and qualified or name
end

local function parent_type(index, type_name)
  local symbol = M.one(index.by_full[type_name])
  return symbol and symbol.superclass and qualified_type(index, symbol.superclass, type_name)
end

local function descends_from(index, type_name, owner)
  while type_name do
    if type_name == owner then
      return true
    end
    type_name = parent_type(index, type_name)
  end
  return false
end

local function accessible(index, scopes, target)
  for _, scope in ipairs(scopes) do
    if target.visibility == "private" and scope.full_name == target.owner then
      return true
    elseif target.visibility == "protected" and descends_from(index, scope.full_name, target.owner) then
      return true
    end
  end
  return target.visibility ~= "private" and target.visibility ~= "protected"
end

local function accessible_targets(index, scopes, targets)
  return vim.tbl_filter(function(target)
    return accessible(index, scopes, target)
  end, targets)
end

local max_depth = 8

local function context(index, path, row, load)
  return { index = index, path = path, row = row, scopes = scopes_at(index, path, row), load = load, loaded = {} }
end

local function at(ctx, path, row)
  local moved = context(ctx.index, path, row, ctx.load)
  moved.loaded = ctx.loaded
  return moved
end

local function ensure(ctx, type_name)
  if ctx.load and not ctx.loaded[type_name] then
    ctx.loaded[type_name] = true
    parser.merge(ctx.index, ctx.load(type_name), true)
  end
end

local function enclosing_type(ctx)
  for _, scope in ipairs(ctx.scopes) do
    if scope.kind ~= "lib" and scope.kind ~= "annotation" then
      return scope.full_name
    end
  end
end

local function resolve_in(index, owner, name)
  if name:find("::", 1, true) then
    return parser.normalize(name)
  end
  local namespace = owner
  while namespace and namespace ~= "" do
    if index.by_full[namespace .. "::" .. name] then
      return namespace .. "::" .. name
    end
    namespace = namespace:match("^(.*)::")
  end
  return name
end

local function superclass_of(index, type_name)
  for _, symbol in ipairs(index.by_full[type_name] or {}) do
    if symbol.superclass then
      return qualified_type(index, symbol.superclass, type_name)
    end
  end
end

local function ancestors(ctx, type_name)
  local found = {}
  local seen = {}
  local function visit(name)
    if not name or seen[name] then
      return
    end
    seen[name] = true
    ensure(ctx, name)
    table.insert(found, name)
    for _, symbol in ipairs(ctx.index.symbols) do
      if symbol.owner == name and symbol.kind == "include" then
        visit(qualified_type(ctx.index, symbol.name, name))
      end
    end
    visit(superclass_of(ctx.index, name))
  end
  visit(type_name)
  return found
end

local function attributes(ctx, type_name, name)
  local found = {}
  for _, symbol in ipairs(ctx.index.by_name[name] or {}) do
    if symbol.kind == "variable" and symbol.owner == type_name and not symbol.routine then
      table.insert(found, symbol)
    end
  end
  return found
end

local function instance_variables(ctx, type_name, name)
  for _, owner in ipairs(ancestors(ctx, type_name)) do
    local found = vim.tbl_filter(function(symbol)
      return symbol.kind == "variable" and symbol.owner == owner
    end, ctx.index.by_name[name] or {})
    if #found > 0 then
      return found
    end
  end
  return {}
end

local function add_value(values, seen, name, class)
  local key = name .. (class and "!" or "")
  if not seen[key] then
    seen[key] = true
    table.insert(values, { name = name, class = class })
  end
end

local function literal_type(expression)
  local suffix = expression:match("^%-?%d[%d_]*%.?[%d_]*_?([iuf]%d+)")
  if suffix then
    return ({ i = "Int", u = "UInt", f = "Float" })[suffix:sub(1, 1)] .. suffix:sub(2)
  end
  local literals = {
    { '^"', "String" },
    { "^'", "Char" },
    { "^:[%a_]", "Symbol" },
    { "^%-?%d[%d_]*%.%d", "Float64" },
    { "^%-?%d", "Int32" },
    { "^%[", "Array" },
    { "^{.-=>", "Hash" },
    { "^{%s*[%a_][%w_]*:%s", "NamedTuple" },
    { "^{", "Tuple" },
    { "^true%f[%W]", "Bool" },
    { "^false%f[%W]", "Bool" },
    { "^/", "Regex" },
  }
  for _, literal in ipairs(literals) do
    if expression:match(literal[1]) then
      return literal[2]
    end
  end
end

local function split_chain(expression)
  local segments = {}
  local current = ""
  local depth = 0
  local quote
  local position = 1
  while position <= #expression do
    local char = expression:sub(position, position)
    local following = expression:sub(position + 1, position + 1)
    if quote then
      if char == "\\" then
        current = current .. char .. following
        position = position + 1
      elseif char == quote then
        quote = nil
      end
      current = current .. (char == "\\" and "" or char)
    elseif char == '"' or char == "'" then
      quote = char
      current = current .. char
    elseif opening[char] then
      depth = depth + 1
      current = current .. char
    elseif closing[char] then
      depth = depth - 1
      current = current .. char
    elseif depth == 0 and char == "&" and following == "." then
      current = current .. " "
    elseif depth == 0 and char == "." and following:match("[%a_]") and current ~= "" then
      table.insert(segments, vim.trim(current))
      current = ""
    else
      current = current .. char
    end
    position = position + 1
  end
  table.insert(segments, vim.trim(current))
  return segments
end

local infer

local function variable_values(ctx, variable, depth)
  local values = {}
  local seen = {}
  local types = variable.value_types or { variable.value_type }
  if #types > 0 then
    local scopes = scopes_at(ctx.index, variable.path, variable.row)
    for _, value_type in ipairs(types) do
      add_value(values, seen, inferred_type(ctx.index, scopes, value_type))
    end
    return values
  end
  if variable.value_expr then
    return infer(at(ctx, variable.path, variable.row - 1), variable.value_expr, depth + 1)
  end
  return values
end

local function returned(ctx, type_name, name, depth)
  local values = {}
  local seen = {}
  for _, owner in ipairs(ancestors(ctx, type_name)) do
    for _, method in ipairs(ctx.index.by_full[owner .. "." .. name] or {}) do
      for _, return_type in ipairs(method.return_types or {}) do
        add_value(values, seen, return_type == "self" and type_name or resolve_in(ctx.index, owner, return_type))
      end
    end
    if #values > 0 then
      return values
    end
    for _, attribute in ipairs(attributes(ctx, owner, name)) do
      vim.list_extend(values, variable_values(ctx, attribute, depth))
    end
    for _, variable in ipairs(instance_variables(ctx, owner, "@" .. name)) do
      vim.list_extend(values, variable_values(ctx, variable, depth))
    end
    if #values > 0 then
      return values
    end
  end
  return values
end

local function call_values(ctx, values, name, depth)
  local results = {}
  local seen = {}
  for _, value in ipairs(values) do
    if name == "new" and value.class then
      add_value(results, seen, value.name)
    elseif name == "class" then
      add_value(results, seen, value.name, true)
    else
      for _, result in ipairs(returned(ctx, value.name, name, depth)) do
        add_value(results, seen, result.name, result.class)
      end
    end
  end
  return results
end

local function method_segment(segment)
  local name = segment:match("^[%a_][%w_]*[!?]?")
  if not name then
    return nil
  end
  local rest = segment:sub(#name + 1):gsub("^%b()", "")
  return name, rest:match("^%[") ~= nil
end

local function first_values(ctx, segment, depth)
  local values = {}
  local literal = literal_type(segment)
  if literal then
    add_value(values, {}, literal)
    return values
  end
  local constant = segment:match("^:*[A-Z][%w_:]*")
  if constant then
    add_value(values, {}, inferred_type(ctx.index, ctx.scopes, parser.normalize(constant)), true)
    return values
  end
  local owner = enclosing_type(ctx)
  if segment == "self" then
    local routine = routine_at(ctx.index, ctx.path, ctx.row)
    if owner then
      add_value(values, {}, owner, routine and routine.class_method)
    end
    return values
  end
  local variable_name = segment:match("^@@?[%a_][%w_]*")
  if variable_name then
    for _, variable in ipairs(owner and instance_variables(ctx, owner, variable_name) or {}) do
      vim.list_extend(values, variable_values(ctx, variable, depth))
    end
    return values
  end
  local name, indexed = method_segment(segment)
  if not name then
    return values
  end
  local variable = local_variable(ctx.index, ctx.path, ctx.row, name)
  if variable then
    values = variable_values(ctx, variable, depth)
  elseif owner and name == "new" then
    add_value(values, {}, owner)
  elseif owner then
    values = returned(ctx, owner, name, depth)
  else
    local seen = {}
    for _, method in ipairs(ctx.index.by_full[name] or {}) do
      for _, return_type in ipairs(method.return_types or {}) do
        add_value(values, seen, resolve_in(ctx.index, nil, return_type))
      end
    end
  end
  return indexed and call_values(ctx, values, "[]", depth) or values
end

function infer(ctx, expression, depth)
  depth = depth or 0
  if depth > max_depth then
    return {}
  end
  local segments = split_chain(expression)
  local values = first_values(ctx, segments[1], depth)
  for position = 2, #segments do
    if #values == 0 then
      break
    end
    local name, indexed = method_segment(segments[position])
    if not name then
      return {}
    end
    values = call_values(ctx, values, name, depth)
    if indexed then
      values = call_values(ctx, values, "[]", depth)
    end
  end
  return values
end

local function method_targets(ctx, type_name, name)
  for _, owner in ipairs(ancestors(ctx, type_name)) do
    local found = ctx.index.by_full[owner .. "." .. name]
    if found then
      return found
    end
    local declared = attributes(ctx, owner, name)
    if #declared > 0 then
      return declared
    end
  end
  return {}
end

local function candidates_from(ctx, token)
  local index, path, row, scopes = ctx.index, ctx.path, ctx.row, ctx.scopes
  local name, receiver = token.name, token.receiver

  if name:match("^[A-Z]") then
    if token.qualified then
      local normalized = parser.normalize(token.qualified)
      return scoped(index, scopes, "::", normalized) or index.by_full[normalized] or {}
    end
    local matches = scoped(index, scopes, "::", name)
    if matches then
      return matches
    end
  elseif receiver and receiver ~= "self" then
    local targets = {}
    local seen = {}
    for _, value in ipairs(infer(ctx, receiver)) do
      local method_name = value.class and name == "new" and "initialize" or name
      for _, target in ipairs(method_targets(ctx, value.name, method_name)) do
        if not seen[target] then
          seen[target] = true
          table.insert(targets, target)
        end
      end
    end
    return accessible_targets(index, scopes, targets)
  else
    local variable = local_variable(index, path, row, name)
    if variable then
      return { variable }
    end
    local matches = scoped(index, scopes, ".", name)
    if matches then
      return accessible_targets(index, scopes, matches)
    end
  end

  return accessible_targets(index, scopes, index.by_name[name] or {})
end

local function stdlib_query(ctx, token)
  if token.name:match("^[A-Z]") then
    return "type",
      token.qualified and parser.normalize(token.qualified) or inferred_type(ctx.index, ctx.scopes, token.name)
  end
  return "method", token.name
end

local function stdlib_types(type_name)
  return stdlib.index("type", type_name)
end

local function only_locals(targets)
  for _, target in ipairs(targets) do
    if target.kind ~= "variable" and target.kind ~= "parameter" then
      return false
    end
  end
  return #targets > 0
end

local function cursor_context(bufnr)
  local path = paths.resolve(vim.api.nvim_buf_get_name(bufnr))
  return index_project(paths.root(path), bufnr, path), path, vim.api.nvim_win_get_cursor(0)[1] - 1
end

function M.candidates(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local token = vim.api.nvim_buf_get_name(bufnr) ~= "" and token_at_cursor(bufnr)
  if not token then
    return {}
  end
  local index, path, row = cursor_context(bufnr)
  local targets = candidates_from(context(index, path, row), token)
  if not stdlib.enabled() or only_locals(targets) then
    return targets, token
  end
  local ctx = context(index, path, row, stdlib_types)
  if not token.receiver or token.receiver == "self" or token.name:match("^[A-Z]") then
    parser.merge(index, stdlib.index(stdlib_query(ctx, token)), true)
  end
  return candidates_from(ctx, token), token
end

local function declarations(index, name)
  local full_name = parser.normalize(name)
  return vim.tbl_filter(function(target)
    return target.kind ~= "variable" and target.kind ~= "parameter"
  end, index.by_full[full_name] or index.by_name[full_name] or {})
end

function M.named(bufnr, name)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(bufnr) == "" then
    return {}
  end
  local index = cursor_context(bufnr)
  if stdlib.enabled() then
    parser.merge(index, stdlib.index(name:match("^:*[A-Z]") and "type" or "method", parser.normalize(name)), true)
  end
  return declarations(index, name)
end

function M.implementations(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local token = vim.api.nvim_buf_get_name(bufnr) ~= "" and token_at_cursor(bufnr)
  if not token or token.name:match("^[A-Z]") then
    return {}, token
  end
  local name = token.name
  local index, path, row = cursor_context(bufnr)
  local owner
  for _, scope in ipairs(scopes_at(index, path, row)) do
    if scope.kind == "class" or scope.kind == "module" then
      owner = scope.full_name
      break
    end
  end
  if not owner then
    return {}, token
  end

  local results = {}
  local seen = {}
  local routine = routine_at(index, path, row)
  local class_method = routine and routine.class_method
  local function visit(type_name, extended)
    if seen[type_name] then
      return
    end
    seen[type_name] = true
    for _, method in ipairs(index.by_full[type_name .. "." .. name] or {}) do
      if not class_method or extended or method.class_method then
        table.insert(results, method)
      end
    end
    local parent = parent_type(index, type_name)
    if parent then
      visit(parent)
    end
    local mixin = class_method and "extend" or "include"
    for _, symbol in ipairs(index.symbols) do
      if symbol.owner == type_name and symbol.kind == mixin then
        visit(qualified_type(index, symbol.name, type_name), class_method)
      end
    end
  end
  visit(owner)
  return results, token
end

return M

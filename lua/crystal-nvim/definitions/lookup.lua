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

local function typed_method_targets(index, scopes, variable, method_name)
  local targets = {}
  local seen = {}
  for _, value_type in ipairs(variable.value_types or { variable.value_type }) do
    for _, target in ipairs(index.by_full[inferred_type(index, scopes, value_type) .. "." .. method_name] or {}) do
      if not seen[target] then
        seen[target] = true
        table.insert(targets, target)
      end
    end
  end
  return targets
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

local function token_at_cursor(bufnr)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_buf_get_lines(bufnr, cursor[1] - 1, cursor[1], false)[1] or ""
  local column = cursor[2]
  for _, pattern in ipairs({ "[A-Z][%w_:]*", "[a-z_][%w_]*[!?=]?" }) do
    local start, finish = find_at(line, column, pattern)
    if start then
      local token = line:sub(start, finish)
      local receiver = line:sub(1, start - 1):match("([%w_:]+)%s*%.$")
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

local function candidates_from(index, path, row, token)
  local scopes = scopes_at(index, path, row)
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
    local method_name = name == "new" and "initialize" or name
    if receiver:match("^[A-Z]") then
      return accessible_targets(
        index,
        scopes,
        index.by_full[inferred_type(index, scopes, receiver) .. "." .. method_name] or {}
      )
    end
    local variable = local_variable(index, path, row, receiver)
    if variable and variable.value_type then
      return accessible_targets(index, scopes, typed_method_targets(index, scopes, variable, method_name))
    end
    return {}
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

local function stdlib_query(index, path, row, token)
  local scopes = scopes_at(index, path, row)
  local name, receiver = token.name, token.receiver
  if name:match("^[A-Z]") then
    return "type", token.qualified and parser.normalize(token.qualified) or inferred_type(index, scopes, name)
  end
  if receiver and receiver ~= "self" then
    if receiver:match("^[A-Z]") then
      return "type", inferred_type(index, scopes, receiver)
    end
    local variable = local_variable(index, path, row, receiver)
    if variable and variable.value_type then
      return "type", inferred_type(index, scopes, variable.value_type)
    end
  end
  return "method", name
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
  local targets = candidates_from(index, path, row, token)
  if not stdlib.enabled() or only_locals(targets) then
    return targets, token
  end
  parser.merge(index, stdlib.index(stdlib_query(index, path, row, token)), true)
  return candidates_from(index, path, row, token), token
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

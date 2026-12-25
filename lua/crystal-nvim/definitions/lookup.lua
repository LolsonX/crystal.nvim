local M = {}
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local cache_store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local requires = require("crystal-nvim.definitions.requires")
local resolve_path = paths.resolve_path
local source_for = paths.source_for
local normalize_name = parser.normalize_name
local new_index = parser.new_index
local add_symbols = parser.add_symbols
local cached_project = cache_store.cached_project
local cached_buffer = cache_store.cached_buffer
local cached_file_index = cache_store.cached_file_index
local required_paths = requires.required_paths
local index_stdlib = stdlib.index_stdlib

local function index_project(root, bufnr)
  local cache = cached_project(root)
  if cache.loading then
    while cache.loading do
      cache.loading.process()
    end
    cache = cached_project(root)
    while cache.loading do
      cache.loading.process()
    end
  end
  local current_path = resolve_path(vim.api.nvim_buf_get_name(bufnr))
  local paths = required_paths(root, cache, current_path, source_for(current_path, bufnr), bufnr) or cache.paths
  local reachable = {}
  for _, path in ipairs(paths) do
    reachable[path] = true
  end
  local overlays = {}

  for _, loaded in ipairs(vim.api.nvim_list_bufs()) do
    local path = vim.api.nvim_buf_get_name(loaded)
    local absolute = path ~= "" and resolve_path(path) or ""
    if vim.api.nvim_buf_is_loaded(loaded) and vim.bo[loaded].modified and (reachable[absolute] or absolute:sub(1, #root + 1) == root .. "/") and absolute:match("%.cr$") then
      overlays[absolute] = cached_buffer(cache, loaded, absolute)
    end
  end

  if current_path ~= "" and not cache.files[current_path] then
    overlays[current_path] = cached_buffer(cache, bufnr, current_path)
  end

  if paths == cache.paths and not next(overlays) and cache.index then
    return cache.index
  end

  for bufnr_key, buffer in pairs(cache.buffers) do
    if not vim.api.nvim_buf_is_valid(bufnr_key) or not vim.api.nvim_buf_is_loaded(bufnr_key) or vim.api.nvim_buf_get_name(bufnr_key) ~= buffer.path then
      cache.buffers[bufnr_key] = nil
    end
  end

  local index = new_index(true)
  for _, path in ipairs(paths) do
    local file = overlays[path] or cache.files[path]
    if not overlays[path] and (not file or path:sub(1, #root + 1) ~= root .. "/") then
      local external = cached_file_index(cache, path)
      file = external and { index = external }
    end
    if file then
      add_symbols(index, file.index or file)
      overlays[path] = nil
    end
  end
  local overlay_paths = vim.tbl_keys(overlays)
  table.sort(overlay_paths)
  for _, path in ipairs(overlay_paths) do
    add_symbols(index, overlays[path])
  end
  if paths == cache.paths and #overlay_paths == 0 then
    cache.index = index
  end
  return index
end

local function one(items)
  return items and #items == 1 and items[1] or nil
end

local function scopes_at(index, path, row)
  local scopes = {}
  local available = index.by_path[path] and index.by_path[path].scopes or {}
  for position = #available, 1, -1 do
    local symbol = available[position]
    if symbol.row <= row and row <= symbol.end_row then
      table.insert(scopes, symbol)
    end
  end
  return scopes
end

local function routine_at(index, path, row)
  local routines = index.by_path[path] and index.by_path[path].routines or {}
  for index = #routines, 1, -1 do
    local routine = routines[index]
    if routine.row <= row and row <= routine.end_row then
      return routine
    end
  end
end

local function local_variable(index, path, row, name)
  local routine = routine_at(index, path, row)
  local nearest
  for _, symbol in ipairs(index.by_name[name] or {}) do
    if (symbol.kind == "variable" or symbol.kind == "parameter") and symbol.path == path and symbol.routine == routine and symbol.row <= row and (not nearest or symbol.row > nearest.row) then
      nearest = symbol
    end
  end
  return nearest
end

local function inferred_type(index, scopes, name)
  if name:find("::", 1, true) then
    return normalize_name(name)
  end
  for _, scope in ipairs(scopes) do
    local candidate = scope.full_name .. "::" .. name
    if index.by_full[candidate] then
      return candidate
    end
  end
  return name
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

local function token_at_cursor(bufnr)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_buf_get_lines(bufnr, cursor[1] - 1, cursor[1], false)[1] or ""
  local column = cursor[2]
  local patterns = { "[A-Z][%w_:]*", "[a-z_][%w_]*[!?=]?" }

  for _, pattern in ipairs(patterns) do
    local start, finish = line:find(pattern)
    while start do
      if column >= start - 1 and column < finish then
        local receiver = line:sub(1, start - 1):match("([%w_:]+)%s*%.$")
        local token = line:sub(start, finish)
        if token:find("::", 1, true) then
          local segment_start = 1
          while segment_start <= #token do
            local segment_end = token:find("::", segment_start, true) or (#token + 1)
            local absolute_start = start + segment_start - 1
            local absolute_end = start + segment_end - 2
            if column >= absolute_start - 1 and column < absolute_end then
              return token:sub(segment_start, segment_end - 1), receiver, token:sub(1, segment_end - 1)
            end
            segment_start = segment_end + 2
          end
        end
        return token, receiver
      end
      start, finish = line:find(pattern, finish + 1)
    end
  end

  local operators = { "[]?", "[]=", "[]", "<=>", "===", "&**", "**", "//", "<<", ">>", "<=", ">=", "==", "!=", "!~", "=~", "&+", "&-", "&*", "+", "-", "*", "/", "%", "&", "|", "^", "<", ">", "!", "~" }
  for _, operator in ipairs(operators) do
    local start, finish = line:find(operator, 1, true)
    while start do
      if column >= start - 1 and column < finish then
        return operator
      end
      start, finish = line:find(operator, finish + 1, true)
    end
  end
end

local function parent_type(index, type_name)
  local symbol = one(index.by_full[type_name])
  if not symbol or not symbol.superclass then
    return nil
  end
  if index.by_full[symbol.superclass] then
    return symbol.superclass
  end
  local namespace = type_name:match("^(.*)::")
  local qualified = namespace and namespace .. "::" .. symbol.superclass
  return qualified and index.by_full[qualified] and qualified or symbol.superclass
end

local function protected_owner(index, type_name, owner)
  while type_name do
    if type_name == owner then
      return true
    end
    type_name = parent_type(index, type_name)
  end
  return false
end

local function accessible_targets(index, scopes, targets)
  local accessible = {}
  for _, target in ipairs(targets) do
    local private = target.visibility == "private"
    local protected = target.visibility == "protected"
    local owner_scope = false
    for _, scope in ipairs(scopes) do
      if scope.full_name == target.owner then
        owner_scope = true
        break
      end
    end
    local protected_scope = false
    if protected then
      for _, scope in ipairs(scopes) do
        if protected_owner(index, scope.full_name, target.owner) then
          protected_scope = true
          break
        end
      end
    end
    if (not private or owner_scope) and (not protected or protected_scope) then
      table.insert(accessible, target)
    end
  end
  return accessible
end

local function candidates_from(index, absolute, row, name, receiver, qualified_name)
  local scopes = scopes_at(index, absolute, row)
  local method_name = name == "new" and "initialize" or name

  if name:match("^[A-Z]") then
    if qualified_name then
      local normalized = normalize_name(qualified_name)
      for _, scope in ipairs(scopes) do
        local matches = index.by_full[scope.full_name .. "::" .. normalized]
        if matches then
          return matches
        end
      end
      return index.by_full[normalized] or {}
    end
    for _, scope in ipairs(scopes) do
      local matches = index.by_full[scope.full_name .. "::" .. name]
      if matches then
        return matches
      end
    end
  else
    if receiver and receiver ~= "self" then
      if receiver:match("^[A-Z]") then
        return accessible_targets(index, scopes, index.by_full[inferred_type(index, scopes, receiver) .. "." .. method_name] or {})
      end
      local variable = local_variable(index, absolute, row, receiver)
      if variable and variable.value_type then
        return accessible_targets(index, scopes, typed_method_targets(index, scopes, variable, method_name))
      end
      return {}
    end
    local variable = local_variable(index, absolute, row, name)
    if variable then
      return { variable }
    end
    for _, scope in ipairs(scopes) do
      local matches = index.by_full[scope.full_name .. "." .. name]
      if matches then
        return accessible_targets(index, scopes, matches)
      end
    end
  end

  return accessible_targets(index, scopes, index.by_name[name] or {})
end

local function stdlib_lookup(index, absolute, row, name, receiver, qualified_name)
  local scopes = scopes_at(index, absolute, row)
  if name:match("^[A-Z]") then
    return "type", qualified_name and normalize_name(qualified_name) or inferred_type(index, scopes, name)
  end
  if receiver and receiver ~= "self" then
    if receiver:match("^[A-Z]") then
      return "type", inferred_type(index, scopes, receiver)
    end
    local variable = local_variable(index, absolute, row, receiver)
    if variable and variable.value_type then
      return "type", inferred_type(index, scopes, variable.value_type)
    end
  end
  return "method", name
end

local function local_targets(targets)
  for _, target in ipairs(targets) do
    if target.kind ~= "variable" and target.kind ~= "parameter" then
      return false
    end
  end
  return #targets > 0
end

function M.candidates(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    return {}
  end
  local name, receiver, qualified_name = token_at_cursor(bufnr)
  if not name then
    return {}
  end

  local absolute = resolve_path(path)
  local index = index_project(paths.root(absolute), bufnr)
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local targets = candidates_from(index, absolute, row, name, receiver, qualified_name)
  if not stdlib.enabled() or local_targets(targets) then
    return targets
  end

  local kind, lookup_name = stdlib_lookup(index, absolute, row, name, receiver, qualified_name)
  add_symbols(index, index_stdlib(kind, lookup_name), true)
  return candidates_from(index, absolute, row, name, receiver, qualified_name)
end

local function hierarchy_name(index, name, owner)
  if index.by_full[name] then
    return name
  end
  local namespace = owner:match("^(.*)::")
  return namespace and index.by_full[namespace .. "::" .. name] and namespace .. "::" .. name or name
end

function M.implementations(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    return {}
  end
  local name = token_at_cursor(bufnr)
  if not name or name:match("^[A-Z]") then
    return {}
  end
  local absolute = resolve_path(path)
  local index = index_project(paths.root(absolute), bufnr)
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local scopes = scopes_at(index, absolute, row)
  local owner
  for _, scope in ipairs(scopes) do
    if scope.kind == "class" or scope.kind == "module" then
      owner = scope.full_name
      break
    end
  end
  if not owner then
    return {}
  end

  local results = {}
  local seen = {}
  local routine = routine_at(index, absolute, row)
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
    local type_symbol = one(index.by_full[type_name])
    if type_symbol and type_symbol.superclass then
      visit(hierarchy_name(index, type_symbol.superclass, type_name))
    end
    for _, include in ipairs(index.symbols) do
      if include.owner == type_name and ((include.kind == "include" and not class_method) or (include.kind == "extend" and class_method)) then
        visit(hierarchy_name(index, include.name, type_name), include.kind == "extend")
      end
    end
  end
  visit(owner)
  return results
end

M.one = one

return M

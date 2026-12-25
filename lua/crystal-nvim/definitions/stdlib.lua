local M = {}
local platform = require("crystal-nvim.platform")
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local store = require("crystal-nvim.definitions.cache")
local version = 8
local enabled = true
local roots
local caches = {}
local libc_target

function M.configure(options)
  enabled = options.stdlib ~= false
  roots = options.paths and vim.tbl_map(paths.resolve, options.paths)
  caches = {}
end

function M.enabled()
  return enabled
end

function M.clear()
  libc_target = nil
  caches = {}
end

function M.paths()
  if roots then
    return roots
  end
  roots = {}
  if vim.fn.executable("crystal") ~= 1 then
    return roots
  end
  local output = vim.fn.systemlist({ "crystal", "env", "CRYSTAL_PATH" })
  if vim.v.shell_error ~= 0 then
    return roots
  end
  for _, path in ipairs(vim.split(output[1] or "", ":", { plain = true })) do
    if path:sub(1, 1) == "/" and vim.uv.fs_stat(path .. "/prelude.cr") then
      table.insert(roots, paths.resolve(path))
    end
  end
  return roots
end

function M.relative(path)
  if not enabled then
    return nil
  end
  for _, root in ipairs(M.paths()) do
    local relative = paths.relative(path, root)
    if relative then
      return relative
    end
  end
end

local function libc_platform()
  if not libc_target then
    local ldd = vim.fn.exepath("ldd")
    libc_target = platform.libc_target(vim.uv.os_uname(), ldd ~= "" and vim.fn.system({ ldd, "--version" }) or "")
  end
  return libc_target
end

local function cache_file(root)
  return store.file(root, "stdlib-")
end

local function load(root)
  local stored = store.read(cache_file(root), version)
  if not stored or type(stored.paths) ~= "table" then
    return nil
  end
  stored.files = store.restore_files(stored.files) or {}
  stored.checked_at = vim.uv.now()
  return stored
end

local function persist(root, cache)
  store.persist(cache_file(root), function()
    return {
      version = version,
      paths = cache.paths,
      types = cache.types,
      methods = cache.methods,
      constants = cache.constants,
      files = store.store_files(cache.files),
    }
  end)
end

local function add_path(map, full_name, name, path)
  for _, key in ipairs(full_name == name and { name } or { full_name, name }) do
    map[key] = map[key] or {}
    table.insert(map[key], path)
  end
end

local function enclosing_scope(scopes, indent)
  while #scopes > 0 and scopes[#scopes].indent >= indent do
    table.remove(scopes)
  end
  return scopes[#scopes] and scopes[#scopes].name
end

local function map_declarations(cache, path, lines)
  local scopes = {}
  for _, line in ipairs(lines) do
    local indent = #line:match("^%s*")
    local declaration = line:gsub("^%s*abstract%s+", ""):gsub("^%s*", "")
    local keyword, name = declaration:match("^(%a+)%s+([%w_:]+)")
    local kind = keyword and parser.declaration_kinds[keyword .. "_def"]
    if kind then
      local scope = enclosing_scope(scopes, indent)
      local full_name = name:find("::", 1, true) and parser.normalize(name) or parser.join_scope(scope, name)
      add_path(cache.types, full_name, name, path)
      if parser.scope_kinds[kind] then
        table.insert(scopes, { indent = indent, name = full_name })
      end
    end
    local constant = line:match("^%s*([A-Z][%w_]*)%s*=")
    if constant then
      add_path(cache.constants, parser.join_scope(enclosing_scope(scopes, indent), constant), constant, path)
    end
    local header = line:match("^%s*def%s+([^%s(]+)")
      or line:match("^%s*macro%s+([^%s(]+)")
      or line:match("^%s*fun%s+([^%s(]+)")
    local method = header and header:match("([a-z_][%w_!?=]*)$")
    if method then
      add_path(cache.methods, method, method, path)
    end
  end
end

local function source_map(root)
  local cache = caches[root] or load(root) or { files = {} }
  caches[root] = cache
  local now = vim.uv.now()
  if cache.paths and now - cache.checked_at < 1000 then
    return cache
  end
  local files = paths.crystal_files(root)
  local signatures = {}
  for _, path in ipairs(files) do
    table.insert(signatures, paths.signature(path) or "")
  end
  local signature = table.concat(signatures, ";")
  cache.checked_at = now
  if vim.deep_equal(cache.paths, files) and cache.source_signature == signature then
    return cache
  end
  cache.paths = files
  cache.source_signature = signature
  cache.types = {}
  cache.methods = {}
  cache.constants = {}
  for _, path in ipairs(files) do
    local target = path:match("/lib_c/([^/]+)/")
    if not target or target == libc_platform() then
      local ok, lines = pcall(vim.fn.readfile, path)
      if ok then
        map_declarations(cache, path, lines)
      end
    end
  end
  persist(root, cache)
  return cache
end

function M.index(kind, name)
  local index = parser.new_index()
  for _, root in ipairs(M.paths()) do
    local cache = source_map(root)
    local files = vim.list_extend({}, (kind == "type" and cache.types or cache.methods)[name] or {})
    if kind == "type" then
      vim.list_extend(files, cache.constants[name] or {})
    end
    local changed = false
    for _, path in ipairs(files) do
      local file_index, parsed = store.file_index(cache, path)
      if file_index then
        changed = changed or parsed
        parser.merge(index, file_index)
      end
    end
    if changed then
      persist(root, cache)
    end
  end
  return index
end

return M

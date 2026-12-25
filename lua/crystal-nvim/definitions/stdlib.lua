local M = {}
local platform = require("crystal-nvim.platform")
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local cache_store = require("crystal-nvim.definitions.cache")
local resolve_path = paths.resolve_path
local file_signature = paths.file_signature
local crystal_paths = paths.crystal_paths
local declaration_kinds = parser.declaration_kinds
local scope_kinds = parser.scope_kinds
local normalize_name = parser.normalize_name
local join_scope = parser.join_scope
local new_index = parser.new_index
local restore_index = parser.restore_index
local stored_symbols = parser.stored_symbols
local add_symbols = parser.add_symbols
local cached_file_index = cache_store.cached_file_index
local stdlib_cache = {}
local stdlib_cache_version = 6
local stdlib_enabled = true
local stdlib_paths

function M.configure(options)
  stdlib_enabled = options.stdlib ~= false
  stdlib_paths = options.paths and paths.resolve_paths(options.paths)
  stdlib_cache = {}
end

function M.enabled()
  return stdlib_enabled
end

local function stdlib_cache_path(root)
  return vim.fs.joinpath(cache_store.directory(), "stdlib-" .. vim.fn.sha256(root) .. ".mpack")
end

local function load_stdlib_cache(root)
  local ok, lines = pcall(vim.fn.readfile, stdlib_cache_path(root), "b")
  if not ok then
    return nil
  end
  local decoded_ok, stored = pcall(function()
    return vim.mpack.decode(vim.base64.decode(table.concat(lines)))
  end)
  if not decoded_ok or type(stored) ~= "table" or stored.version ~= stdlib_cache_version or type(stored.paths) ~= "table" then
    return nil
  end
  local files = {}
  for path, file in pairs(stored.files or {}) do
    if type(path) == "string" and type(file) == "table" and type(file.signature) == "string" and type(file.symbols) == "table" then
      local restored, index = pcall(restore_index, file.symbols)
      if restored then
        files[path] = { signature = file.signature, index = index }
      end
    end
  end
  stored.files = files
  stored.checked_at = vim.uv.now()
  return stored
end

local function persist_stdlib_cache(root, cache)
  local path = stdlib_cache_path(root)
  local generation = cache_store.generation()
  vim.defer_fn(function()
    if generation ~= cache_store.generation() then
      return
    end
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local files = {}
    for file_path, file in pairs(cache.files) do
      files[file_path] = { signature = file.signature, symbols = stored_symbols(file.index) }
    end
    local ok, encoded = pcall(vim.mpack.encode, {
      version = stdlib_cache_version,
      paths = cache.paths,
      types = cache.types,
      methods = cache.methods,
      constants = cache.constants,
      files = files,
    })
    if ok then
      local temp = path .. "." .. vim.uv.os_getpid() .. "." .. vim.uv.hrtime()
      if vim.fn.writefile({ vim.base64.encode(encoded) }, temp) == 0 and vim.uv.fs_rename(temp, path) then
        return
      end
      vim.fn.delete(temp)
    end
  end, 10)
end

local function standard_library_paths()
  if stdlib_paths then
    return stdlib_paths
  end
  if vim.fn.executable("crystal") ~= 1 then
    stdlib_paths = {}
    return stdlib_paths
  end

  local output = vim.fn.systemlist({ "crystal", "env", "CRYSTAL_PATH" })
  if vim.v.shell_error ~= 0 then
    stdlib_paths = {}
    return stdlib_paths
  end

  stdlib_paths = {}
  for _, path in ipairs(vim.split(output[1] or "", ":", { plain = true })) do
    if path:sub(1, 1) == "/" and vim.uv.fs_stat(path .. "/prelude.cr") then
      table.insert(stdlib_paths, resolve_path(path))
    end
  end
  return stdlib_paths
end

local function add_path(paths, name, path)
  paths[name] = paths[name] or {}
  table.insert(paths[name], path)
end

local function same_paths(first, second)
  if not first or #first ~= #second then
    return false
  end
  for index, path in ipairs(first) do
    if path ~= second[index] then
      return false
    end
  end
  return true
end

local function paths_signature(paths)
  local signatures = {}
  for _, path in ipairs(paths) do
    table.insert(signatures, file_signature(path) or "")
  end
  return table.concat(signatures, ";")
end

local libc_target

local function libc_platform()
  if libc_target then
    return libc_target
  end
  local uname = vim.uv.os_uname()
  local ldd = vim.fn.exepath("ldd")
  local output = ldd ~= "" and vim.fn.system({ ldd, "--version" }) or ""
  libc_target = platform.libc_target(uname, output)
  return libc_target
end

local function stdlib_source_map(root)
  local cache = stdlib_cache[root] or load_stdlib_cache(root) or { files = {} }
  stdlib_cache[root] = cache
  local now = vim.uv.now()
  if cache.paths and now - cache.checked_at < 1000 then
    return cache
  end
  local paths = crystal_paths(root)
  local signature = paths_signature(paths)
  cache.checked_at = now
  if same_paths(cache.paths, paths) and cache.source_signature == signature then
    return cache
  end
  cache.paths = paths
  cache.source_signature = signature
  cache.types = {}
  cache.methods = {}
  cache.constants = {}
  for _, path in ipairs(paths) do
    local platform = path:match("/lib_c/([^/]+)/")
    if not platform or platform == libc_platform() then
      local ok, lines = pcall(vim.fn.readfile, path)
      if ok then
      local scopes = {}
      for _, line in ipairs(lines) do
        local indent = #(line:match("^(%s*)") or "")
        local declaration = line:gsub("^%s*abstract%s+", ""):gsub("^%s*", "")
        local kind, name = declaration:match("^(%a+)%s+([%w_:]+)")
        if kind and declaration_kinds[kind .. "_def"] then
          while #scopes > 0 and scopes[#scopes].indent >= indent do
            table.remove(scopes)
          end
          local full_name = name:find("::", 1, true) and normalize_name(name) or join_scope(scopes[#scopes] and scopes[#scopes].name, name)
          add_path(cache.types, full_name, path)
          if full_name ~= name then
            add_path(cache.types, name, path)
          end
          if scope_kinds[declaration_kinds[kind .. "_def"]] then
            table.insert(scopes, { indent = indent, name = full_name })
          end
        end
        local constant = line:match("^%s*([A-Z][%w_]*)%s*=")
        if constant then
          while #scopes > 0 and scopes[#scopes].indent >= indent do
            table.remove(scopes)
          end
          local full_name = join_scope(scopes[#scopes] and scopes[#scopes].name, constant)
          add_path(cache.constants, full_name, path)
          if full_name ~= constant then
            add_path(cache.constants, constant, path)
          end
        end

        local header = line:match("^%s*def%s+([^%s(]+)") or line:match("^%s*macro%s+([^%s(]+)") or line:match("^%s*fun%s+([^%s(]+)")
        local method = header and header:match("([a-z_][%w_!?=]*)$")
        if method then
          add_path(cache.methods, method, path)
        end
      end
      end
    end
  end
  persist_stdlib_cache(root, cache)
  return cache
end

local function index_stdlib(kind, name)
  local index = new_index()
  for _, root in ipairs(standard_library_paths()) do
    local cache = stdlib_source_map(root)
    local changed = false
    local paths = (kind == "type" and cache.types or cache.methods)[name] or {}
    for _, path in ipairs(paths) do
      local file_index, file_changed = cached_file_index(cache, path)
      if file_index then
        changed = changed or file_changed
        add_symbols(index, file_index)
      end
    end
    if kind == "type" then
      for _, path in ipairs(cache.constants[name] or {}) do
        local file_index, file_changed = cached_file_index(cache, path)
        if file_index then
          changed = changed or file_changed
          add_symbols(index, file_index)
        end
      end
    end
    if changed then
      persist_stdlib_cache(root, cache)
    end
  end
  return index
end

function M.clear()
  libc_target = nil
  stdlib_cache = {}
end

M.standard_library_paths = standard_library_paths
M.index_stdlib = index_stdlib

return M

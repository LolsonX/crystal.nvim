local M = {}
local paths = require("crystal-nvim.definitions.paths")
local store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local namespace = vim.api.nvim_create_namespace("crystal-nvim-requires")
local diagnostic_buffers = {}

local function shard_section(cache, path, key)
  cache.shard_files = cache.shard_files or {}
  local signature = paths.signature(path)
  local cached = cache.shard_files[path]
  if cached and cached.signature == signature then
    return cached.entries
  end
  local entries = {}
  local indentation
  local current
  local ok, lines = pcall(vim.fn.readfile, path)
  for _, line in ipairs(ok and lines or {}) do
    local spaces = #line:match("^%s*")
    if line:match("^%s*" .. key .. ":%s*$") then
      indentation = spaces
    elseif indentation and spaces <= indentation and line:match("%S") then
      break
    elseif indentation and spaces == indentation + 2 then
      current = line:match("^%s*([%w_-]+):")
      if current then
        entries[current] = {}
      end
    elseif current and spaces > indentation + 2 then
      local value = line:match("^%s*path:%s*[\"']?([^\"'#]+)")
      if value then
        entries[current].path = vim.trim(value)
      end
    end
  end
  cache.shard_files[path] = { signature = signature, entries = entries }
  return entries
end

local function declared(cache, root)
  return shard_section(cache, vim.fs.joinpath(root, "shard.yml"), "dependencies")
end

local function locked(cache, root)
  return shard_section(cache, vim.fs.joinpath(root, "shard.lock"), "shards")
end

local function shard_name(directory)
  local ok, lines = pcall(vim.fn.readfile, directory .. "/shard.yml")
  for _, line in ipairs(ok and lines or {}) do
    local name = line:match("^%s*name:%s*[\"']?([%w_-]+)")
    if name then
      return name
    end
  end
end

local function installed_shard(root, name)
  for _, path in ipairs(vim.fn.globpath(vim.fs.joinpath(root, "lib"), "*", false, true)) do
    if vim.fs.basename(path) == name or shard_name(path) == name then
      return paths.resolve(path)
    end
  end
end

local function dependency_root(root, owner, cache, name)
  if not declared(cache, owner)[name] then
    return nil, "undeclared shard '" .. name .. "'"
  end
  for _, lock_root in ipairs(owner == root and { root } or { root, owner }) do
    local entry = locked(cache, lock_root)[name]
    if entry then
      local path = entry.path
        and paths.resolve(entry.path:sub(1, 1) == "/" and entry.path or vim.fs.joinpath(lock_root, entry.path))
      if path and vim.uv.fs_stat(path) then
        return path
      end
      break
    end
  end
  local installed = installed_shard(owner, name) or (owner ~= root and installed_shard(root, name))
  if installed then
    return installed
  end
  return nil, "missing shard source"
end

local function within(path, boundary)
  boundary = vim.fs.normalize(boundary)
  return path == boundary or paths.relative(path, boundary) ~= nil
end

local function directory_sources(directory)
  local sources = {}
  local handle = vim.uv.fs_scandir(directory)
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local path = vim.fs.joinpath(directory, name)
    if name:sub(-3) == ".cr" and paths.signature(path) then
      table.insert(sources, paths.resolve(path))
    end
  end
  table.sort(sources)
  return sources
end

local function resolve_require(entries, name)
  local prefix, wildcard = name:match("^(.*)/(%*%*?)$")
  for _, entry in ipairs(entries) do
    if wildcard then
      local directory = vim.fs.normalize(vim.fn.fnamemodify(vim.fs.joinpath(entry.base, prefix), ":p"))
      local stat = vim.uv.fs_stat(directory)
      if within(directory, entry.boundary) and stat and stat.type == "directory" then
        return wildcard == "**" and paths.crystal_files(directory) or directory_sources(directory)
      end
    else
      local candidates = name:match("%.cr$") and { name }
        or { name .. ".cr", vim.fs.joinpath(name, vim.fs.basename(name) .. ".cr") }
      for _, candidate in ipairs(candidates) do
        candidate = vim.fn.fnamemodify(vim.fs.joinpath(entry.base, candidate), ":p")
        if within(candidate, entry.boundary) and paths.signature(candidate) then
          return { paths.resolve(candidate) }
        end
      end
    end
  end
end

local function standard_library_source(name)
  local entries = {}
  for _, root in ipairs(stdlib.paths()) do
    table.insert(entries, { base = root, boundary = root })
  end
  return resolve_require(entries, name) ~= nil
end

local function resolve_shard(shard_root, name)
  return resolve_require({
    { base = vim.fs.joinpath(shard_root, "src"), boundary = shard_root },
    { base = shard_root, boundary = shard_root },
  }, name)
end

local function require_nodes(source)
  if not source:find("require", 1, true) then
    return {}
  end
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "crystal")
  if not ok then
    return nil
  end
  local parsed, trees = pcall(parser.parse, parser)
  if not parsed then
    return nil
  end
  local requires = {}
  local function visit(node)
    if node:type() ~= "require" then
      for child in node:iter_children() do
        visit(child)
      end
      return
    end
    local literal = node:named_child(0)
    local value = literal and vim.treesitter.get_node_text(literal, source):match("^[%\"'](.-)[%\"']$")
    if value then
      local row, col = literal:range()
      table.insert(requires, { path = value, row = row + 1, col = col + 1 })
    end
  end
  visit(trees[1]:root())
  return requires
end

local function required_path(root, cache, path, name)
  local owner = paths.owner(path)
  if name:sub(1, 1) == "." then
    local resolved = resolve_require({ { base = vim.fs.dirname(path), boundary = owner } }, name)
    if resolved then
      return resolved
    end
    return nil, name:match("/%*%*?$") and "missing relative directory" or "missing relative source"
  end
  local shard, nested = name:match("^([^/]+)/(.+)$")
  if shard then
    if not declared(cache, owner)[shard] and standard_library_source(name) then
      return nil, "standard library source"
    end
    local shard_root, reason = dependency_root(root, owner, cache, shard)
    if not shard_root then
      return nil, reason
    end
    return resolve_shard(shard_root, nested), "missing shard source"
  end
  local reason = "missing project source"
  if declared(cache, owner)[name] then
    local shard_root, error = dependency_root(root, owner, cache, name)
    reason = error or "missing shard source"
    local resolved = shard_root and resolve_shard(shard_root, name)
    if resolved then
      return resolved
    end
  end
  if standard_library_source(name) then
    return nil, "standard library source"
  end
  return resolve_require({ { base = vim.fs.joinpath(root, "src"), boundary = root } }, name), reason
end

function M.required_paths(root, cache, path, source, buffers)
  local reachable = {}
  local seen = {}
  local has_require = false
  cache.requires = cache.requires or {}

  local function signature(current_path)
    local owner = paths.owner(current_path)
    local buffer = buffers[current_path]
    return table.concat({
      buffer and "buffer:" .. vim.api.nvim_buf_get_changedtick(buffer) or paths.signature(current_path) or "",
      paths.signature(vim.fs.joinpath(owner, "shard.yml")) or "",
      paths.signature(vim.fs.joinpath(owner, "shard.lock")) or "",
      paths.signature(vim.fs.joinpath(root, "shard.lock")) or "",
    }, ";")
  end

  local function visit(current_path, current_source)
    if seen[current_path] then
      return
    end
    seen[current_path] = true
    table.insert(reachable, current_path)
    local current_signature = signature(current_path)
    local entry = cache.requires[current_path]
    if not entry or entry.signature ~= current_signature then
      local requires = require_nodes(current_source or paths.source(current_path, buffers[current_path]))
      if not requires then
        return
      end
      entry = { signature = current_signature, paths = {} }
      for _, required in ipairs(requires) do
        vim.list_extend(entry.paths, required_path(root, cache, current_path, required.path) or {})
      end
      cache.requires[current_path] = entry
    end
    for _, resolved in ipairs(entry.paths) do
      has_require = true
      visit(resolved)
    end
  end

  visit(path, source)
  return has_require and reachable or nil
end

function M.diagnostics(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return {}
  end
  local path = paths.resolve(name)
  local root = paths.root(path)
  local cache = store.project(root)
  local buffers = paths.modified_buffers()
  local diagnostics = {}
  local seen = {}

  local function visit(current_path, source)
    if seen[current_path] then
      return
    end
    seen[current_path] = true
    local requires = require_nodes(source)
    if not requires then
      table.insert(
        diagnostics,
        { path = current_path, reason = "Crystal Tree-sitter parser unavailable", row = 1, col = 0 }
      )
      return
    end
    for _, required in ipairs(requires) do
      local resolved, reason = required_path(root, cache, current_path, required.path)
      for _, resolved_path in ipairs(resolved or {}) do
        visit(resolved_path, paths.source(resolved_path, buffers[resolved_path]))
      end
      if not resolved and reason ~= "standard library source" then
        table.insert(
          diagnostics,
          { path = current_path, require_path = required.path, reason = reason, row = required.row, col = required.col }
        )
      end
    end
  end

  visit(path, paths.source(path, bufnr))
  return diagnostics
end

function M.message(diagnostic)
  if not diagnostic.require_path then
    return diagnostic.reason
  end
  return string.format("require %q: %s", diagnostic.require_path, diagnostic.reason)
end

function M.publish(bufnr)
  for diagnostic_buffer in pairs(diagnostic_buffers) do
    vim.diagnostic.reset(namespace, diagnostic_buffer)
  end
  diagnostic_buffers = {}

  local diagnostics = M.diagnostics(bufnr)
  local by_buffer = {}
  for _, diagnostic in ipairs(diagnostics) do
    local diagnostic_buffer = vim.fn.bufadd(diagnostic.path)
    by_buffer[diagnostic_buffer] = by_buffer[diagnostic_buffer] or {}
    table.insert(by_buffer[diagnostic_buffer], {
      lnum = diagnostic.row - 1,
      col = diagnostic.col,
      severity = vim.diagnostic.severity.WARN,
      source = "crystal.nvim",
      message = M.message(diagnostic),
    })
  end
  for diagnostic_buffer, entries in pairs(by_buffer) do
    vim.diagnostic.set(namespace, diagnostic_buffer, entries)
    diagnostic_buffers[diagnostic_buffer] = true
  end
  return diagnostics
end

function M.report(diagnostics)
  local quickfix = {}
  local lines = {}
  for _, diagnostic in ipairs(diagnostics) do
    local message = M.message(diagnostic)
    table.insert(
      quickfix,
      { filename = diagnostic.path, lnum = diagnostic.row, col = diagnostic.col + 1, text = message, type = "W" }
    )
    table.insert(lines, string.format("%s: %s", vim.fn.fnamemodify(diagnostic.path, ":."), message))
  end
  vim.fn.setqflist({}, " ", { title = "Crystal require diagnostics", items = quickfix })
  if #diagnostics == 0 then
    vim.notify("crystal.nvim: all project requires resolve", vim.log.levels.INFO)
  else
    vim.notify("crystal.nvim: unresolved requires\n" .. table.concat(lines, "\n"), vim.log.levels.WARN)
  end
end

return M

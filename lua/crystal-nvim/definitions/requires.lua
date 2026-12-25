local M = {}
local paths = require("crystal-nvim.definitions.paths")
local cache_store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local resolve_path = paths.resolve_path
local resolved_root = paths.resolved_root
local file_signature = paths.file_signature
local crystal_paths = paths.crystal_paths
local source_for = paths.source_for
local standard_library_paths = stdlib.standard_library_paths
local cached_project = cache_store.cached_project
local require_diagnostics_namespace = vim.api.nvim_create_namespace("crystal-nvim-requires")
local require_diagnostic_buffers = {}

local function declared_dependencies(project_root, cache)
  cache.dependencies = cache.dependencies or {}
  local signature = file_signature(vim.fs.joinpath(project_root, "shard.yml"))
  local cached = cache.dependencies[project_root]
  if cached and cached.signature == signature then
    return cached.names
  end
  local dependencies = {}
  local indentation
  local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(project_root, "shard.yml"))
  if not ok then
    cache.dependencies[project_root] = { signature = signature, names = dependencies }
    return dependencies
  end
  for _, line in ipairs(lines) do
    local spaces = #(line:match("^(%s*)") or "")
    if line:match("^%s*dependencies:%s*$") then
      indentation = spaces
    elseif indentation and spaces <= indentation and line:match("%S") then
      break
    elseif indentation and spaces == indentation + 2 then
      local name = line:match("^%s*([%w_-]+):")
      if name then
        dependencies[name] = true
      end
    end
  end
  cache.dependencies[project_root] = { signature = signature, names = dependencies }
  return dependencies
end

local function locked_dependencies(project_root, cache)
  cache.lockfiles = cache.lockfiles or {}
  local path = vim.fs.joinpath(project_root, "shard.lock")
  local signature = file_signature(path)
  local cached = cache.lockfiles[project_root]
  if cached and cached.signature == signature then
    return cached.dependencies
  end
  local dependencies = {}
  local indentation
  local current
  local ok, lines = pcall(vim.fn.readfile, path)
  if ok then
    for _, line in ipairs(lines) do
      local spaces = #(line:match("^(%s*)") or "")
      if line:match("^%s*shards:%s*$") then
        indentation = spaces
      elseif indentation and spaces <= indentation and line:match("%S") then
        break
      elseif indentation and spaces == indentation + 2 then
        current = line:match("^%s*([%w_-]+):")
        if current then
          dependencies[current] = {}
        end
      elseif current and spaces > indentation + 2 then
        local value = line:match("^%s*path:%s*[\"']?([^\"'#]+)")
        if value then
          dependencies[current].path = value:match("^%s*(.-)%s*$")
        end
      end
    end
  end
  cache.lockfiles[project_root] = { signature = signature, dependencies = dependencies }
  return dependencies
end

local function installed_shard_root(root, name)
  for _, path in ipairs(vim.fn.globpath(vim.fs.joinpath(root, "lib"), "*", false, true)) do
    if vim.fs.basename(path) == name then
      return resolve_path(path)
    end
    if vim.uv.fs_stat(path .. "/shard.yml") then
      local installed_name
      local ok, lines = pcall(vim.fn.readfile, path .. "/shard.yml")
      if ok then
        for _, line in ipairs(lines) do
          installed_name = line:match("^%s*name:%s*[\"']?([%w_-]+)")
          if installed_name then
            break
          end
        end
      end
      if installed_name == name then
        return resolve_path(path)
      end
    end
  end
end

local function dependency_root(root, project_root, cache, name)
  if not declared_dependencies(project_root, cache)[name] then
    return nil, "undeclared shard '" .. name .. "'"
  end
  local lock_root = root
  local locked = locked_dependencies(lock_root, cache)[name]
  if not locked and project_root ~= root then
    lock_root = project_root
    locked = locked_dependencies(lock_root, cache)[name]
  end
  if locked and locked.path then
    local path = locked.path:sub(1, 1) == "/" and locked.path or vim.fs.joinpath(lock_root, locked.path)
    path = resolve_path(path)
    if vim.uv.fs_stat(path) then
      return path
    end
  end
  local path = installed_shard_root(project_root, name) or (project_root ~= root and installed_shard_root(root, name))
  if path then
    return path
  end
  return nil, "missing shard source"
end

local function require_candidates(base, name)
  if name:match("%.cr$") then
    return { vim.fs.joinpath(base, name) }
  end
  return {
    vim.fs.joinpath(base, name .. ".cr"),
    vim.fs.joinpath(base, name, vim.fs.basename(name) .. ".cr"),
  }
end

local function within(path, boundary)
  boundary = vim.fs.normalize(boundary)
  return path == boundary or path:sub(1, #boundary + 1) == boundary .. "/"
end

local function wildcard_sources(directory, recursive)
  if recursive then
    return crystal_paths(directory)
  end
  local paths = {}
  local handle = vim.uv.fs_scandir(directory)
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local path = vim.fs.joinpath(directory, name)
    local stat = name:sub(-3) == ".cr" and vim.uv.fs_stat(path)
    if stat and stat.type == "file" then
      table.insert(paths, resolve_path(path))
    end
  end
  table.sort(paths)
  return paths
end

local function resolve_require(entries, name)
  local prefix, wildcard = name:match("^(.*)/(%*%*?)$")
  for _, entry in ipairs(entries) do
    if wildcard then
      local directory = vim.fs.normalize(vim.fn.fnamemodify(vim.fs.joinpath(entry.base, prefix), ":p"))
      local stat = vim.uv.fs_stat(directory)
      if within(directory, entry.boundary) and stat and stat.type == "directory" then
        return wildcard_sources(directory, wildcard == "**")
      end
    else
      for _, candidate in ipairs(require_candidates(entry.base, name)) do
        candidate = vim.fn.fnamemodify(candidate, ":p")
        local stat = vim.uv.fs_stat(candidate)
        if within(candidate, entry.boundary) and stat and stat.type == "file" then
          return { resolve_path(candidate) }
        end
      end
    end
  end
end

local function standard_library_require_path(require_path)
  local entries = {}
  for _, root in ipairs(standard_library_paths()) do
    table.insert(entries, { base = root, boundary = root })
  end
  return resolve_require(entries, require_path)
end

local function shard_entries(shard_root)
  return {
    { base = vim.fs.joinpath(shard_root, "src"), boundary = shard_root },
    { base = shard_root, boundary = shard_root },
  }
end

local function require_paths(source)
  if not source:find("require", 1, true) then
    return {}
  end
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, "crystal")
  if not ok then
    return nil
  end
  local paths = {}
  local function visit(node)
    if node:type() == "require" then
      local string = node:named_child(0)
      local value = string and vim.treesitter.get_node_text(string, source):match("^[%\"'](.-)[%\"']$")
      if value then
        local row, col = string:range()
        table.insert(paths, { path = value, row = row + 1, col = col + 1 })
      end
      return
    end
    for child in node:iter_children() do
      visit(child)
    end
  end
  local parsed, trees = pcall(parser.parse, parser)
  if not parsed then
    return nil
  end
  visit(trees[1]:root())
  return paths
end

local function required_path(root, cache, path, require_path)
  if require_path:sub(1, 1) == "." then
    local resolved = resolve_require({ { base = vim.fs.dirname(path), boundary = resolved_root(path) } }, require_path)
    if resolved then
      return resolved
    end
    return nil, require_path:match("/%*%*?$") and "missing relative directory" or "missing relative source"
  end
  local owner = resolved_root(path)
  local shard, nested = require_path:match("^([^/]+)/(.+)$")
  if shard then
    if not declared_dependencies(owner, cache)[shard] and standard_library_require_path(require_path) then
      return nil, "standard library source"
    end
    local shard_root, error = dependency_root(root, owner, cache, shard)
    if not shard_root then
      return nil, error
    end
    return resolve_require(shard_entries(shard_root), nested), "missing shard source"
  end
  local reason = "missing project source"
  if declared_dependencies(owner, cache)[require_path] then
    local shard_root, error = dependency_root(root, owner, cache, require_path)
    reason = error or "missing shard source"
    local resolved = shard_root and resolve_require(shard_entries(shard_root), require_path)
    if resolved then
      return resolved
    end
  end
  if standard_library_require_path(require_path) then
    return nil, "standard library source"
  end
  return resolve_require({ { base = vim.fs.joinpath(root, "src"), boundary = root } }, require_path), reason
end

local function required_paths(root, cache, path, source, bufnr)
  local paths = {}
  local seen = {}
  local has_require = false
  cache.requires = cache.requires or {}
  local buffers = {}
  for _, loaded in ipairs(vim.api.nvim_list_bufs()) do
    local loaded_path = vim.api.nvim_buf_get_name(loaded)
    if vim.api.nvim_buf_is_loaded(loaded) and vim.bo[loaded].modified and loaded_path ~= "" then
      buffers[resolve_path(loaded_path)] = loaded
    end
  end
  local function signature(current_path)
    local owner = resolved_root(current_path)
    local dependencies = table.concat({
      file_signature(vim.fs.joinpath(owner, "shard.yml")) or "",
      file_signature(vim.fs.joinpath(owner, "shard.lock")) or "",
      file_signature(vim.fs.joinpath(root, "shard.lock")) or "",
    }, ";")
    local buffer = buffers[current_path]
    if buffer then
      return "buffer:" .. vim.api.nvim_buf_get_changedtick(buffer) .. ";" .. dependencies
    end
    return (file_signature(current_path) or "") .. ";" .. dependencies
  end
  local function visit(current_path, current_source)
    if seen[current_path] then
      return
    end
    seen[current_path] = true
    paths[#paths + 1] = current_path
    local current_signature = signature(current_path)
    local entry = cache.requires[current_path]
    if not entry or entry.signature ~= current_signature then
      entry = { signature = current_signature, paths = {} }
      current_source = current_source or source_for(current_path, buffers[current_path])
      local requires = require_paths(current_source)
      if not requires then
        return
      end
      for _, require_path in ipairs(requires) do
        for _, resolved in ipairs(required_path(root, cache, current_path, require_path.path) or {}) do
          table.insert(entry.paths, resolved)
        end
      end
      cache.requires[current_path] = entry
    end
    for _, resolved in ipairs(entry.paths) do
      has_require = true
      visit(resolved)
    end
  end
  visit(path, source)
  return has_require and paths or nil
end

function M.require_diagnostics(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    return {}
  end
  local absolute = resolve_path(path)
  local root = paths.root(absolute)
  local cache = cached_project(root)
  local diagnostics = {}
  local seen = {}
  local buffers = {}
  for _, loaded in ipairs(vim.api.nvim_list_bufs()) do
    local loaded_path = vim.api.nvim_buf_get_name(loaded)
    if vim.api.nvim_buf_is_loaded(loaded) and vim.bo[loaded].modified and loaded_path ~= "" then
      buffers[resolve_path(loaded_path)] = loaded
    end
  end
  local function visit(current_path, source)
    if seen[current_path] then
      return
    end
    seen[current_path] = true
    local requires = require_paths(source)
    if not requires then
      table.insert(diagnostics, {
        path = current_path,
        reason = "Crystal Tree-sitter parser unavailable",
        row = 1,
        col = 0,
      })
      return
    end
    for _, require_path in ipairs(requires) do
      local resolved, reason = required_path(root, cache, current_path, require_path.path)
      if resolved then
        for _, resolved_path in ipairs(resolved) do
          visit(resolved_path, source_for(resolved_path, buffers[resolved_path]))
        end
      elseif reason ~= "standard library source" then
        table.insert(diagnostics, {
          path = current_path,
          require_path = require_path.path,
          reason = reason,
          row = require_path.row,
          col = require_path.col,
        })
      end
    end
  end
  visit(absolute, source_for(absolute, bufnr))
  return diagnostics
end

local function require_diagnostic_message(diagnostic)
  if not diagnostic.require_path then
    return diagnostic.reason
  end
  return string.format("require %q: %s", diagnostic.require_path, diagnostic.reason)
end

function M.publish_require_diagnostics(bufnr)
  for diagnostic_buffer in pairs(require_diagnostic_buffers) do
    vim.diagnostic.reset(require_diagnostics_namespace, diagnostic_buffer)
  end
  require_diagnostic_buffers = {}

  local diagnostics = M.require_diagnostics(bufnr)
  local by_buffer = {}
  for _, diagnostic in ipairs(diagnostics) do
    local diagnostic_buffer = vim.fn.bufadd(diagnostic.path)
    by_buffer[diagnostic_buffer] = by_buffer[diagnostic_buffer] or {}
    table.insert(by_buffer[diagnostic_buffer], {
      lnum = diagnostic.row - 1,
      col = diagnostic.col,
      severity = vim.diagnostic.severity.WARN,
      source = "crystal.nvim",
      message = require_diagnostic_message(diagnostic),
    })
  end
  for diagnostic_buffer, entries in pairs(by_buffer) do
    vim.diagnostic.set(require_diagnostics_namespace, diagnostic_buffer, entries)
    require_diagnostic_buffers[diagnostic_buffer] = true
  end
  return diagnostics
end

M.required_paths = required_paths
M.require_diagnostic_message = require_diagnostic_message

return M

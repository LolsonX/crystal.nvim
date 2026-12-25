local M = {}
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local disk_source = paths.disk_source
local source_for = paths.source_for
local file_signature = paths.file_signature
local crystal_paths = paths.crystal_paths
local parse_file = parser.parse_file
local restore_index = parser.restore_index
local stored_symbols = parser.stored_symbols
local project_cache = {}
local disk_cache = {}
local disk_cache_write_pending = false
local pending_disk_projects = {}
local cache_clock = 0
local cache_generation = 0
local max_cached_projects = 8
local disk_cache_version = 7

function M.generation()
  return cache_generation
end

function M.directory()
  return vim.g.crystal_nvim_cache_dir or vim.fs.joinpath(vim.fn.stdpath("cache"), "crystal-nvim", "definitions")
end

local function cache_path(root)
  return vim.fs.joinpath(M.directory(), vim.fn.sha256(root) .. ".mpack")
end

local function load_disk_cache(root)
  if disk_cache[root] ~= nil then
    return disk_cache[root] or nil
  end
  local ok, lines = pcall(vim.fn.readfile, cache_path(root), "b")
  if not ok then
    disk_cache[root] = false
    return nil
  end
  local decoded_ok, stored = pcall(function()
    return vim.mpack.decode(vim.base64.decode(table.concat(lines)))
  end)
  if decoded_ok and type(stored) == "table" and stored.version == disk_cache_version and stored.root == root and type(stored.files) == "table" then
    disk_cache[root] = stored
    return stored
  end
  disk_cache[root] = false
end

local function save_disk_cache()
  if disk_cache_write_pending then
    return
  end
  disk_cache_write_pending = true
  vim.defer_fn(function()
    disk_cache_write_pending = false
    for root, pending in pairs(pending_disk_projects) do
      if pending.generation ~= cache_generation then
        pending_disk_projects[root] = nil
        goto continue
      end
      local cache = pending.cache
      local files = {}
      for path, file in pairs(cache.files) do
        files[path] = { signature = file.signature, symbols = stored_symbols(file.index) }
      end
      local stored = { version = disk_cache_version, root = root, files = files }
      disk_cache[root] = stored
      pending_disk_projects[root] = nil
      if vim.uv.fs_stat(root) then
        local path = pending.path
        vim.fn.mkdir(vim.fs.dirname(path), "p")
        local temp = path .. "." .. vim.uv.hrtime() .. ".tmp"
        local ok, encoded = pcall(vim.mpack.encode, stored)
        if ok and vim.fn.writefile({ vim.base64.encode(encoded) }, temp) == 0 and vim.uv.fs_rename(temp, path) then
          -- Atomic rename completed.
        else
          vim.uv.fs_unlink(temp)
        end
      end
      ::continue::
    end
  end, 10)
end

local function hydrate_project(root)
  local stored = load_disk_cache(root)
  if not stored then
    return { files = {}, buffers = {} }
  end
  local files = {}
  for path, file in pairs(stored.files) do
    if type(path) ~= "string" or type(file) ~= "table" or type(file.signature) ~= "string" or type(file.symbols) ~= "table" then
      return { files = {}, buffers = {} }
    end
    local ok, index = pcall(restore_index, file.symbols)
    if not ok then
      return { files = {}, buffers = {} }
    end
    files[path] = { signature = file.signature, index = index }
  end
  local paths = vim.tbl_keys(files)
  table.sort(paths)
  return { files = files, paths = paths, buffers = {}, needs_validation = true }
end

local function persist_project(root, cache)
  pending_disk_projects[root] = { cache = cache, path = cache_path(root), generation = cache_generation }
  save_disk_cache()
end

local function cached_file_index(cache, path, before_parse)
  local signature = file_signature(path)
  if not signature then
    return nil
  end
  local file = cache.files[path]
  if not file or file.signature ~= signature then
    if before_parse then
      before_parse()
    end
    local index, parsed = parse_file(disk_source(path), path)
    if not parsed then
      return nil, false
    end
    file = { signature = signature, index = index }
    cache.files[path] = file
    return file.index, true
  end
  return file.index, false
end

local function indexing_progress(total)
  if total < 25 then
    return function() end
  end
  return function(complete)
    vim.notify(
      complete and "Crystal project indexed." or "Indexing Crystal project...",
      vim.log.levels.INFO,
      { title = "crystal.nvim" }
    )
  end
end

local function start_indexing(root, cache)
  if cache.loading then
    return
  end
  local paths = crystal_paths(root)
  local state = {
    position = 1,
    seen = {},
    changed = false,
    progress = indexing_progress(#paths),
    generation = cache_generation,
  }
  cache.loading = state
  state.progress()

  local function finish()
    if state.generation ~= cache_generation or project_cache[root] ~= cache then
      return
    end
    for path in pairs(cache.files) do
      if not state.seen[path] then
        cache.files[path] = nil
        state.changed = true
      end
    end
    cache.paths = vim.tbl_keys(cache.files)
    table.sort(cache.paths)
    cache.loading = nil
    cache.initialized = true
    cache.checked_at = nil
    if state.changed then
      cache.index = nil
      persist_project(root, cache)
    end
    state.progress(true)
  end

  local function process()
    if cache.loading ~= state or state.generation ~= cache_generation or project_cache[root] ~= cache then
      if cache.loading == state then
        cache.loading = nil
      end
      return
    end
    local last = math.min(state.position + 23, #paths)
    for position = state.position, last do
      local absolute = vim.fn.fnamemodify(paths[position], ":p")
      local index, changed = cached_file_index(cache, absolute)
      if index then
        state.changed = state.changed or changed
        state.seen[absolute] = true
      end
    end
    state.position = last + 1
    if state.position > #paths then
      finish()
    else
      vim.defer_fn(process, 0)
    end
  end

  state.process = process
  vim.defer_fn(process, 0)
end

local function cache_has_changes(root, cache)
  local paths = crystal_paths(root)
  if #paths ~= #cache.paths then
    return true
  end
  for _, path in ipairs(paths) do
    local absolute = vim.fn.fnamemodify(path, ":p")
    local file = cache.files[absolute]
    if not file or file.signature ~= file_signature(absolute) then
      return true
    end
  end
  return false
end

local function cached_project(root)
  local cache = project_cache[root] or hydrate_project(root)
  project_cache[root] = cache
  cache_clock = cache_clock + 1
  cache.last_used = cache_clock
  local now = vim.uv.now()
  local stale = not cache.loading and (not cache.checked_at or now - cache.checked_at >= 1000)
  if stale and cache.initialized and not cache.needs_validation then
    cache.checked_at = now
  end
  if not cache.validation_scheduled and (cache.needs_validation or not cache.initialized or (stale and cache_has_changes(root, cache))) then
    local delay = cache.needs_validation and 250 or 0
    cache.needs_validation = nil
    cache.validation_scheduled = true
    local function begin()
      cache.validation_scheduled = nil
      start_indexing(root, cache)
    end
    if delay == 0 then
      begin()
    else
      vim.defer_fn(begin, delay)
    end
  end

  local count = 0
  local oldest_root
  local oldest_used
  for cached_root, cached in pairs(project_cache) do
    count = count + 1
    if not oldest_used or cached.last_used < oldest_used then
      oldest_root = cached_root
      oldest_used = cached.last_used
    end
  end
  if count > max_cached_projects then
    project_cache[oldest_root] = nil
  end

  return cache
end

local function cached_buffer(cache, bufnr, path)
  local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
  local buffer = cache.buffers[bufnr]
  if not buffer or buffer.path ~= path or buffer.changedtick ~= changedtick then
    buffer = {
      path = path,
      changedtick = changedtick,
      index = parse_file(source_for(path, bufnr), path),
    }
    cache.buffers[bufnr] = buffer
  end
  return buffer.index
end

function M.prewarm(root)
  local cache = project_cache[root]
  if not cache then
    cached_project(root)
  elseif cache.initialized and not cache.loading and not cache.validation_scheduled then
    cache.validation_scheduled = true
    vim.defer_fn(function()
      if project_cache[root] ~= cache then
        return
      end
      cache.validation_scheduled = nil
      if cache_has_changes(root, cache) then
        start_indexing(root, cache)
      end
    end, 0)
  end
end

function M.clear()
  project_cache = {}
  disk_cache = {}
  pending_disk_projects = {}
  cache_clock = 0
end

function M.clear_files()
  cache_generation = cache_generation + 1
  M.clear()
  for _, path in ipairs(vim.fn.globpath(M.directory(), "*.mpack", false, true)) do
    local name = vim.fs.basename(path)
    if name:match("^[0-9a-fA-F]+%.mpack$") or name:match("^stdlib%-[0-9a-fA-F]+%.mpack$") then
      vim.fn.delete(path)
    end
  end
end

function M.invalidate()
  for _, cache in pairs(project_cache) do
    cache.checked_at = nil
  end
end

M.cached_file_index = cached_file_index
M.cached_project = cached_project
M.cached_buffer = cached_buffer

return M

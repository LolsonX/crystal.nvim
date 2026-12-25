local M = {}
local paths = require("crystal-nvim.definitions.paths")
local parser = require("crystal-nvim.definitions.parser")
local project_version = 8
local max_cached_projects = 8
local project_cache = {}
local pending_writes = {}
local write_scheduled = false
local cache_clock = 0
local configured_directory

function M.configure(options)
  configured_directory = options.cache_dir and vim.fn.expand(options.cache_dir)
end

function M.directory()
  return configured_directory
    or vim.g.crystal_nvim_cache_dir
    or vim.fs.joinpath(vim.fn.stdpath("cache"), "crystal-nvim", "definitions")
end

function M.file(root, prefix)
  return vim.fs.joinpath(M.directory(), (prefix or "") .. vim.fn.sha256(root) .. ".mpack")
end

function M.read(path, version)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local data = file:read("*a")
  file:close()
  local ok, stored = pcall(vim.mpack.decode, data)
  if ok and type(stored) == "table" and stored.version == version then
    return stored
  end
end

local function write(path, value)
  local ok, encoded = pcall(vim.mpack.encode, value)
  if not ok then
    return
  end
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local temp = string.format("%s.%d.%d.tmp", path, vim.uv.os_getpid(), vim.uv.hrtime())
  local file = io.open(temp, "wb")
  if not file then
    return
  end
  local written = file:write(encoded)
  file:close()
  if not (written and vim.uv.fs_rename(temp, path)) then
    vim.uv.fs_unlink(temp)
  end
end

function M.persist(path, build)
  pending_writes[path] = build
  if write_scheduled then
    return
  end
  write_scheduled = true
  vim.defer_fn(function()
    write_scheduled = false
    local writes = pending_writes
    pending_writes = {}
    for file, value in pairs(writes) do
      value = value()
      if value then
        write(file, value)
      end
    end
  end, 10)
end

function M.store_files(files)
  local stored = {}
  for path, file in pairs(files) do
    stored[path] = { signature = file.signature, symbols = parser.store(file.index) }
  end
  return stored
end

function M.restore_files(stored)
  if type(stored) ~= "table" then
    return nil
  end
  local files = {}
  for path, file in pairs(stored) do
    if
      type(path) ~= "string"
      or type(file) ~= "table"
      or type(file.signature) ~= "string"
      or type(file.symbols) ~= "table"
    then
      return nil
    end
    local ok, index = pcall(parser.restore, file.symbols)
    if not ok then
      return nil
    end
    files[path] = { signature = file.signature, index = index }
  end
  return files
end

function M.file_index(cache, path)
  local signature = paths.signature(path)
  if not signature then
    return nil
  end
  local file = cache.files[path]
  if file and file.signature == signature then
    return file.index, false
  end
  local index, parsed = parser.parse(paths.read(path), path)
  if not parsed then
    return nil, false
  end
  cache.files[path] = { signature = signature, index = index }
  return index, true
end

local function hydrate(root)
  local stored = M.read(M.file(root), project_version)
  local files = stored and stored.root == root and M.restore_files(stored.files)
  if not files then
    return { files = {}, buffers = {} }
  end
  local sorted = vim.tbl_keys(files)
  table.sort(sorted)
  return { files = files, paths = sorted, buffers = {}, needs_validation = true }
end

local function persist_project(root, cache)
  M.persist(M.file(root), function()
    if vim.uv.fs_stat(root) then
      return { version = project_version, root = root, files = M.store_files(cache.files) }
    end
  end)
end

local function notify_progress(complete)
  vim.notify(
    complete and "Crystal project indexed." or "Indexing Crystal project...",
    vim.log.levels.INFO,
    { title = "crystal.nvim" }
  )
end

local function start_indexing(root, cache)
  if cache.loading then
    return
  end
  local files = paths.crystal_files(root)
  local state = { position = 1, seen = {}, changed = false, notify = #files >= 25 }
  cache.loading = state
  if state.notify then
    notify_progress(false)
  end

  local function finish()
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
    if state.notify then
      notify_progress(true)
    end
  end

  function state.process()
    if cache.loading ~= state or project_cache[root] ~= cache then
      if cache.loading == state then
        cache.loading = nil
      end
      return
    end
    local last = math.min(state.position + 23, #files)
    for position = state.position, last do
      local path = files[position]
      local index, changed = M.file_index(cache, path)
      if index then
        state.changed = state.changed or changed
        state.seen[path] = true
      end
    end
    state.position = last + 1
    if state.position > #files then
      finish()
    else
      vim.defer_fn(state.process, 0)
    end
  end

  vim.defer_fn(state.process, 0)
end

local function has_changes(root, cache)
  local files = paths.crystal_files(root)
  if #files ~= #cache.paths then
    return true
  end
  for _, path in ipairs(files) do
    local file = cache.files[path]
    if not file or file.signature ~= paths.signature(path) then
      return true
    end
  end
  return false
end

local function validate_later(root, cache, delay, only_changes)
  cache.validation_scheduled = true
  vim.defer_fn(function()
    if project_cache[root] ~= cache then
      return
    end
    cache.validation_scheduled = nil
    if not only_changes or has_changes(root, cache) then
      start_indexing(root, cache)
    end
  end, delay)
end

local function evict()
  local count = 0
  local oldest
  for root, cache in pairs(project_cache) do
    count = count + 1
    if not oldest or cache.last_used < project_cache[oldest].last_used then
      oldest = root
    end
  end
  if count > max_cached_projects then
    project_cache[oldest] = nil
  end
end

local function cached_project(root)
  local cache = project_cache[root] or hydrate(root)
  project_cache[root] = cache
  cache_clock = cache_clock + 1
  cache.last_used = cache_clock
  local now = vim.uv.now()
  local stale = not cache.loading and (not cache.checked_at or now - cache.checked_at >= 1000)
  if stale and cache.initialized and not cache.needs_validation then
    cache.checked_at = now
  end
  if not cache.validation_scheduled then
    if cache.needs_validation then
      cache.needs_validation = nil
      validate_later(root, cache, 250)
    elseif not cache.initialized or (stale and has_changes(root, cache)) then
      start_indexing(root, cache)
    end
  end
  evict()
  return cache
end

local function finish_loading(cache)
  while cache.loading do
    cache.loading.process()
  end
end

function M.project(root, complete)
  local cache = cached_project(root)
  if complete and cache.loading then
    finish_loading(cache)
    cached_project(root)
    finish_loading(cache)
  end
  return cache
end

function M.buffer_index(cache, bufnr, path)
  local changedtick = vim.api.nvim_buf_get_changedtick(bufnr)
  local buffer = cache.buffers[bufnr]
  if not buffer or buffer.path ~= path or buffer.changedtick ~= changedtick then
    buffer = { path = path, changedtick = changedtick, index = parser.parse(paths.source(path, bufnr), path) }
    cache.buffers[bufnr] = buffer
  end
  return buffer.index
end

function M.prune_buffers(cache)
  for bufnr, buffer in pairs(cache.buffers) do
    if
      not vim.api.nvim_buf_is_valid(bufnr)
      or not vim.api.nvim_buf_is_loaded(bufnr)
      or vim.api.nvim_buf_get_name(bufnr) ~= buffer.path
    then
      cache.buffers[bufnr] = nil
    end
  end
end

function M.prewarm(root)
  local cache = project_cache[root]
  if not cache then
    cached_project(root)
  elseif cache.initialized and not cache.loading and not cache.validation_scheduled then
    validate_later(root, cache, 0, true)
  end
end

function M.indexing(root)
  local cache = project_cache[root]
  return cache ~= nil and (cache.loading ~= nil or cache.validation_scheduled == true)
end

function M.invalidate()
  for _, cache in pairs(project_cache) do
    cache.checked_at = nil
  end
end

function M.clear()
  project_cache = {}
  pending_writes = {}
  cache_clock = 0
end

function M.clear_files()
  M.clear()
  for _, path in ipairs(vim.fn.globpath(M.directory(), "*.mpack", false, true)) do
    local name = vim.fs.basename(path)
    if name:match("^[0-9a-fA-F]+%.mpack$") or name:match("^stdlib%-[0-9a-fA-F]+%.mpack$") then
      vim.fn.delete(path)
    end
  end
end

return M

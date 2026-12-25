local M = {}
local platform = require("crystal-nvim.platform")
local project_cache = {}
local stdlib_cache = {}
local disk_cache = {}
local disk_cache_write_pending = false
local pending_disk_projects = {}
local cache_clock = 0
local cache_generation = 0
local max_cached_projects = 8
local disk_cache_version = 7
local stdlib_cache_version = 6
local stdlib_enabled = true
local stdlib_paths
local definition_mapping = "gd"
local implementation_mapping = "gD"
local managed_mappings = {}
local require_diagnostics_namespace = vim.api.nvim_create_namespace("crystal-nvim-requires")
local require_diagnostic_buffers = {}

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

local function disk_source(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and table.concat(lines, "\n") or ""
end

local function resolve_path(path)
  local absolute = vim.fn.fnamemodify(path, ":p")
  if #absolute > 1 then
    absolute = absolute:gsub("/$", "")
  end
  local real = vim.uv.fs_realpath(absolute)
  if real then
    return real
  end
  local parent = vim.uv.fs_realpath(vim.fs.dirname(absolute))
  return parent and vim.fs.joinpath(parent, vim.fs.basename(absolute)) or absolute
end

local function resolve_paths(paths)
  local resolved = {}
  for _, path in ipairs(paths) do
    table.insert(resolved, resolve_path(path))
  end
  return resolved
end

local function source_for(path, bufnr)
  local absolute = resolve_path(path)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) and resolve_path(vim.api.nvim_buf_get_name(bufnr)) == absolute then
    return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  end
  return disk_source(absolute)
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

local function directory_root(current, fallback)
  local git_root

  while current and current ~= "" do
    if vim.uv.fs_stat(current .. "/shard.yml") then
      return current
    end
    if not git_root and vim.uv.fs_stat(current .. "/.git") then
      git_root = current
    end
    local parent = vim.fs.dirname(current)
    if parent == current then
      break
    end
    current = parent
  end

  return git_root or fallback
end

local function resolved_root(path)
  local directory = vim.fs.dirname(path)
  return directory_root(directory, directory)
end

function M.root(path)
  local current = vim.fn.fnamemodify(path, ":p")
  if not current:match("/$") then
    current = vim.fs.dirname(current)
  end
  return directory_root(resolve_path(current)) or resolve_path(vim.fn.fnamemodify(path, ":p:h"))
end

local function file_signature(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" then
    return nil
  end
  return string.format("%d:%d:%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.ctime.sec, stat.ctime.nsec, stat.size), stat
end

local function crystal_paths(root)
  local paths = {}
  local visited = {}
  root = resolve_path(root)

  local function visit(directory)
    local real = vim.uv.fs_realpath(directory)
    if not real or visited[real] then
      return
    end
    visited[real] = true
    local handle = vim.uv.fs_scandir(directory)
    if not handle then
      return
    end
    while true do
      local name, kind = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local path = vim.fs.joinpath(directory, name)
      if kind == "unknown" then
        local stat = vim.uv.fs_stat(path)
        kind = stat and stat.type
      end
      if kind == "directory" and name:sub(1, 1) == "." then
        kind = nil
      elseif kind == "directory" then
        local stat = vim.uv.fs_lstat(path)
        if not stat or stat.type ~= "link" then
          visit(path)
        end
      elseif kind == "link" then
        local stat = vim.uv.fs_stat(path)
        if stat and stat.type == "file" and name:sub(-3) == ".cr" then
          table.insert(paths, resolve_path(path))
        end
      elseif kind == "file" and name:sub(-3) == ".cr" then
        table.insert(paths, path)
      end
    end
  end

  visit(root)
  table.sort(paths)
  return paths
end

local function cache_path(root)
  local directory = vim.g.crystal_nvim_cache_dir or vim.fs.joinpath(vim.fn.stdpath("cache"), "crystal-nvim", "definitions")
  return vim.fs.joinpath(directory, vim.fn.sha256(root) .. ".mpack")
end

local function stdlib_cache_path(root)
  local directory = vim.g.crystal_nvim_cache_dir or vim.fs.joinpath(vim.fn.stdpath("cache"), "crystal-nvim", "definitions")
  return vim.fs.joinpath(directory, "stdlib-" .. vim.fn.sha256(root) .. ".mpack")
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
  local generation = cache_generation
  vim.defer_fn(function()
    if generation ~= cache_generation then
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
  local root = M.root(absolute)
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

function M.prewarm(bufnr)
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    return
  end
  local root = M.root(resolve_path(path))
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

function M.clear_cache()
  libc_target = nil
  project_cache = {}
  stdlib_cache = {}
  disk_cache = {}
  pending_disk_projects = {}
  cache_clock = 0
end

function M.clear_disk_cache()
  cache_generation = cache_generation + 1
  M.clear_cache()
  local directory = vim.g.crystal_nvim_cache_dir or vim.fs.joinpath(vim.fn.stdpath("cache"), "crystal-nvim", "definitions")
  for _, path in ipairs(vim.fn.globpath(directory, "*.mpack", false, true)) do
    local name = vim.fs.basename(path)
    if name:match("^[0-9a-fA-F]+%.mpack$") or name:match("^stdlib%-[0-9a-fA-F]+%.mpack$") then
      vim.fn.delete(path)
    end
  end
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
  local index = index_project(M.root(absolute), bufnr)
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local targets = candidates_from(index, absolute, row, name, receiver, qualified_name)
  if not stdlib_enabled or local_targets(targets) then
    return targets
  end

  local kind, lookup_name = stdlib_lookup(index, absolute, row, name, receiver, qualified_name)
  add_symbols(index, index_stdlib(kind, lookup_name), true)
  return candidates_from(index, absolute, row, name, receiver, qualified_name)
end

function M.find(bufnr)
  return one(M.candidates(bufnr))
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
  local index = index_project(M.root(absolute), bufnr)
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

local function resolved_path(path)
  local absolute = vim.fn.fnamemodify(path, ":p")
  return vim.uv.fs_realpath(absolute) or absolute
end

local function jump_to(target)
  local window = vim.api.nvim_get_current_win()
  local origin = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(window)
  vim.cmd("normal! m'")
  if resolved_path(vim.api.nvim_buf_get_name(origin)) ~= resolved_path(target.path) then
    local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(target.path))
    if not ok then
      vim.notify("crystal.nvim: could not open definition: " .. err, vim.log.levels.WARN)
      return false
    end
  end
  local row = math.max(1, math.min(target.row + 1, vim.api.nvim_buf_line_count(0)))
  local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
  local col = math.max(0, math.min(target.col or 0, math.max(#line - 1, 0)))
  vim.api.nvim_win_set_cursor(0, { row, col })
  vim.fn.settagstack(window, {
    items = { { tagname = target.name or "", from = { origin, cursor[1], cursor[2] + 1, 0 } } },
  }, "t")
  return true
end

local function display_path(path, project_root)
  local absolute = vim.fn.fnamemodify(path, ":p")
  if stdlib_enabled then
    for _, root in ipairs(standard_library_paths()) do
      local prefix = root .. "/"
      if absolute:sub(1, #prefix) == prefix then
        return absolute:sub(#prefix + 1)
      end
    end
  end
  if project_root then
    local prefix = project_root .. "/lib/"
    if absolute:sub(1, #prefix) == prefix then
      return absolute:sub(#prefix + 1)
    end
  end
  return vim.fn.fnamemodify(absolute, ":.")
end

local function target_group(path, project_root)
  local absolute = vim.fn.fnamemodify(path, ":p")
  if stdlib_enabled then
    for _, root in ipairs(standard_library_paths()) do
      if absolute:sub(1, #root + 1) == root .. "/" then
        return "stdlib", 3
      end
    end
  end
  if project_root and absolute:sub(1, #project_root + 5) == project_root .. "/lib/" then
    return "shard", 2
  end
  return "project", 1
end

local function choose_target(bufnr, targets, prompt)
  if #targets == 1 then
    return jump_to(targets[1])
  end

  local project_root = M.root(vim.api.nvim_buf_get_name(bufnr))
  table.sort(targets, function(first, second)
    local _, first_rank = target_group(first.path, project_root)
    local _, second_rank = target_group(second.path, project_root)
    if first_rank ~= second_rank then
      return first_rank < second_rank
    end
    return first.path < second.path
  end)
  vim.ui.select(targets, {
    prompt = prompt,
    format_item = function(target)
      local group = target_group(target.path, project_root)
      local owner = target.owner and target.owner .. "::" or ""
      local visibility = target.visibility and " [" .. target.visibility:sub(1, 3) .. "]" or ""
      return string.format("[%s]%s %s %s%s  %s:%d", group, visibility, target.kind, owner, target.name, display_path(target.path, project_root), target.row + 1)
    end,
  }, function(target)
    if target then
      jump_to(target)
    end
  end)
  return true
end

function M.jump(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local targets = M.candidates(bufnr)
  if #targets == 0 then
    vim.notify("crystal.nvim: definition not found", vim.log.levels.INFO)
    return false
  end
  return choose_target(bufnr, targets, "Select Crystal definition")
end

function M.jump_implementation(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local targets = M.implementations(bufnr)
  if #targets == 0 then
    vim.notify("crystal.nvim: implementation not found", vim.log.levels.INFO)
    return false
  end
  return choose_target(bufnr, targets, "Select Crystal implementation")
end

local function buffer_mappings(bufnr)
  local mappings = {}
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    mappings[mapping.lhs] = mapping
  end
  return mappings
end

local function map_definition(bufnr)
  local existing = buffer_mappings(bufnr)
  for lhs, callback in pairs(managed_mappings[bufnr] or {}) do
    local mapping = existing[lhs]
    if mapping and rawequal(mapping.callback, callback) then
      pcall(vim.keymap.del, "n", lhs, { buffer = bufnr })
    end
  end
  managed_mappings[bufnr] = {}
  local mappings = buffer_mappings(bufnr)
  local function set_mapping(lhs, callback, desc)
    if lhs and not mappings[lhs] then
      vim.keymap.set("n", lhs, callback, { buffer = bufnr, desc = desc })
      managed_mappings[bufnr][lhs] = callback
    end
  end
  if definition_mapping then
    set_mapping(definition_mapping, function()
      M.jump(bufnr)
    end, "Crystal definition")
  end
  if implementation_mapping then
    set_mapping(implementation_mapping, function()
      M.jump_implementation(bufnr)
    end, "Crystal implementation")
  end
end

function M.setup(options)
  options = options or {}
  stdlib_enabled = options.stdlib ~= false
  stdlib_paths = options.paths and resolve_paths(options.paths)
  local mappings = options.mappings or {}
  if mappings.definition == false then
    definition_mapping = nil
  else
    definition_mapping = mappings.definition or "gd"
  end
  if mappings.implementation == false then
    implementation_mapping = nil
  else
    implementation_mapping = mappings.implementation or "gD"
  end
  stdlib_cache = {}
  vim.api.nvim_create_user_command("CrystalDefinitionsClearCache", function()
    M.clear_disk_cache()
    vim.notify("crystal.nvim: definition caches cleared", vim.log.levels.INFO)
  end, { desc = "Clear Crystal definition caches", force = true })
  vim.api.nvim_create_user_command("CrystalDefinitionsRequires", function()
    local diagnostics = M.publish_require_diagnostics()
    local quickfix = {}
    for _, diagnostic in ipairs(diagnostics) do
      table.insert(quickfix, {
        filename = diagnostic.path,
        lnum = diagnostic.row,
        col = diagnostic.col + 1,
        text = require_diagnostic_message(diagnostic),
        type = "W",
      })
    end
    vim.fn.setqflist({}, " ", { title = "Crystal require diagnostics", items = quickfix })
    if #diagnostics == 0 then
      vim.notify("crystal.nvim: all project requires resolve", vim.log.levels.INFO)
      return
    end
    local lines = {}
    for _, diagnostic in ipairs(diagnostics) do
      table.insert(lines, string.format("%s: %s", vim.fn.fnamemodify(diagnostic.path, ":."), require_diagnostic_message(diagnostic)))
    end
    vim.notify("crystal.nvim: unresolved requires\n" .. table.concat(lines, "\n"), vim.log.levels.WARN)
  end, { desc = "Show unresolved Crystal requires", force = true })
  local group = vim.api.nvim_create_augroup("CrystalNvimDefinitions", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = "*.cr",
    callback = function()
      for _, cache in pairs(project_cache) do
        cache.checked_at = nil
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      managed_mappings[event.buf] = nil
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "crystal",
    callback = function(event)
      map_definition(event.buf)
      M.prewarm(event.buf)
    end,
  })
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == "crystal" then
      map_definition(bufnr)
      M.prewarm(bufnr)
    end
  end
end

return M

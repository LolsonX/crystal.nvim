local M = {}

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

M.disk_source = disk_source
M.resolve_path = resolve_path
M.resolve_paths = resolve_paths
M.source_for = source_for
M.resolved_root = resolved_root
M.file_signature = file_signature
M.crystal_paths = crystal_paths

return M

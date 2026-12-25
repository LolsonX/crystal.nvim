local M = {}

function M.resolve(path)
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

function M.relative(path, directory)
  local prefix = directory .. "/"
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
end

function M.read(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and table.concat(lines, "\n") or ""
end

function M.source(path, bufnr)
  local absolute = M.resolve(path)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) and M.resolve(vim.api.nvim_buf_get_name(bufnr)) == absolute then
    return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  end
  return M.read(absolute)
end

function M.modified_buffers()
  local buffers = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].modified and name ~= "" then
      buffers[M.resolve(name)] = bufnr
    end
  end
  return buffers
end

local function project_root(directory)
  local git_root
  local current = directory
  while true do
    if vim.uv.fs_stat(current .. "/shard.yml") then
      return current
    end
    if not git_root and vim.uv.fs_stat(current .. "/.git") then
      git_root = current
    end
    local parent = vim.fs.dirname(current)
    if parent == current then
      return git_root or directory
    end
    current = parent
  end
end

function M.root(path)
  local current = vim.fn.fnamemodify(path, ":p")
  if not current:match("/$") then
    current = vim.fs.dirname(current)
  end
  return project_root(M.resolve(current))
end

function M.owner(path)
  return project_root(vim.fs.dirname(path))
end

function M.signature(path)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "file" then
    return string.format("%d:%d:%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.ctime.sec, stat.ctime.nsec, stat.size)
  end
end

function M.crystal_files(root)
  local files = {}
  local visited = {}

  local function visit(directory)
    local real = vim.uv.fs_realpath(directory)
    local handle = real and not visited[real] and vim.uv.fs_scandir(directory)
    if not handle then
      return
    end
    visited[real] = true
    for name, kind in vim.uv.fs_scandir_next, handle do
      local path = vim.fs.joinpath(directory, name)
      if kind == "unknown" then
        local stat = vim.uv.fs_stat(path)
        kind = stat and stat.type
      end
      if kind == "directory" and name:sub(1, 1) ~= "." then
        local stat = vim.uv.fs_lstat(path)
        if not stat or stat.type ~= "link" then
          visit(path)
        end
      elseif name:sub(-3) == ".cr" and kind == "file" then
        table.insert(files, path)
      elseif name:sub(-3) == ".cr" and kind == "link" and M.signature(path) then
        table.insert(files, M.resolve(path))
      end
    end
  end

  visit(M.resolve(root))
  table.sort(files)
  return files
end

return M

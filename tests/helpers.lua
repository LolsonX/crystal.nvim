local M = {}

function M.temp_dir()
  local path = vim.fn.tempname()
  vim.fn.mkdir(path, "p")
  return vim.uv.fs_realpath(path)
end

function M.write(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile(lines, path)
end

function M.create_project()
  local root = M.temp_dir()
  vim.g.crystal_nvim_cache_dir = root .. "/cache"
  M.write(root .. "/shard.yml", { "name: definitions-spec" })
  M.write(root .. "/src/types.cr", {
    "module App",
    "  class Widget",
    "    def initialize",
    "    end",
    "",
    "    def render",
    "    end",
    "  end",
    "",
    "  struct Token",
    "  end",
    "",
    "  VERSION = \"1.0\"",
    "",
    "  macro build",
    "  end",
    "end",
  })
  M.write(root .. "/src/other.cr", {
    "module Other",
    "  class Widget",
    "  end",
    "end",
  })
  M.write(root .. "/src/external.cr", {
    "App::Widget.new",
  })
  local buffer = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buffer, root .. "/src/app.cr")
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
    "module App",
    "  value = Widget.new",
    "  token = Token.new",
    "  version = VERSION",
    "  build",
    "end",
  })
  vim.bo[buffer].filetype = "crystal"
  vim.api.nvim_set_current_buf(buffer)
  return root, buffer
end

function M.remove_project(root, buffer)
  if vim.api.nvim_buf_is_valid(buffer) then
    vim.api.nvim_set_current_buf(buffer)
  end
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    if bufnr ~= buffer and name:sub(1, #root + 1) == root .. "/" then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
  end
  if vim.api.nvim_buf_is_valid(buffer) then
    vim.api.nvim_buf_delete(buffer, { force = true })
  end
  vim.fn.delete(root, "rf")
  vim.g.crystal_nvim_cache_dir = nil
end

return M

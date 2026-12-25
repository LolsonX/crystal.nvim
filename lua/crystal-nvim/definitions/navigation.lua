local M = {}
local paths = require("crystal-nvim.definitions.paths")
local stdlib = require("crystal-nvim.definitions.stdlib")
local standard_library_paths = stdlib.standard_library_paths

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
  if stdlib.enabled() then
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
  if stdlib.enabled() then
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

  local project_root = paths.root(vim.api.nvim_buf_get_name(bufnr))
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

M.choose_target = choose_target

return M

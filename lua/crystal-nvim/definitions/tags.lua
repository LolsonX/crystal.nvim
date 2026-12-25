local M = {}
local lookup = require("crystal-nvim.definitions.lookup")
local tagfunc = "v:lua.require'crystal-nvim.definitions.tags'.find"
local enabled = true

local function entry(target)
  return {
    name = target.name,
    filename = target.path,
    cmd = tostring(target.row + 1),
    kind = target.kind,
  }
end

function M.find(pattern, flags)
  if flags:find("i", 1, true) or flags:find("r", 1, true) then
    return vim.NIL
  end
  local bufnr = vim.api.nvim_get_current_buf()
  local targets = flags:find("c", 1, true) and lookup.candidates(bufnr) or lookup.named(bufnr, pattern)
  if #targets == 0 then
    return vim.NIL
  end
  return vim.tbl_map(entry, targets)
end

function M.configure(option)
  enabled = option ~= false
end

function M.attach(bufnr)
  local current = vim.bo[bufnr].tagfunc
  if enabled and current == "" then
    vim.bo[bufnr].tagfunc = tagfunc
  elseif not enabled and current == tagfunc then
    vim.bo[bufnr].tagfunc = ""
  end
end

return M

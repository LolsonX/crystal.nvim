local M = {}
local paths = require("crystal-nvim.definitions.paths")
local stdlib = require("crystal-nvim.definitions.stdlib")
local parser = require("crystal-nvim.definitions.parser")
local store = require("crystal-nvim.definitions.cache")
local group_ranks = { project = 1, shard = 2, stdlib = 3 }
local names = { "definition", "implementation" }
local methods = { definition = "textDocument/definition", implementation = "textDocument/implementation" }
local managed = {}
local kept = {}
local handlers = {}

local function defaults()
  return { definition = "gd", implementation = rawget(_G, "LazyVim") and "gI" or "gD" }
end

local keys = defaults()

M.plugs = { definition = "<Plug>(crystal-definition)", implementation = "<Plug>(crystal-implementation)" }

local function jump_to(target)
  local window = vim.api.nvim_get_current_win()
  local origin = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(window)
  vim.cmd("normal! m'")
  if paths.resolve(vim.api.nvim_buf_get_name(origin)) ~= paths.resolve(target.path) then
    local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(target.path))
    if not ok then
      vim.notify("crystal.nvim: could not open definition: " .. err, vim.log.levels.WARN)
      return false
    end
  end
  local row = math.max(1, math.min(target.row + 1, vim.api.nvim_buf_line_count(0)))
  local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
  local col = math.max(0, math.min(target.col or 0, #line - 1))
  vim.api.nvim_win_set_cursor(0, { row, col })
  vim.fn.settagstack(window, {
    items = { { tagname = target.name or "", from = { origin, cursor[1], cursor[2] + 1, 0 } } },
  }, "t")
  return true
end

local function location(path, project_root)
  local absolute = vim.fn.fnamemodify(path, ":p")
  local stdlib_path = stdlib.relative(absolute)
  if stdlib_path then
    return "stdlib", stdlib_path
  end
  local shard_path = paths.relative(absolute, project_root .. "/lib")
  if shard_path then
    return "shard", shard_path
  end
  return "project", vim.fn.fnamemodify(absolute, ":.")
end

local function not_found(bufnr, kind, token)
  if not parser.available() then
    return "Crystal Tree-sitter parser unavailable; run :TSInstall crystal", vim.log.levels.WARN
  end
  if not token then
    return "no symbol under cursor", vim.log.levels.INFO
  end
  if store.indexing(paths.root(paths.resolve(vim.api.nvim_buf_get_name(bufnr)))) then
    return "project index is still building; try again shortly", vim.log.levels.INFO
  end
  return "no " .. kind .. " found for " .. token.name, vim.log.levels.INFO
end

function M.go(bufnr, targets, kind, token)
  if #targets == 0 then
    local message, level = not_found(bufnr, kind, token)
    vim.notify("crystal.nvim: " .. message, level)
    return false
  end
  if #targets == 1 then
    return jump_to(targets[1])
  end

  local project_root = paths.root(vim.api.nvim_buf_get_name(bufnr))
  local function rank(target)
    return group_ranks[(location(target.path, project_root))]
  end
  table.sort(targets, function(first, second)
    if rank(first) ~= rank(second) then
      return rank(first) < rank(second)
    end
    return first.path < second.path
  end)
  vim.ui.select(targets, {
    prompt = "Select Crystal " .. kind,
    format_item = function(target)
      local group, display = location(target.path, project_root)
      local owner = target.owner and target.owner .. "::" or ""
      local visibility = target.visibility and " [" .. target.visibility:sub(1, 3) .. "]" or ""
      return string.format(
        "[%s]%s %s %s%s  %s:%d",
        group,
        visibility,
        target.kind,
        owner,
        target.name,
        display,
        target.row + 1
      )
    end,
  }, function(target)
    if target then
      jump_to(target)
    end
  end)
  return true
end

function M.configure(mappings)
  for name, default in pairs(defaults()) do
    keys[name] = mappings[name] ~= false and (mappings[name] or default) or nil
  end
end

function M.keys()
  return vim.deepcopy(keys)
end

function M.manages(bufnr, lhs, callback)
  local mapped = managed[bufnr] and managed[bufnr][lhs]
  return mapped ~= nil and rawequal(mapped, callback)
end

local function buffer_mappings(bufnr)
  local mappings = {}
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    mappings[mapping.lhs] = mapping
  end
  return mappings
end

local function report_skipped(name, lhs)
  vim.notify_once(
    string.format(
      "crystal.nvim: %s is already mapped in this buffer; set definitions.mappings.%s to use another key",
      lhs,
      name
    ),
    vim.log.levels.DEBUG
  )
end

function M.define(callbacks)
  handlers = callbacks
  for name, plug in pairs(M.plugs) do
    vim.keymap.set("n", plug, callbacks[name], { desc = "Crystal " .. name })
  end
end

local function map(bufnr, name, lhs)
  vim.keymap.set("n", lhs, handlers[name], { buffer = bufnr, desc = "Crystal " .. name })
  managed[bufnr][lhs] = handlers[name]
end

function M.attach(bufnr)
  local existing = buffer_mappings(bufnr)
  for lhs, callback in pairs(managed[bufnr] or {}) do
    if existing[lhs] and rawequal(existing[lhs].callback, callback) then
      pcall(vim.keymap.del, "n", lhs, { buffer = bufnr })
    end
  end
  managed[bufnr] = {}
  kept[bufnr] = {}
  existing = buffer_mappings(bufnr)
  for _, name in ipairs(names) do
    local lhs = keys[name]
    if lhs and existing[lhs] then
      kept[bufnr][lhs] = true
      if existing[lhs].rhs ~= M.plugs[name] then
        report_skipped(name, lhs)
      end
    elseif lhs then
      map(bufnr, name, lhs)
    end
  end
end

local function lsp_handles(bufnr, method)
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
    if client:supports_method(method, bufnr) then
      return true
    end
  end
  return false
end

function M.reclaim(bufnr)
  if not managed[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local existing = buffer_mappings(bufnr)
  for _, name in ipairs(names) do
    local lhs = keys[name]
    local current = lhs and existing[lhs]
    local ours = current and rawequal(current.callback, handlers[name])
    if lhs and not kept[bufnr][lhs] and not ours and not lsp_handles(bufnr, methods[name]) then
      map(bufnr, name, lhs)
    end
  end
end

local function snacks_keymap()
  local snacks = rawget(_G, "Snacks")
  local ok, keymap = pcall(function()
    return snacks and snacks.keymap
  end)
  return ok and type(keymap) == "table" and type(keymap.set) == "function" and keymap or nil
end

function M.register_lsp_keys()
  local keymap = snacks_keymap()
  if not keymap then
    return
  end
  for _, name in ipairs(names) do
    local lhs = keys[name]
    if lhs then
      keymap.set("n", lhs, handlers[name], {
        lsp = {},
        desc = "Crystal " .. name,
        enabled = function(bufnr)
          return keys[name] == lhs
            and managed[bufnr] ~= nil
            and not kept[bufnr][lhs]
            and not lsp_handles(bufnr, methods[name])
        end,
      })
    end
  end
end

function M.detach(bufnr)
  managed[bufnr] = nil
  kept[bufnr] = nil
end

return M

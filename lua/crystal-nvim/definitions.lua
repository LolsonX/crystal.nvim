local M = {}
local paths = require("crystal-nvim.definitions.paths")
local cache_store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local requires = require("crystal-nvim.definitions.requires")
local lookup = require("crystal-nvim.definitions.lookup")
local navigation = require("crystal-nvim.definitions.navigation")
local resolve_path = paths.resolve_path
local require_diagnostic_message = requires.require_diagnostic_message
local choose_target = navigation.choose_target
local definition_mapping = "gd"
local implementation_mapping = "gD"
local managed_mappings = {}

M.root = paths.root
M.candidates = lookup.candidates
M.implementations = lookup.implementations
M.require_diagnostics = requires.require_diagnostics
M.publish_require_diagnostics = requires.publish_require_diagnostics

function M.find(bufnr)
  return lookup.one(M.candidates(bufnr))
end

function M.prewarm(bufnr)
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    return
  end
  cache_store.prewarm(M.root(resolve_path(path)))
end

function M.clear_cache()
  stdlib.clear()
  cache_store.clear()
end

function M.clear_disk_cache()
  stdlib.clear()
  cache_store.clear_files()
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
  stdlib.configure(options)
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
      cache_store.invalidate()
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

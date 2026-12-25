local M = {}
local paths = require("crystal-nvim.definitions.paths")
local store = require("crystal-nvim.definitions.cache")
local stdlib = require("crystal-nvim.definitions.stdlib")
local requires = require("crystal-nvim.definitions.requires")
local lookup = require("crystal-nvim.definitions.lookup")
local navigation = require("crystal-nvim.definitions.navigation")
local tags = require("crystal-nvim.definitions.tags")

M.root = paths.root
M.candidates = lookup.candidates
M.implementations = lookup.implementations
M.tagfunc = tags.find
M.require_diagnostics = requires.diagnostics
M.publish_require_diagnostics = requires.publish

function M.find(bufnr)
  return lookup.one(M.candidates(bufnr))
end

function M.jump(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local targets, token = M.candidates(bufnr)
  return navigation.go(bufnr, targets, "definition", token)
end

function M.jump_implementation(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local targets, token = M.implementations(bufnr)
  return navigation.go(bufnr, targets, "implementation", token)
end

function M.prewarm(bufnr)
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path ~= "" then
    store.prewarm(M.root(paths.resolve(path)))
  end
end

function M.clear_cache()
  stdlib.clear()
  store.clear()
end

function M.clear_disk_cache()
  stdlib.clear()
  store.clear_files()
end

local function attach(bufnr)
  navigation.attach(bufnr)
  tags.attach(bufnr)
  M.prewarm(bufnr)
end

function M.setup(options)
  options = options or {}
  store.configure(options)
  stdlib.configure(options)
  navigation.configure(options.mappings or {})
  tags.configure(options.tagfunc)
  navigation.define({
    definition = function()
      M.jump()
    end,
    implementation = function()
      M.jump_implementation()
    end,
  })
  vim.api.nvim_create_user_command("CrystalDefinitionsClearCache", function()
    M.clear_disk_cache()
    vim.notify("crystal.nvim: definition caches cleared", vim.log.levels.INFO)
  end, { desc = "Clear Crystal definition caches", force = true })
  vim.api.nvim_create_user_command("CrystalDefinitionsRequires", function()
    requires.report(M.publish_require_diagnostics())
  end, { desc = "Show unresolved Crystal requires", force = true })
  local group = vim.api.nvim_create_augroup("CrystalNvimDefinitions", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", { group = group, pattern = "*.cr", callback = store.invalidate })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      navigation.detach(event.buf)
    end,
  })
  navigation.register_lsp_keys()
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(event)
      vim.schedule(function()
        vim.schedule(function()
          navigation.reclaim(event.buf)
        end)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "crystal",
    callback = function(event)
      attach(event.buf)
    end,
  })
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == "crystal" then
      attach(bufnr)
    end
  end
end

return M

local M = {}

---@class crystal-nvim.MappingsConfig
---@field definition? string|false
---@field implementation? string|false

---@class crystal-nvim.DefinitionsConfig
---@field stdlib? boolean
---@field tagfunc? boolean
---@field cache_dir? string
---@field mappings? crystal-nvim.MappingsConfig

---@class crystal-nvim.Config
---@field lint? boolean|"auto"
---@field format? boolean|"auto"
---@field treesitter? boolean
---@field definitions? boolean|crystal-nvim.DefinitionsConfig

local defaults = {
  lint = "auto",
  format = "auto",
  treesitter = true,
  definitions = true,
}
local active
local definition_types = { stdlib = "boolean", tagfunc = "boolean", cache_dir = "string" }

local function optional(module, feature, plugin, mode)
  local ok, loaded = pcall(require, module)
  if ok then
    return loaded
  end
  if mode == "auto" then
    return nil
  end
  vim.notify_once(
    string.format("crystal.nvim: %s is disabled because %s is not installed", feature, plugin),
    vim.log.levels.WARN
  )
end

local function add_for_crystal(by_filetype, name)
  by_filetype.crystal = by_filetype.crystal or {}
  if not vim.list_contains(by_filetype.crystal, name) then
    table.insert(by_filetype.crystal, name)
  end
end

local function configure_linting(mode)
  local lint = optional("lint", "linting", "nvim-lint", mode)
  if lint then
    lint.linters.ameba = require("crystal-nvim.linters.ameba")
    add_for_crystal(lint.linters_by_ft, "ameba")
  end
end

local function configure_formatting(mode)
  local conform = optional("conform", "formatting", "conform.nvim", mode)
  if conform then
    conform.formatters_by_ft = conform.formatters_by_ft or {}
    add_for_crystal(conform.formatters_by_ft, "crystal")
  end
end

local function check(ok, message)
  if not ok then
    error("crystal.nvim: " .. message)
  end
end

local function validate_mappings(mappings)
  check(type(mappings) == "table", "definitions.mappings must be a table")
  for name, lhs in pairs(mappings) do
    check(name == "definition" or name == "implementation", "unknown definitions mapping '" .. name .. "'")
    check(type(lhs) == "string" or lhs == false, "definitions.mappings." .. name .. " must be a string or false")
  end
end

local function validate_definitions(definitions)
  for name, value in pairs(definitions) do
    if name == "mappings" then
      validate_mappings(value)
    else
      local expected = definition_types[name]
      check(expected ~= nil, "unknown definitions option '" .. name .. "'")
      check(type(value) == expected, "definitions." .. name .. " must be a " .. expected)
    end
  end
end

local function validate_options(options)
  for name, value in pairs(options) do
    check(defaults[name] ~= nil, "unknown option '" .. name .. "'")
    if name == "definitions" and type(value) == "table" then
      validate_definitions(value)
    elseif name == "lint" or name == "format" then
      check(type(value) == "boolean" or value == "auto", "option '" .. name .. "' must be a boolean or \"auto\"")
    else
      check(type(value) == "boolean", "option '" .. name .. "' must be a boolean")
    end
  end
end

---@param opts? crystal-nvim.Config
function M.setup(opts)
  opts = opts or {}
  validate_options(opts)
  local options = vim.tbl_extend("force", defaults, opts)
  active = options

  if options.lint then
    configure_linting(options.lint)
  end
  if options.format then
    configure_formatting(options.format)
  end
  if options.treesitter then
    require("crystal-nvim.treesitter").setup()
  end
  if options.definitions then
    require("crystal-nvim.definitions").setup(type(options.definitions) == "table" and options.definitions or nil)
  end
end

function M.config()
  return active
end

return M

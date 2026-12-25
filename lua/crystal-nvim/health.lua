local M = {}

local function check_dependency(health, module, feature)
  if pcall(require, module) then
    health.ok(module .. " available for " .. feature)
  else
    health.info(module .. " unavailable; " .. feature .. " disabled")
  end
end

local function check_ameba(health)
  local command = require("crystal-nvim.linters.ameba").cmd()
  if command ~= "ameba" then
    health.ok("Ameba executable: " .. command)
  elseif vim.fn.executable("ameba") == 1 then
    health.ok("Ameba executable: ameba on PATH")
  else
    health.warn("Ameba executable not found", { "Install Ameba or add it to the project as `bin/ameba`." })
  end
end

local function check_endwise(health)
  if #vim.api.nvim_get_runtime_file("lua/nvim-treesitter-endwise.lua", false) > 0 then
    health.ok("nvim-treesitter-endwise available")
  else
    health.info("nvim-treesitter-endwise unavailable; `end` insertion disabled")
  end
end

local function check_stdlib(health)
  local stdlib = require("crystal-nvim.definitions.stdlib")
  if not stdlib.enabled() then
    health.info("Standard library definitions disabled")
    return
  end
  local roots = stdlib.paths()
  if #roots > 0 then
    health.ok("Standard library: " .. table.concat(roots, ", "))
  else
    health.warn(
      "Standard library not found",
      { "Install Crystal or set CRYSTAL_PATH so `crystal env CRYSTAL_PATH` lists it." }
    )
  end
end

local function mapping_owner(mapping)
  if mapping.desc and mapping.desc ~= "" then
    return mapping.desc
  end
  if mapping.rhs and mapping.rhs ~= "" then
    return mapping.rhs
  end
  return "a Lua function"
end

local function crystal_buffer()
  local current = vim.api.nvim_get_current_buf()
  if vim.bo[current].filetype == "crystal" then
    return current
  end
  for _, window in ipairs(vim.api.nvim_list_wins()) do
    local bufnr = vim.api.nvim_win_get_buf(window)
    if vim.bo[bufnr].filetype == "crystal" then
      return bufnr
    end
  end
end

local function check_mapping(health, navigation, bufnr, name, lhs)
  local label = "`" .. lhs .. "` " .. name .. " mapping"
  local mapping = vim.api.nvim_buf_call(bufnr, function()
    return vim.fn.maparg(lhs, "n", false, true)
  end)
  if mapping.buffer ~= 1 then
    health.warn(label .. " unavailable", { 'Call `require("crystal-nvim").setup()` after opening Neovim.' })
  elseif mapping.rhs == navigation.plugs[name] or navigation.manages(bufnr, lhs, mapping.callback) then
    health.ok(label .. " available")
  else
    health.warn(label .. " owned by " .. mapping_owner(mapping), {
      "Choose another key with `definitions.mappings." .. name .. "`.",
    })
  end
end

local function check_mappings(health)
  local navigation = require("crystal-nvim.definitions.navigation")
  local keys = navigation.keys()
  local crystal = crystal_buffer()
  for _, name in ipairs({ "definition", "implementation" }) do
    local lhs = keys[name]
    if not lhs then
      health.info(name .. " mapping disabled")
    elseif crystal then
      check_mapping(health, navigation, crystal, name, lhs)
    end
  end
  if not crystal then
    health.info("Open a Crystal buffer to verify the definition mappings")
  end
end

local function check_definitions(health)
  health.start("crystal.nvim definitions")
  local config = require("crystal-nvim").config()
  if not config then
    health.info('Call `require("crystal-nvim").setup()` to enable definitions')
    return
  end
  if not config.definitions then
    health.info("Definitions disabled")
    return
  end
  health.ok("Definitions enabled")
  health.info("Cache directory: " .. require("crystal-nvim.definitions.cache").directory())
  check_stdlib(health)
  check_mappings(health)
end

function M.check()
  local health = vim.health
  health.start("crystal.nvim")

  if vim.fn.executable("crystal") == 1 then
    local version = vim.fn.systemlist({ "crystal", "--version" })[1] or "unknown version"
    if vim.v.shell_error == 0 then
      health.ok("Crystal executable: " .. version)
    else
      health.warn("Crystal executable failed: " .. version)
    end
  else
    health.warn(
      "Crystal executable not found",
      { "Install Crystal to use formatting and standard-library definitions." }
    )
  end

  if pcall(vim.treesitter.language.inspect, "crystal") then
    health.ok("Crystal Tree-sitter parser available")
  else
    local install = pcall(require, "nvim-treesitter.parsers") and "Run" or "Install nvim-treesitter, then run"
    health.warn("Crystal Tree-sitter parser unavailable", { install .. " `:TSInstall crystal`." })
  end

  check_dependency(health, "lint", "linting")
  check_ameba(health)
  check_dependency(health, "conform", "formatting")
  check_endwise(health)
  check_definitions(health)
end

return M

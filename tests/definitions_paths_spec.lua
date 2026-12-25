package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local temp_dir = helpers.temp_dir
local write = helpers.write

describe("Crystal definition paths", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  it("uses the nearest shard.yml as the project root", function()
    write(root .. "/src/nested/shard.yml", { "name: nested" })

    assert.equals(root .. "/src/nested", definitions.root(root .. "/src/nested/file.cr"))
  end)

  it("falls back to the nearest git root", function()
    vim.fn.delete(root .. "/shard.yml")
    vim.fn.mkdir(root .. "/.git", "p")

    assert.equals(root, definitions.root(root .. "/src/file.cr"))
  end)

  it("resolves a project reached through a symlinked directory", function()
    local parent = temp_dir()
    local link = parent .. "/project"
    vim.uv.fs_symlink(root, link)
    write(root .. "/stdlib/string.cr", {
      "class String",
      "  def initialize",
      "  end",
      "",
      "  def upcase",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, link .. "/src/app.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  value = Widget.new",
      "  text = String.new",
      "  text.upcase",
      "end",
    })
    definitions.clear_cache()
    definitions.setup({ paths = { link .. "/stdlib" } })

    local ok, err = pcall(function()
      assert.equals(root, definitions.root(link .. "/src/app.cr"))
      vim.api.nvim_win_set_cursor(0, { 2, 10 })
      local widget = definitions.candidates(buffer)
      assert.equals(1, #widget)
      assert.equals(root .. "/src/types.cr", widget[1].path)
      vim.api.nvim_win_set_cursor(0, { 3, 17 })
      local initialize = definitions.candidates(buffer)
      assert.equals(1, #initialize)
      assert.equals(root .. "/stdlib/string.cr", initialize[1].path)
      vim.api.nvim_win_set_cursor(0, { 4, 8 })
      local upcase = definitions.candidates(buffer)
      assert.equals(1, #upcase)
      assert.equals(root .. "/stdlib/string.cr", upcase[1].path)
    end)
    definitions.setup()
    vim.fn.delete(parent, "rf")
    if not ok then
      error(err)
    end
  end)
end)

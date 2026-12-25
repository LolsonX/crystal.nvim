package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local temp_dir = helpers.temp_dir
local write = helpers.write

describe("Crystal standard library definitions", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  it("falls back to an enabled standard library index", function()
    local stdlib = root .. "/stdlib"
    write(stdlib .. "/string.cr", {
      "abstract class String",
      "  def initialize",
      "  end",
      "",
      "  def upcase",
      "  end",
      "end",
      "",
      "STDOUT = \"stdout\"",
      "",
      "module Time",
      "  class Span",
      "    ZERO = 0",
      "  end",
      "end",
      "",
      "module Parent",
      "  class Child",
      "  end",
      "  VALUE = 1",
      "end",
      "",
      "macro helper",
      "end",
    })
    write(stdlib .. "/string_extension.cr", {
      "class String",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "value = String.new",
      "value.upcase",
    })
    definitions.clear_cache()
    definitions.setup({ paths = { stdlib } })

    vim.api.nvim_win_set_cursor(0, { 1, 16 })
    local initialize = definitions.find(buffer)
    assert.equals("initialize", initialize.name)
    assert.equals(stdlib .. "/string.cr", initialize.path)

    vim.api.nvim_win_set_cursor(0, { 2, 9 })
    local upcase = definitions.find(buffer)
    assert.equals("upcase", upcase.name)
    assert.equals(stdlib .. "/string.cr", upcase.path)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "STDOUT" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local stdout = definitions.find(buffer)
    assert.equals("STDOUT", stdout.name)
    assert.equals(stdlib .. "/string.cr", stdout.path)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Time::Span::ZERO" })
    vim.api.nvim_win_set_cursor(0, { 1, 7 })
    local span = definitions.find(buffer)
    assert.equals("Span", span.name)
    assert.equals(stdlib .. "/string.cr", span.path)

    vim.api.nvim_win_set_cursor(0, { 1, 13 })
    local zero = definitions.find(buffer)
    assert.equals("ZERO", zero.name)
    assert.equals(stdlib .. "/string.cr", zero.path)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Parent::VALUE" })
    vim.api.nvim_win_set_cursor(0, { 1, 9 })
    local value = definitions.find(buffer)
    assert.equals("VALUE", value.name)
    assert.equals(stdlib .. "/string.cr", value.path)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "helper" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local helper = definitions.find(buffer)
    assert.equals("helper", helper.name)
    assert.equals(stdlib .. "/string.cr", helper.path)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "String" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local original_select = vim.ui.select
    local selected
    vim.ui.select = function(items, options)
      selected = { items = items, options = options }
    end
    definitions.jump(buffer)
    vim.ui.select = original_select
    assert.matches("%[stdlib%].*string", selected.options.format_item(selected.items[1]))
    definitions.setup()
  end)

  it("resolves aliases from the standard library", function()
    local stdlib = temp_dir()
    write(stdlib .. "/prelude.cr", {
      "lib LibC",
      "  alias SizeT = ULong",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "LibC::SizeT" })
    vim.api.nvim_win_set_cursor(0, { 1, 8 })
    definitions.setup({ paths = { stdlib } })

    local target = definitions.find(buffer)

    vim.wait(1000)
    definitions.clear_cache()
    local original_parser = vim.treesitter.get_string_parser
    local stdlib_parse_count = 0
    vim.treesitter.get_string_parser = function(source, ...)
      if source:find("alias SizeT", 1, true) then
        stdlib_parse_count = stdlib_parse_count + 1
      end
      return original_parser(source, ...)
    end
    local ok, err = pcall(function()
      local hydrated = definitions.find(buffer)
      assert.equals("SizeT", hydrated.name)
      assert.equals(0, stdlib_parse_count)
    end)
    vim.treesitter.get_string_parser = original_parser
    if not ok then
      error(err)
    end

    definitions.setup()
    vim.fn.delete(stdlib, "rf")
    assert.equals("SizeT", target.name)
    assert.equals(stdlib .. "/prelude.cr", target.path)
  end)

  it("detects the libc target again after clearing caches", function()
    local stdlib = vim.fn.tempname()
    write(stdlib .. "/prelude.cr", { "require \"lib_c\"" })
    write(stdlib .. "/lib_c/first-target/c/marker.cr", {
      "lib LibC",
      "  alias Marker = Int32",
      "end",
    })
    write(stdlib .. "/lib_c/second-target/c/marker.cr", {
      "lib LibC",
      "  alias Marker = Int64",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "LibC::Marker" })
    vim.api.nvim_win_set_cursor(0, { 1, 8 })
    local platform = require("crystal-nvim.platform")
    local original_target = platform.libc_target
    local target_name = "first-target"
    platform.libc_target = function()
      return target_name
    end
    local ok, err = pcall(function()
      definitions.setup({ paths = { stdlib } })
      definitions.clear_disk_cache()
      local first = definitions.find(buffer)
      target_name = "second-target"
      definitions.clear_disk_cache()
      local second = definitions.find(buffer)
      assert.matches("/lib_c/first%-target/c/marker%.cr$", first.path)
      assert.matches("/lib_c/second%-target/c/marker%.cr$", second.path)
    end)
    platform.libc_target = original_target
    definitions.setup()
    vim.fn.delete(stdlib, "rf")
    if not ok then
      error(err)
    end
  end)

  it("discovers standard library roots from CRYSTAL_PATH", function()
    local stdlib = temp_dir()
    write(stdlib .. "/prelude.cr", { "class String", "end" })
    write(stdlib .. "/json.cr", { "module JSON", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "String" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local original_executable = vim.fn.executable
    local original_systemlist = vim.fn.systemlist
    vim.fn.executable = function()
      return 1
    end
    vim.fn.systemlist = function()
      return { stdlib }
    end
    vim.fn.system("true")
    definitions.clear_cache()
    definitions.setup()

    local target = definitions.find(buffer)
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "json"' })
    assert.same({}, definitions.require_diagnostics(buffer))
    definitions.setup({ stdlib = false })
    assert.is_nil(definitions.find(buffer))
    vim.fn.executable = original_executable
    vim.fn.systemlist = original_systemlist
    definitions.setup()
    vim.fn.delete(stdlib, "rf")

    assert.equals("String", target.name)
    assert.equals(stdlib .. "/prelude.cr", target.path)
  end)
end)

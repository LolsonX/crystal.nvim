package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal definition lookup", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  it("resolves project classes, structs, constants, and macros in the current namespace", function()
    local expected = {
      { 2, 10, "Widget", "class" },
      { 3, 10, "Token", "struct" },
      { 4, 12, "VERSION", "constant" },
      { 5, 2, "build", "macro" },
    }

    for _, case in ipairs(expected) do
      vim.api.nvim_win_set_cursor(0, { case[1], case[2] })
      local target = definitions.find(buffer)
      assert.equals(case[3], target.name)
      assert.equals(case[4], target.kind)
      assert.equals(root .. "/src/types.cr", target.path)
    end
  end)

  it("refuses ambiguous bare names outside their namespace", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Widget.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })

    assert.is_nil(definitions.find(buffer))
  end)

  it("resolves a qualified class name outside its namespace", function()
    vim.api.nvim_buf_set_name(buffer, root .. "/src/external.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Widget.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 6 })

    local target = definitions.find(buffer)
    assert.equals("Widget", target.name)
    assert.equals(root .. "/src/types.cr", target.path)
  end)

  it("resolves a namespace-relative qualified constant", function()
    write(root .. "/src/formatting.cr", {
      "module App",
      "  module Formatting",
      "    DEFAULT_WIDTH = 80",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  Formatting::DEFAULT_WIDTH",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 17 })

    local target = definitions.find(buffer)

    assert.equals("DEFAULT_WIDTH", target.name)
    assert.equals(root .. "/src/formatting.cr", target.path)
  end)

  it("resolves aliases", function()
    write(root .. "/src/lib_c.cr", {
      "lib LibC",
      "  alias SizeT = ULong",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "LibC::SizeT" })
    vim.api.nvim_win_set_cursor(0, { 1, 8 })
    definitions.setup({ stdlib = false })

    local target = definitions.find(buffer)

    definitions.setup()
    assert.equals("SizeT", target.name)
    assert.equals(root .. "/src/lib_c.cr", target.path)
  end)

  it("resolves Type.new to Type#initialize", function()
    vim.api.nvim_buf_set_name(buffer, root .. "/src/external.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Widget.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 14 })

    local target = definitions.find(buffer)
    assert.equals("initialize", target.name)
    assert.equals("method", target.kind)
    assert.equals(root .. "/src/types.cr", target.path)
    assert.equals(2, target.row)
  end)

  it("keeps predicate and bang suffixes apart from plain method names", function()
    vim.api.nvim_buf_set_name(buffer, root .. "/src/predicates.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Box",
      "  def empty?",
      "  end",
      "  def empty",
      "  end",
      "  def check",
      "    empty?",
      "    self.empty?",
      "    empty",
      "  end",
      "end",
    })

    vim.api.nvim_win_set_cursor(0, { 7, 6 })
    local predicate = definitions.find(buffer)
    assert.equals("empty?", predicate.name)
    assert.equals(1, predicate.row)

    vim.api.nvim_win_set_cursor(0, { 8, 10 })
    assert.equals(1, definitions.find(buffer).row)

    vim.api.nvim_win_set_cursor(0, { 9, 4 })
    local plain = definitions.find(buffer)
    assert.equals("empty", plain.name)
    assert.equals(3, plain.row)
  end)

  it("resolves the qualifier or class under the cursor", function()
    vim.api.nvim_buf_set_name(buffer, root .. "/src/external.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Widget.new" })

    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local module = definitions.find(buffer)
    assert.equals("App", module.name)
    assert.equals("module", module.kind)

    vim.api.nvim_win_set_cursor(0, { 1, 7 })
    local class = definitions.find(buffer)
    assert.equals("Widget", class.name)
    assert.equals("class", class.kind)
  end)

  it("resolves local variables and methods on directly constructed values", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "widget = App::Widget.new",
      "widget",
      "widget.render",
    })

    vim.api.nvim_win_set_cursor(0, { 2, 1 })
    local variable = definitions.find(buffer)
    assert.equals("widget", variable.name)
    assert.equals("variable", variable.kind)
    assert.equals(0, variable.row)

    vim.api.nvim_win_set_cursor(0, { 3, 8 })
    local method = definitions.find(buffer)
    assert.equals("render", method.name)
    assert.equals("method", method.kind)
    assert.equals(root .. "/src/types.cr", method.path)
  end)

  it("resolves an unqualified constructor through the current namespace", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  widget = Widget.new",
      "  widget.render",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 3, 9 })

    local method = definitions.find(buffer)
    assert.equals("render", method.name)
    assert.equals(root .. "/src/types.cr", method.path)
  end)

  it("does not use a local variable from a sibling method", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def first",
      "    widget = App::Widget.new",
      "  end",
      "",
      "  def second",
      "    widget.render",
      "  end",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 7, 10 })

    assert.is_nil(definitions.find(buffer))
  end)

  it("resolves a method in its enclosing type", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render",
      "  end",
      "",
      "  render",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 5, 2 })

    local target = definitions.find(buffer)
    assert.equals("render", target.name)
    assert.equals("method", target.kind)
    assert.equals(1, target.row)
  end)

  it("finds superclass and included-module implementations", function()
    write(root .. "/src/hierarchy.cr", {
      "module App",
      "  module Renderable",
      "    def render",
      "    end",
      "  end",
      "  class Parent",
      "    def draw",
      "    end",
      "  end",
      "  class Child < Parent",
      "    include Renderable",
      "    def show",
      "      draw",
      "      render",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/hierarchy.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn.readfile(root .. "/src/hierarchy.cr"))
    vim.bo[buffer].modified = false

    vim.api.nvim_win_set_cursor(0, { 13, 7 })
    assert.equals("draw", definitions.implementations(buffer)[1].name)
    assert.equals(6, definitions.implementations(buffer)[1].row)
    vim.api.nvim_win_set_cursor(0, { 14, 9 })
    assert.equals("render", definitions.implementations(buffer)[1].name)
    assert.equals(2, definitions.implementations(buffer)[1].row)
  end)

  it("finds class methods from extended modules", function()
    write(root .. "/src/extended.cr", {
      "module App",
      "  module Factory",
      "    def build",
      "    end",
      "  end",
      "  class Widget",
      "    extend Factory",
      "    def self.create",
      "      build",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/extended.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn.readfile(root .. "/src/extended.cr"))
    vim.bo[buffer].modified = false
    vim.api.nvim_win_set_cursor(0, { 9, 8 })

    local target = definitions.implementations(buffer)[1]

    assert.equals("build", target.name)
    assert.equals(2, target.row)
  end)

  it("hides private methods outside their owning type", function()
    write(root .. "/src/access.cr", {
      "module App",
      "  class Secret",
      "    private def hidden",
      "    end",
      "    def check",
      "      hidden",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/access.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  class Caller",
      "    def check",
      "      secret = Secret.new",
      "      secret.hidden",
      "    end",
      "  end",
      "end",
    })
    definitions.setup({ stdlib = false })
    vim.api.nvim_win_set_cursor(0, { 5, 14 })
    assert.is_nil(definitions.find(buffer))
    definitions.setup()
  end)

  it("hides protected methods outside owner and subclasses", function()
    write(root .. "/src/parent.cr", {
      "module App",
      "  class Parent",
      "    protected def guarded",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/child.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  class Child < Parent",
      "    def check",
      "      parent = Parent.new",
      "      parent.guarded",
      "    end",
      "  end",
      "end",
    })
    definitions.setup({ stdlib = false })
    vim.api.nvim_win_set_cursor(0, { 5, 14 })
    assert.equals("guarded", definitions.find(buffer).name)

    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  class Other",
      "    def check",
      "      parent = Parent.new",
      "      parent.guarded",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 5, 14 })
    assert.is_nil(definitions.find(buffer))
    definitions.setup()
  end)

  it("uses the innermost enclosing scope", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module Outer",
      "  class Inner",
      "    def render",
      "    end",
      "",
      "    render",
      "  end",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 6, 6 })

    local target = definitions.find(buffer)
    assert.equals("render", target.name)
    assert.equals(2, target.row)
  end)

  it("resolves method arguments", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render(value : String, count = 1)",
      "    value",
      "    count",
      "  end",
      "end",
    })

    vim.api.nvim_win_set_cursor(0, { 3, 5 })
    local value = definitions.find(buffer)
    assert.equals("value", value.name)
    assert.equals("parameter", value.kind)
    assert.equals(1, value.row)

    vim.api.nvim_win_set_cursor(0, { 4, 5 })
    local count = definitions.find(buffer)
    assert.equals("count", count.name)
    assert.equals("parameter", count.kind)
    assert.equals(1, count.row)
  end)

  it("refuses an instance receiver that needs type inference", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render",
      "  end",
      "",
      "  other.render",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 5, 8 })

    assert.is_nil(definitions.find(buffer))
  end)
end)

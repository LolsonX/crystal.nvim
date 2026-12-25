package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal definition parser", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  it("indexes generic, nilable, and union typed variables", function()
    write(root .. "/src/typed.cr", {
      "module App",
      "  class Foo",
      "    def ping",
      "    end",
      "  end",
      "  class Bar",
      "    def ping",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  def typed",
      "    items : Array(Widget)",
      "    lookup : Hash(String, Widget)",
      "    maybe : Widget?",
      "    choice : Foo | Bar",
      "    choice.ping",
      "  end",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 3, 5 })
    assert.equals("Array", definitions.find(buffer).value_type)
    vim.api.nvim_win_set_cursor(0, { 4, 5 })
    assert.equals("Hash", definitions.find(buffer).value_type)
    vim.api.nvim_win_set_cursor(0, { 5, 5 })
    assert.equals("Widget", definitions.find(buffer).value_type)
    vim.api.nvim_win_set_cursor(0, { 7, 12 })
    assert.equals(2, #definitions.candidates(buffer))
  end)

  it("indexes method visibility", function()
    write(root .. "/src/visibility.cr", {
      "module App",
      "  class Visibility",
      "    def open",
      "    end",
      "    private def hidden",
      "    end",
      "    protected def guarded",
      "    end",
      "    def check",
      "      open",
      "      hidden",
      "      guarded",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/visibility.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn.readfile(root .. "/src/visibility.cr"))
    vim.bo[buffer].modified = false

    for line, visibility in pairs({ [10] = "public", [11] = "private", [12] = "protected" }) do
      vim.api.nvim_win_set_cursor(0, { line, 8 })
      assert.equals(visibility, definitions.find(buffer).visibility)
    end
  end)

  it("indexes parameter columns after the method name", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def name(name)",
      "    name",
      "  end",
      "end",
    })

    vim.api.nvim_win_set_cursor(0, { 3, 5 })
    local parameter = definitions.find(buffer)
    assert.equals("parameter", parameter.kind)
    assert.equals(1, parameter.row)
    assert.equals(11, parameter.col)
  end)

  it("indexes external, splat, double splat, and block parameters", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render(external internal : String, *args, **opts, &block : String -> Nil)",
      "    internal",
      "    args",
      "    opts",
      "    block",
      "    external",
      "  end",
      "end",
    })
    local expected = {
      { 3, "internal", 22 },
      { 4, "args", 42 },
      { 5, "opts", 50 },
      { 6, "block", 57 },
    }

    for _, case in ipairs(expected) do
      vim.api.nvim_win_set_cursor(0, { case[1], 5 })
      local parameter = definitions.find(buffer)
      assert.equals(case[2], parameter.name)
      assert.equals("parameter", parameter.kind)
      assert.equals(1, parameter.row)
      assert.equals(case[3], parameter.col)
    end
    vim.api.nvim_win_set_cursor(0, { 7, 5 })
    local external = definitions.find(buffer)
    assert.is_true(external == nil or external.kind ~= "parameter")
  end)

  it("indexes multi-line parameter lists", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render(",
      "    value : Hash(String, Int32),",
      "    label = \"a, (b)\",",
      "    count = 1",
      "  )",
      "    value",
      "    label",
      "    count",
      "  end",
      "end",
    })
    local expected = {
      { 7, "value", 2 },
      { 8, "label", 3 },
      { 9, "count", 4 },
    }

    for _, case in ipairs(expected) do
      vim.api.nvim_win_set_cursor(0, { case[1], 5 })
      local parameter = definitions.find(buffer)
      assert.equals(case[2], parameter.name)
      assert.equals("parameter", parameter.kind)
      assert.equals(case[3], parameter.row)
      assert.equals(4, parameter.col)
    end
  end)
end)

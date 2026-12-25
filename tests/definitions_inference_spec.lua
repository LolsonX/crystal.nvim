package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal lexical type inference", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
    write(root .. "/src/box.cr", {
      "module App",
      "  class Owner",
      "    def greet : String",
      '      "hi"',
      "    end",
      "  end",
      "",
      "  class Base",
      "    def shared",
      "    end",
      "  end",
      "",
      "  class Box < Base",
      "    getter label : String",
      "    @owner = Owner.new",
      "",
      "    def empty? : Bool",
      "      true",
      "    end",
      "",
      "    def owner : Owner",
      "      @owner",
      "    end",
      "",
      "    def self.make : self",
      "      new",
      "    end",
      "  end",
      "end",
    })
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  local function resolves(lines, cases)
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    for _, case in ipairs(cases) do
      vim.api.nvim_win_set_cursor(0, { case[1], case[2] })
      local target = definitions.find(buffer)
      assert.is_not_nil(target, "nothing at " .. case[1] .. ":" .. case[2])
      assert.equals(case[3], target.full_name)
    end
  end

  it("resolves calls chained on a constructor and on declared return types", function()
    resolves({
      "module App",
      "  Box.new.empty?",
      "  Box.make.owner.greet",
      "  Box.new.shared",
      "end",
    }, {
      { 2, 11, "App::Box.empty?" },
      { 3, 18, "App::Owner.greet" },
      { 4, 11, "App::Base.shared" },
    })
  end)

  it("infers locals assigned from calls and parameters with type restrictions", function()
    resolves({
      "module App",
      "  def run(other : Owner)",
      "    box = Box.make",
      "    first = box.owner",
      "    first.greet",
      "    other.greet",
      "  end",
      "end",
    }, {
      { 4, 17, "App::Box.owner" },
      { 5, 11, "App::Owner.greet" },
      { 6, 11, "App::Owner.greet" },
    })
  end)

  it("infers instance variables, getters, and implicit self calls", function()
    write(root .. "/src/box_extra.cr", {
      "module App",
      "  class Box",
      "    def check",
      "      @owner.greet",
      "      owner.greet",
      "      self.owner.greet",
      "      label",
      "    end",
      "  end",
      "end",
    })
    definitions.clear_cache()
    vim.cmd("edit " .. root .. "/src/box_extra.cr")
    local extra = vim.api.nvim_get_current_buf()
    for _, case in ipairs({
      { 4, 14, "App::Owner.greet" },
      { 5, 13, "App::Owner.greet" },
      { 6, 18, "App::Owner.greet" },
    }) do
      vim.api.nvim_win_set_cursor(0, { case[1], case[2] })
      assert.equals(case[3], definitions.find(extra).full_name)
    end
    vim.api.nvim_win_set_cursor(0, { 7, 7 })
    assert.equals("App::Box::label", definitions.find(extra).full_name)
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_delete(extra, { force = true })
  end)

  it("infers literal receivers through the standard library", function()
    local stdlib = root .. "/stdlib"
    write(stdlib .. "/string.cr", {
      "class String",
      "  def upcase : String",
      "  end",
      "",
      "  def size : Int32",
      "  end",
      "end",
    })
    write(stdlib .. "/int.cr", {
      "struct Int32",
      "  def succ : Int32",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      '"abc".upcase.size',
      "count = 1",
      "count.succ",
    })
    definitions.clear_cache()
    definitions.setup({ paths = { stdlib } })

    vim.api.nvim_win_set_cursor(0, { 1, 14 })
    assert.equals(stdlib .. "/string.cr", definitions.find(buffer).path)
    assert.equals(4, definitions.find(buffer).row)
    vim.api.nvim_win_set_cursor(0, { 3, 7 })
    assert.equals("Int32.succ", definitions.find(buffer).full_name)
    definitions.setup()
  end)

  it("leaves receivers it cannot infer unresolved", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  mystery.call.greet",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 16 })
    assert.is_nil(definitions.find(buffer))
  end)
end)

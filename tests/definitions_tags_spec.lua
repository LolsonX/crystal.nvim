package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local tagfunc = "v:lua.require'crystal-nvim.definitions.tags'.find"

describe("Crystal definition tags", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
    definitions.setup()
  end)

  it("sets tagfunc on Crystal buffers", function()
    definitions.setup()

    assert.equals(tagfunc, vim.bo[buffer].tagfunc)
  end)

  it("keeps a tagfunc the user set for the buffer", function()
    vim.bo[buffer].tagfunc = "v:lua.vim.lsp.tagfunc"
    definitions.setup()

    assert.equals("v:lua.vim.lsp.tagfunc", vim.bo[buffer].tagfunc)
  end)

  it("removes its tagfunc when the option is disabled", function()
    definitions.setup()
    definitions.setup({ tagfunc = false })

    assert.equals("", vim.bo[buffer].tagfunc)
  end)

  it("returns the declaration under the cursor", function()
    vim.api.nvim_win_set_cursor(0, { 3, 10 })

    assert.same({
      { name = "Token", filename = root .. "/src/types.cr", cmd = "10", kind = "struct" },
    }, definitions.tagfunc("Token", "c"))
  end)

  it("searches declarations by name", function()
    local tags = definitions.tagfunc("Widget", "")
    local files = vim.tbl_map(function(tag)
      return tag.filename
    end, tags)
    table.sort(files)

    assert.same({ root .. "/src/other.cr", root .. "/src/types.cr" }, files)
    assert.equals(1, #definitions.tagfunc("App::Widget", ""))
  end)

  it("falls back for unknown names, regular expressions, and completion", function()
    assert.equals(vim.NIL, definitions.tagfunc("Missing", ""))
    assert.equals(vim.NIL, definitions.tagfunc("Wid.*", "r"))
    assert.equals(vim.NIL, definitions.tagfunc("Widget", "i"))
  end)

  it("jumps with CTRL-] through the tagfunc", function()
    definitions.setup()
    vim.api.nvim_win_set_cursor(0, { 3, 10 })

    vim.cmd("execute \"normal! \\<C-]>\"")

    assert.equals(root .. "/src/types.cr", vim.api.nvim_buf_get_name(0))
    assert.equals(10, vim.api.nvim_win_get_cursor(0)[1])
  end)
end)

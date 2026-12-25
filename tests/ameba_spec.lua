local test_file = debug.getinfo(1, "S").source:sub(2)
local test_dir = vim.fn.fnamemodify(test_file, ":h")
local plugin_root = vim.fn.fnamemodify(test_dir, ":h")

package.path = table.concat({
  plugin_root .. "/lua/?.lua",
  plugin_root .. "/lua/?/init.lua",
  package.path,
}, ";")

describe("Ameba command selection", function()
  local buffer
  local project_dir

  before_each(function()
    project_dir = vim.fn.tempname()
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_set_name(buffer, project_dir .. "/example.cr")
  end)

  after_each(function()
    vim.api.nvim_buf_delete(buffer, { force = true })
    vim.fn.delete(project_dir, "rf")
  end)

  it("uses a project-local bin/ameba", function()
    local local_ameba = project_dir .. "/bin/ameba"
    vim.fn.mkdir(project_dir .. "/bin", "p")
    vim.fn.writefile({}, local_ameba)
    vim.fn.setfperm(local_ameba, "rwxr-xr-x")

    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals(local_ameba, ameba.cmd())
  end)

  it("falls back to Ameba from PATH", function()
    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals("ameba", ameba.cmd())
  end)

  it("ignores a non-executable project-local Ameba", function()
    local local_ameba = project_dir .. "/bin/ameba"
    vim.fn.mkdir(project_dir .. "/bin", "p")
    vim.fn.writefile({}, local_ameba)

    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals("ameba", ameba.cmd())
  end)
end)

describe("Ameba output parser", function()
  local ameba = require("crystal-nvim.linters.ameba")

  it("returns no diagnostics for empty output", function()
    assert.same({}, ameba.parser(""))
    assert.same({}, ameba.parser("  \n"))
  end)

  it("returns no diagnostics for non-JSON output", function()
    assert.same({}, ameba.parser("Error: unable to load config .ameba.yml"))
  end)

  it("returns no diagnostics for JSON without sources", function()
    assert.same({}, ameba.parser("null"))
    assert.same({}, ameba.parser("[1, 2]"))
    assert.same({}, ameba.parser('{"sources": null}'))
  end)

  it("parses issues from Ameba JSON", function()
    local output = vim.json.encode({
      sources = {
        {
          path = "src/example.cr",
          issues = {
            {
              rule_name = "Lint/UselessAssign",
              severity = "Warning",
              message = "Useless assignment",
              location = { line = 3, column = 5 },
              end_location = { line = 3, column = 9 },
            },
          },
        },
      },
    })

    assert.same({
      {
        source = "ameba",
        message = "Useless assignment",
        severity = vim.diagnostic.severity.WARN,
        code = "Lint/UselessAssign",
        lnum = 2,
        col = 4,
        end_lnum = 2,
        end_col = 8,
      },
    }, ameba.parser(output))
  end)
end)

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

  local function make_executable(path)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.fn.writefile({}, path)
    vim.fn.setfperm(path, "rwxr-xr-x")
  end

  local function open_nested_buffer(path)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.api.nvim_buf_delete(buffer, { force = true })
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_set_name(buffer, path)
  end

  it("finds bin/ameba at the shard root from a nested source file", function()
    vim.fn.mkdir(project_dir, "p")
    vim.fn.writefile({ "name: example" }, project_dir .. "/shard.yml")
    local local_ameba = project_dir .. "/bin/ameba"
    make_executable(local_ameba)
    open_nested_buffer(project_dir .. "/src/nested/example.cr")

    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals(vim.uv.fs_realpath(local_ameba), vim.uv.fs_realpath(ameba.cmd()))
  end)

  it("finds bin/ameba at the git root when there is no shard.yml", function()
    vim.fn.mkdir(project_dir .. "/.git", "p")
    local local_ameba = project_dir .. "/bin/ameba"
    make_executable(local_ameba)
    open_nested_buffer(project_dir .. "/src/example.cr")

    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals(vim.uv.fs_realpath(local_ameba), vim.uv.fs_realpath(ameba.cmd()))
  end)

  it("prefers the shard root over the git root", function()
    vim.fn.mkdir(project_dir .. "/.git", "p")
    local shard_dir = project_dir .. "/shards/example"
    vim.fn.mkdir(shard_dir, "p")
    vim.fn.writefile({ "name: example" }, shard_dir .. "/shard.yml")
    make_executable(project_dir .. "/bin/ameba")
    local shard_ameba = shard_dir .. "/bin/ameba"
    make_executable(shard_ameba)
    open_nested_buffer(shard_dir .. "/src/example.cr")

    local ameba = require("crystal-nvim.linters.ameba")
    assert.equals(vim.uv.fs_realpath(shard_ameba), vim.uv.fs_realpath(ameba.cmd()))
  end)
end)

describe("Ameba stdin filename", function()
  local ameba = require("crystal-nvim.linters.ameba")
  local stdin_filename = ameba.args[4]

  it("passes the buffer path", function()
    local buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)
    local path = vim.fn.tempname() .. "/example.cr"
    vim.api.nvim_buf_set_name(buffer, path)

    assert.equals(vim.fn.fnamemodify(path, ":p"), stdin_filename())
    vim.api.nvim_buf_delete(buffer, { force = true })
  end)

  it("passes a Crystal filename in the working directory for unnamed buffers", function()
    local buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)

    assert.equals(vim.fs.joinpath(vim.fn.getcwd(), "untitled.cr"), stdin_filename())
    vim.api.nvim_buf_delete(buffer, { force = true })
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

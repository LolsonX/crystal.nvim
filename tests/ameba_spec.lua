local ameba = require("crystal-nvim.linters.ameba")

local function make_executable(path)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile({}, path)
  vim.fn.setfperm(path, "rwxr-xr-x")
end

describe("Ameba command selection", function()
  local buffer
  local project_dir

  local function open_buffer(path)
    if buffer then
      vim.api.nvim_buf_delete(buffer, { force = true })
    end
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_set_name(buffer, path)
  end

  local function assert_command(expected)
    assert.equals(vim.uv.fs_realpath(expected), vim.uv.fs_realpath(ameba.cmd()))
  end

  before_each(function()
    project_dir = vim.fn.tempname()
    open_buffer(project_dir .. "/example.cr")
  end)

  after_each(function()
    vim.api.nvim_buf_delete(buffer, { force = true })
    buffer = nil
    vim.fn.delete(project_dir, "rf")
  end)

  it("uses a project-local bin/ameba", function()
    make_executable(project_dir .. "/bin/ameba")

    assert.equals(project_dir .. "/bin/ameba", ameba.cmd())
  end)

  it("falls back to Ameba from PATH", function()
    assert.equals("ameba", ameba.cmd())
  end)

  it("ignores a non-executable project-local Ameba", function()
    vim.fn.mkdir(project_dir .. "/bin", "p")
    vim.fn.writefile({}, project_dir .. "/bin/ameba")

    assert.equals("ameba", ameba.cmd())
  end)

  it("finds bin/ameba at the shard root from a nested source file", function()
    vim.fn.mkdir(project_dir .. "/src/nested", "p")
    vim.fn.writefile({ "name: example" }, project_dir .. "/shard.yml")
    make_executable(project_dir .. "/bin/ameba")
    open_buffer(project_dir .. "/src/nested/example.cr")

    assert_command(project_dir .. "/bin/ameba")
  end)

  it("finds bin/ameba at the git root when there is no shard.yml", function()
    vim.fn.mkdir(project_dir .. "/.git", "p")
    vim.fn.mkdir(project_dir .. "/src", "p")
    make_executable(project_dir .. "/bin/ameba")
    open_buffer(project_dir .. "/src/example.cr")

    assert_command(project_dir .. "/bin/ameba")
  end)

  it("prefers the shard root over the git root", function()
    local shard_dir = project_dir .. "/shards/example"
    vim.fn.mkdir(project_dir .. "/.git", "p")
    vim.fn.mkdir(shard_dir .. "/src", "p")
    vim.fn.writefile({ "name: example" }, shard_dir .. "/shard.yml")
    make_executable(project_dir .. "/bin/ameba")
    make_executable(shard_dir .. "/bin/ameba")
    open_buffer(shard_dir .. "/src/example.cr")

    assert_command(shard_dir .. "/bin/ameba")
  end)
end)

describe("Ameba stdin filename", function()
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

  it("uses the start location when the end location is missing", function()
    local output = vim.json.encode({
      sources = { { issues = { { message = "Missing end", location = { line = 2 } } } } },
    })

    local diagnostic = ameba.parser(output)[1]
    assert.same({ 1, 0, 1, 0 }, { diagnostic.lnum, diagnostic.col, diagnostic.end_lnum, diagnostic.end_col })
  end)
end)

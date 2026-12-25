package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal definition cache", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
  end)

  it("indexes unsaved source from the current buffer", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  class Unsaved",
      "  end",
      "  Unsaved.new",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 4, 4 })

    local target = definitions.find(buffer)
    assert.equals("Unsaved", target.name)
    assert.equals(root .. "/src/app.cr", target.path)
    assert.equals(1, target.row)
  end)

  it("indexes an unsaved noncurrent project buffer", function()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(other, root .. "/src/unsaved.cr")
    vim.api.nvim_buf_set_lines(other, 0, -1, false, {
      "module App",
      "  class FromOther",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  FromOther.new",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 2 })

    local target = definitions.find(buffer)
    assert.equals("FromOther", target.name)
    assert.equals(root .. "/src/unsaved.cr", target.path)
    vim.api.nvim_buf_delete(other, { force = true })
  end)

  it("reuses unchanged project and unsaved-buffer indexes", function()
    definitions.clear_cache()
    local original_parser = vim.treesitter.get_string_parser
    local parse_count = 0
    vim.treesitter.get_string_parser = function(...)
      parse_count = parse_count + 1
      return original_parser(...)
    end

    local ok, err = pcall(function()
      vim.api.nvim_win_set_cursor(0, { 2, 12 })
      assert.equals("Widget", definitions.find(buffer).name)
      local initial_count = parse_count
      assert.is_true(initial_count > 0)

      assert.equals("Widget", definitions.find(buffer).name)
      assert.equals(initial_count, parse_count)
    end)
    vim.treesitter.get_string_parser = original_parser
    if not ok then
      error(err)
    end
  end)

  it("hydrates unchanged project indexes from disk", function()
    write(root .. "/src/app.cr", { "App::Widget.new" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Widget.new" })
    vim.bo[buffer].modified = false
    vim.api.nvim_win_set_cursor(0, { 1, 6 })
    definitions.clear_cache()
    assert.equals("Widget", definitions.find(buffer).name)
    vim.wait(100)

    local original_parser = vim.treesitter.get_string_parser
    local parse_count = 0
    vim.treesitter.get_string_parser = function(...)
      parse_count = parse_count + 1
      return original_parser(...)
    end
    local ok, err = pcall(function()
      definitions.clear_cache()
      assert.equals("Widget", definitions.find(buffer).name)
      assert.equals(0, parse_count)
    end)
    vim.treesitter.get_string_parser = original_parser
    if not ok then
      error(err)
    end

    write(root .. "/src/types.cr", {
      "module App",
      "  class Replacement",
      "  end",
      "end",
    })
    definitions.clear_cache()
    assert.equals("Widget", definitions.find(buffer).name)
    vim.wait(300)
    assert.is_nil(definitions.find(buffer))
  end)

  it("uses the configured cache directory before the global variable", function()
    definitions.setup({ cache_dir = root .. "/configured" })
    local configured = require("crystal-nvim.definitions.cache").directory()
    definitions.setup()

    assert.equals(root .. "/configured", configured)
    assert.equals(root .. "/cache", require("crystal-nvim.definitions.cache").directory())
  end)

  it("knows when a project index is still building", function()
    local cache = require("crystal-nvim.definitions.cache")
    definitions.clear_cache()

    definitions.prewarm(buffer)
    local building = cache.indexing(root)
    vim.wait(1000, function()
      return not cache.indexing(root)
    end)

    assert.is_true(building)
    assert.is_false(cache.indexing(root))
  end)

  it("clears persisted definition caches with a command", function()
    local cache_file = vim.g.crystal_nvim_cache_dir .. "/" .. string.rep("a", 64) .. ".mpack"
    write(cache_file, { "cache" })
    definitions.setup()
    local original_notify = vim.notify
    local message
    vim.notify = function(value)
      message = value
    end

    vim.cmd("CrystalDefinitionsClearCache")
    vim.notify = original_notify

    assert.equals(0, vim.fn.filereadable(cache_file))
    assert.equals("crystal.nvim: definition caches cleared", message)
  end)

  it("reports progress while indexing large changed projects", function()
    for number = 1, 22 do
      write(root .. "/src/progress_" .. number .. ".cr", {
        "module App",
        "  class Progress" .. number,
        "  end",
        "end",
      })
    end
    definitions.clear_cache()
    local original_notify = vim.notify
    local messages = {}
    vim.notify = function(message)
      table.insert(messages, message)
      return #messages
    end

    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)
    vim.notify = original_notify

    assert.equals("Indexing Crystal project...", messages[1])
    assert.equals("Crystal project indexed.", messages[#messages])
  end)

  it("indexes large cold projects after prewarm returns", function()
    for number = 1, 25 do
      write(root .. "/src/async_" .. number .. ".cr", {
        "module App",
        "  class Async" .. number,
        "  end",
        "end",
      })
    end
    definitions.clear_cache()
    local original_parser = vim.treesitter.get_string_parser
    local parse_count = 0
    vim.treesitter.get_string_parser = function(...)
      parse_count = parse_count + 1
      return original_parser(...)
    end

    definitions.prewarm(buffer)
    assert.equals(0, parse_count)
    vim.wait(1000, function()
      return parse_count > 0
    end, 10)
    vim.treesitter.get_string_parser = original_parser

    assert.is_true(parse_count > 0)
    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)
  end)

  it("defers validation of initialized projects while prewarming buffers", function()
    definitions.clear_cache()
    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)
    local original_scandir = vim.uv.fs_scandir
    local scans = 0
    vim.uv.fs_scandir = function(...)
      scans = scans + 1
      return original_scandir(...)
    end

    local ok, err = pcall(function()
      definitions.prewarm(buffer)
      definitions.prewarm(buffer)
      assert.equals(0, scans)
      vim.wait(100, function()
        return scans > 0
      end, 10)
      assert.is_true(scans > 0)
    end)
    vim.uv.fs_scandir = original_scandir
    if not ok then
      error(err)
    end
  end)

  it("does not follow cyclic source-directory symlinks", function()
    write(root .. "/src/linked.cr", { "module Linked", "end" })
    vim.fn.mkdir(root .. "/lib", "p")
    assert(vim.uv.fs_symlink(root, root .. "/lib/cycle"))
    definitions.clear_cache()

    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)
  end)

  it("does not persist failed Tree-sitter parses", function()
    definitions.clear_cache()
    local original_parser = vim.treesitter.get_string_parser
    vim.treesitter.get_string_parser = function()
      error("parser unavailable")
    end
    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.is_nil(definitions.find(buffer))
    vim.treesitter.get_string_parser = original_parser

    definitions.clear_cache()
    assert.equals("Widget", definitions.find(buffer).name)
  end)

  it("refreshes a cached project file when it changes on disk", function()
    definitions.clear_cache()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Widget" })
    vim.api.nvim_win_set_cursor(0, { 1, 6 })
    assert.equals("Widget", definitions.find(buffer).name)

    write(root .. "/src/types.cr", {
      "module App",
      "  class Replacement",
      "  end",
      "end",
    })
    vim.wait(1100)

    assert.is_nil(definitions.find(buffer))
  end)

  it("throttles project change checks between lookups", function()
    definitions.clear_cache()
    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)
    assert.equals("Widget", definitions.find(buffer).name)
    local original_scandir = vim.uv.fs_scandir
    local scans = 0
    vim.uv.fs_scandir = function(...)
      scans = scans + 1
      return original_scandir(...)
    end
    local ok, err = pcall(function()
      for _ = 1, 5 do
        assert.equals("Widget", definitions.find(buffer).name)
      end
      assert.equals(0, scans)
    end)
    vim.uv.fs_scandir = original_scandir
    if not ok then
      error(err)
    end
  end)

  it("skips dot directories when indexing a project", function()
    write(root .. "/.hidden/hidden.cr", {
      "module App",
      "  class Hidden",
      "  end",
      "end",
    })
    definitions.clear_cache()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Hidden" })
    vim.api.nvim_win_set_cursor(0, { 1, 6 })

    assert.is_nil(definitions.find(buffer))
  end)

  it("indexes Crystal files added after the project cache is created", function()
    definitions.setup()
    definitions.clear_cache()
    vim.api.nvim_win_set_cursor(0, { 2, 12 })
    assert.equals("Widget", definitions.find(buffer).name)

    write(root .. "/src/later.cr", {
      "module App",
      "  class Later",
      "  end",
      "end",
    })
    vim.api.nvim_exec_autocmds("BufWritePost", { pattern = root .. "/src/later.cr" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "App::Later" })
    vim.api.nvim_win_set_cursor(0, { 1, 6 })

    assert.equals("Later", definitions.find(buffer).name)
  end)

  it("indexes shards installed under the project lib directory", function()
    definitions.setup()
    write(root .. "/lib/example/shard.yml", { "name: example" })
    write(root .. "/lib/example/src/example.cr", {
      "module Example",
      "  class Client",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Example::Client.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 10 })

    local target = definitions.find(buffer)
    assert.equals("Client", target.name)
    assert.equals(root .. "/lib/example/src/example.cr", target.path)

    write(root .. "/lib/example/src/extension.cr", {
      "module Example",
      "  class Client",
      "  end",
      "end",
    })
    vim.api.nvim_exec_autocmds("BufWritePost", { pattern = root .. "/lib/example/src/extension.cr" })
    local original_select = vim.ui.select
    local selected
    vim.ui.select = function(items, options)
      selected = { items = items, options = options }
    end
    definitions.jump(buffer)
    vim.ui.select = original_select

    assert.matches("  example/src/[^:]+:%d+$", selected.options.format_item(selected.items[1]))
  end)
end)

local test_file = debug.getinfo(1, "S").source:sub(2)
local test_dir = vim.fn.fnamemodify(test_file, ":h")
local plugin_root = vim.fn.fnamemodify(test_dir, ":h")

package.path = table.concat({
  plugin_root .. "/lua/?.lua",
  plugin_root .. "/lua/?/init.lua",
  package.path,
}, ";")

local definitions = require("crystal-nvim.definitions")

local function temp_dir()
  local path = vim.fn.tempname()
  vim.fn.mkdir(path, "p")
  return vim.uv.fs_realpath(path)
end

local function write(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile(lines, path)
end

describe("Crystal definitions", function()
  local root
  local buffer

  before_each(function()
    root = temp_dir()
    vim.g.crystal_nvim_cache_dir = root .. "/cache"
    write(root .. "/shard.yml", { "name: definitions-spec" })
    write(root .. "/src/types.cr", {
      "module App",
      "  class Widget",
      "    def initialize",
      "    end",
      "",
      "    def render",
      "    end",
      "  end",
      "",
      "  struct Token",
      "  end",
      "",
      "  VERSION = \"1.0\"",
      "",
      "  macro build",
      "  end",
      "end",
    })
    write(root .. "/src/other.cr", {
      "module Other",
      "  class Widget",
      "  end",
      "end",
    })
    write(root .. "/src/external.cr", {
      "App::Widget.new",
    })
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buffer, root .. "/src/app.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  value = Widget.new",
      "  token = Token.new",
      "  version = VERSION",
      "  build",
      "end",
    })
    vim.bo[buffer].filetype = "crystal"
    vim.api.nvim_set_current_buf(buffer)
  end)

  after_each(function()
    if vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_set_current_buf(buffer)
    end
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(bufnr)
      if bufnr ~= buffer and name:sub(1, #root + 1) == root .. "/" then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end
    if vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_buf_delete(buffer, { force = true })
    end
    vim.fn.delete(root, "rf")
    vim.g.crystal_nvim_cache_dir = nil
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

  it("maps gd only for Crystal buffers", function()
    definitions.setup()
    vim.api.nvim_exec_autocmds("FileType", { buffer = buffer })

    assert.equals("Crystal definition", vim.fn.maparg("gd", "n", false, true).desc)
    assert.equals("Crystal implementation", vim.fn.maparg("gD", "n", false, true).desc)
  end)

  it("configures definition mappings", function()
    definitions.setup({ mappings = { definition = "gq", implementation = false } })
    local configured = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(configured, root .. "/src/configured.cr")
    vim.bo[configured].filetype = "crystal"

    assert.equals("Crystal definition", vim.fn.maparg("gq", "n", false, true).desc)
    assert.equals("", vim.api.nvim_buf_call(configured, function()
      return vim.fn.maparg("gD", "n")
    end))
    vim.api.nvim_buf_delete(configured, { force = true })
    definitions.setup()
  end)

  it("preserves an existing buffer-local gd mapping", function()
    vim.keymap.set("n", "gd", "<cmd>echo 'custom'<cr>", { buffer = buffer })
    definitions.setup()

    assert.equals("<cmd>echo 'custom'<cr>", vim.fn.maparg("gd", "n", false, true).rhs)
  end)

  it("preserves a noncurrent Crystal buffer's gd mapping", function()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(other, root .. "/src/other-buffer.cr")
    vim.bo[other].filetype = "crystal"
    vim.keymap.set("n", "gd", "<cmd>echo 'other'<cr>", { buffer = other })

    definitions.setup()

    local mappings = vim.api.nvim_buf_get_keymap(other, "n")
    local gd = vim.tbl_filter(function(mapping)
      return mapping.lhs == "gd"
    end, mappings)[1]
    assert.equals("<Cmd>echo 'other'<CR>", gd.rhs)
    vim.api.nvim_buf_delete(other, { force = true })
  end)

  it("keeps a user's Lua gd mapping that replaced the managed one", function()
    definitions.setup()
    local custom = function() end
    vim.keymap.set("n", "gd", custom, { buffer = buffer })

    definitions.setup()

    local gd = vim.tbl_filter(function(mapping)
      return mapping.lhs == "gd"
    end, vim.api.nvim_buf_get_keymap(buffer, "n"))[1]
    assert.is_true(rawequal(custom, gd.callback))
    assert.equals("Crystal implementation", vim.fn.maparg("gD", "n", false, true).desc)
  end)

  it("replaces managed mappings in a noncurrent buffer when setup runs again", function()
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(other, root .. "/src/other-buffer.cr")
    vim.bo[other].filetype = "crystal"
    definitions.setup()
    local custom = function() end
    vim.keymap.set("n", "gd", custom, { buffer = buffer })

    definitions.setup({ mappings = { definition = "gq" } })

    local other_mappings = {}
    for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(other, "n")) do
      other_mappings[mapping.lhs] = mapping
    end
    assert.is_nil(other_mappings.gd)
    assert.equals("Crystal definition", other_mappings.gq.desc)
    local gd = vim.tbl_filter(function(mapping)
      return mapping.lhs == "gd"
    end, vim.api.nvim_buf_get_keymap(buffer, "n"))[1]
    assert.is_true(rawequal(custom, gd.callback))
    vim.api.nvim_buf_delete(other, { force = true })
    definitions.setup()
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

  it("presents ambiguous definitions and jumps to the selected one", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Widget.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    local original_select = vim.ui.select
    local original_systemlist = vim.fn.systemlist
    local systemlist_calls = 0
    local selected
    vim.ui.select = function(items, options, callback)
      selected = { items = items, options = options }
      callback(vim.tbl_filter(function(item)
        return item.path == root .. "/src/other.cr"
      end, items)[1])
    end
    vim.fn.systemlist = function(...)
      systemlist_calls = systemlist_calls + 1
      return original_systemlist(...)
    end

    assert.is_true(definitions.jump(buffer))
    vim.ui.select = original_select

    assert.equals("Select Crystal definition", selected.options.prompt)
    assert.equals(2, #selected.items)
    assert.matches("%[project%] class %a+::Widget", selected.options.format_item(selected.items[1]))
    assert.equals(root .. "/src/other.cr", vim.api.nvim_buf_get_name(0))
    assert.equals(0, systemlist_calls)
    vim.fn.systemlist = original_systemlist
  end)

  it("limits candidates to transitive project requires", function()
    write(root .. "/src/required.cr", {
      "require \"./nested\"",
    })
    write(root .. "/src/nested.cr", {
      "module Shared",
      "  class Widget",
      "  end",
      "end",
    })
    write(root .. "/src/unrequired.cr", {
      "module Shared",
      "  class Widget",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"./required\"",
      "Shared::Widget.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 10 })

    local target = definitions.find(buffer)

    assert.equals(root .. "/src/nested.cr", target.path)
    local original_readfile = vim.fn.readfile
    local reads = 0
    vim.fn.readfile = function(path, ...)
      if path == root .. "/src/required.cr" or path == root .. "/src/nested.cr" then
        reads = reads + 1
      end
      return original_readfile(path, ...)
    end
    local ok, err = pcall(function()
      assert.equals(root .. "/src/nested.cr", definitions.find(buffer).path)
      assert.equals(0, reads)
    end)
    vim.fn.readfile = original_readfile
    if not ok then
      error(err)
    end
  end)

  it("follows requires through declared shard dependencies", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  example:",
      "    github: example/example",
    })
    write(root .. "/lib/example/src/client.cr", {
      "module Example",
      "  class Client",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"example/client\"",
      "Example::Client.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 11 })

    local target = definitions.find(buffer)

    assert.equals(root .. "/lib/example/src/client.cr", target.path)
  end)

  it("follows a bare require to a declared shard entry point", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  kemal:",
      "    github: kemalcr/kemal",
      "  tiny:",
      "    github: example/tiny",
    })
    write(root .. "/lib/kemal/src/kemal.cr", {
      "module Kemal",
      "  class Server",
      "  end",
      "end",
    })
    write(root .. "/lib/tiny/tiny.cr", {
      "module Tiny",
      "  class Server",
      "  end",
      "end",
    })
    write(root .. "/src/unrequired.cr", {
      "module Kemal",
      "  class Server",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"kemal\"",
      "require \"tiny\"",
      "Kemal::Server.new",
      "Tiny::Server.new",
    })

    assert.same({}, definitions.require_diagnostics(buffer))
    vim.api.nvim_win_set_cursor(0, { 3, 9 })
    assert.equals(root .. "/lib/kemal/src/kemal.cr", definitions.find(buffer).path)
    vim.api.nvim_win_set_cursor(0, { 4, 8 })
    assert.equals(root .. "/lib/tiny/tiny.cr", definitions.find(buffer).path)
  end)

  it("reports a bare require of a declared shard without source", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  kemal:",
      "    github: kemalcr/kemal",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "require \"kemal\"" })

    local diagnostics = definitions.require_diagnostics(buffer)

    assert.equals(1, #diagnostics)
    assert.equals("missing shard source", diagnostics[1].reason)
  end)

  it("expands wildcard requires", function()
    write(root .. "/src/models/a.cr", { "module Models", "  class A", "  end", "end" })
    write(root .. "/src/models/b.cr", { "module Models", "  class B", "  end", "end" })
    write(root .. "/src/models/deep/c.cr", { "module Models", "  class C", "  end", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"./models/*\"",
      "Models::A.new",
      "Models::B.new",
      "Models::C.new",
    })

    assert.same({}, definitions.require_diagnostics(buffer))
    vim.api.nvim_win_set_cursor(0, { 2, 8 })
    assert.equals(root .. "/src/models/a.cr", definitions.find(buffer).path)
    vim.api.nvim_win_set_cursor(0, { 3, 8 })
    assert.equals(root .. "/src/models/b.cr", definitions.find(buffer).path)
    vim.api.nvim_win_set_cursor(0, { 4, 8 })
    assert.is_nil(definitions.find(buffer))

    vim.api.nvim_buf_set_lines(buffer, 0, 1, false, { "require \"./models/**\"" })
    assert.same({}, definitions.require_diagnostics(buffer))
    vim.api.nvim_win_set_cursor(0, { 4, 8 })
    assert.equals(root .. "/src/models/deep/c.cr", definitions.find(buffer).path)
  end)

  it("reports a wildcard require of a missing directory", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"./missing/*\"",
      "require \"./missing/**\"",
    })

    local diagnostics = definitions.require_diagnostics(buffer)

    assert.equals(2, #diagnostics)
    assert.equals("missing relative directory", diagnostics[1].reason)
    assert.equals("missing relative directory", diagnostics[2].reason)
  end)

  it("falls back to a same-named file inside a required directory", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  example:",
      "    github: example/example",
    })
    write(root .. "/src/feature/feature.cr", { "module Feature", "  class Item", "  end", "end" })
    write(root .. "/lib/example/src/client/client.cr", { "module Example", "  class Client", "  end", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "require \"./feature\"",
      "require \"example/client\"",
      "Feature::Item.new",
      "Example::Client.new",
    })

    assert.same({}, definitions.require_diagnostics(buffer))
    vim.api.nvim_win_set_cursor(0, { 3, 10 })
    assert.equals(root .. "/src/feature/feature.cr", definitions.find(buffer).path)
    vim.api.nvim_win_set_cursor(0, { 4, 10 })
    assert.equals(root .. "/lib/example/src/client/client.cr", definitions.find(buffer).path)
  end)

  it("follows requires declared by a shard dependency", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  example:",
      "    github: example/example",
    })
    write(root .. "/lib/example/shard.yml", {
      "name: example",
      "dependencies:",
      "  nested:",
      "    github: example/nested",
    })
    write(root .. "/lib/example/src/client.cr", { 'require "nested/thing"' })
    write(root .. "/lib/nested/src/thing.cr", {
      "module Nested",
      "  class Thing",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "example/client"',
      "Nested::Thing.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 9 })

    local target = definitions.find(buffer)

    assert.equals(root .. "/lib/nested/src/thing.cr", target.path)
  end)

  it("resolves path and git-locked shard dependencies", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  local:",
      "    path: vendor/local",
      "  canonical:",
      "    github: example/canonical",
    })
    write(root .. "/shard.lock", {
      "version: 2.0",
      "shards:",
      "  local:",
      "    path: vendor/local",
      "  canonical:",
      "    git: https://github.com/example/canonical.git",
      "    version: 1.2.3",
    })
    write(root .. "/vendor/local/src/client.cr", { "class LocalClient", "end" })
    write(root .. "/lib/checkout-name/shard.yml", { "name: canonical" })
    write(root .. "/lib/checkout-name/src/client.cr", { "class CanonicalClient", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "local/client"',
      'require "canonical/client"',
      "CanonicalClient.new",
    })
    vim.api.nvim_win_set_cursor(0, { 3, 3 })

    local target = definitions.find(buffer)

    assert.equals(root .. "/lib/checkout-name/src/client.cr", target.path)
  end)

  it("uses the top-level lockfile for transitive shard dependencies", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  parent:",
      "    github: example/parent",
    })
    write(root .. "/shard.lock", {
      "shards:",
      "  parent:",
      "    git: https://github.com/example/parent.git",
      "  child:",
      "    path: vendor/child",
    })
    write(root .. "/lib/parent/shard.yml", {
      "name: parent",
      "dependencies:",
      "  child:",
      "    path: ../vendor/child",
    })
    write(root .. "/lib/parent/shard.lock", {
      "shards:",
      "  child:",
      "    git: https://github.com/example/other-child.git",
    })
    write(root .. "/lib/parent/src/entry.cr", { 'require "child/client"' })
    write(root .. "/vendor/child/src/client.cr", { "class ChildClient", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "parent/entry"',
      "ChildClient.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 3 })

    assert.equals(root .. "/vendor/child/src/client.cr", definitions.find(buffer).path)
  end)

  it("resolves external path dependencies and refreshes changed lockfiles", function()
    local shared = root .. "-shared"
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  local:",
      "    path: ../shared",
    })
    write(root .. "/shard.lock", { "shards:", "  local:", "    path: ../" .. vim.fs.basename(shared) })
    write(shared .. "/shard.yml", { "name: local" })
    write(shared .. "/src/client.cr", { "class LocalClient", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "local/client"', "LocalClient.new" })
    vim.api.nvim_win_set_cursor(0, { 2, 3 })
    assert.equals(shared .. "/src/client.cr", definitions.find(buffer).path)

    write(shared .. "/src/client.cr", { "class UpdatedClient", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "local/client"', "UpdatedClient.new" })
    assert.equals("UpdatedClient", definitions.find(buffer).name)

    local external = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(external, shared .. "/src/client.cr")
    vim.api.nvim_buf_set_lines(external, 0, -1, false, { "class UnsavedClient", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "local/client"', "UnsavedClient.new" })
    assert.equals("UnsavedClient", definitions.find(buffer).name)

    write(shared .. "/src/nested.cr", { "class UnsavedNested", "end" })
    vim.api.nvim_buf_set_lines(external, 0, -1, false, { 'require "./nested"' })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "local/client"', "UnsavedNested.new" })
    assert.equals("UnsavedNested", definitions.find(buffer).name)

    vim.api.nvim_buf_set_lines(external, 0, -1, false, { 'require "./missing"' })
    local diagnostics = definitions.require_diagnostics(buffer)
    assert.equals(shared .. "/src/client.cr", diagnostics[1].path)
    assert.equals("./missing", diagnostics[1].require_path)
    vim.api.nvim_buf_delete(external, { force = true })

    vim.fn.delete(shared .. "/src/client.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "local/client"', "LocalClient.new" })
    assert.is_nil(definitions.find(buffer))

    write(root .. "/vendor/local/src/client.cr", { "class LocalClient", "end" })
    write(root .. "/shard.lock", { "shards:", "  local:", "    path: " .. root .. "/vendor/local" })
    assert.equals(root .. "/vendor/local/src/client.cr", definitions.find(buffer).path)
    vim.fn.delete(shared, "rf")
  end)

  it("reports unresolved project and shard requires", function()
    write(root .. "/shard.yml", {
      "name: definitions-spec",
      "dependencies:",
      "  example:",
      "    github: example/example",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "./missing"',
      'require "unknown/client"',
      'require "example/client"',
    })

    local diagnostics = definitions.require_diagnostics(buffer)

    assert.equals("missing relative source", diagnostics[1].reason)
    assert.equals("undeclared shard 'unknown'", diagnostics[2].reason)
    assert.equals("missing shard source", diagnostics[3].reason)
  end)

  it("does not report a bare standard library require", function()
    local stdlib = root .. "/stdlib"
    write(stdlib .. "/json.cr", { "module JSON", "end" })
    write(stdlib .. "/http/server.cr", { "module HTTP", "end" })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "json"', 'require "http/server"' })
    definitions.setup({ paths = { stdlib } })

    assert.same({}, definitions.require_diagnostics(buffer))
    definitions.setup()
  end)

  it("reports unresolved requires with a command", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "./missing"' })
    definitions.setup()
    local original_notify = vim.notify
    local message
    vim.notify = function(value)
      message = value
    end

    vim.cmd("CrystalDefinitionsRequires")
    vim.notify = original_notify

    assert.matches("unresolved requires", message)
    assert.matches("missing relative source", message)
    local diagnostic = vim.diagnostic.get(buffer)[1]
    assert.equals(0, diagnostic.lnum)
    assert.equals(9, diagnostic.col)
    assert.matches("missing relative source", diagnostic.message)
    local quickfix = vim.fn.getqflist()
    assert.equals(1, quickfix[1].lnum)
    assert.equals(10, quickfix[1].col)
    assert.matches("missing relative source", quickfix[1].text)
  end)

  it("ignores require-like text in comments and strings", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      '# require "./comment"',
      'message = "require \\"./string\\""',
      'require "./missing"',
    })

    local diagnostics = definitions.require_diagnostics(buffer)

    assert.equals(1, #diagnostics)
    assert.equals("./missing", diagnostics[1].require_path)
    assert.equals(3, diagnostics[1].row)
  end)

  it("reports an unavailable Tree-sitter parser", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'require "./missing"' })
    local original_parser = vim.treesitter.get_string_parser
    vim.treesitter.get_string_parser = function()
      error("unavailable")
    end
    local ok, diagnostics = pcall(definitions.require_diagnostics, buffer)
    vim.treesitter.get_string_parser = original_parser

    assert.is_true(ok)
    assert.equals("Crystal Tree-sitter parser unavailable", diagnostics[1].reason)
  end)

  it("refreshes cached require paths after an external source change", function()
    write(root .. "/src/required.cr", { 'require "./original"' })
    write(root .. "/src/original.cr", {
      "module App",
      "  class Original",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "./required"',
      "App::Original.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 6 })
    assert.equals("Original", definitions.find(buffer).name)

    write(root .. "/src/required.cr", { 'require "./replacement"' })
    write(root .. "/src/replacement.cr", {
      "module App",
      "  class Replacement",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      'require "./required"',
      "App::Replacement.new",
    })
    vim.api.nvim_win_set_cursor(0, { 2, 6 })

    local target = definitions.find(buffer)

    assert.equals("Replacement", target.name)
    assert.equals(root .. "/src/replacement.cr", target.path)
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

  it("indexes shards installed under the project lib directory", function()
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
    local original_select = vim.ui.select
    local selected
    vim.ui.select = function(items, options)
      selected = { items = items, options = options }
    end
    definitions.jump(buffer)
    vim.ui.select = original_select

    assert.matches("  example/src/[^:]+:%d+$", selected.options.format_item(selected.items[1]))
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

  it("jumps to implementations through the gD mapping", function()
    write(root .. "/src/overrides.cr", {
      "module App",
      "  class Parent",
      "    def draw",
      "    end",
      "    def paint",
      "    end",
      "  end",
      "  class Child < Parent",
      "    def draw",
      "    end",
      "    def show",
      "      draw",
      "      paint",
      "      missing",
      "    end",
      "  end",
      "end",
    })
    vim.api.nvim_buf_set_name(buffer, root .. "/src/overrides.cr")
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn.readfile(root .. "/src/overrides.cr"))
    vim.bo[buffer].modified = false
    definitions.setup()
    local implementation = vim.fn.maparg("gD", "n", false, true).callback
    local original_select = vim.ui.select
    local original_notify = vim.notify
    local selected
    local notified
    vim.ui.select = function(items, options, callback)
      selected = { items = items, options = options }
      callback(vim.tbl_filter(function(item)
        return item.owner == "App::Parent"
      end, items)[1])
    end
    vim.notify = function(message)
      notified = message
    end

    vim.api.nvim_win_set_cursor(0, { 13, 7 })
    implementation()
    assert.is_nil(selected)
    assert.same({ 5, 4 }, vim.api.nvim_win_get_cursor(0))

    vim.api.nvim_win_set_cursor(0, { 12, 7 })
    implementation()
    assert.equals("Select Crystal implementation", selected.options.prompt)
    assert.equals(2, #selected.items)
    assert.same({ 3, 4 }, vim.api.nvim_win_get_cursor(0))

    vim.api.nvim_win_set_cursor(0, { 14, 7 })
    implementation()
    vim.ui.select = original_select
    vim.notify = original_notify
    assert.equals("crystal.nvim: implementation not found", notified)
    assert.same({ 14, 7 }, vim.api.nvim_win_get_cursor(0))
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

  it("lists project definitions before matching standard library definitions", function()
    local stdlib = root .. "/stdlib"
    write(root .. "/src/local_string.cr", { "class String", "end" })
    write(stdlib .. "/prelude.cr", { "class String", "end" })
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
    definitions.setup({ stdlib = true })

    local targets = definitions.candidates(buffer)
    vim.fn.executable = original_executable
    vim.fn.systemlist = original_systemlist
    definitions.setup()

    assert.equals(root .. "/src/local_string.cr", targets[1].path)
    assert.equals(stdlib .. "/prelude.cr", targets[2].path)
  end)

  it("jumps without changing source text", function()
    local source = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
    vim.bo[buffer].modified = false
    vim.api.nvim_win_set_cursor(0, { 2, 12 })

    assert.is_true(definitions.jump(buffer))
    assert.same(source, vim.api.nvim_buf_get_lines(buffer, 0, -1, false))
    assert.equals(root .. "/src/types.cr", vim.api.nvim_buf_get_name(0))
    assert.equals(2, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("preserves a modified buffer when jumping", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "module App",
      "  Widget.new",
      "end",
    })
    local source = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
    vim.api.nvim_win_set_cursor(0, { 2, 2 })

    definitions.jump(buffer)
    assert.same(source, vim.api.nvim_buf_get_lines(buffer, 0, -1, false))
  end)

  it("records same-file jumps in the jumplist and tagstack", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, {
      "class Local",
      "  def render(value : String)",
      "    value",
      "  end",
      "end",
    })
    vim.api.nvim_win_set_cursor(0, { 3, 5 })

    assert.is_true(definitions.jump(buffer))
    assert.equals(buffer, vim.api.nvim_get_current_buf())
    assert.same({ 2, 13 }, vim.api.nvim_win_get_cursor(0))
    local tagstack = vim.fn.gettagstack()
    assert.equals("value", tagstack.items[tagstack.curidx - 1].tagname)
    assert.same({ buffer, 3, 6, 0 }, tagstack.items[tagstack.curidx - 1].from)

    vim.cmd("normal! \15")
    assert.same({ 3, 5 }, vim.api.nvim_win_get_cursor(0))

    vim.api.nvim_win_set_cursor(0, { 3, 5 })
    assert.is_true(definitions.jump(buffer))
    vim.cmd("pop")
    assert.same({ 3, 5 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("clamps a jump target beyond the end of the file", function()
    local original_candidates = definitions.candidates
    definitions.candidates = function()
      return { { name = "render", kind = "method", path = root .. "/src/types.cr", row = 200, col = 80 } }
    end

    local ok, result = pcall(definitions.jump, buffer)
    definitions.candidates = original_candidates

    assert.is_true(ok)
    assert.is_true(result)
    assert.equals(vim.uv.fs_realpath(root .. "/src/types.cr"), vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0)))
    assert.same({ 17, 2 }, vim.api.nvim_win_get_cursor(0))
    local opened = vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_delete(opened, { force = true })
  end)
end)

package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal definition requires", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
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
end)

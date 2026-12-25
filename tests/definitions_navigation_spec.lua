package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/?.lua;" .. package.path

local helpers = require("helpers")
local definitions = require("crystal-nvim.definitions")
local write = helpers.write

describe("Crystal definition navigation", function()
  local root
  local buffer

  before_each(function()
    root, buffer = helpers.create_project()
  end)

  after_each(function()
    helpers.remove_project(root, buffer)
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
    assert.equals(
      "",
      vim.api.nvim_buf_call(configured, function()
        return vim.fn.maparg("gD", "n")
      end)
    )
    vim.api.nvim_buf_delete(configured, { force = true })
    definitions.setup()
  end)

  it("preserves an existing buffer-local gd mapping", function()
    vim.keymap.set("n", "gd", "<cmd>echo 'custom'<cr>", { buffer = buffer })
    definitions.setup()

    assert.equals("<cmd>echo 'custom'<cr>", vim.fn.maparg("gd", "n", false, true).rhs)
  end)

  it("uses LazyVim's gI key for implementations under LazyVim", function()
    _G.LazyVim = {}
    definitions.setup()
    _G.LazyVim = nil

    assert.equals("Crystal implementation", vim.fn.maparg("gI", "n", false, true).desc)
    assert.equals("", vim.fn.maparg("gD", "n"))
    definitions.setup()
  end)

  describe("when an LSP client attaches", function()
    local original_get_clients
    local supported

    local function attach_lsp()
      vim.api.nvim_exec_autocmds("LspAttach", { buffer = buffer, data = { client_id = 1 } })
      vim.wait(100, function()
        return false
      end)
    end

    before_each(function()
      supported = {}
      original_get_clients = vim.lsp.get_clients
      vim.lsp.get_clients = function()
        return {
          {
            supports_method = function(_, method)
              return supported[method] == true
            end,
          },
        }
      end
      definitions.setup()
    end)

    after_each(function()
      vim.lsp.get_clients = original_get_clients
    end)

    it("takes back keys an LSP mapped for methods it does not support", function()
      vim.keymap.set("n", "gD", vim.lsp.buf.declaration, { buffer = buffer, desc = "Goto Declaration" })

      attach_lsp()

      assert.equals("Crystal implementation", vim.fn.maparg("gD", "n", false, true).desc)
    end)

    it("takes back keys mapped by another scheduled LspAttach handler", function()
      local group = vim.api.nvim_create_augroup("CrystalNvimSpecLsp", { clear = true })
      vim.api.nvim_create_autocmd("LspAttach", {
        group = group,
        callback = function(event)
          vim.schedule(function()
            vim.keymap.set("n", "gD", vim.lsp.buf.implementation, { buffer = event.buf, desc = "Goto Implementation" })
          end)
        end,
      })

      attach_lsp()
      vim.api.nvim_del_augroup_by_id(group)

      assert.equals("Crystal implementation", vim.fn.maparg("gD", "n", false, true).desc)
    end)

    it("registers its keys with Snacks so LazyVim's LSP keys yield in Crystal buffers", function()
      local registered = {}
      _G.Snacks = {
        keymap = {
          set = function(mode, lhs, rhs, opts)
            registered[lhs] = { mode = mode, rhs = rhs, opts = opts }
          end,
        },
      }
      definitions.setup()
      _G.Snacks = nil
      local other = vim.api.nvim_create_buf(true, false)

      assert.equals("n", registered.gD.mode)
      assert.same({}, registered.gD.opts.lsp)
      assert.is_true(registered.gD.opts.enabled(buffer))
      assert.is_false(registered.gD.opts.enabled(other))
      supported["textDocument/implementation"] = true
      assert.is_false(registered.gD.opts.enabled(buffer))
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    it("leaves keys to an LSP that supports the method", function()
      supported["textDocument/implementation"] = true
      vim.keymap.set("n", "gD", vim.lsp.buf.implementation, { buffer = buffer, desc = "Goto Implementation" })

      attach_lsp()

      assert.equals("Goto Implementation", vim.fn.maparg("gD", "n", false, true).desc)
    end)

    it("keeps mappings that existed before the buffer was attached", function()
      local other = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_buf_set_name(other, root .. "/src/other.cr")
      vim.keymap.set("n", "gd", "<cmd>echo 'custom'<cr>", { buffer = other })
      vim.bo[other].filetype = "crystal"

      vim.api.nvim_exec_autocmds("LspAttach", { buffer = other, data = { client_id = 1 } })
      vim.wait(100, function()
        return false
      end)

      local mapping = vim.api.nvim_buf_call(other, function()
        return vim.fn.maparg("gd", "n", false, true)
      end)
      assert.equals("<cmd>echo 'custom'<cr>", mapping.rhs)
      vim.api.nvim_buf_delete(other, { force = true })
    end)
  end)

  it("tells the user once when an existing mapping is kept", function()
    local notify_once = vim.notify_once
    local notifications = {}
    vim.notify_once = function(message, level)
      table.insert(notifications, { message, level })
    end
    vim.keymap.set("n", "gd", "<cmd>echo 'custom'<cr>", { buffer = buffer })
    definitions.setup()
    vim.notify_once = notify_once

    assert.same({
      {
        "crystal.nvim: gd is already mapped in this buffer; set definitions.mappings.definition to use another key",
        vim.log.levels.DEBUG,
      },
    }, notifications)
  end)

  it("defines Plug mappings shared by the buffer mappings", function()
    definitions.setup()

    local plug = vim.fn.maparg("<Plug>(crystal-definition)", "n", false, true)
    assert.equals("Crystal definition", plug.desc)
    assert.is_true(rawequal(plug.callback, vim.fn.maparg("gd", "n", false, true).callback))
    assert.equals("Crystal implementation", vim.fn.maparg("<Plug>(crystal-implementation)", "n", false, true).desc)
  end)

  it("jumps through a user mapping to the Plug mapping", function()
    local notify_once = vim.notify_once
    local notified = false
    vim.notify_once = function()
      notified = true
    end
    vim.keymap.set("n", "gd", "<Plug>(crystal-definition)", { buffer = buffer, remap = true })
    definitions.setup()
    vim.notify_once = notify_once
    vim.api.nvim_win_set_cursor(0, { 3, 10 })

    vim.api.nvim_feedkeys("gd", "x", false)

    assert.is_false(notified)
    assert.equals(root .. "/src/types.cr", vim.api.nvim_buf_get_name(0))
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
    assert.equals("crystal.nvim: no implementation found for missing", notified)
    assert.same({ 14, 7 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("presents ambiguous definitions and jumps to the selected one", function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Widget.new" })
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    require("crystal-nvim.definitions.stdlib").paths()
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

  describe("when nothing is found", function()
    local original_notify
    local notifications

    before_each(function()
      original_notify = vim.notify
      notifications = {}
      vim.notify = function(message, level)
        table.insert(notifications, { message, level })
      end
    end)

    after_each(function()
      vim.notify = original_notify
    end)

    it("names the symbol without a declaration", function()
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Missing.new" })
      vim.api.nvim_win_set_cursor(0, { 1, 1 })

      assert.is_false(definitions.jump(buffer))
      assert.same({ { "crystal.nvim: no definition found for Missing", vim.log.levels.INFO } }, notifications)
    end)

    it("reports no symbol under the cursor", function()
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "   " })
      vim.api.nvim_win_set_cursor(0, { 1, 1 })

      assert.is_false(definitions.jump(buffer))
      assert.same({ { "crystal.nvim: no symbol under cursor", vim.log.levels.INFO } }, notifications)
    end)

    it("reports an unavailable Crystal parser", function()
      local original_inspect = vim.treesitter.language.inspect
      local original_parser = vim.treesitter.get_string_parser
      vim.treesitter.language.inspect = function()
        error("unavailable")
      end
      vim.treesitter.get_string_parser = vim.treesitter.language.inspect
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Missing.new" })
      vim.api.nvim_win_set_cursor(0, { 1, 1 })

      local ok, jumped = pcall(definitions.jump, buffer)
      vim.treesitter.language.inspect = original_inspect
      vim.treesitter.get_string_parser = original_parser

      assert.is_true(ok)
      assert.is_false(jumped)
      assert.same({
        { "crystal.nvim: Crystal Tree-sitter parser unavailable; run :TSInstall crystal", vim.log.levels.WARN },
      }, notifications)
    end)

    it("reports a project index that is still building", function()
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "Missing.new" })
      vim.api.nvim_win_set_cursor(0, { 1, 1 })
      local cache = require("crystal-nvim.definitions.cache")
      local original_indexing = cache.indexing
      cache.indexing = function()
        return true
      end

      definitions.jump(buffer)
      cache.indexing = original_indexing

      assert.same({
        { "crystal.nvim: project index is still building; try again shortly", vim.log.levels.INFO },
      }, notifications)
    end)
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

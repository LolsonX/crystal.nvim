local health = require("crystal-nvim.health")

describe("Crystal health", function()
  local original_health
  local original_executable
  local original_systemlist
  local original_inspect
  local original_filetype
  local events
  local root

  local function has(name, message)
    for _, event in ipairs(events) do
      if event[1] == name and event[2] == message then
        return true
      end
    end
    return false
  end

  local function setup(options)
    require("crystal-nvim").setup(
      vim.tbl_extend("force", { lint = false, format = false, treesitter = false }, options or {})
    )
  end

  local function open_crystal_buffer()
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(bufnr, root .. "/src/app.cr")
    vim.api.nvim_set_current_buf(bufnr)
    vim.bo[bufnr].filetype = "crystal"
    return bufnr
  end

  before_each(function()
    original_health = vim.health
    original_executable = vim.fn.executable
    original_systemlist = vim.fn.systemlist
    original_inspect = vim.treesitter.language.inspect
    original_filetype = vim.bo.filetype
    events = {}
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    root = vim.uv.fs_realpath(root)
    vim.g.crystal_nvim_cache_dir = root .. "/cache"
    vim.health = setmetatable({}, {
      __index = function(_, name)
        return function(message)
          table.insert(events, { name, message })
        end
      end,
    })
    vim.fn.executable = function()
      return 1
    end
    vim.fn.systemlist = function()
      return { "Crystal 1.21.0" }
    end
    vim.fn.system("true")
    vim.treesitter.language.inspect = function()
      return {}
    end
  end)

  after_each(function()
    vim.health = original_health
    vim.fn.executable = original_executable
    vim.fn.systemlist = original_systemlist
    vim.treesitter.language.inspect = original_inspect
    vim.bo.filetype = original_filetype
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(bufnr):sub(1, #root + 1) == root .. "/" then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end
    pcall(vim.api.nvim_del_augroup_by_name, "CrystalNvimDefinitions")
    vim.fn.delete(root, "rf")
    vim.g.crystal_nvim_cache_dir = nil
  end)

  it("reports a working Crystal executable and parser", function()
    health.check()

    assert.same({ "ok", "Crystal executable: Crystal 1.21.0" }, events[2])
    assert.same({ "ok", "Crystal Tree-sitter parser available" }, events[3])
  end)

  it("warns when Crystal exits with an error", function()
    vim.fn.systemlist = function()
      return { "broken Crystal" }
    end
    vim.fn.system("false")

    health.check()

    assert.same({ "warn", "Crystal executable failed: broken Crystal" }, events[2])
  end)

  it("warns when Crystal is unavailable", function()
    vim.fn.executable = function()
      return 0
    end

    health.check()

    assert.same({ "warn", "Crystal executable not found" }, events[2])
  end)

  it("asks for setup before checking definitions", function()
    package.loaded["crystal-nvim"] = nil

    health.check()

    assert.is_true(has("info", 'Call `require("crystal-nvim").setup()` to enable definitions'))
  end)

  it("reports disabled definitions", function()
    setup({ definitions = false })

    health.check()

    assert.is_true(has("info", "Definitions disabled"))
  end)

  it("reports enabled definitions and the cache directory", function()
    setup({ definitions = { cache_dir = root .. "/configured" } })

    health.check()

    assert.is_true(has("ok", "Definitions enabled"))
    assert.is_true(has("info", "Cache directory: " .. root .. "/configured"))
  end)

  it("reports the configured mappings in a Crystal buffer", function()
    open_crystal_buffer()
    setup({ definitions = { mappings = { definition = "gq" } } })

    health.check()

    assert.is_true(has("ok", "`gq` definition mapping available"))
    assert.is_true(has("ok", "`gD` implementation mapping available"))
  end)

  it("checks mappings in a visible Crystal buffer when health runs from another buffer", function()
    local bufnr = open_crystal_buffer()
    vim.keymap.set("n", "gD", function() end, { buffer = bufnr, desc = "Goto Declaration" })
    setup()
    vim.cmd("tabnew")

    health.check()

    vim.cmd("tabclose")
    assert.is_true(has("ok", "`gd` definition mapping available"))
    assert.is_true(has("warn", "`gD` implementation mapping owned by Goto Declaration"))
  end)

  it("reports disabled mappings", function()
    setup({ definitions = { mappings = { implementation = false } } })

    health.check()

    assert.is_true(has("info", "implementation mapping disabled"))
    assert.is_true(has("info", "Open a Crystal buffer to verify the definition mappings"))
  end)

  it("warns about a mapping shadowed by another buffer mapping", function()
    local bufnr = open_crystal_buffer()
    vim.keymap.set("n", "gd", function() end, { buffer = bufnr, desc = "LSP definition" })
    setup()

    health.check()

    assert.is_true(has("warn", "`gd` definition mapping owned by LSP definition"))
  end)

  it("reports disabled standard library definitions", function()
    setup({ definitions = { stdlib = false } })

    health.check()

    assert.is_true(has("info", "Standard library definitions disabled"))
  end)

  it("reports the standard library path", function()
    setup()
    require("crystal-nvim.definitions.stdlib").configure({ paths = { "/opt/crystal/src" } })

    health.check()

    assert.is_true(has("ok", "Standard library: /opt/crystal/src"))
  end)

  it("warns when the standard library is missing", function()
    setup()
    require("crystal-nvim.definitions.stdlib").configure({})

    health.check()

    assert.is_true(has("warn", "Standard library not found"))
  end)

  it("reports a project Ameba executable", function()
    vim.fn.writefile({ "name: health" }, root .. "/shard.yml")
    local bufnr = open_crystal_buffer()
    vim.fn.executable = function(path)
      return path == root .. "/bin/ameba" and 1 or 0
    end

    health.check()

    assert.is_true(has("ok", "Ameba executable: " .. root .. "/bin/ameba"))
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("reports Ameba on PATH", function()
    vim.fn.executable = function(path)
      return path == "ameba" and 1 or 0
    end

    health.check()

    assert.is_true(has("ok", "Ameba executable: ameba on PATH"))
  end)

  it("warns when Ameba is missing", function()
    vim.fn.executable = function()
      return 0
    end

    health.check()

    assert.is_true(has("warn", "Ameba executable not found"))
  end)

  it("reports nvim-treesitter-endwise", function()
    local original_runtime_file = vim.api.nvim_get_runtime_file
    vim.api.nvim_get_runtime_file = function(name, all)
      if name == "lua/nvim-treesitter-endwise.lua" then
        return { "/plugins/nvim-treesitter-endwise.lua" }
      end
      return original_runtime_file(name, all)
    end

    health.check()
    vim.api.nvim_get_runtime_file = original_runtime_file

    assert.is_true(has("ok", "nvim-treesitter-endwise available"))
  end)
end)

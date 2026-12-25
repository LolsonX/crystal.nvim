local M = {}

local function buffer_dir()
  local bufname = vim.api.nvim_buf_get_name(0)
  if bufname == "" then
    return vim.fn.getcwd()
  end
  return vim.fn.fnamemodify(bufname, ":p:h")
end

local function command_for_buffer()
  local dir = buffer_dir()
  local candidates = {}

  for _, marker in ipairs({ "shard.yml", ".git" }) do
    local root = vim.fs.root(dir, marker)
    if root then
      table.insert(candidates, root)
    end
  end
  table.insert(candidates, dir)

  for _, candidate in ipairs(candidates) do
    local local_ameba = vim.fs.joinpath(candidate, "bin", "ameba")
    if vim.fn.executable(local_ameba) == 1 then
      return local_ameba
    end
  end

  return "ameba"
end

local function stdin_filename()
  local bufname = vim.api.nvim_buf_get_name(0)
  if bufname == "" then
    return vim.fs.joinpath(vim.fn.getcwd(), "untitled.cr")
  end
  return vim.fn.fnamemodify(bufname, ":p")
end

M.name = "ameba"

M.meta = {
  url = "https://github.com/crystal-ameba/ameba",
  description = "A static code analysis tool for Crystal",
}

M.cmd = command_for_buffer

M.args = {
  "--format",
  "json",
  "--stdin-filename",
  stdin_filename,
}

M.stdin = true

M.append_fname = false

M.ignore_exitcode = true

local severity_map = {
  Error = vim.diagnostic.severity.ERROR,
  Warning = vim.diagnostic.severity.WARN,
  Convention = vim.diagnostic.severity.HINT,
}

M.parser = function(output)
  local diagnostics = {}

  if type(output) ~= "string" or vim.trim(output) == "" then
    return diagnostics
  end

  local ok, decoded = pcall(vim.json.decode, output, { luanil = { object = true, array = true } })

  if not ok or type(decoded) ~= "table" or type(decoded.sources) ~= "table" then
    return diagnostics
  end

  for _, source in ipairs(decoded.sources) do
    if type(source) == "table" and type(source.issues) == "table" then
      for _, issue in ipairs(source.issues) do
        local diagnostic = {
          source = "ameba",
          message = issue.message,
          severity = severity_map[issue.severity] or vim.diagnostic.severity.HINT,
          code = issue.rule_name,
        }

        local ok, loc = pcall(function()
          if not issue.location or not issue.location.line then
            return nil
          end
          local col = issue.location.column and issue.location.column - 1 or 0
          return {
            lnum = issue.location.line - 1,
            col = col,
          }
        end)

        if ok and loc then
          diagnostic.lnum = loc.lnum
          diagnostic.col = loc.col
          diagnostic.end_lnum = loc.lnum
          diagnostic.end_col = loc.col
        end

        local ok2, eloc = pcall(function()
          if not issue.end_location or not issue.end_location.line then
            return nil
          end
          return {
            end_lnum = issue.end_location.line - 1,
            end_col = issue.end_location.column and issue.end_location.column - 1 or 0,
          }
        end)

        if ok2 and eloc then
          diagnostic.end_lnum = eloc.end_lnum
          diagnostic.end_col = eloc.end_col
        end

        table.insert(diagnostics, diagnostic)
      end
    end
  end

  return diagnostics
end

return M

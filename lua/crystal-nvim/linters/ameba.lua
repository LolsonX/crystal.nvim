local function buffer_name(modifier, fallback)
  local bufname = vim.api.nvim_buf_get_name(0)
  if bufname == "" then
    return fallback
  end
  return vim.fn.fnamemodify(bufname, modifier)
end

local function command_for_buffer()
  local dir = buffer_name(":p:h", vim.fn.getcwd())
  for _, root in ipairs({ vim.fs.root(dir, "shard.yml") or dir, vim.fs.root(dir, ".git") or dir, dir }) do
    local local_ameba = vim.fs.joinpath(root, "bin", "ameba")
    if vim.fn.executable(local_ameba) == 1 then
      return local_ameba
    end
  end
  return "ameba"
end

local function stdin_filename()
  return buffer_name(":p", vim.fs.joinpath(vim.fn.getcwd(), "untitled.cr"))
end

local severity_map = {
  Error = vim.diagnostic.severity.ERROR,
  Warning = vim.diagnostic.severity.WARN,
  Convention = vim.diagnostic.severity.HINT,
}

local function position(location)
  local line = type(location) == "table" and tonumber(location.line)
  if line then
    return line - 1, (tonumber(location.column) or 1) - 1
  end
end

local function parser(output)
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
        diagnostic.lnum, diagnostic.col = position(issue.location)
        diagnostic.end_lnum, diagnostic.end_col = diagnostic.lnum, diagnostic.col
        local end_lnum, end_col = position(issue.end_location)
        if end_lnum then
          diagnostic.end_lnum, diagnostic.end_col = end_lnum, end_col
        end
        table.insert(diagnostics, diagnostic)
      end
    end
  end

  return diagnostics
end

return {
  name = "ameba",
  meta = {
    url = "https://github.com/crystal-ameba/ameba",
    description = "A static code analysis tool for Crystal",
  },
  cmd = command_for_buffer,
  args = { "--format", "json", "--stdin-filename", stdin_filename },
  stdin = true,
  append_fname = false,
  ignore_exitcode = true,
  parser = parser,
}

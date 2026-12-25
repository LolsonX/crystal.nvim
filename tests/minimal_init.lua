local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local deps_dir = os.getenv("DEPS_DIR") or (plugin_root .. "/.tests")

vim.cmd([[set runtimepath=$VIMRUNTIME]])
vim.opt.packpath = { vim.env.VIMRUNTIME }
vim.opt.runtimepath:prepend(deps_dir .. "/plenary.nvim")
vim.opt.runtimepath:prepend(deps_dir .. "/site")
vim.opt.runtimepath:prepend(plugin_root)

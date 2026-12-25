local deps_dir = os.getenv("DEPS_DIR") or vim.fn.expand("~/.local/share/nvim/lazy")
local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

vim.cmd([[set runtimepath=$VIMRUNTIME]])
vim.opt.runtimepath:prepend(deps_dir .. "/plenary.nvim")
vim.opt.runtimepath:prepend(vim.fn.expand("~/.local/share/nvim/site"))
vim.opt.runtimepath:prepend(plugin_root)

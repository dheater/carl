if vim.g.loaded_carl then
  return
end
vim.g.loaded_carl = true
require("carl.ui").setup_commands()

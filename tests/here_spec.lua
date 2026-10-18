local here = require("carl.here")

local function buf_with(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].undolevels = 100
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

local function tick(buf)
  return vim.api.nvim_buf_get_changedtick(buf)
end

return {
  replaces_only_the_range = function()
    local buf = buf_with({ "a", "b", "c", "d" })
    assert(here.apply_edit(buf, { first = 2, last = 3, tick = tick(buf) }, { "X" }))
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "a", "X", "d" }))
  end,

  inserts_below_a_line = function()
    local buf = buf_with({ "a", "b" })
    assert(here.apply_edit(buf, { line = 1, tick = tick(buf) }, { "X", "Y" }))
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "a", "X", "Y", "b" }))
  end,

  discards_a_stale_tick = function()
    local buf = buf_with({ "a" })
    local t = tick(buf)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "typed" })
    local ok, err = here.apply_edit(buf, { line = 1, tick = t }, { "X" })
    assert(ok == nil and err:find("edit discarded"), "expected the edit to be discarded")
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "typed" }))
  end,

  undoes_in_one_step = function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].undolevels = -1 -- the setup lines are not undoable
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
    vim.bo[buf].undolevels = 100
    here.apply_edit(buf, { first = 2, last = 3, tick = tick(buf) }, { "X", "Y", "Z" })
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent undo")
    end)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert(vim.deep_equal(lines, { "a", "b", "c" }), vim.inspect(lines))
  end,
}

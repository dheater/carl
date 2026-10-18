-- Putting an `edit` reply into a buffer. The reply's lines replace the range,
-- or go below one line; nothing else changes, and one `u` undoes it.
local M = {}

---@param buf integer
---@param range { first: integer, last: integer, tick: integer } | { line: integer, tick: integer }
---@param lines string[]
---@return boolean? ok, string? err
function M.apply_edit(buf, range, lines)
  if vim.api.nvim_buf_get_changedtick(buf) ~= range.tick then
    return nil, "buffer changed while the edit ran; edit discarded"
  end
  if range.first then
    vim.api.nvim_buf_set_lines(buf, range.first - 1, range.last, false, lines)
  else
    vim.api.nvim_buf_set_lines(buf, range.line, range.line, false, lines)
  end
  return true
end

return M

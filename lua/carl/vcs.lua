local M = {}

-- First line of stdout from a command, or nil when it fails or prints nothing.
-- A missing executable makes `vim.system` throw, so the call sits in a pcall.
local function first_line(cmd, root)
  local ok, res = pcall(function()
    return vim.system(cmd, { cwd = root, text = true }):wait()
  end)
  if not ok or res.code ~= 0 then
    return nil
  end
  local out = vim.trim(res.stdout or "")
  if out == "" then
    return nil
  end
  return out
end

-- jj first, then git, as `getCurrentBranch` does.
---@param root string
---@return string|nil
function M.branch(root)
  return first_line({ "jj", "log", "--no-graph", "-r", "@", "--template", "local_bookmarks" }, root)
    or first_line({ "git", "rev-parse", "--abbrev-ref", "HEAD" }, root)
end

---@param root string
---@return string|nil
function M.sha(root)
  return first_line({ "jj", "log", "--no-graph", "-r", "@", "--template", "commit_id" }, root)
    or first_line({ "git", "rev-parse", "HEAD" }, root)
end

return M

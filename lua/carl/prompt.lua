local M = {}

-- Rules and skills ship with the plugin. Callers pass this as `root`.
M.plugin_root = debug.getinfo(1, "S").source:sub(2):match("^(.*)/lua/carl/[^/]*$")

-- Missing files are skipped, so a rule can be removed without a code change.
local RULE_FILES = { "carl.md", "tools.md", "writing.md" }

local function read(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

local function strip_frontmatter(text)
  if text:sub(1, 4) == "---\n" then
    -- Plain find: in a Lua pattern, `-` is a quantifier, not a literal.
    local _, stop = text:find("\n---\n", 4, true)
    if stop then
      text = text:sub(stop + 1)
    end
  end
  return (text:gsub("^%s+", ""))
end

local function load_body(path)
  local text = read(path)
  return text and strip_frontmatter(text) or ""
end

-- The agent's identity: carl's rules and the skill it performs.
-- `root` is the plugin directory that holds `rules/` and `skills/`.
function M.build_persona(root, skill)
  local rules = {}
  for _, name in ipairs(RULE_FILES) do
    local text = load_body(root .. "/rules/" .. name)
    if text ~= "" then
      table.insert(rules, text)
    end
  end

  local body = load_body(root .. "/skills/" .. skill .. ".md")
  if body == "" then
    body = ("Follow the %s skill."):format(skill)
  end
  if #rules == 0 then
    return body
  end
  return ("# Rules\n\n%s\n\n---\n\n%s"):format(table.concat(rules, "\n\n---\n\n"), body)
end

-- The workspace line, `AGENTS.md` if present, and the read-only notice.
-- `workspace` is the user's project. Every skill is read-only, so the notice
-- is unconditional.
function M.build_workspace(workspace, skill)
  local out = ("# Workspace\n\nThe workspace root is `%s`."):format(workspace)

  local agents = vim.trim(read(workspace .. "/AGENTS.md") or "")
  if agents ~= "" then
    out = out .. "\n\n---\n\n" .. agents
  end

  -- Said out loud because a model that hits a denied write and does not know
  -- the denial is the point reports a blocker and asks for write access.
  return out
    .. "\n\n---\n\n# Sandbox\n\n"
    .. (
      "This session is read-only. Do not ask for write access, and do not tell the human to apply something by hand. "
      .. "Carl saves your response to `.agent/notes/%s.md`, which is how the work leaves this session.\n"
    ):format(skill)
end

return M

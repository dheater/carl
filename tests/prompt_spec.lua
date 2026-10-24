local prompt = require("carl.prompt")

local function tree(files)
  local dir = vim.fn.tempname()
  for name, text in pairs(files) do
    local path = dir .. "/" .. name
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local f = assert(io.open(path, "w"))
    f:write(text)
    f:close()
  end
  vim.fn.mkdir(dir, "p")
  return dir
end

local function eq(want, got)
  assert(want == got, ("want %q, got %q"):format(want, got))
end

return {
  persona_joins_rules_and_skill = function()
    local root = tree({
      ["rules/carl.md"] = "---\nname: x\n---\nA",
      ["rules/tools.md"] = "B",
      ["skills/ask.md"] = "---\nname: ask\n---\n\nSKILL",
    })
    eq("# Rules\n\nA\n\n---\n\nB\n\n---\n\nSKILL", prompt.build_persona(root, "ask"))
  end,

  persona_falls_back_without_skill_file = function()
    local root = tree({ ["rules/carl.md"] = "A" })
    eq("# Rules\n\nA\n\n---\n\nFollow the nope skill.", prompt.build_persona(root, "nope"))
  end,

  persona_without_rules_is_the_skill = function()
    eq("Follow the ask skill.", prompt.build_persona(tree({}), "ask"))
  end,

  shipped_rules_and_skills_load = function()
    local text = prompt.build_persona(prompt.plugin_root, "ask")
    assert(text:find("^# Rules"), "missing rules header")
    assert(text:find("# Ask", 1, true), "missing ask skill")
  end,

  workspace_has_agents_md_then_sandbox = function()
    local ws = tree({ ["AGENTS.md"] = "\n  be kind\n\n" })
    local out = prompt.build_workspace(ws, "plan")
    assert(
      out:find(
        "^# Workspace\n\nThe workspace root is `" .. vim.pesc(ws) .. "`%.\n\n%-%-%-\n\nbe kind\n\n%-%-%-\n\n# Sandbox"
      )
    )
    assert(out:find(".agent/notes/plan.md", 1, true))
    assert(not out:lower():find("bash"), "sandbox text must not mention bash")
  end,

  workspace_without_agents_md = function()
    local out = prompt.build_workspace(tree({}), "ask")
    assert(out:find("%.\n\n%-%-%-\n\n# Sandbox"))
  end,
}

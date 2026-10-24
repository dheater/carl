local claude = require("carl.claude")
local models = require("carl.models")

local function value_after(argv, flag)
  local i = vim.fn.index(argv, flag)
  assert(i >= 0, flag .. " missing from argv: " .. table.concat(argv, " "))
  return argv[i + 2]
end

local function eq(actual, expected)
  assert(actual == expected, ("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local function build(effort)
  return claude.build_argv({ persona = "P", model_id = "us.anthropic.claude-haiku-5-5", effort = effort })
end

return {
  argv_runs_a_restricted_read_only_stream_session = function()
    local argv = build("default")
    eq(argv[1], "claude")
    eq(argv[2], "-p")
    assert(vim.list_contains(argv, "--restricted"), "--restricted missing")
    eq(value_after(argv, "--tools"), "Read,Glob,Grep")
    eq(value_after(argv, "--allowed-tools"), "Read,Glob,Grep")
    eq(value_after(argv, "--permission-mode"), "dontAsk")
    eq(value_after(argv, "--input-format"), "stream-json")
    eq(value_after(argv, "--output-format"), "stream-json")
    assert(vim.list_contains(argv, "--no-session-persistence"), "--no-session-persistence missing")
  end,

  argv_carries_persona_model_and_budget = function()
    local argv = build("default")
    eq(value_after(argv, "--system-prompt"), "P")
    eq(value_after(argv, "--model"), "us.anthropic.claude-haiku-5-5")
  end,

  default_effort_sends_no_effort_flag = function()
    assert(not vim.list_contains(build("default"), "--effort"), "--effort present for default effort")
  end,

  named_effort_sends_effort_flag = function()
    eq(value_after(build("high"), "--effort"), "high")
  end,

  env_selects_bedrock_and_haiku_profile = function()
    local env = claude.build_env()
    eq(env.CLAUDE_CODE_USE_BEDROCK, "1")
    eq(env.AWS_REGION, "us-east-1")
    eq(env.ANTHROPIC_DEFAULT_HAIKU_MODEL, models.BEDROCK_MODEL_IDS["haiku5.5"])
    eq(env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC, "1")
  end,
}

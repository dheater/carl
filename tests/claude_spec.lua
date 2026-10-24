local claude = require("carl.claude")
local models = require("carl.models")

local function value_after(argv, flag)
  local i = vim.fn.index(argv, flag)
  assert(i >= 0, flag .. " missing from argv: " .. table.concat(argv, " "))
  return argv[i + 2]
end

local function build(effort)
  return claude.build_argv({ persona = "P", model_id = "us.anthropic.claude-haiku-5-5", effort = effort })
end

return {
  argv_runs_a_restricted_read_only_stream_session = function()
    local argv = build("default")
    assert(argv[1] == "claude" and argv[2] == "-p")
    assert(vim.list_contains(argv, "--restricted"), "--restricted missing")
    assert(value_after(argv, "--tools") == "Read,Glob,Grep")
    assert(value_after(argv, "--allowed-tools") == "Read,Glob,Grep")
    assert(value_after(argv, "--permission-mode") == "dontAsk")
    assert(value_after(argv, "--input-format") == "stream-json")
    assert(value_after(argv, "--output-format") == "stream-json")
    assert(vim.list_contains(argv, "--no-session-persistence"))
  end,

  argv_carries_persona_model_and_budget = function()
    local argv = build("default")
    assert(value_after(argv, "--system-prompt") == "P")
    assert(value_after(argv, "--model") == "us.anthropic.claude-haiku-5-5")
  end,

  default_effort_sends_no_effort_flag = function()
    assert(not vim.list_contains(build("default"), "--effort"))
  end,

  named_effort_sends_effort_flag = function()
    assert(value_after(build("high"), "--effort") == "high")
  end,

  env_selects_bedrock_and_haiku_profile = function()
    local env = claude.build_env()
    assert(env.CLAUDE_CODE_USE_BEDROCK == "1")
    assert(env.AWS_REGION == "us-east-1")
    assert(env.ANTHROPIC_DEFAULT_HAIKU_MODEL == models.BEDROCK_MODEL_IDS["haiku5.5"])
    assert(env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC == "1")
  end,
}

local models = require("carl.models")

local M = {}

function M.build_env()
  return {
    CLAUDE_CODE_USE_BEDROCK = "1",
    AWS_REGION = "us-east-1",
    ANTHROPIC_DEFAULT_HAIKU_MODEL = models.BEDROCK_MODEL_IDS["haiku5.5"],
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1",
  }
end

local READ_TOOLS = { "Read", "Glob", "Grep" }

function M.build_argv(opts)
  local tools = table.concat(READ_TOOLS, ",")
  local argv = {
    "claude",
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
    "--restricted", -- Drops the tools that run commands or code.
    "--tools",
    tools,
    "--allowed-tools",
    tools,
    "--permission-mode",
    "dontAsk", -- Noone can answer a question mid-run with carl.
    "--setting-sources",
    "project", -- Read only the project files. Not ~/.claude, etc...
    "--no-session-persistence", -- Do not save to disk. No resume.
    "--settings",
    '{"includeGitInstructions":false}', -- Git is blocked
    "--system-prompt",
    opts.persona, -- carl's persona
    "--model",
    opts.model_id,
  }

  if opts.effort ~= "default" then
    vim.list_extend(argv, { "--effort", opts.effort })
  end

  return argv
end

return M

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

function M.build_argv(opts)
  local READ_TOOLS = "Read,Glob,Grep"
  local argv = {
    "claude",
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
    "--restricted", -- Drops the tools that run commands or code.
    "--strict-mcp-config",
    "--tools",
    READ_TOOLS,
    "--allowed-tools",
    READ_TOOLS,
    "--permission-mode",
    "dontAsk", -- Noone can answer a question mid-run with carl.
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

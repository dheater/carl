-- Runs one request per `claude` session. Every I/O dependency comes in through
-- `deps`, so a spec can fake the process and the config.
local cost = require("carl.cost")
local events = require("carl.events")
local models = require("carl.models")
local options = require("carl.options")
local prompt = require("carl.prompt")
local Session = require("carl.session")

local M = {}

local Core = {}
Core.__index = Core

---@param deps { root: string, defaults: fun(skill: string): { model: string, effort: string }, spawn?: function, plugin_root?: string }
---  `root` is the user's workspace. `spawn` defaults to `vim.fn.jobstart`.
function M.new(deps)
  assert(deps.root, "core.new needs deps.root, the workspace directory")
  assert(deps.defaults, "core.new needs deps.defaults(skill) returning { model, effort }")
  return setmetatable({ deps = deps }, Core)
end

-- "Completed in 1.2s · 3 turns · 100 in / 20 out tokens · $0.0012"
local function format_status(usage, duration_ms)
  local parts = { ("%.1fs"):format(duration_ms / 1000) }
  if usage.turns then
    table.insert(parts, ("%d turn%s"):format(usage.turns, usage.turns == 1 and "" or "s"))
  end
  if usage.inputTokens and usage.outputTokens then
    table.insert(parts, ("%d in / %d out tokens"):format(usage.inputTokens, usage.outputTokens))
  end
  if usage.cacheReadTokens or usage.cacheWriteTokens then
    table.insert(
      parts,
      ("%d cache read / %d cache write tokens"):format(usage.cacheReadTokens or 0, usage.cacheWriteTokens or 0)
    )
  end
  local dollars = cost.compute_cost(usage)
  if dollars then
    table.insert(parts, ("$%.4f"):format(dollars))
  end
  return "Completed in " .. table.concat(parts, " · ")
end

-- The `prompt` event on success, then the `skill` event either way.
local function write_events(ctx, skill, model, persona, text, reply, err, duration_ms)
  local usage = reply and reply.usage
  if not err then
    events.emit(
      ctx,
      "prompt",
      ("%s/%s"):format(skill, model),
      duration_ms,
      events.obj({
        { "prompt_chars", #persona + #text },
        { "persona_chars", #persona },
        { "instruction_chars", #text },
        { "response_chars", #reply.text },
        { "usage", usage },
      })
    )
  end
  events.emit(
    ctx,
    "skill",
    skill,
    duration_ms,
    events.obj({
      { "status", err and "error" or "success" },
      { "error_type", err and "exception" or vim.NIL },
      { "error_message", err and vim.trim(err):sub(1, 500) or nil },
      { "retry_count", 0 },
      { "usage", err and usage or nil },
    })
  )
end

-- Opens a session, sends `params.text`, closes the session, writes the events.
-- `on_progress` is accepted for the `rpc` call shape. `session` does not report
-- progress yet, so nothing calls it.
---@param params { text: string, useTest?: boolean }
---@param on_progress fun(line: string)
---@param cb fun(err?: string, result?: { text: string, status: string, model: string, effort: string })
function Core:ask(params, on_progress, cb)
  local _ = on_progress
  local skill = "ask"
  local text = vim.trim(params.text or "")
  if text == "" then
    return cb("ask needs a question, got an empty text. Type a question and send again.")
  end
  if params.useTest then
    return cb("ask with useTest is not supported yet: core has no test runner. Send without useTest.")
  end

  local setting = self.deps.defaults(skill)
  local model, effort = setting.model, setting.effort
  if not models.is_model_alias(model) then
    return cb(
      ("Model %q is not a known Bedrock model. Use one of: %s."):format(
        model,
        table.concat(vim.tbl_keys(models.BEDROCK_MODEL_IDS), ", ")
      )
    )
  end
  if not models.is_effort_level(effort) then
    return cb(
      ("Effort %q is not valid. Use one of: %s."):format(effort, table.concat(models.EFFORT_LEVELS, ", "))
    )
  end

  local root = self.deps.root
  local persona = prompt.build_persona(self.deps.plugin_root or prompt.plugin_root, skill)
    .. "\n\n---\n\n"
    .. prompt.build_workspace(root, skill)
  local ctx = events.context(root, events.new_id(), skill, model, effort)
  local started = vim.uv.now()

  local ok, session = pcall(Session.new, {
    argv = options.build_argv({ persona = persona, model_id = models.BEDROCK_MODEL_IDS[model], effort = effort }),
    env = options.build_env(),
    cwd = root,
    model = model,
    effort = effort,
    spawn = self.deps.spawn,
  })
  if not ok then
    return cb(("Cannot start claude for %s: %s"):format(skill, session))
  end

  session:send(text, {
    on_done = function(err, reply)
      session:close()
      local duration_ms = vim.uv.now() - started
      local wrote, werr = pcall(write_events, ctx, skill, model, persona, text, reply, err, duration_ms)
      if err then
        return cb(err)
      end
      if not wrote then
        return cb(("The %s reply arrived but events.jsonl was not written: %s"):format(skill, werr))
      end
      cb(nil, {
        text = reply.text,
        status = format_status(reply.usage, duration_ms),
        model = model,
        effort = effort,
      })
    end,
  })
end

return M

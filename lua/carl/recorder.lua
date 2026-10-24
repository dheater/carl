local USAGE_SOURCE = "claude-bedrock"
local PROGRESS_LIMIT = 120
local SUMMARY_LIMIT = 200

local function nonzero(n)
  if n ~= nil and n ~= 0 then
    return n
  end
end

local function prompt_tokens(turn)
  return (turn.inputTokens or 0) + (turn.cacheReadTokens or 0) + (turn.cacheWriteTokens or 0)
end

-- Collapses whitespace and truncates, so any text fits one terminal line.
local function one_line(text, limit)
  local collapsed = vim.trim((text:gsub("%s+", " ")))
  if vim.fn.strchars(collapsed) > limit then
    return vim.fn.strcharpart(collapsed, 0, limit) .. "…"
  end
  return collapsed
end

local function summarize(args, limit)
  if args == nil then
    return ""
  end
  return one_line(type(args) == "string" and args or vim.json.encode(args), limit)
end

local function blocks(msg)
  local content = msg.message and msg.message.content
  return type(content) == "table" and content or {}
end

local function content_bytes(content)
  if content == nil then
    return 0
  end
  return #(type(content) == "string" and content or vim.json.encode(content))
end

-- Text of a failed tool result, one line, capped. Nil when there is none.
local function error_text(content)
  local text = ""
  if type(content) == "string" then
    text = content
  elseif type(content) == "table" then
    local parts = {}
    for _, block in ipairs(content) do
      parts[#parts + 1] = type(block) == "table" and type(block.text) == "string" and block.text or ""
    end
    text = table.concat(parts, " ")
  end
  if vim.trim(text) ~= "" then
    return one_line(text, SUMMARY_LIMIT)
  end
end

-- Names why a run ended without an answer.
local function describe_failure(result)
  local reason = result.terminal_reason or result.subtype or "unknown"
  local detail = ""
  if type(result.errors) == "table" and #result.errors > 0 then
    detail = table.concat(result.errors, "; ")
  elseif result.is_error and type(result.result) == "string" then
    detail = result.result
  end
  if detail == "" then
    return ("The agent turn ended as %s"):format(reason)
  end
  return ("The agent turn ended as %s: %s"):format(reason, one_line(detail, 500))
end

local Recorder = {}
Recorder.__index = Recorder

function Recorder.new(opts)
  return setmetatable({
    model_id = opts.model_id,
    baseline = opts.baseline or {},
    on_progress = opts.on_progress or function() end,
    on_tool_call = opts.on_tool_call or function() end,
    now = opts.now or vim.uv.now,
    pending = {},
    requests = {},
    request_ids = {},
    compactions = 0,
    result = nil,
  }, Recorder)
end

function Recorder:start()
  self.on_progress("thinking…")
end

function Recorder:record(msg)
  if msg.type == "assistant" then
    self:_record_assistant(msg)
  elseif msg.type == "user" then
    self:_record_tool_results(msg)
  elseif msg.type == "result" then
    self.result = msg
  elseif msg.type == "system" then
    if msg.subtype == "api_retry" then
      self.on_progress(("model request failed, retrying (%s/%s)…"):format(msg.attempt or "?", msg.max_retries or "?"))
    elseif msg.subtype == "compact_boundary" then
      self.compactions = self.compactions + 1
      self.on_progress("compacted context")
    end
  end
end

function Recorder:_record_assistant(msg)
  local id = msg.message and msg.message.id
  local u = msg.message and msg.message.usage
  -- The CLI emits one message per content block, all sharing the request's id.
  -- Input and cache counts are final on the first. Output is not, so the run's
  -- totals come from the result's modelUsage when there is one.
  if type(id) == "string" and type(u) == "table" then
    if not self.requests[id] then
      self.request_ids[#self.request_ids + 1] = id
    end
    self.requests[id] = {
      inputTokens = nonzero(u.input_tokens),
      outputTokens = nonzero(u.output_tokens),
      cacheReadTokens = nonzero(u.cache_read_input_tokens),
      cacheWriteTokens = nonzero(u.cache_creation_input_tokens),
    }
  end

  for _, block in ipairs(blocks(msg)) do
    if block.type == "text" and type(block.text) == "string" and vim.trim(block.text) ~= "" then
      self.on_progress(one_line(block.text, PROGRESS_LIMIT))
    elseif block.type == "tool_use" and type(block.id) == "string" then
      -- The log and `carl stats` key on lowercase tool names.
      local tool = (block.name or "unknown"):lower()
      self.pending[block.id] =
        { tool = tool, input_summary = summarize(block.input, SUMMARY_LIMIT), started_at = self.now() }
      self.on_progress(("%s %s"):format(tool, summarize(block.input, PROGRESS_LIMIT)))
    end
  end
end

function Recorder:_record_tool_results(msg)
  local settled = false
  for _, block in ipairs(blocks(msg)) do
    if block.type == "tool_result" and type(block.tool_use_id) == "string" then
      local call = self.pending[block.tool_use_id]
      if call then
        self.pending[block.tool_use_id] = nil
      end
      settled = true
      local failed = block.is_error == true
      local tool = call and call.tool or "unknown"
      if failed then
        self.on_progress(tool .. " failed")
      end
      self.on_tool_call({
        tool = tool,
        inputSummary = call and call.input_summary or "",
        outputBytes = content_bytes(block.content),
        durationMs = call and (self.now() - call.started_at) or nil,
        error = failed,
        errorMessage = failed and error_text(block.content) or nil,
      })
    end
  end
  -- The next model request starts once every call it waits on settles.
  if settled and next(self.pending) == nil then
    self.on_progress("thinking…")
  end
end

function Recorder:usage(latency_ms)
  local turns = {}
  for _, id in ipairs(self.request_ids) do
    turns[#turns + 1] = self.requests[id]
  end

  local sums = { inputTokens = 0, outputTokens = 0, cacheReadTokens = 0, cacheWriteTokens = 0 }
  local model_usage = self.result and self.result.modelUsage
  if model_usage then
    -- modelUsage is cumulative across the session, so subtract the baseline.
    local keys = {
      { "inputTokens", "inputTokens" },
      { "outputTokens", "outputTokens" },
      { "cacheReadTokens", "cacheReadInputTokens" },
      { "cacheWriteTokens", "cacheCreationInputTokens" },
    }
    for model, m in pairs(model_usage) do
      local b = self.baseline[model] or {}
      for _, k in ipairs(keys) do
        local sum_key, model_key = k[1], k[2]
        sums[sum_key] = sums[sum_key] + (m[model_key] or 0) - (b[model_key] or 0)
      end
    end
  else
    -- Without a result, output counts may be low.
    for _, t in ipairs(turns) do
      for key in pairs(sums) do
        sums[key] = sums[key] + (t[key] or 0)
      end
    end
  end

  local usage = {
    source = USAGE_SOURCE,
    modelId = self.model_id,
    turns = #turns,
    inputTokens = nonzero(sums.inputTokens),
    outputTokens = nonzero(sums.outputTokens),
    cacheReadTokens = nonzero(sums.cacheReadTokens),
    cacheWriteTokens = nonzero(sums.cacheWriteTokens),
    compactions = self.compactions,
    latencyMs = latency_ms,
  }

  if #turns > 0 then
    usage.firstTurn = turns[1]
    usage.turnPromptTokens = vim.tbl_map(prompt_tokens, turns)
  end

  return usage
end

function Recorder:outcome()
  local result = self.result
  if not result then
    return nil, "The agent ended without a result."
  end
  if result.subtype == "success" and not result.is_error then
    return result.result or ""
  end
  return nil, describe_failure(result)
end

function Recorder:result_model_usage()
  return self.result and self.result.modelUsage or self.baseline
end

return Recorder

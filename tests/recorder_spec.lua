local Recorder = require("carl.recorder")
local models = require("carl.models")

local SONNET = models.BEDROCK_MODEL_IDS["sonnet5.5"]
local OPUS = models.BEDROCK_MODEL_IDS["opus5.5"]

local function success(text, model_usage)
  return { type = "result", subtype = "success", is_error = false, result = text, modelUsage = model_usage }
end

local function eq(actual, expected)
  assert(actual == expected, ("expected: %s\nactual:    %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local M = {}

M["subtracts its baseline per model"] = function()
  local totals = {
    [SONNET] = { inputTokens = 130, outputTokens = 14 },
    [OPUS] = { inputTokens = 50, outputTokens = 5 },
  }

  local rec = Recorder.new({
    model_id = OPUS,
    baseline = {
      [SONNET] = { inputTokens = 100, outputTokens = 10 },
      [OPUS] = { inputTokens = 20, outputTokens = 2 },
    },
  })

  rec:record(success("ok", totals))
  local usage = rec:usage()
  eq(usage.inputTokens, 60)
  eq(usage.outputTokens, 7)
  eq(rec:result_model_usage(), totals)
end

M["records cache tokens, per-turn prompt sizes, and compactions"] = function()
  local rec = Recorder.new({ model_id = SONNET })
  rec:record({ type = "assistant", message = { id = "a", usage = { input_tokens = 5, cache_read_input_tokens = 100 } } })
  rec:record({ type = "assistant", message = { id = "a", usage = { input_tokens = 5, cache_read_input_tokens = 100 } } })
  rec:record({ type = "system", subtype = "compact_boundary" })
  rec:record(
    success("ok", { [SONNET] = { inputTokens = 5, cacheReadInputTokens = 100, cacheCreationInputTokens = 7 } })
  )
  local usage = rec:usage(12)
  eq(usage.turns, 1)
  eq(usage.cacheReadTokens, 100)
  eq(usage.cacheWriteTokens, 7)
  eq(usage.compactions, 1)
  eq(usage.turnPromptTokens[1], 105)
end

M["falls back to per-request counts without a result"] = function()
  local rec = Recorder.new({ model_id = SONNET })
  rec:record({ type = "assistant", message = { id = "a", usage = { input_tokens = 3, output_tokens = 2 } } })
  eq(rec:usage().inputTokens, 3)
  eq(rec:usage().outputTokens, 2)
  local text, failure = rec:outcome()
  eq(text, nil)
  eq(failure, "The agent ended without a result.")
end

M["settles tool calls and reports progress"] = function()
  local lines, calls, tick = {}, {}, 0
  local rec = Recorder.new({
    model_id = SONNET,
    on_progress = function(line)
      lines[#lines + 1] = line
    end,
    on_tool_call = function(e)
      calls[#calls + 1] = e
    end,
    now = function()
      tick = tick + 10
      return tick
    end,
  })
  rec:start()
  rec:record({
    type = "assistant",
    message = { id = "a", content = {
      { type = "tool_use", id = "t1", name = "Read", input = "x.lua" },
    } },
  })
  rec:record({
    type = "user",
    message = {
      content = {
        { type = "tool_result", tool_use_id = "t1", is_error = true, content = "no such file" },
      },
    },
  })
  eq(calls[1].tool, "read")
  eq(calls[1].error, true)
  eq(calls[1].errorMessage, "no such file")
  eq(calls[1].outputBytes, 12)
  eq(calls[1].durationMs, 10)
  eq(table.concat(lines, "|"), "thinking…|read x.lua|read failed|thinking…")
end

M["names the failure when the result is an error"] = function()
  local rec = Recorder.new({ model_id = SONNET })
  rec:record({ type = "result", subtype = "error_during_execution", is_error = true, errors = { "boom" } })
  local _, failure = rec:outcome()
  eq(failure, "The agent turn ended as error_during_execution: boom")
end

return M

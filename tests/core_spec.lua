local core = require("carl.core")
local models = require("carl.models")

local function eq(actual, expected)
  assert(actual == expected, ("expected: %s\nactual:    %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

-- Fake `spawn`: records argv and writes, and lets the test push stdout lines.
local function fake()
  local f = { writes = {}, stops = 0, spawns = 0 }
  function f.spawn(argv, opts)
    f.spawns = f.spawns + 1
    f.argv, f.opts = argv, opts
    return {
      send = function(data)
        table.insert(f.writes, data)
      end,
      stop = function()
        f.stops = f.stops + 1
      end,
    }
  end

  function f.reply(msg)
    f.opts.on_stdout(1, vim.split(vim.json.encode(msg) .. "\n", "\n", { plain = true }), "stdout")
  end

  return f
end

-- Points the event log at a temp dir and returns a reader for its lines.
local function setup(f, defaults)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.env.CARL_CONFIG_DIR = dir
  local c = core.new({
    root = dir,
    spawn = f.spawn,
    defaults = function()
      return defaults or { model = "sonnet5.5", effort = "default" }
    end,
  })
  local function events()
    local path = dir .. "/events.jsonl"
    if vim.fn.filereadable(path) == 0 then
      return {}
    end
    return vim.tbl_map(vim.json.decode, vim.fn.readfile(path))
  end
  return c, events
end

local function ask(c, params)
  local out = { calls = 0 }
  c:ask(params, function() end, function(err, res)
    out.calls, out.err, out.res = out.calls + 1, err, res
  end)
  return out
end

local ID = models.BEDROCK_MODEL_IDS["sonnet5.5"]

local function success(text)
  return {
    type = "result",
    subtype = "success",
    is_error = false,
    result = text,
    modelUsage = { [ID] = { inputTokens = 100, outputTokens = 10 } },
  }
end

local M = {}

M["opens one session, sends the question, closes it"] = function()
  local f = fake()
  local c = setup(f)
  local out = ask(c, { text = "  what is this?  " })
  eq(f.spawns, 1)
  eq(vim.json.decode(f.writes[1]).message.content, "what is this?")
  eq(f.stops, 0)
  f.reply(success("an answer"))
  eq(out.calls, 1)
  eq(out.err, nil)
  eq(out.res.text, "an answer")
  eq(out.res.model, "sonnet5.5")
  eq(out.res.effort, "default")
  assert(out.res.status:find("100 in / 10 out tokens", 1, true), out.res.status)
  eq(f.stops, 1)
  assert(vim.list_contains(f.argv, ID), "argv should name the Bedrock model id")
end

M["writes a prompt event then a skill event under one run_id"] = function()
  local f = fake()
  local c, events = setup(f)
  ask(c, { text = "q" })
  f.reply(success("answer"))
  local e = events()
  eq(#e, 2)
  eq(e[1].event, "prompt")
  eq(e[1].subject, "ask/sonnet5.5")
  eq(e[1].meta.instruction_chars, 1)
  eq(e[1].meta.response_chars, 6)
  eq(e[2].event, "skill")
  eq(e[2].subject, "ask")
  eq(e[2].meta.status, "success")
  eq(e[1].run_id, e[2].run_id)
  eq(e[1].invocation_id, e[2].invocation_id)
end

M["a failed result calls back with the error, closes, and logs only a skill event"] = function()
  local f = fake()
  local c, events = setup(f)
  local out = ask(c, { text = "q" })
  f.reply({ type = "result", subtype = "error_during_execution", is_error = true, errors = { "boom" } })
  eq(out.calls, 1)
  eq(out.err, "claude failed: boom")
  eq(f.stops, 1)
  local e = events()
  eq(#e, 1)
  eq(e[1].event, "skill")
  eq(e[1].meta.status, "error")
  eq(e[1].meta.error_type, "exception")
  assert(e[1].meta.error_message:find("boom", 1, true), e[1].meta.error_message)
end

M["rejects an unknown model before it spawns"] = function()
  local f = fake()
  local c = setup(f, { model = "gpt9", effort = "default" })
  local out = ask(c, { text = "q" })
  eq(f.spawns, 0)
  assert(out.err:find("gpt9", 1, true), out.err)
  assert(out.err:find("sonnet5.5", 1, true), out.err)
end

M["rejects an unknown effort before it spawns"] = function()
  local f = fake()
  local c = setup(f, { model = "sonnet5.5", effort = "turbo" })
  local out = ask(c, { text = "q" })
  eq(f.spawns, 0)
  assert(out.err:find("turbo", 1, true), out.err)
end

M["rejects empty text and useTest before it spawns"] = function()
  local f = fake()
  local c = setup(f)
  assert(ask(c, { text = "  " }).err:find("empty", 1, true))
  assert(ask(c, { text = "q", useTest = true }).err:find("useTest", 1, true))
  eq(f.spawns, 0)
end

M["reports a spawn failure"] = function()
  local f = fake()
  f.spawn = function()
    error("claude is not executable")
  end
  local c = setup(f)
  local out = ask(c, { text = "q" })
  eq(out.calls, 1)
  assert(out.err:find("not executable", 1, true), out.err)
end

return M

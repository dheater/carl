local Session = require("carl.session")
local models = require("carl.models")

local function fake()
  local f = { writes = {}, stops = 0 }
  function f.spawn(argv, opts)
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

  function f.stdout(chunk)
    f.opts.on_stdout(1, vim.split(chunk, "\n", { plain = true }), "stdout")
  end

  function f.stderr(chunk)
    f.opts.on_stderr(1, vim.split(chunk, "\n", { plain = true }), "stderr")
  end

  function f.reply(msg)
    f.stdout(vim.json.encode(msg) .. "\n")
  end

  function f.exit(code)
    f.opts.on_exit(1, code, "exit")
  end

  function f.written(i)
    return vim.json.decode(f.writes[i])
  end

  return f
end

local function new_session(f)
  return Session.new({
    argv = { "claude" },
    env = {},
    cwd = "/work",
    model = "sonnet5.5",
    effort = "default",
    spawn = f.spawn,
  })
end

local function sends(s, text)
  local done = { calls = 0 }
  s:send(text, {
    on_done = function(err, reply)
      done.calls, done.err, done.reply = done.calls + 1, err, reply
    end,
  })

  return done
end

local function success(text, model_usage)
  return { type = "result", subtype = "success", is_error = false, result = text, modelUsage = model_usage }
end

local function failure(model_usage)
  return {
    type = "result",
    subtype = "error_during_execution",
    is_error = true,
    errors = { "boom" },
    modelUsage = model_usage,
  }
end

local function eq(actual, expected)
  assert(actual == expected, ("expected: %s\nactual:    %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local M = {}

M["writes the prompt as a user message"] = function()
  local f = fake()
  local s = new_session(f)
  sends(s, "hi")
  eq(#f.writes, 1)
  eq(f.writes[1]:sub(-1), "\n")
  local msg = f.written(1)
  eq(msg.type, "user")
  eq(msg.message.role, "user")
  eq(msg.message.content, "hi")
end

M["reassembles a result split across chunks"] = function()
  local f = fake()
  local s = new_session(f)
  local done = sends(s, "hi")
  local line = vim.json.encode(success("hello", {})) .. "\n"
  f.stdout(line:sub(1, 10))
  eq(done.calls, 0)
  f.stdout(line:sub(11))
  eq(done.calls, 1)
  eq(done.reply.text, "hello")
end

M["ignores lines that are not JSON"] = function()
  local f = fake()
  local s = new_session(f)
  local done = sends(s, "hi")
  f.stdout("not json\n")
  eq(done.calls, 0)
  f.reply(success("ok", {}))
  eq(done.calls, 1)
end

M["reports an error result"] = function()
  local f = fake()
  local s = new_session(f)
  local done = sends(s, "hi")
  f.reply(failure({}))
  eq(done.calls, 1)
  eq(done.err, "claude failed: boom")
  assert(done.reply.usage, "failed turn reply should still carry usage")
end

M["rejects a second send while one is in flight"] = function()
  local f = fake()
  local s = new_session(f)
  sends(s, "one")
  local ok, err = pcall(s.send, s, "two", { on_done = function() end })
  assert(not ok, "second send while in flight should error")
  assert(tostring(err):find("in flight", 1, true), err)
end

M["allows a new send after the result"] = function()
  local f = fake()
  local s = new_session(f)
  sends(s, "one")
  f.reply(success("a", {}))
  local done = sends(s, "two")
  f.reply(success("b", {}))
  eq(done.reply.text, "b")
end

M["reports usage per turn using the previous totals as baseline"] = function()
  local f = fake()
  local s = new_session(f)
  local id = models.BEDROCK_MODEL_IDS["sonnet5.5"]
  sends(s, "one")
  f.reply(success("a", { [id] = { inputTokens = 100, outputTokens = 10 } }))
  local done = sends(s, "two")
  f.reply(success("b", { [id] = { inputTokens = 130, outputTokens = 14 } }))
  eq(done.reply.usage.inputTokens, 30)
  eq(done.reply.usage.outputTokens, 4)
end

M["fails the turn when the process exits, with stderr"] = function()
  local f = fake()
  local s = new_session(f)
  local done = sends(s, "hi")
  f.stderr("bad creds\n")
  f.exit(3)
  eq(done.calls, 1)
  assert(done.err:find("exited with code 3", 1, true), done.err)
  assert(done.err:find("bad creds", 1, true), done.err)
  eq(s.closed, true)
end

M["send after close errors"] = function()
  local f = fake()
  local s = new_session(f)
  s:close()
  local ok, err = pcall(s.send, s, "hi", { on_done = function() end })
  assert(not ok, "send on a closed session should error")
  assert(tostring(err):find("closed", 1, true), err)
end

M["close stops the job once"] = function()
  local f = fake()
  local s = new_session(f)
  s:close()
  s:close()
  eq(f.stops, 1)
end

return M

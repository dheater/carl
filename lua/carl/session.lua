local Session = {}
Session.__index = Session

local Recorder = require("carl.recorder")
local models = require("carl.models")

local STDERR_LINES = 20

local function line_reader(on_line)
  local partial = ""
  return function(_, data)
    data[1] = partial .. data[1]
    partial = table.remove(data)
    for _, line in ipairs(data) do
      if line ~= "" then
        on_line(line)
      end
    end
  end
end

function Session.new(opts)
  local self = setmetatable({
    model = opts.model,
    model_id = models.BEDROCK_MODEL_IDS[opts.model],
    effort = opts.effort,
    baseline = {},
    stderr = {},
    turn = nil,
    closed = false,
  }, Session)

  local spawn = opts.spawn or Session.jobstart
  self.job = spawn(opts.argv, {
    env = opts.env,
    cwd = opts.cwd,
    on_stdout = line_reader(function(line)
      self:_on_line(line)
    end),
    on_stderr = line_reader(function(line)
      table.insert(self.stderr, line)
      if #self.stderr > STDERR_LINES then
        table.remove(self.stderr, 1)
      end
    end),
    on_exit = function(_, code)
      self:_on_exit(code)
    end,
  })

  return self
end

function Session:send(text, cb)
  if self.closed then
    error("session is closed")
  end
  if self.turn then
    error("session already has a request in flight")
  end

  self.turn = {
    cb = cb.on_done,
    started = vim.uv.now(),
    recorder = Recorder.new({ model_id = self.model_id, baseline = self.baseline }),
  }
  self.job.send(vim.json.encode({ type = "user", message = { role = "user", content = text } }) .. "\n")
end

function Session:close()
  if self.closed then
    return
  end
  self.closed = true
  self.job.stop()
end

function Session:_finish(err, reply)
  local turn = self.turn
  self.turn = nil
  if turn then
    turn.cb(err, reply)
  end
end

function Session:_on_line(line)
  local turn = self.turn
  local ok, msg = pcall(vim.json.decode, line)
  if not turn or not ok or type(msg) ~= "table" then
    return
  end

  turn.recorder:record(msg)
  if msg.type ~= "result" then
    return
  end

  local usage = turn.recorder:usage(vim.uv.now() - turn.started)
  self.baseline = turn.recorder:result_model_usage()
  if msg.is_error then
    local detail = msg.errors and table.concat(msg.errors, "; ") or msg.result or msg.subtype
    self:_finish(("claude failed: %s"):format(detail), { usage = usage })
  else
    self:_finish(nil, { text = msg.result, usage = usage })
  end
end

function Session:_on_exit(code)
  self.closed = true
  self:_finish(("claude exited with code %d before it replied.\n%s"):format(code, table.concat(self.stderr, "\n")), nil)
end
function Session.jobstart(argv, opts)
  local id = vim.fn.jobstart(argv, opts)
  if id <= 0 then
    error(
      ("%s did not start: jobstart returned %d. 0 means bad arguments, -1 means %s is not executable. Check that it is on PATH."):format(
        argv[1],
        id,
        argv[1]
      )
    )
  end

  return {
    send = function(data)
      vim.fn.chansend(id, data)
    end,
    stop = function()
      vim.fn.jobstop(id)
    end,
  }
end

return Session

-- Talks to `carl serve`: one JSON object per line each way. Takes `spawn` as an
-- argument (vim.fn.jobstart in nvim, a fake in tests).
local M = {}

local Client = {}
Client.__index = Client

---@param opts { argv: string[], cwd?: string, spawn: function, write?: function, stop?: function, on_exit?: function }
function M.new(opts)
  local self = setmetatable({ next_id = 0, pending = {}, partial = "" }, Client)
  self.write = opts.write or vim.fn.chansend
  self.halt = opts.stop or vim.fn.jobstop
  self.job = opts.spawn(opts.argv, {
    cwd = opts.cwd,
    on_stdout = function(_, chunks)
      self:_feed(chunks)
    end,
    on_stderr = function(_, chunks)
      self.stderr = self.stderr or {}
      for _, c in ipairs(chunks) do
        if c ~= "" then
          table.insert(self.stderr, c)
          if #self.stderr > 20 then
            table.remove(self.stderr, 1)
          end
        end
      end
    end,
    on_exit = function(_, code)
      self:_exited(code)
      if opts.on_exit then
        opts.on_exit(code)
      end
    end,
  })
  return self
end

-- jobstart splits output at any byte: the first item of a chunk continues the
-- last line, and the last item may be partial.
function Client:_feed(chunks)
  self.partial = self.partial .. chunks[1]
  for i = 2, #chunks do
    self:_line(self.partial)
    self.partial = chunks[i]
  end
end

function Client:_line(line)
  if line == "" then
    return
  end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= "table" then
    return
  end
  local req = msg.id and self.pending[msg.id]
  if not req then
    return
  end
  if msg.event == "progress" then
    if req.on_progress then
      req.on_progress(msg.line)
    end
  elseif msg.error ~= nil then
    self.pending[msg.id] = nil
    req.cb(msg.error)
  else
    self.pending[msg.id] = nil
    req.cb(nil, msg.result)
  end
end

function Client:_exited(code)
  self.exited = true
  local why = ("carl exited with code %d: %s"):format(code, table.concat(self.stderr or {}, "\n"))
  local pending = self.pending
  self.pending = {}
  for _, req in pairs(pending) do
    req.cb(why)
  end
end

---@param method string
---@param params table
---@param opts? { on_progress?: fun(line: string) }
---@param cb fun(err?: string, result?: any)
function Client:request(method, params, opts, cb)
  if self.exited then
    return cb("carl is not running")
  end
  self.next_id = self.next_id + 1
  self.pending[self.next_id] = { cb = cb, on_progress = opts and opts.on_progress }
  self.write(self.job, vim.json.encode({ id = self.next_id, method = method, params = params }) .. "\n")
end

function Client:stop()
  if not self.exited then
    self.halt(self.job)
  end
end

return M

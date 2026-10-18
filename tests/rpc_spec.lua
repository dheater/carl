local rpc = require("carl.rpc")

local function fake()
  local f = { writes = {} }
  f.client = rpc.new({
    argv = { "carl", "serve" },
    spawn = function(_, opts)
      f.opts = opts
      return 1
    end,
    write = function(_, data)
      table.insert(f.writes, data)
    end,
    stop = function() end,
  })
  function f.stdout(chunks)
    f.opts.on_stdout(1, chunks, "stdout")
  end
  return f
end

return {
  request_writes_one_json_line = function()
    local f = fake()
    f.client:request("ask", { text = "hi" }, nil, function() end)
    local msg = vim.json.decode(f.writes[1])
    assert(msg.id == 1 and msg.method == "ask" and msg.params.text == "hi", "unexpected result")
    assert(f.writes[1]:sub(-1) == "\n", "unexpected result")
  end,

  line_split_across_chunks_decodes_once = function()
    local f = fake()
    local got = {}
    f.client:request("ask", {}, nil, function(err, res)
      table.insert(got, { err, res })
    end)
    local line = vim.json.encode({ id = 1, result = { text = "ok" } })
    f.stdout({ line:sub(1, 5) })
    f.stdout({ line:sub(6, 12) })
    f.stdout({ line:sub(13), "" })
    assert(#got == 1 and got[1][2].text == "ok", "unexpected result")
  end,

  progress_reaches_the_request = function()
    local f = fake()
    local lines
    f.client:request("ask", {}, {
      on_progress = function(l)
        lines = l
      end,
    }, function() end)
    f.stdout({ vim.json.encode({ event = "progress", id = 1, line = "reading" }), "" })
    assert(lines == "reading", "unexpected result")
  end,

  error_reply_calls_back_with_the_error = function()
    local f = fake()
    local err
    f.client:request("ask", {}, nil, function(e)
      err = e
    end)
    f.stdout({ vim.json.encode({ id = 1, error = "nope" }), "" })
    assert(err == "nope", "unexpected result")
  end,

  exit_fails_pending_requests = function()
    local f = fake()
    local err
    f.client:request("ask", {}, nil, function(e)
      err = e
    end)
    f.opts.on_stderr(1, { "bad flag", "" }, "stderr")
    f.opts.on_exit(1, 2, "exit")
    assert(err:find("code 2") and err:find("bad flag"), "unexpected result")
    f.client:request("ask", {}, nil, function(e)
      err = e
    end)
    assert(err == "carl is not running", "unexpected result")
  end,
}

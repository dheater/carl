
local M = {}

local ORDERED = {}

-- Event field order is part of the format, and `vim.json.encode` does not keep
-- key order. `obj` takes a list of `{ key, value }` pairs and `encode` writes
-- them in that order. A nil value drops the key; use `vim.NIL` for a JSON null.
-- Plain tables inside an `obj` use `vim.json`.
---@param pairs_ table[]
function M.obj(pairs_)
  return setmetatable(pairs_, ORDERED)
end

---@param v any
---@return string
function M.encode(v)
  if getmetatable(v) == ORDERED then
    local parts = {}
    for _, p in ipairs(v) do
      if p[2] ~= nil then
        parts[#parts + 1] = vim.json.encode(p[1]) .. ":" .. M.encode(p[2])
      end
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return vim.json.encode(v)
end

M.EVENTS_LOG_FILE = "events.jsonl"

---@return string
function M.config_dir()
  return vim.env.CARL_CONFIG_DIR or vim.fs.joinpath(vim.uv.os_homedir(), ".config", "carl")
end

-- v4 UUID from 16 random bytes.
function M.new_id()
  local b = { assert(vim.uv.random(16)):byte(1, 16) }
  b[7] = b[7] % 16 + 0x40
  b[9] = b[9] % 64 + 0x80
  return string.format("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", unpack(b))
end

-- UTC, like `new Date().toISOString()`: 2026-01-02T03:04:05.678Z
---@return string
function M.timestamp()
  local sec, usec = vim.uv.gettimeofday()
  return os.date("!%Y-%m-%dT%H:%M:%S", sec) .. string.format(".%03dZ", math.floor(usec / 1000))
end

-- First line of stdout from a command, or nil when it fails or prints nothing.
-- A missing executable makes `vim.system` throw, so the call sits in a pcall.
local function first_line(cmd, root)
  local ok, res = pcall(function()
    return vim.system(cmd, { cwd = root, text = true }):wait()
  end)
  if not ok or res.code ~= 0 then
    return nil
  end
  local out = vim.trim(res.stdout or "")
  if out == "" then
    return nil
  end
  return out
end

-- jj first, then git, as `getCurrentBranch` does.
---@param root string
---@return string|nil
function M.git_branch(root)
  return first_line({ "jj", "log", "--no-graph", "-r", "@", "--template", "local_bookmarks" }, root)
    or first_line({ "git", "rev-parse", "--abbrev-ref", "HEAD" }, root)
end

---@param root string
---@return string|nil
function M.git_sha(root)
  return first_line({ "jj", "log", "--no-graph", "-r", "@", "--template", "commit_id" }, root)
    or first_line({ "git", "rev-parse", "HEAD" }, root)
end

-- One id per nvim process, like `INVOCATION_ID` per node process.
local INVOCATION_ID = M.new_id()

-- Appends one JSON line to `events.jsonl`. Throws when the file cannot open.
---@param event table an `obj`
function M.write(event)
  local dir = M.config_dir()
  vim.fn.mkdir(dir, "p")
  local f = assert(io.open(vim.fs.joinpath(dir, M.EVENTS_LOG_FILE), "a"))
  f:write(M.encode(event), "\n")
  f:close()
end

-- Fields shared by every event of one run.
---@param root string
---@param run_id string
---@param skill string
---@param model string
---@param effort string "default" when none is set
function M.context(root, run_id, skill, model, effort)
  local branch, sha = M.git_branch(root), M.git_sha(root)
  return {
    run_id = run_id,
    skill = skill,
    model = model,
    effort = effort,
    workspace = root,
    git_branch = branch == nil and vim.NIL or branch,
    git_sha = sha == nil and vim.NIL or sha,
  }
end

-- Field order matches `emitEvent` in src/skill.ts.
---@param ctx table from `context`
---@param event string prompt|skill|tool_call|validate|validation|test
---@param subject string
---@param duration_ms number
---@param meta table|nil an `obj`, so its key order holds
function M.emit(ctx, event, subject, duration_ms, meta)
  M.write(M.obj({
    { "timestamp", M.timestamp() },
    { "run_id", ctx.run_id },
    { "invocation_id", INVOCATION_ID },
    { "event", event },
    { "subject", subject },
    { "duration_ms", duration_ms },
    { "skill", ctx.skill },
    { "model", ctx.model },
    { "effort", ctx.effort },
    { "workspace", ctx.workspace },
    { "git_branch", ctx.git_branch },
    { "git_sha", ctx.git_sha },
    { "meta", meta },
  }))
end

-- Mirrors `recordTestRun`: a `test` event under a fresh run id. `meta.exit_code`
-- is nil when the process was killed.
---@param root string
---@param recipe string
---@param duration_ms number
---@param meta { exit_code: number|nil, output_chars: number }
---@param model string
---@param effort string
function M.record_test_run(root, recipe, duration_ms, meta, model, effort)
  local ctx = M.context(root, M.new_id(), "test", model, effort)
  M.emit(
    ctx,
    "test",
    recipe,
    duration_ms,
    M.obj({
      { "exit_code", meta.exit_code == nil and vim.NIL or meta.exit_code },
      { "output_chars", meta.output_chars },
    })
  )
end

return M

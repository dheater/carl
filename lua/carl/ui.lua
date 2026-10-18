local models = require("carl.models")
local rpc = require("carl.rpc")
local here = require("carl.here")

local M = {}

local ns = vim.api.nvim_create_namespace("carl")
local TITLES = {
  ask = "Ask",
  plan = "Plan",
  review = "Review",
  explain = "Explain",
  edit = "Edit",
}

local state = {
  client = nil,
  draft = nil, ---@type { skill: string, loc?: table, use_test?: boolean }?
  prompt = { buf = nil, win = nil },
  response = { buf = nil, win = nil },
  last_test = nil,
}

local function notify(msg, level)
  vim.schedule(function()
    vim.notify(msg, level or vim.log.levels.INFO, { title = "carl" })
  end)
end

local function float_config(title)
  local w = math.floor(vim.o.columns * 0.8)
  local h = math.floor((vim.o.lines - vim.o.cmdheight) * 0.8)
  return {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2) - 1,
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
  }
end

local function shown(slot)
  return slot.win and vim.api.nvim_win_is_valid(slot.win)
end

local function hide(slot)
  if shown(slot) then
    vim.api.nvim_win_close(slot.win, true)
  end
  slot.win = nil
end

local function open(slot, title)
  if shown(slot) then
    vim.api.nvim_win_set_config(slot.win, float_config(title))
    return
  end
  slot.win = vim.api.nvim_open_win(slot.buf, true, float_config(title))
  vim.wo[slot.win].wrap = true
end

local function ensure_client()
  if state.client and not state.client.exited then
    return state.client
  end
  local root = vim.fs.root(0, { ".jj", ".git" }) or vim.uv.cwd()
  local cmd = vim.g.carl_cmd or { "carl", "serve" }
  state.client = rpc.new({ argv = cmd, cwd = root, spawn = vim.fn.jobstart })
  return state.client
end

-- Response float ------------------------------------------------------------

local function response_buf()
  local r = state.response
  if r.buf and vim.api.nvim_buf_is_valid(r.buf) then
    return r.buf
  end
  r.buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(r.buf, "carl://response")
  vim.bo[r.buf].filetype = "markdown"
  vim.bo[r.buf].bufhidden = "hide"
  vim.bo[r.buf].modifiable = false
  vim.keymap.set("n", "q", function()
    hide(state.response)
  end, { buffer = r.buf, desc = "Hide the carl response" })
  return r.buf
end

local function set_response(text)
  local buf = response_buf()
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  vim.bo[buf].modifiable = false
end

local function show_response(text, title)
  set_response(text)
  hide(state.prompt)
  open(state.response, title or "Response")
end

-- Prompt float --------------------------------------------------------------

local function prompt_title()
  local d = state.draft
  local title = TITLES[d.skill]
  if d.loc then
    title = ("%s %s"):format(title, d.loc.label())
  end
  return title
end

local function prompt_text()
  return vim.trim(table.concat(vim.api.nvim_buf_get_lines(state.prompt.buf, 0, -1, false), "\n"))
end

local function set_prompt_text(text)
  vim.api.nvim_buf_set_lines(state.prompt.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  vim.bo[state.prompt.buf].modified = false
end

local function discard()
  state.draft = nil
  if state.prompt.buf and vim.api.nvim_buf_is_valid(state.prompt.buf) then
    set_prompt_text("")
  end
end

local function on_progress(line)
  notify(line)
end

-- Records the source buffer's location as an extmark that follows edits.
local function mark_location(buf, range)
  local id
  local path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":.")
  if range.first then
    id =
      vim.api.nvim_buf_set_extmark(buf, ns, range.first - 1, 0, { end_row = range.last, end_col = 0, strict = false })
  else
    id = vim.api.nvim_buf_set_extmark(buf, ns, range.line - 1, 0, {})
  end
  return {
    buf = buf,
    id = id,
    path = path,
    selection = range.first ~= nil,
    label = function()
      local m = vim.api.nvim_buf_get_extmark_by_id(buf, ns, id, { details = true })
      if #m == 0 then
        return path
      end
      if range.first then
        return ("%s:%d-%d"):format(path, m[1] + 1, m[3].end_row)
      end
      return ("%s:%d"):format(path, m[1] + 1)
    end,
  }
end

-- Reads the extmark back, after saving the buffer: the model reads from disk.
local function resolve_location(loc)
  vim.api.nvim_buf_call(loc.buf, function()
    vim.cmd("silent! update")
  end)
  local m = vim.api.nvim_buf_get_extmark_by_id(loc.buf, ns, loc.id, { details = true })
  if #m == 0 then
    return nil, "the location was deleted"
  end
  local range, lines
  if loc.selection then
    range = { first = m[1] + 1, last = math.max(m[3].end_row, m[1] + 1) }
    lines = vim.api.nvim_buf_get_lines(loc.buf, range.first - 1, range.last, false)
  else
    range = { line = m[1] + 1 }
    local count = vim.api.nvim_buf_line_count(loc.buf)
    lines = vim.api.nvim_buf_get_lines(loc.buf, math.max(0, range.line - 6), math.min(count, range.line + 5), false)
  end
  range.tick = vim.api.nvim_buf_get_changedtick(loc.buf)
  return range, lines
end

local function send()
  local d = state.draft
  local text = prompt_text()
  if not d then
    return
  end
  local skill = d.skill
  local client = ensure_client()

  local function restore(err)
    vim.schedule(function()
      if not state.draft then
        state.draft = d
        set_prompt_text(text)
      end
      vim.notify(("%s failed: %s"):format(skill, err), vim.log.levels.ERROR, { title = "carl" })
    end)
  end
  local function done(cb)
    return function(err, res)
      if err then
        return restore(err)
      end
      vim.schedule(function()
        vim.g.carl_status = ("[%s · %s %s · %s]"):format(skill, res.model, res.effort, res.status)
        cb(res)
      end)
    end
  end

  if skill == "ask" or skill == "plan" then
    if text == "" then
      return notify("nothing to send", vim.log.levels.WARN)
    end
    client:request(
      skill,
      { text = text, useTest = d.use_test },
      { on_progress = on_progress },
      done(function(res)
        show_response(res.text, TITLES[skill])
      end)
    )
  else
    if skill == "edit" and text == "" then
      return notify("edit needs an instruction", vim.log.levels.WARN)
    end
    local range, lines = resolve_location(d.loc)
    if not range then
      return notify(lines, vim.log.levels.WARN)
    end
    local loc = d.loc
    client:request(
      skill,
      {
        text = text,
        path = loc.path,
        range = { first = range.first, last = range.last, line = range.line },
        lines = lines,
      },
      { on_progress = on_progress },
      done(function(res)
        if skill == "explain" then
          return show_response(res.text, "Explain")
        end
        if res.edit.kind == "refuse" then
          return vim.notify("edit refused: " .. res.edit.reason, vim.log.levels.WARN, { title = "carl" })
        end
        local ok, err = here.apply_edit(loc.buf, range, res.edit.lines)
        if ok then
          vim.notify("edit applied (u to undo)", vim.log.levels.INFO, { title = "carl" })
        else
          vim.notify(err, vim.log.levels.WARN, { title = "carl" })
        end
      end)
    )
  end
  discard()
end

local function prompt_buf()
  local p = state.prompt
  if p.buf and vim.api.nvim_buf_is_valid(p.buf) then
    return p.buf
  end
  p.buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(p.buf, "carl://prompt")
  vim.bo[p.buf].buftype = "acwrite"
  vim.bo[p.buf].filetype = "markdown"
  vim.bo[p.buf].bufhidden = "hide"
  vim.bo[p.buf].swapfile = false
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = p.buf,
    callback = function()
      send()
      -- Closing inside the autocmd would make `:wq` quit the window underneath.
      vim.schedule(function()
        hide(state.prompt)
      end)
    end,
  })
  -- `:q` abandons the draft. Hiding with :CarlToggle does not pass through here.
  vim.api.nvim_create_autocmd("QuitPre", {
    buffer = p.buf,
    callback = function()
      if state.draft and prompt_text() ~= "" then
        discard()
      end
    end,
  })
  return p.buf
end

---@param skill string
---@param opts? { loc?: table, text?: string, use_test?: boolean }
local function open_prompt(skill, opts)
  opts = opts or {}
  prompt_buf()
  local d = state.draft
  if d then
    -- A command that finds a draft switches its skill. It never discards it.
    d.skill = skill
    d.loc = opts.loc or d.loc
    d.use_test = opts.use_test or d.use_test
    if opts.text then
      local cur = prompt_text()
      set_prompt_text(cur == "" and opts.text or (cur .. "\n\n" .. opts.text))
    end
  else
    state.draft = { skill = skill, loc = opts.loc, use_test = opts.use_test }
    set_prompt_text(opts.text or "")
  end
  hide(state.response)
  open(state.prompt, prompt_title())
  vim.cmd("startinsert!")
end

-- Commands ------------------------------------------------------------------

local function location_from(cmd)
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) == "" or vim.bo[buf].buftype ~= "" then
    notify("buffer has no file", vim.log.levels.ERROR)
    return nil
  end
  if cmd.range > 0 then
    return mark_location(buf, { first = cmd.line1, last = cmd.line2 })
  end
  return mark_location(buf, { line = vim.api.nvim_win_get_cursor(0)[1] })
end

function M.setup_commands()
  local function cmd(name, fn, opts)
    vim.api.nvim_create_user_command(name, fn, opts or {})
  end

  cmd("CarlAsk", function()
    open_prompt("ask")
  end)
  cmd("CarlPlan", function()
    open_prompt("plan")
  end)
  cmd("CarlReview", function()
    local client = ensure_client()
    client:request("review", {}, { on_progress = on_progress }, function(err, res)
      vim.schedule(function()
        if err then
          return vim.notify("review failed: " .. err, vim.log.levels.ERROR, { title = "carl" })
        end
        vim.g.carl_status = ("[review · %s %s · %s]"):format(res.model, res.effort, res.status)
        show_response(res.text, "Review")
      end)
    end)
    notify("reviewing the working-copy diff")
  end)
  cmd("CarlExplain", function(c)
    local loc = location_from(c)
    if loc then
      open_prompt("explain", { loc = loc, text = c.args ~= "" and c.args or nil })
    end
  end, { range = true, nargs = "*" })
  cmd("CarlEdit", function(c)
    if c.args == "" then
      return notify("edit needs an instruction: :CarlEdit {instruction}", vim.log.levels.WARN)
    end
    local loc = location_from(c)
    if loc then
      open_prompt("edit", { loc = loc, text = c.args })
    end
  end, { range = true, nargs = "*" })

  cmd("CarlTest", function(c)
    vim.cmd("silent! wall")
    local recipe = c.args ~= "" and c.args or "test"
    notify("just " .. recipe)
    ensure_client():request("test", { recipe = recipe }, nil, function(err, res)
      vim.schedule(function()
        if err then
          return vim.notify("test failed to run: " .. err, vim.log.levels.ERROR, { title = "carl" })
        end
        state.last_test = res
        local header = ("just %s: %s (%.1fs)\n\n"):format(
          res.recipe,
          res.exitCode == 0 and "pass" or "fail",
          res.durationMs / 1000
        )
        if res.exitCode == 0 then
          set_response(header .. res.output)
          vim.notify(header:gsub("\n", ""), vim.log.levels.INFO, { title = "carl" })
        else
          show_response(header .. res.output, "Test")
        end
      end)
    end)
  end, {
    nargs = "?",
    complete = function()
      local out = vim.fn.systemlist({ "just", "--summary" })
      return vim.split(out[1] or "", " ", { trimempty = true })
    end,
  })
  cmd("CarlWhy", function()
    if not state.last_test then
      return notify("no test has run yet: :CarlTest", vim.log.levels.WARN)
    end
    -- The server attaches the output and the diff when it sends.
    open_prompt("ask", {
      use_test = true,
      text = ("Why did `just %s` %s?"):format(
        state.last_test.recipe,
        state.last_test.exitCode == 0 and "pass" or "fail"
      ),
    })
  end)

  cmd("CarlToggle", function()
    if shown(state.prompt) or shown(state.response) then
      hide(state.prompt)
      hide(state.response)
    elseif state.draft then
      open_prompt(state.draft.skill)
    elseif state.response.buf and vim.api.nvim_buf_is_valid(state.response.buf) then
      open(state.response, "Response")
    else
      notify("nothing to show")
    end
  end)

  cmd("CarlModel", function(c)
    if not models.is_model_alias(c.args) then
      return notify(("unknown model: %s"):format(c.args), vim.log.levels.ERROR)
    end

    ensure_client():request("set_model", { alias = c.args }, nil, function(err, res)
      notify(err or ("model: " .. res.model), err and vim.log.levels.ERROR or nil)
    end)
  end, {
    nargs = 1,
    complete = function()
      local aliases = vim.tbl_keys(models.BEDROCK_MODEL_IDS)
      table.sort(aliases)
      return aliases
    end,
  })

  cmd("CarlEffort", function(c)
    if not models.is_effort_level(c.args) then
      return notify(("unknown effort: %s"):format(c.args), vim.log.levels.ERROR)
    end

    ensure_client():request("set_effort", { level = c.args }, nil, function(err, res)
      notify(err or ("effort: " .. res.effort), err and vim.log.levels.ERROR or nil)
    end)
  end, {
    nargs = 1,
    complete = function()
      return models.EFFORT_LEVELS
    end,
  })
  cmd("CarlStop", function()
    if state.client then
      state.client:stop()
      state.client = nil
    end
  end)

  vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
      if state.client then
        state.client:stop()
      end
    end,
  })
end

return M

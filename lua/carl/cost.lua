local M = {}

-- Match against the lowercased model name with string.find(..., 1, true).
-- First match wins, so more specific entries must come first.
local MODEL_RATES = {
  { match = "opus-5", rates = { input = 4.0, output = 20.0, cache_write = 5.0, cache_read = 0.4 } },
  -- Opus 4.x and older.
  { match = "opus", rates = { input = 5.0, output = 25.0, cache_write = 6.25, cache_read = 0.5 } },
  { match = "sonnet-5-5", rates = { input = 2.0, output = 10.0, cache_write = 2.5, cache_read = 0.1 } },
  { match = "sonnet-5", rates = { input = 2.0, output = 10.0, cache_write = 2.5, cache_read = 0.2 } },
  -- Sonnet 4.x and older.
  { match = "sonnet", rates = { input = 3.0, output = 15.0, cache_write = 3.75, cache_read = 0.3 } },
  { match = "haiku-5", rates = { input = 0.1, output = 0.5, cache_write = 0.125, cache_read = 0.01 } },
  -- Haiku 4.x and older.
  { match = "haiku", rates = { input = 1.0, output = 5.0, cache_write = 1.25, cache_read = 0.1 } },
}

-- Estimated USD cost of a run at *current* rates, or nil when the model has no
-- known rates (non-Anthropic backends). Returning nil keeps unpriced runs
-- distinguishable from genuinely-free ones; callers must not coerce it to 0.
--
-- Deliberately not historical: these metrics exist to show whether changes to
-- carl made it cheaper, so every run is priced with one rate table. Pricing each
-- run at the rates in effect on its own date would make a vendor price change
-- look like a regression (or an improvement) in carl.
---@param usage table
---@return number|nil
function M.compute_cost(usage)
  local model_id = usage.modelId
  if not model_id or model_id == "" then
    return nil
  end
  local name = model_id:lower()
  for _, entry in ipairs(MODEL_RATES) do
    if name:find(entry.match, 1, true) then
      local rates = entry.rates
      return (
        (usage.inputTokens or 0) * rates.input
        + (usage.outputTokens or 0) * rates.output
        + (usage.cacheWriteTokens or 0) * rates.cache_write
        + (usage.cacheReadTokens or 0) * rates.cache_read
      ) / 1000000
    end
  end
  return nil
end

return M

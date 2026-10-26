--- Session settings: model, mode and any other agent config option.
---
--- The agent advertises its switchable settings as ACP session config options
--- (`{ id, name, description, category, type, currentValue, options }`), where
--- `options` lists `{ value, name, description }` choices (optionally grouped as
--- `{ group, name, options }`). Which options exist varies by agent: Claude
--- sends a mode, Codex adds model, reasoning effort, fast mode, …
--- This module finds them, mirrors model/mode into flat state for the
--- statusline, and offers pickers (one per option and one over all of them)
--- plus a mode cycler for the composer keys.
---@class Agentic.ui.settings
local M = {}

local util = require("agentic.util")
local api = require("agentic.rpc.api")

--- Finds the config option for a category (`"model"`, `"mode"`) or id.
---@param category string
---@param options table[]? defaults to the session's cached config options
---@return table?
function M.find(category, options)
  for _, opt in ipairs(options or util.getState().config_options or {}) do
    if opt.category == category or opt.id == category then
      return opt
    end
  end
  return nil
end

--- Finds the config option with exactly this id (several options can share a
--- category, so lookups after a change go by id).
---@param id string
---@param options table[]?
---@return table?
function M.find_id(id, options)
  for _, opt in ipairs(options or util.getState().config_options or {}) do
    if opt.id == id then
      return opt
    end
  end
  return nil
end

--- The selectable choices of an option as a flat `{ value, name, description }`
--- list: groups are flattened, and boolean options become On/Off.
---@param opt table?
---@return table[]
function M.choices(opt)
  if not opt then
    return {}
  end
  if opt.type == "boolean" then
    return { { value = true, name = "On" }, { value = false, name = "Off" } }
  end
  local list = {}
  for _, entry in ipairs(opt.options or {}) do
    if type(entry) == "table" and entry.value == nil and type(entry.options) == "table" then
      for _, choice in ipairs(entry.options) do
        list[#list + 1] = choice
      end
    else
      list[#list + 1] = entry
    end
  end
  return list
end

--- Display name of an option's current value (falls back to the raw value).
---@param opt table?
---@return string?
function M.current_name(opt)
  if not opt or opt.currentValue == nil then
    return nil
  end
  for _, choice in ipairs(M.choices(opt)) do
    if choice.value == opt.currentValue then
      return choice.name or tostring(choice.value)
    end
  end
  return tostring(opt.currentValue)
end

--- Mirrors model/mode (value and display name) out of the config options into
--- flat state, which the statusline/lualine components read.
function M.mirror()
  local state = util.getState()
  local model, mode = M.find("model"), M.find("mode")
  state.update("model", model and model.currentValue or nil)
  state.update("model_name", M.current_name(model))
  state.update("mode", mode and mode.currentValue or nil)
  state.update("mode_name", M.current_name(mode))
  require("agentic.ui.statusline").refresh("main")
  require("agentic.ui.statusline").refresh("chat")
end

--- Agent-supplied descriptions may be null (`vim.NIL`) or span lines.
---@param text any
---@return string?
function M.description(text)
  if type(text) ~= "string" or vim.trim(text) == "" then
    return nil
  end
  return vim.trim((text:gsub("%s*\n%s*", " ")))
end

--- Formats picker rows, padding the columns so the trailing descriptions line up.
---@param rows { cols: string[], description: string? }[]
---@return string[]
function M.align(rows)
  local widths = {}
  for _, row in ipairs(rows) do
    for i, col in ipairs(row.cols) do
      widths[i] = math.max(widths[i] or 0, vim.fn.strdisplaywidth(col))
    end
  end
  local lines = {}
  for r, row in ipairs(rows) do
    local parts = {}
    for i, col in ipairs(row.cols) do
      parts[i] = col .. string.rep(" ", widths[i] - vim.fn.strdisplaywidth(col))
    end
    if row.description then
      parts[#parts + 1] = row.description
    end
    lines[r] = (table.concat(parts, "  "):gsub("%s+$", ""))
  end
  return lines
end

--- Ensures the session's config options are cached, then runs `fn()`.
---@param fn fun()
local function with_options(fn)
  local state = util.getState()
  if not state.session_id then
    util.notify("No active session", vim.log.levels.WARN)
    return
  end
  if #(state.config_options or {}) > 0 then
    fn()
    return
  end
  api.list_config_options(state.session_id, function(_, err)
    if err then
      util.notify(tostring(err.message), vim.log.levels.ERROR)
      return
    end
    fn()
  end)
end

--- Runs `fn(opt)` with the option for `key` (an id or category), fetching the
--- session's config options first when none are cached.
---@param key string
---@param fn fun(opt: table)
local function with_option(key, fn)
  with_options(function()
    local opt = M.find(key)
    if not opt or #M.choices(opt) == 0 then
      util.notify(string.format("The agent exposes no %s options", key), vim.log.levels.WARN)
      return
    end
    fn(opt)
  end)
end

--- Sets an option's value and refreshes the mirrored state.
---@param opt table
---@param value any
local function set(opt, value)
  local label = opt.name or opt.id
  api.set_config_option(opt.id, value, util.getState().session_id, function(result, err)
    if err or (result and result.success == false) then
      util.notify(tostring(err and err.message or result.error or "request failed"), vim.log.levels.ERROR)
      return
    end
    -- Servers may omit the updated list; keep the cache consistent ourselves.
    if not (result and result.configOptions) then
      opt.currentValue = value
    end
    M.mirror()
    local updated = M.find_id(opt.id)
    local name = M.current_name(updated) or tostring(value)
    if updated and updated.currentValue ~= value then
      -- The agent's reply is authoritative; say so rather than fail silently.
      util.notify(string.format("The agent did not switch %s (still %s)", label:lower(), name), vim.log.levels.WARN)
      return
    end
    util.notify(string.format("%s: %s", label, name))
  end)
end

--- `util.select` over `items`, labelled by aligned rows.
---@param items table[]
---@param prompt string
---@param row fun(item: table): { cols: string[], description: string? }
---@param on_choice fun(item: table?)
local function select_rows(items, prompt, row, on_choice)
  local lines = M.align(vim.tbl_map(row, items))
  local label_of = {}
  for i, item in ipairs(items) do
    label_of[item] = lines[i]
  end
  util.select(items, {
    prompt = prompt,
    format_item = function(item)
      return label_of[item]
    end,
  }, on_choice)
end

--- Picks a value for one option; choices show the agent's descriptions.
---@param opt table
function M.pick_value(opt)
  select_rows(M.choices(opt), opt.name or opt.id, function(choice)
    local marker = choice.value == opt.currentValue and "● " or "  "
    return {
      cols = { marker .. (choice.name or tostring(choice.value)) },
      description = M.description(choice.description),
    }
  end, function(choice)
    if choice and choice.value ~= opt.currentValue then
      set(opt, choice.value)
    end
  end)
end

--- Picks the option for `key` (an id or category) and then its value. With no
--- `key`, first picks among all the options the agent exposes.
---@param key string?
function M.pick(key)
  if key and key ~= "" then
    with_option(key, M.pick_value)
    return
  end
  with_options(function()
    local options = vim.tbl_filter(function(opt)
      return #M.choices(opt) > 0
    end, util.getState().config_options or {})
    if #options == 0 then
      util.notify("The agent exposes no settings", vim.log.levels.WARN)
      return
    end
    select_rows(options, "Agent settings", function(opt)
      return {
        cols = { opt.name or opt.id, M.current_name(opt) or "" },
        description = M.description(opt.description),
      }
    end, function(opt)
      if opt then
        M.pick_value(opt)
      end
    end)
  end)
end

--- Ids of the cached config options (for command completion).
---@return string[]
function M.ids()
  return vim.tbl_map(function(opt)
    return opt.id
  end, util.getState().config_options or {})
end

function M.pick_model()
  M.pick("model")
end

function M.pick_mode()
  M.pick("mode")
end

--- Switches to the next mode (wrapping), like Claude Code's `<S-Tab>`.
function M.cycle_mode()
  with_option("mode", function(opt)
    local choices = M.choices(opt)
    local next_index = 1
    for i, choice in ipairs(choices) do
      if choice.value == opt.currentValue then
        next_index = i % #choices + 1
        break
      end
    end
    set(opt, choices[next_index].value)
  end)
end

return M

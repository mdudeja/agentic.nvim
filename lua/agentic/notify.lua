--- Notifications for things that happen while you're looking elsewhere: a
--- turn ending, and the agent waiting for an answer (a permission request,
--- a question, a form, a sign-in choice).
---
--- While Neovim has focus, only a long turn's end is reported (in the
--- editor). While it doesn't, each turn end and the first wait of each absence
--- are sent as system notifications: `notify-send` when there's a desktop
--- session, else the terminal's notification escape code (OSC 777, which
--- Ghostty, kitty, WezTerm, foot and others show). Focus is what the terminal
--- reports through FocusGained/FocusLost.
---@class Agentic.notify
local M = {}

---@alias Agentic.notify.method "auto"|"system"|"terminal"|"none"|fun(title: string, body: string, kind: string)

---@class Agentic.config.notify
---@field enabled boolean?
---@field method Agentic.notify.method? -- how a system notification is sent
---@field when "unfocused"|"always"? -- when to send system notifications
---@field turn_end boolean? -- notify when a turn ends
---@field waiting boolean? -- notify when the agent waits for an answer
---@field min_seconds integer? -- turns at least this long are also reported in the editor

---@return Agentic.config.notify
local function options()
  local opts = (require("agentic.config").options or {}).notify
  if opts == false then
    return { enabled = false }
  end
  return vim.tbl_extend("keep", opts or {}, {
    enabled = true,
    method = "auto",
    when = "unfocused",
    turn_end = true,
    waiting = true,
    min_seconds = 30,
  })
end

--- Whether Neovim has focus, as the terminal last reported it.
M.focused = true
--- A wait was already announced during this absence.
local waiting_sent = false

---@param s string
---@return string
local function clean(s)
  -- One line, no control characters (they'd end the escape sequence).
  return (s:gsub("[%c]+", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

--- The escape sequence for a terminal notification (wrapped for tmux, whose
--- `allow-passthrough` must be on).
---@param title string
---@param body string
---@return string
function M.osc(title, body)
  local t = clean(title):gsub(";", ",")
  local b = clean(body):gsub(";", ",")
  local seq = ("\27]777;notify;%s;%s\27\\"):format(t, b)
  if vim.env.TMUX then
    seq = "\27Ptmux;" .. seq:gsub("\27", "\27\27") .. "\27\\"
  end
  return seq
end

---@return "system"|"terminal"
local function auto_method()
  local desktop = (vim.env.WAYLAND_DISPLAY or vim.env.DISPLAY) and not vim.env.SSH_TTY
  if desktop and vim.fn.executable("notify-send") == 1 then
    return "system"
  end
  return "terminal"
end

--- Sends a system notification the configured way.
---@param title string
---@param body string
---@param kind "turn_end"|"waiting"
function M.send(title, body, kind)
  local method = options().method
  if type(method) == "function" then
    local ok, err = pcall(method, title, body, kind)
    if not ok then
      require("agentic.ui.log").warn("notify.method failed: " .. tostring(err))
    end
    return
  end
  if method == "none" then
    return
  end
  if method == "auto" then
    method = auto_method()
  end
  if method == "system" then
    local cmd = { "notify-send", "--app-name=agentic.nvim", "--icon=nvim" }
    if kind == "waiting" then
      cmd[#cmd + 1] = "--urgency=critical"
    end
    vim.list_extend(cmd, { title, body })
    local ok = pcall(vim.system, cmd, {}, function(res)
      if res.code ~= 0 then
        vim.schedule(function()
          require("agentic.ui.log").debug("notify-send failed: " .. tostring(res.stderr))
        end)
      end
    end)
    if ok then
      return
    end
  end
  local seq = M.osc(title, body)
  if vim.api.nvim_ui_send then
    vim.api.nvim_ui_send(seq)
  else
    -- Before 0.12, the server's stderr is the terminal.
    pcall(vim.api.nvim_chan_send, 2, seq)
  end
end

---@return boolean
local function system_wanted()
  return options().when == "always" or not M.focused
end

---@return string
local function title()
  local config = require("agentic.config")
  local provider = require("agentic.acp.agent").state.provider or config.options.provider
  local workspace = vim.fs.basename((config.root():gsub("/$", "")))
  return ("%s · %s"):format(config.provider_info(provider).name, workspace)
end

---@param seconds number
---@return string
local function duration(seconds)
  seconds = math.floor(seconds + 0.5)
  if seconds < 60 then
    return seconds .. "s"
  end
  return ("%dm %02ds"):format(math.floor(seconds / 60), seconds % 60)
end

--- A turn ended. A cancelled turn (you cancelled it) isn't reported.
---@param seconds number how long it ran
---@param stop_reason string?
---@param err table? the error it failed with
function M.turn_end(seconds, stop_reason, err)
  local o = options()
  if not o.enabled or not o.turn_end or stop_reason == "cancelled" then
    return
  end
  local text
  if err then
    text = ("Turn failed after %s: %s"):format(duration(seconds), tostring(err.message or err))
  elseif stop_reason and stop_reason ~= "end_turn" then
    text = ("Turn stopped (%s) after %s"):format(stop_reason:gsub("_", " "), duration(seconds))
  else
    text = ("Turn finished after %s"):format(duration(seconds))
  end
  if system_wanted() then
    M.send(title(), text, "turn_end")
  elseif seconds >= (o.min_seconds or 30) then
    require("agentic.util").notify(text, err and vim.log.levels.WARN or vim.log.levels.INFO)
  end
end

--- The agent is waiting for an answer. Sent once per absence: more
--- questions while you're away don't add notifications.
---@param summary string what it asks
function M.waiting(summary)
  local o = options()
  if not o.enabled or not o.waiting or not system_wanted() then
    return
  end
  if waiting_sent and o.when ~= "always" then
    return
  end
  waiting_sent = true
  M.send(title(), "Waiting for you: " .. clean(summary):sub(1, 200), "waiting")
end

function M.setup()
  local group = vim.api.nvim_create_augroup("AgenticNotify", { clear = true })
  vim.api.nvim_create_autocmd("FocusLost", {
    group = group,
    callback = function()
      M.focused = false
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      M.focused = true
      waiting_sent = false
    end,
  })
end

return M

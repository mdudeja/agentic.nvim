--- User commands.
---@class Agentic.commands
local M = {}

local config = require("agentic.config")
local util = require("agentic.util")
local api = require("agentic.rpc.api")

---@param msg string
---@param level? integer
local function notify(msg, level)
  util.notify(msg, level)
end

local ok = util.ok

function M.setup()
  vim.api.nvim_create_user_command("AgenticToggle", function()
    require("agentic.ui.main").get():toggle()
  end, { desc = "Agentic: Toggle UI", nargs = 0 })

  vim.api.nvim_create_user_command("AgenticProviders", function()
    require("agentic.ui.providers").open()
  end, { desc = "Agentic: Pick provider" })

  vim.api.nvim_create_user_command("AgenticProvider", function(opts)
    if opts.args == "" then
      require("agentic.ui.providers").open()
    else
      require("agentic.ui.providers").switch(opts.args)
    end
  end, {
    nargs = "?",
    desc = "Agentic: Switch provider (no argument opens the picker)",
    complete = function()
      return config.provider_names()
    end,
  })

  vim.api.nvim_create_user_command("AgenticTerminals", function()
    require("agentic.ui.terminal").pick()
  end, { desc = "Agentic: Show the agent's terminal (picker when there are several)" })

  vim.api.nvim_create_user_command("AgenticCancel", function()
    require("agentic.ui.chat").get():cancel_turn()
  end, { desc = "Agentic: Cancel the running turn" })

  vim.api.nvim_create_user_command("AgenticCommands", function()
    require("agentic.ui.slash").pick()
  end, { desc = "Agentic: Pick an agent slash command" })

  vim.api.nvim_create_user_command("AgenticNewSession", function(opts)
    local name = opts.args ~= "" and opts.args or nil
    api.new_session(name, function(result, err)
      if ok(result, err) and result then
        notify("Session " .. tostring(result.sessionId))
        local main = require("agentic.ui.main").get()
        main:reset_transcript(name or "New session")
        main:_sync_config_options()
      end
    end)
  end, { nargs = "?", desc = "Agentic: New session" })

  vim.api.nvim_create_user_command("AgenticSessions", function(opts)
    require("agentic.ui.sessions").open({ ask_agents = opts.bang })
  end, {
    bang = true,
    desc = "Agentic: Sessions (switch, rename, delete; <C-a> all agents; ! asks every agent)",
  })

  vim.api.nvim_create_user_command("AgenticRenameSession", function(opts)
    local state = util.getState()
    if not state.session_id then
      notify("No active session", vim.log.levels.WARN)
      return
    end
    local name = opts.args
    if name == "" then
      util.input({ prompt = "New session name: " }, function(value)
        if value and value ~= "" then
          api.rename_session(state.session_id, value, function(r, e)
            if ok(r, e) then
              notify("Renamed session")
            end
          end)
        end
      end)
      return
    end
    api.rename_session(state.session_id, name, function(r, e)
      if ok(r, e) then
        notify("Renamed session")
      end
    end)
  end, { nargs = "?", desc = "Agentic: Rename active session" })

  vim.api.nvim_create_user_command("AgenticDeleteSession", function()
    local state = util.getState()
    local id = state.session_id
    if not id then
      notify("No active session", vim.log.levels.WARN)
      return
    end
    vim.ui.select({ "delete", "cancel" }, { prompt = "Delete session " .. id .. "?" }, function(choice)
      if choice == "delete" then
        api.delete_session(id --[[@as string]], function(r, e)
          if ok(r, e) then
            notify("Deleted session")
          end
        end)
      end
    end)
  end, { desc = "Agentic: Delete active session" })

  vim.api.nvim_create_user_command("AgenticModel", function()
    require("agentic.ui.settings").pick_model()
  end, { desc = "Agentic: Switch model" })

  vim.api.nvim_create_user_command("AgenticSettings", function(opts)
    require("agentic.ui.settings").pick(opts.args)
  end, {
    nargs = "?",
    desc = "Agentic: Pick any agent setting (or the one with this id)",
    complete = function()
      return require("agentic.ui.settings").ids()
    end,
  })

  vim.api.nvim_create_user_command("AgenticMode", function(opts)
    if opts.args == "next" then
      require("agentic.ui.settings").cycle_mode()
    else
      require("agentic.ui.settings").pick_mode()
    end
  end, {
    nargs = "?",
    desc = "Agentic: Switch mode (`next` cycles)",
    complete = function()
      return { "next" }
    end,
  })

  vim.api.nvim_create_user_command("AgenticStats", function(opts)
    local provider, days
    for _, arg in ipairs(opts.fargs) do
      if tonumber(arg) then
        days = tonumber(arg)
      else
        provider = arg
      end
    end
    require("agentic.stats").open(provider, days)
  end, {
    nargs = "*",
    desc = "Agentic: Usage stats ([provider] [days])",
    complete = function()
      return vim.tbl_filter(function(name)
        return name ~= "echo"
      end, vim.fn.sort(require("agentic.config").provider_names()))
    end,
  })

  vim.api.nvim_create_user_command("AgenticHandoff", function(opts)
    local handoff = require("agentic.handoff")
    if opts.args == "" then
      return handoff.pick()
    end
    handoff.run(opts.args)
  end, {
    nargs = "?",
    desc = "Agentic: Continue this session's task on another agent",
    complete = function()
      return require("agentic.handoff").targets()
    end,
  })

  vim.api.nvim_create_user_command("AgenticSkills", function(opts)
    require("agentic.skills").command(opts.fargs[1], opts.fargs[2])
  end, {
    nargs = "*",
    desc = "Agentic: Skills (`sync` links them, `new [name]` creates one, `adopt` makes others global)",
    complete = function(_, line)
      if #vim.split(line, "%s+", { trimempty = true }) <= 2 then
        return { "sync", "new", "adopt" }
      end
      return {}
    end,
  })

  vim.api.nvim_create_user_command("AgenticCommitMessage", function(opts)
    if not require("agentic.skills").find("commit-message") then
      local message = "This needs the `commit-message` skill, from github.com/mdudeja/agentic-skills. "
        .. "Add that repo to `skills.sources`, then pick it in `:AgenticSkills adopt`"
      return notify(message, vim.log.levels.WARN)
    end
    require("agentic.ui.slash").run("commit-message", opts.args)
  end, { nargs = "*", desc = "Agentic: Draft a commit message (optionally: what to mention)" })

  vim.api.nvim_create_user_command("AgenticDashboard", function(opts)
    local dashboard = require("agentic.dashboard")
    if opts.args == "" then
      dashboard.open()
    elseif opts.args == "stop" then
      notify(dashboard.stop() > 0 and "Dashboard stopped" or "No dashboard is running")
    else
      notify("Unknown argument: " .. opts.args .. " (only `stop`)", vim.log.levels.WARN)
    end
  end, {
    nargs = "?",
    desc = "Agentic: Open the issues dashboard in the browser (`stop` stops it)",
    complete = function()
      return { "stop" }
    end,
  })

  vim.api.nvim_create_user_command("AgenticContexts", function()
    local st = util.getState()
    if #(st.contexts or {}) == 0 then
      notify("No staged contexts", vim.log.levels.WARN)
      return
    end
    local lines = {}
    for i, ctx in ipairs(st.contexts) do
      lines[#lines + 1] = string.format("%d. [%s] %s", i, ctx.type or "text", (ctx.text or ""):sub(1, 80))
    end
    local file = vim.fn.tempname()
    vim.fn.writefile(lines, file)
    vim.cmd("new " .. vim.fn.fnameescape(file))
    vim.bo.bufhidden = "wipe"
  end, { desc = "Agentic: Show staged contexts" })

  vim.api.nvim_create_user_command("AgenticClearContexts", function()
    util.getState().clear_contexts()
    require("agentic.ui.chat").get():_refresh_chip()
    notify("Contexts cleared")
  end, { desc = "Agentic: Clear staged contexts" })

  vim.api.nvim_create_user_command("AgenticLog", function()
    require("agentic.ui.log").open()
  end, { desc = "Agentic: Open server log" })

  vim.api.nvim_create_user_command("AgenticDispose", function()
    api.dispose(function(r, e)
      if ok(r, e) then
        notify("Server disposed")
      end
    end)
  end, { desc = "Agentic: Dispose the server" })

  vim.api.nvim_create_user_command("AgenticReview", function(opts)
    if opts.args ~= "" then
      require("agentic.ui.review").open(opts.args)
    else
      require("agentic.ui.review").open_latest()
    end
  end, { nargs = "?", desc = "Agentic: Review changes since the latest turn checkpoint (or the given sha)" })

  vim.api.nvim_create_user_command("AgenticChanges", function(opts)
    require("agentic.ui.changes").open(opts.args ~= "" and opts.args or nil)
  end, {
    nargs = "?",
    desc = "Agentic: Changed files in reading order, since the latest turn (or the given revision)",
    complete = function(lead)
      return require("agentic.ui.changes").complete(lead)
    end,
  })

  vim.api.nvim_create_user_command("AgenticCheckpoints", function()
    require("agentic.ui.checkpoints").open()
  end, { desc = "Agentic: Pick a turn checkpoint to roll back to or review" })

  vim.api.nvim_create_user_command("AgenticRollback", function(opts)
    if opts.args ~= "" then
      require("agentic.checkpoints").rollback(opts.args)
    else
      require("agentic.ui.checkpoints").open()
    end
  end, { nargs = "?", desc = "Agentic: Roll the workspace back to a checkpoint (picker without a sha)" })
end

return M

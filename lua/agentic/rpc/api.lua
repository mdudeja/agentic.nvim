--- The calls the UI makes, each with a `cb(result, err)` callback. They talk to
--- the agent directly over ACP (`agentic.acp.agent`) and keep plugin state in
--- sync; nothing blocks.
---@class Agentic.rpc.Api
local M = {}

local agent = require("agentic.acp.agent")
local async = require("agentic.acp.async")
local events = require("agentic.acp.events")
local records = require("agentic.acp.records")
local state = require("agentic.state")

---@return string
local function root()
  return require("agentic.config").root()
end

---@return string
local function active_provider()
  return agent.state.provider or state.get().provider or require("agentic.config").options.provider
end

---@param key string
---@param value any
local function update(key, value)
  state.get().update(key, value)
end

---@param cb fun(result: table?, err: table?)?
---@param result table?
---@param err table?
local function reply(cb, result, err)
  if cb then
    cb(result, err)
  end
end

---@param res table
local function on_agent_ready(res)
  update("server_ready", true)
  update("agent_id", agent.state.provider)
  -- Replace, never merge: a new provider's capabilities stand alone.
  state.get().agent_capabilities = res.agentCapabilities
  state.changed()
end

--- Titles the agent gives the active session are recorded (and shown, unless
--- the user set one).
events.on("session_update", function(data)
  local u = data.update or {}
  if data.updateType == "session_info_update" and type(u.title) == "string" and data.sessionId then
    -- Being named isn't being used: agents also send titles for idle sessions.
    local r = records.get(root(), active_provider(), data.sessionId)
    records.touch(root(), active_provider(), data.sessionId, { title = u.title, updated = r and r.updated })
  end
end)

--- The title to show for one of the active agent's sessions: the user's own
--- (set where the agent can't rename), else `agent_title`.
---@param session_id string
---@param agent_title string?
---@return string?
function M.display_title(session_id, agent_title)
  local r = records.get(root(), active_provider(), session_id)
  return r and r.custom_title or agent_title
end

--- How each session operation works for `provider`'s sessions:
---   * rename: "agent" (`session/set_title`) or "local" (only agentic shows it)
---   * delete: "agent" (`session/delete`), "cli" (Gemini) or nil, with a reason
--- Another provider's sessions can only be renamed locally until it's active.
---@param provider string
---@return { rename: "agent"|"local", delete: "agent"|"cli"|nil, delete_reason: string? }
function M.session_ops(provider)
  local active = provider == active_provider() and agent.is_running()
  local ops = { rename = (active and agent.can("sessionCapabilities.title")) and "agent" or "local" }
  if not active then
    ops.delete_reason = "switch to " .. require("agentic.config").provider_info(provider).name .. " first"
  elseif agent.can("sessionCapabilities.delete") then
    ops.delete = "agent"
  elseif provider == "gemini" then
    ops.delete = "cli"
  elseif provider == "copilot" then
    ops.delete_reason = "delete it with Copilot's own `/session delete` command"
  else
    ops.delete_reason = "the agent can't delete sessions"
  end
  return ops
end

--- The agent stopped on its own (crashed, failed to sign in, killed).
events.on("agent_exit", function(data)
  local st = state.get()
  st.update("server_ready", false)
  st.update("agent_id", nil)
  st.update("session_id", nil)
  st.update("streaming", false)
  local util = require("agentic.util")
  local msg = string.format("The %s agent exited (code %s)", tostring(data.provider), tostring(data.code))
  if data.stderr and data.stderr ~= "" then
    msg = msg .. ":\n" .. data.stderr
  end
  util.notify(msg, vim.log.levels.WARN)
  if st.main_buffer and vim.api.nvim_buf_is_valid(st.main_buffer) then
    require("agentic.ui.render").notice(st.main_buffer, msg, "warn")
  end
end)

--- Starts the provider's agent for the workspace.
---@param provider string
---@param cb? fun(result: table?, err: table?)
function M.init(provider, cb)
  update("provider", provider)
  agent.start(provider, require("agentic.config").root(), function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    on_agent_ready(res)
    reply(cb, { success = true, agentId = provider, agentCapabilities = res.agentCapabilities })
  end)
end

---@return boolean
function M.is_running()
  return agent.is_running()
end

---@param cb? fun(result: table?, err: table?)
function M.list_providers(cb)
  local active = state.get().provider
  local providers = {}
  for _, name in ipairs(require("agentic.config").provider_names()) do
    providers[#providers + 1] = {
      provider = name,
      active = name == active,
      agentId = name == active and state.get().agent_id or nil,
      connected = name == active and agent.is_running(),
    }
  end
  reply(cb, { success = true, providers = providers })
end

--- Stops the current agent and starts `provider`'s.
---@param provider string
---@param cb? fun(result: table?, err: table?)
function M.switch_provider(provider, cb)
  local previous = state.get().provider
  update("provider", provider)
  agent.start(provider, require("agentic.config").root(), function(res, err)
    if err then
      update("provider", previous)
      return reply(cb, nil, err)
    end
    on_agent_ready(res)
    -- Sessions belong to the provider; the active one is gone.
    update("session_id", nil)
    update("session_name", nil)
    update("quota", nil)
    reply(cb, { success = true, agentId = provider, agentCapabilities = res.agentCapabilities })
  end)
end

---@param name? string
---@param cb? fun(result: table?, err: table?)
function M.new_session(name, cb)
  agent.new_session(function(res, err)
    if err then
      return reply(cb, nil, err)
    end
    update("session_id", res.sessionId)
    update("session_name", name)
    update("quota", nil) -- usage is per session
    records.touch(root(), active_provider(), res.sessionId, { prompted = false })
    if name and name ~= "" then
      M.rename_session(res.sessionId, name)
    end
    reply(cb, { success = true, sessionId = res.sessionId })
  end)
end

---@param how "load"|"resume"
---@param session_id string
---@param cb? fun(result: table?, err: table?)
local function open_session(how, session_id, cb)
  agent.open_session(how, session_id, function(res, err)
    if err then
      -- Don't try to continue it automatically again.
      local r = records.get(root(), active_provider(), session_id)
      if r then
        records.touch(root(), active_provider(), session_id, { prompted = false, updated = r.updated })
      end
      return reply(cb, nil, err)
    end
    update("session_id", session_id)
    update("quota", nil) -- usage is per session
    records.touch(root(), active_provider(), session_id)
    reply(cb, res)
  end)
end

---@param session_id string
---@param cb? fun(result: table?, err: table?)
function M.load_session(session_id, cb)
  open_session("load", session_id, cb)
end

---@param session_id string
---@param cb? fun(result: table?, err: table?)
function M.resume_session(session_id, cb)
  open_session("resume", session_id, cb)
end

--- Renames a session: through the agent when it can (`session/set_title`),
--- else only in agentic's record.
---@param session_id string
---@param new_name string
---@param cb? fun(result: table?, err: table?)
---@param provider? string defaults to the active one
function M.rename_session(session_id, new_name, cb, provider)
  provider = provider or active_provider()
  local function done()
    if state.get().session_id == session_id and provider == active_provider() then
      update("session_name", new_name)
    end
    reply(cb, { success = true })
  end
  if M.session_ops(provider).rename == "local" then
    records.touch(root(), provider, session_id, { custom_title = new_name, updated = os.time() })
    return done()
  end
  agent.set_title(session_id, new_name, function(_, err)
    if err then
      return reply(cb, nil, err)
    end
    records.touch(root(), provider, session_id, { title = new_name, custom_title = false })
    done()
  end)
end

--- Deletes one of the active agent's sessions: through the agent, or
--- Gemini's CLI. Other agents can't (see `session_ops`).
---@param session_id string
---@param cb? fun(result: table?, err: table?)
---@param provider? string defaults to the active one
function M.delete_session(session_id, cb, provider)
  provider = provider or active_provider()
  local ops = M.session_ops(provider)
  local function done(err)
    if err then
      return reply(cb, nil, err)
    end
    records.remove(root(), provider, session_id)
    if state.get().session_id == session_id and provider == active_provider() then
      update("session_id", nil)
    end
    reply(cb, { success = true })
  end
  if ops.delete == "agent" then
    agent.delete_session(session_id, function(_, err)
      done(err)
    end)
  elseif ops.delete == "cli" then
    require("agentic.acp.listing").gemini_delete(root(), session_id, function(err)
      done(err and { message = "gemini --delete-session failed: " .. err } or nil)
    end)
  else
    reply(cb, nil, { message = "Can't delete this session: " .. tostring(ops.delete_reason) })
  end
end

--- The running turn. `held` collects messages for it until its prompt is sent
--- (a checkpoint is taken first), then is nil.
---@type { session_id: string, cancelled: boolean, held: fun()[]? }?
local turn

--- Sends a prompt (with its contexts) to the active session; `cb` runs when
--- the turn ends.
---@param prompt string
---@param contexts table[]?
---@param cb? fun(result: table?, err: table?)
function M.ask(prompt, contexts, cb)
  local session_id = state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  local this = { session_id = session_id, cancelled = false, held = {} }
  turn = this
  update("turn_session", session_id)
  update("streaming", true)
  local r = records.get(root(), active_provider(), session_id)
  -- Until the agent names it, the first prompt is the title.
  local title = (r and r.title) or vim.trim(prompt):match("^[^\n]*"):sub(1, 60)
  records.touch(root(), active_provider(), session_id, { prompted = true, title = title })
  local name = state.get().session_name
  if not name or name == "" then
    update("session_name", M.display_title(session_id, title))
  end
  local provider = active_provider()
  local started = vim.uv.hrtime()
  -- The checkpoint is taken before anything is sent, so it holds the tree as
  -- it was before the turn.
  M._checkpoint_turn(session_id, prompt, function()
    require("agentic.acp.content").prompt(prompt, contexts or {}, function(blocks)
      agent.prompt(session_id, blocks, function(res, err)
        if turn == this then
          turn = nil
        end
        update("streaming", false)
        local seconds = (vim.uv.hrtime() - started) / 1e9
        require("agentic.notify").turn_end(seconds, res and res.stopReason, err)
        if err then
          return reply(cb, nil, err)
        end
        require("agentic.stats").on_turn(root(), provider, res, session_id)
        reply(cb, { success = true, stopReason = res.stopReason })
      end)
      local held = this.held or {}
      this.held = nil
      for _, send in ipairs(held) do
        send()
      end
    end)
  end)
end

--- Whether the agent takes messages into a running turn.
---@return boolean
function M.can_steer()
  return agent.can_steer()
end

--- Sends a message into the running turn. `cb`'s `outcome` is:
---   * `injected`: the turn has it
---   * `promptRequired`: no turn could take it, so it should be sent as a prompt
---   * `withdrawn`: the turn was cancelled before the message reached it
---@param prompt string
---@param contexts table[]?
---@param cb? fun(result: { outcome: "injected"|"promptRequired"|"withdrawn" }?, err: table?)
function M.steer(prompt, contexts, cb)
  local this = turn
  if not this or this.cancelled then
    return reply(cb, { outcome = "promptRequired" })
  end
  local function not_taken()
    reply(cb, { outcome = this.cancelled and "withdrawn" or "promptRequired" })
  end
  local function send()
    require("agentic.acp.content").prompt(prompt, contexts or {}, function(blocks)
      if turn ~= this or this.cancelled then
        return not_taken()
      end
      agent.steer(this.session_id, blocks, function(res, err)
        if err or not res then
          return reply(cb, nil, err)
        elseif res.outcome == "promptRequired" then
          return not_taken()
        elseif res.outcome == "failed" then
          return reply(cb, nil, { message = "the agent could not take the message" })
        end
        reply(cb, { outcome = "injected" })
      end)
    end)
  end
  if this.held then
    table.insert(this.held, send)
  else
    send()
  end
end

local turns_since_prune = 0

--- Snapshots every checkout's working tree before a turn (when checkpoints are on and the
--- workspace is a git repository), then calls `cb`, also when it failed.
---@param session_id string
---@param prompt string
---@param cb fun()
function M._checkpoint_turn(session_id, prompt, cb)
  local checkpoints = require("agentic.acp.checkpoints")
  if not checkpoints.options().enabled then
    return cb()
  end
  local here = root()
  async.run(function()
    if not checkpoints.toplevel(here) then
      return cb()
    end
    local ok, err = pcall(function()
      local sha = checkpoints.snapshot_turn(here, { session_id = session_id, prompt = prompt })
      require("agentic.ui.log").debug("Saved checkpoint " .. (sha or "(none)"):sub(1, 8))
      turns_since_prune = turns_since_prune + 1
      if turns_since_prune >= checkpoints.options().prune_every then
        turns_since_prune = 0
        checkpoints.prune(here)
      end
    end)
    if not ok then
      -- git failed: the turn goes ahead without a checkpoint.
      require("agentic.ui.log").warn("Could not save a checkpoint: " .. checkpoints.message(err))
    end
    cb()
  end)
end

---@param question_id string
---@param answer string
---@param cb? fun(result: table?, err: table?)
function M.answer(question_id, answer, cb)
  if require("agentic.acp.questions").answer(question_id, answer) then
    reply(cb, { success = true })
  else
    reply(cb, nil, { message = "No pending question " .. tostring(question_id) })
  end
end

---@class Agentic.api.list_opts
---@field all boolean? -- every agent's sessions, not only the active agent's
---@field ask_agents boolean? -- also start each other installed agent and ask it (implies `all`)

--- The workspace's sessions, each `{ sessionId, title, updatedAt, provider,
--- prompted, sources, usedAt }` (`usedAt`: when agentic last opened or prompted
--- it, nil when only the agent knows it). The active agent is asked live (`session/list`);
--- other agents' sessions come from agentic's record, or from the agents
--- themselves with `ask_agents`. User-set titles win.
---@param opts Agentic.api.list_opts?
---@param cb? fun(result: table?, err: table?)
function M.list_sessions(opts, cb)
  opts = type(opts) == "table" and opts or {}
  local all = opts.all or opts.ask_agents
  local here = root()
  local active = active_provider()

  ---@type table<string, table>
  local merged = {}
  local order = {}
  ---@param provider string
  ---@param raw table
  ---@param source string
  local function add(provider, raw, source)
    local id = raw.sessionId or raw.id
    if type(id) ~= "string" then
      return
    end
    local k = provider .. "\t" .. id
    local e = merged[k]
    if not e then
      e = { sessionId = id, provider = provider, sources = {} }
      merged[k] = e
      order[#order + 1] = k
    end
    e.sources[#e.sources + 1] = source
    local title = raw.title ~= vim.NIL and raw.title or nil
    if title and title ~= "" and (source ~= "record" or not e.title) then
      e.title = title
    end
    local updated = raw.updatedAt ~= vim.NIL and raw.updatedAt or nil
    if updated and (not e.updatedAt or source ~= "record") then
      e.updatedAt = updated
    end
  end

  local function finish(err)
    for _, r in ipairs(records.list(here, not all and active or nil)) do
      add(r.provider, { sessionId = r.id, title = records.title(r), updatedAt = r.updated }, "record")
    end
    local list = {}
    for _, k in ipairs(order) do
      local e = merged[k]
      local r = records.get(here, e.provider, e.sessionId)
      if r and r.custom_title then
        e.title = r.custom_title
      end
      -- Sessions agentic made and never prompted can't always be reopened.
      e.prompted = not r or r.prompted ~= false
      e.usedAt = r and r.updated
      list[#list + 1] = e
    end
    update("sessions", list)
    reply(cb, { success = true, sessions = list, error = err })
  end

  local pending = 1
  local errors = {}
  local function step()
    pending = pending - 1
    if pending == 0 then
      finish(#errors > 0 and table.concat(errors, "; ") or nil)
    end
  end

  if opts.ask_agents then
    local listing = require("agentic.acp.listing")
    for _, provider in ipairs(require("agentic.config").provider_names()) do
      if provider ~= active and provider ~= "echo" then
        local cmd = agent.command(provider)
        if cmd and vim.fn.executable(cmd[1]) == 1 then
          pending = pending + 1
          listing.probe(provider, here, function(sessions, err)
            if sessions then
              for _, raw in ipairs(sessions) do
                add(provider, raw, "agent")
              end
            elseif err ~= "can't list sessions" then
              errors[#errors + 1] = provider .. ": " .. tostring(err)
            end
            step()
          end)
        end
      end
    end
  end

  if agent.is_running() and agent.can("sessionCapabilities.list") then
    agent.list_sessions(function(sessions, err)
      for _, raw in ipairs(sessions or {}) do
        add(active, raw, "agent")
      end
      if err then
        errors[#errors + 1] = active .. ": " .. tostring(err.message)
      end
      step()
    end)
  elseif opts.ask_agents and active == "gemini" then
    require("agentic.acp.listing").gemini_list(here, function(sessions, err)
      for _, raw in ipairs(sessions or {}) do
        add(active, raw, "agent")
      end
      if err then
        errors[#errors + 1] = "gemini: " .. tostring(err)
      end
      step()
    end)
  else
    step()
  end
end

---@param session_id? string
---@param cb? fun(result: table?, err: table?)
function M.list_config_options(session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  local options = agent.config_options(session_id)
  update("config_options", options)
  reply(cb, { success = true, sessionId = session_id, configOptions = options })
end

---@param option_id string
---@param value string|boolean
---@param session_id? string
---@param cb? fun(result: table?, err: table?)
function M.set_config_option(option_id, value, session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  agent.set_config_option(session_id, option_id, value, function(options, err)
    if err then
      return reply(cb, nil, err)
    end
    update("config_options", options)
    reply(cb, { success = true, configOptions = options })
  end)
end

--- Runs `fn` (which uses the git checkpoint functions) in a coroutine and
--- replies with what it returns, or with its error.
---@param cb? fun(result: table?, err: table?)
---@param fn fun(checkpoints: Agentic.acp.checkpoints, root: string): table
local function with_checkpoints(cb, fn)
  local checkpoints = require("agentic.acp.checkpoints")
  local here = root()
  async.run(function()
    local ok, result = pcall(fn, checkpoints, here)
    if ok then
      reply(cb, vim.tbl_extend("keep", result, { success = true }))
    else
      reply(cb, nil, { message = checkpoints.message(result) })
    end
  end)
end

--- A checkout as the UI needs it. `workspace` is the folder in it that
--- corresponds to the configured root, which may be below the repository's.
---@class Agentic.api.checkout
---@field root string its top folder
---@field workspace string
---@field name string
---@field current boolean whether the configured root is in it

---@param checkpoints Agentic.acp.checkpoints
---@param here string
---@param checkout Agentic.acp.Checkout
---@return Agentic.api.checkout
local function describe(checkpoints, here, checkout)
  local top = checkpoints.toplevel(here) --[[@as string]]
  local path = (vim.uv.fs_realpath(here) or here):gsub("/+$", "")
  local below = vim.startswith(path, top .. "/") and path:sub(#top + 1) or ""
  local workspace = checkout.path .. below
  return {
    root = checkout.path,
    workspace = vim.fn.isdirectory(workspace) == 1 and workspace or checkout.path,
    name = checkout.name,
    current = checkout.path == top,
  }
end

--- The checkouts of the workspace's repository: the main one and its git
--- worktrees. Empty outside a git repository.
---@param cb? fun(result: table?, err: table?) `{ checkouts: Agentic.api.checkout[] }`
function M.checkouts(cb)
  with_checkpoints(cb, function(checkpoints, here)
    local list = checkpoints.toplevel(here) and checkpoints.checkouts(here) or {}
    return {
      checkouts = vim.tbl_map(function(c)
        return describe(checkpoints, here, c)
      end, list),
    }
  end)
end

--- One checkout's checkpoints, newest first. `enabled` is false when
--- checkpoints are off or the workspace isn't a git repository (`reason` says
--- which).
---@param session_id string?
---@param limit integer?
---@param cb? fun(result: table?, err: table?)
---@param checkout string? its folder (default: the workspace's)
function M.list_checkpoints(session_id, limit, cb, checkout)
  with_checkpoints(cb, function(checkpoints, here)
    here = checkout or here
    if not checkpoints.options().enabled then
      return { enabled = false, reason = "Checkpoints are off (`checkpoints.enabled`)", checkpoints = {} }
    end
    local top = checkpoints.toplevel(here)
    if not top then
      return { enabled = false, reason = "Checkpoints need a git repository", checkpoints = {} }
    end
    local list = checkpoints.list(here, { session_id = session_id, limit = limit })
    return { enabled = true, root = top, checkpoints = list }
  end)
end

--- The checkout checkpoint `sha` is of. `alone` is true when the repository
--- has no other; `unlabelled` when the checkpoint predates worktree support, so
--- its checkout is assumed to be the main one.
---@param sha string
---@param cb? fun(result: table?, err: table?) an `Agentic.api.checkout` with those fields
function M.checkpoint_checkout(sha, cb)
  with_checkpoints(cb, function(checkpoints, here)
    local owner, c = checkpoints.owner(here, sha)
    return vim.tbl_extend("error", describe(checkpoints, here, owner), {
      alone = #checkpoints.checkouts(here) == 1,
      unlabelled = c.worktree == nil,
    })
  end)
end

--- The files that differ between checkpoint `sha` and its checkout's working
--- tree.
---@param sha string
---@param cb? fun(result: table?, err: table?) `files`, and the fields of `Agentic.api.checkout`
function M.checkpoint_changes(sha, cb)
  with_checkpoints(cb, function(checkpoints, here)
    local owner = checkpoints.owner(here, sha)
    return vim.tbl_extend("error", describe(checkpoints, here, owner), { files = checkpoints.changes(owner.path, sha) })
  end)
end

--- What changed since the turn checkpoint `sha` was taken for, in every
--- checkout that did.
---@param sha string
---@param cb? fun(result: table?, err: table?) `changed`: `Agentic.api.checkout`s with `sha` and `files`
function M.turn_changes(sha, cb)
  with_checkpoints(cb, function(checkpoints, here)
    local changed = {}
    for _, t in ipairs(checkpoints.turn_changes(here, sha)) do
      if #t.files > 0 then
        changed[#changed + 1] =
          vim.tbl_extend("error", describe(checkpoints, here, t.checkout), { sha = t.sha, files = t.files })
      end
    end
    return { changed = changed }
  end)
end

--- A file as it was at checkpoint `sha` (`content` nil when it didn't exist).
---@param sha string
---@param path string relative to the repository root
---@param cb? fun(result: table?, err: table?)
function M.checkpoint_file(sha, path, cb)
  with_checkpoints(cb, function(checkpoints, here)
    return checkpoints.file_at(here, sha, path)
  end)
end

--- Restores checkpoint `sha`'s checkout (or `paths` in it), after recording a
--- backup checkpoint. Refused while a turn runs.
---@param sha string
---@param paths string[]?
---@param cb? fun(result: table?, err: table?)
function M.restore_checkpoint(sha, paths, cb)
  if state.get().streaming then
    return reply(cb, nil, { message = "A turn is in progress; cancel it before restoring" })
  end
  local session_id = state.get().session_id
  with_checkpoints(cb, function(checkpoints, here)
    local owner = checkpoints.owner(here, sha)
    return checkpoints.restore(owner.path, sha, { paths = paths, session_id = session_id })
  end)
end

--- Cancels the session's running turn; the pending `ask` then completes.
---@param session_id? string defaults to the active session
---@param cb? fun(result: table?, err: table?)
function M.cancel_turn(session_id, cb)
  session_id = session_id or state.get().session_id
  if not session_id then
    return reply(cb, nil, { message = "No active session" })
  end
  if turn and turn.session_id == session_id then
    turn.cancelled = true
  end
  agent.cancel(session_id)
  reply(cb, { success = true })
end

--- Stops the agent.
---@param cb? fun(result: table?, err: table?)
function M.dispose(cb)
  agent.stop()
  local st = state.get()
  st.update("server_ready", false)
  st.update("agent_id", nil)
  st.update("session_id", nil)
  st.update("streaming", false)
  reply(cb, { success = true })
end

--- The UI's answer to a `terminal` event.
---@param request_id string
---@param response table? `{ request, params }`
---@param err table?
function M.terminal_response(request_id, response, err)
  require("agentic.acp.terminal").respond(request_id, response, err)
end

return M

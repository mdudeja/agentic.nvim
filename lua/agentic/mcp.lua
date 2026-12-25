--- MCP through mcphub.nvim (7.2+). Sessions get mcphub's Neovim bridge: a stdio
--- MCP server the agent starts, which relays to this Neovim over a private
--- socket. It serves every server mcp-hub runs, plus mcphub's editor tools, and
--- follows mcp-hub when it restarts or the workspace changes. Optional: without
--- mcphub, sessions get no MCP servers.
---@class Agentic.mcp
local M = {}

---@class Agentic.config.mcphub
---@field enabled boolean? -- give sessions mcphub's bridge (and start mcphub, unless your own spec set it up)
---@field port integer? -- where the global mcp-hub listens
---@field wait_ms integer? -- how long an agent's first tool listing waits for a starting mcp-hub
---@field opts table? -- merged over the options agentic passes to mcphub's setup()

---@return Agentic.config.mcphub
local function options()
  local opts = require("agentic.config").options or {}
  if opts.mcphub == false then
    return { enabled = false }
  end
  return opts.mcphub or {}
end

---@return boolean
function M.enabled()
  return options().enabled ~= false
end

--- mcphub, when it's installed and has the bridge.
---@return table? mcphub, string? err
function M.hub()
  local ok, mcphub = pcall(require, "mcphub")
  if not ok then
    return nil, "mcphub.nvim is not installed"
  end
  if not mcphub.acp_server then
    return nil, "mcphub.nvim is too old: agentic needs 7.2 or later (`:Lazy update mcphub.nvim`)"
  end
  return mcphub
end

--- The options agentic passes to mcphub's setup(): the bundled mcp-hub when
--- it's built (else the one on PATH), project configs on, plus `opts`.
---@return table
function M.hub_options()
  local o = options()
  local opts = {
    port = o.port or 37373,
    -- Off by default in mcphub 7; it asks before using a project's file.
    workspace = { enabled = true },
    bridge = { startup_wait_ms = o.wait_ms or 5000 },
  }
  local ok, utils = pcall(require, "mcphub.utils")
  if ok and utils.get_bundled_mcp_path and vim.uv.fs_stat(utils.get_bundled_mcp_path()) then
    opts.use_bundled_binary = true
  end
  return vim.tbl_deep_extend("force", opts, o.opts or {})
end

-- WORKAROUND for mcp-hub 5.1.0, which never starts its idle shutdown timer: a
-- dropped client is removed on the request's `error`, so its `close` handler
-- sees nothing to do. Without this, each project's hub (and its MCP servers)
-- outlives Neovim. Remove `stop_idle_hubs` and `watch_hubs` once that's fixed:
-- https://github.com/ravitemer/mcphub.nvim/issues/304

--- Ports of the local hubs this Neovim has connected to.
---@type table<integer, true>
local visited = {}

--- Stops the visited hubs nothing else is connected to. Runs while Neovim
--- exits, so it waits at most `HEALTH_TIMEOUT_MS`; a hub that doesn't answer in
--- time is left alone.
local HEALTH_TIMEOUT_MS = 300
local function stop_idle_hubs()
  local st = package.loaded["mcphub"].get_state()
  local current = st.hub_instance and st.hub_instance.ready and st.current_hub and st.current_hub.port
  local state_home = vim.env.XDG_STATE_HOME
  if not state_home or state_home == "" then
    state_home = vim.fs.joinpath(vim.uv.os_homedir(), ".local", "state")
  end
  local requests = {}
  for port in pairs(visited) do
    -- mcphub's own credential for the hub, read by curl.
    local auth = vim.fs.joinpath(state_home, "mcp-hub", "auth", port .. ".header")
    local ok, request = pcall(vim.system, {
      "curl", "--silent", "--fail", "--noproxy", "*", "--max-time", tostring(HEALTH_TIMEOUT_MS / 1000),
      "--header", "@" .. auth, ("http://127.0.0.1:%d/api/health"):format(port),
    }, { text = true })
    requests[port] = ok and request or nil
  end
  for port, request in pairs(requests) do
    local res = request:wait(HEALTH_TIMEOUT_MS + 100)
    local ok, health = pcall(vim.json.decode, res.code == 0 and res.stdout or "")
    if ok and type(health) == "table" and health.server_id == "mcp-hub" then
      local editors, clients = health.activeClients, vim.tbl_get(health, "mcpEndpoint", "activeClients")
      local pid = vim.tbl_get(health, "workspaces", "allActive", tostring(port), "pid")
      local own = port == current and 1 or 0
      -- Only when both counts are known and nobody else is there.
      if type(pid) == "number" and type(editors) == "number" and editors <= own and clients == 0 then
        vim.uv.kill(pid, "sigterm")
      end
    end
  end
end

--- Notes the hubs this Neovim uses, and stops the idle ones when it exits.
---@param mcphub table
local function watch_hubs(mcphub)
  mcphub.on("servers_updated", function()
    local st = mcphub.get_state()
    local port = st.hub_instance and st.hub_instance.ready and st.current_hub and tonumber(st.current_hub.port)
    if port then
      visited[port] = true
    end
  end)
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("AgenticMcp", { clear = true }),
    callback = function()
      pcall(stop_idle_hubs)
    end,
  })
end

--- Starts mcphub unless it's disabled, not usable, or already set up (by the
--- user's own spec, say). Called from agentic's setup().
function M.setup()
  if not M.enabled() then
    return
  end
  local mcphub = M.hub()
  if not mcphub or mcphub.get_state().setup_state ~= "not_started" then
    return
  end
  local opts = M.hub_options()
  if not opts.use_bundled_binary and not opts.cmd and not opts.server_url and vim.fn.executable("mcp-hub") ~= 1 then
    require("agentic.ui.log").debug("mcp-hub is not built (`:Lazy build mcphub.nvim`); MCP is off")
    return
  end
  if not opts.server_url then
    -- Before setup(): on exit, this has to run ahead of mcphub's own cleanup,
    -- while our connection still counts.
    watch_hubs(mcphub)
  end
  mcphub.setup(opts)
end

local said_off = false

--- The MCP servers for a new or reopened session: mcphub's bridge, or none.
--- Doesn't wait for mcp-hub: the bridge does, when the agent lists its tools.
---@return table[]
function M.servers()
  if not M.enabled() then
    return {}
  end
  local mcphub, err = M.hub()
  if mcphub then
    if mcphub.get_state().setup_state == "not_started" then
      err = "mcphub isn't set up (see `:checkhealth agentic`)"
    else
      local server
      server, err = mcphub.acp_server()
      if server then
        said_off = false
        return { server }
      end
    end
  end
  if not said_off then
    said_off = true
    -- mcphub is optional; only a present but unusable one is worth a warning.
    local log = require("agentic.ui.log")
    local say = package.loaded["mcphub"] and log.warn or log.info
    say("Sessions start without MCP: " .. tostring(err))
  end
  return {}
end

return M

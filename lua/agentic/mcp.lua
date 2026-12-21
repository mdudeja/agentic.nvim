--- MCP through mcphub.nvim: mcp-hub serves every configured MCP server at one
--- HTTP endpoint (`http://localhost:<port>/mcp`), which is passed to each
--- session the agent starts. Optional: without mcphub, or while mcp-hub isn't
--- answering, sessions get no MCP servers.
---@class Agentic.mcp
local M = {}

---@class Agentic.config.mcphub
---@field enabled boolean? -- pass mcphub's endpoint to sessions (and start mcphub when agentic set it up)
---@field port integer? -- where mcp-hub listens
---@field runner string? -- runs the bundled mcp-hub (and installs it, see `agentic.deps`)
---@field mcp_hub_version string? -- pinned for the bundled install
---@field wait_ms integer? -- how long a new session waits for a starting mcp-hub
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

---@return table? mcphub's state, when the plugin is installed
local function hub_state()
  local ok, mcphub = pcall(require, "mcphub")
  return ok and mcphub.get_state and mcphub.get_state() or nil
end

--- The port of the hub mcphub is connected to: a workspace hub's own port in a project
--- with its own mcphub config, else the global hub's.
---@return integer
function M.port()
  local st = hub_state()
  local port = st and st.current_hub and st.current_hub.port
  if type(port) ~= "number" then
    port = st and st.config and st.config.port
  end
  return type(port) == "number" and port or options().port or 37373
end

---@return string
function M.endpoint()
  return ("http://localhost:%d/mcp"):format(M.port())
end

--- The options agentic passes to mcphub's setup(): the bundled mcp-hub run
--- with `runner` when both exist (else mcphub's own defaults), plus `opts`.
---@return table
function M.hub_options()
  local o = options()
  local opts = { port = o.port or 37373 }
  local ok, utils = pcall(require, "mcphub.utils")
  local runner = o.runner or "bun"
  if ok and utils.get_bundled_mcp_path then
    local bin = utils.get_bundled_mcp_path()
    if vim.uv.fs_stat(bin) and vim.fn.executable(runner) == 1 then
      opts.use_bundled_binary = true
      opts.cmd = runner
      opts.cmdArgs = { bin }
    end
  end
  return vim.tbl_deep_extend("force", opts, o.opts or {})
end

--- Starts mcphub unless it's disabled, not installed, or already set up (by
--- the user's own spec, say). Called from agentic's setup().
function M.setup()
  if not M.enabled() then
    return
  end
  local ok, mcphub = pcall(require, "mcphub")
  if not ok then
    return
  end
  local st = mcphub.get_state()
  if st.setup_state ~= "not_started" then
    return
  end
  local opts = M.hub_options()
  if not opts.use_bundled_binary and vim.fn.executable("mcp-hub") ~= 1 then
    require("agentic.ui.log").debug("mcp-hub is not built (`:Lazy build mcphub.nvim`); MCP is off")
    return
  end
  mcphub.setup(opts)
end

--- Whether something accepts connections on localhost:`port`.
---@param port integer
---@param cb fun(open: boolean)
local function probe(port, cb)
  local tcp = vim.uv.new_tcp()
  if not tcp then
    return cb(false)
  end
  local done = false
  local timer = vim.uv.new_timer()
  local function finish(open)
    if done then
      return
    end
    done = true
    if timer then
      timer:stop()
      timer:close()
    end
    if not tcp:is_closing() then
      tcp:close()
    end
    vim.schedule(function()
      cb(open)
    end)
  end
  if timer then
    timer:start(1000, 0, function()
      finish(false)
    end)
  end
  local ok = pcall(tcp.connect, tcp, "127.0.0.1", port, function(err)
    finish(not err)
  end)
  if not ok then
    finish(false)
  end
end

--- Whether mcphub is still on its way up (then it's worth waiting for).
---@return boolean
local function starting()
  local st = hub_state()
  if not st then
    return false
  end
  if st.setup_state == "in_progress" then
    return true
  end
  local hub = st.setup_state == "completed" and st.hub_instance
  return hub and not hub.ready and st.server_state and st.server_state.state ~= "error" or false
end

local said_off = false

--- The MCP servers for a new or reopened session: mcphub's endpoint when it
--- answers (waiting up to `wait_ms` for one that is starting), else none.
---@param can_http boolean the agent supports HTTP MCP servers
---@param cb fun(servers: table[])
function M.servers(can_http, cb)
  if not M.enabled() or not can_http then
    return cb({})
  end
  local port = M.port()
  local deadline = vim.uv.now() + (options().wait_ms or 5000)
  local function try()
    probe(port, function(open)
      if open then
        said_off = false
        return cb({ { type = "http", name = "mcphub", url = M.endpoint(), headers = {} } })
      end
      if starting() and vim.uv.now() < deadline then
        vim.defer_fn(try, 200)
        return
      end
      if not said_off then
        said_off = true
        require("agentic.ui.log").info("mcphub isn't answering on " .. M.endpoint() .. "; sessions start without MCP")
      end
      cb({})
    end)
  end
  try()
end

return M

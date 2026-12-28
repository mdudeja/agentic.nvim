--- `:AgenticDashboard`: runs the dashboard of the `issues` skill for the
--- workspace and opens it in the browser. It keeps running in the background,
--- so opening it again only opens the page, and it stops with Neovim.
---@class Agentic.dashboard
local M = {}

local util = require("agentic.util")

---@class Agentic.dashboard.server
---@field process vim.SystemObj
---@field address string? -- nil until the script has printed it
---@field stopping boolean?

--- Running dashboards, by workspace root.
---@type table<string, Agentic.dashboard.server>
local servers = {}

---@param address string
local function browse(address)
  local _, err = vim.ui.open(address)
  util.notify("Dashboard: " .. address .. (err and " (could not open a browser)" or ""))
end

--- Opens the workspace's dashboard, starting it first when it isn't running.
function M.open()
  local root = require("agentic.config").root()
  local running = servers[root]
  if running then
    if running.address then
      browse(running.address)
    end
    return
  end

  local skill = require("agentic.skills").find("issues", true)
  local script = skill and vim.fs.joinpath(skill, "scripts", "issues.py")
  if not script or vim.fn.filereadable(script) == 0 then
    local message = "The dashboard comes with the `issues` skill, from github.com/mdudeja/agentic-skills. "
      .. "Add that repo to `skills.sources`, then pick it in `:AgenticSkills adopt`"
    return util.notify(message, vim.log.levels.WARN)
  end

  local server = {} ---@type Agentic.dashboard.server
  local output = ""
  local cmd = { "python3", script, "dashboard", "--no-open" }
  local ok, result = pcall(vim.system, cmd, {
    cwd = root,
    text = true,
    stdout = function(_, data)
      output = output .. (data or "")
      local address = not server.address and output:match("(http://%S+)%s")
      if address then
        server.address = address
        vim.schedule(function()
          browse(address)
        end)
      end
    end,
  }, function(res)
    vim.schedule(function()
      if servers[root] == server then
        servers[root] = nil
      end
      if not server.stopping then
        local reason = vim.trim(res.stderr or "")
        reason = reason ~= "" and reason or ("exited with code " .. res.code)
        util.notify("The dashboard stopped: " .. reason, vim.log.levels.ERROR)
      end
    end)
  end)
  if not ok then
    return util.notify("Could not start the dashboard: " .. tostring(result), vim.log.levels.ERROR)
  end
  server.process = result
  servers[root] = server
end

--- Stops every dashboard started here.
---@return integer count how many were running
function M.stop()
  local count = 0
  for root, server in pairs(servers) do
    server.stopping = true
    server.process:kill("sigterm")
    servers[root] = nil
    count = count + 1
  end
  return count
end

return M

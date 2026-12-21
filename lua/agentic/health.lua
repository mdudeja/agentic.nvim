local M = {}

M.check = function()
  local version = require("agentic.version")

  vim.health.start("agentic.nvim")
  vim.health.info("Version: " .. version.string)

  if vim.fn.has("nvim-" .. version.min_nvim) == 1 then
    vim.health.ok("Neovim " .. tostring(vim.version()) .. " >= " .. version.min_nvim)
  else
    vim.health.error("Neovim " .. version.min_nvim .. "+ is required, found " .. tostring(vim.version()))
  end

  local config = require("agentic.config")
  local agent = require("agentic.acp.agent")
  local active = (config.options or {}).provider
  for _, provider in ipairs(vim.fn.sort(config.provider_names())) do
    local cmd = agent.command(provider)
    local exe = cmd and cmd[1]
    local label = string.format("%s%s", config.provider_info(provider).name, provider == active and " (default)" or "")
    if cmd and exe and vim.fn.executable(exe) == 1 then
      vim.health.ok(string.format("%s: %s", label, table.concat(cmd, " ")))
    elseif provider == active then
      vim.health.error(string.format("%s: `%s` not found on PATH", label, tostring(exe)))
    else
      vim.health.info(string.format("%s: `%s` not installed", label, tostring(exe)))
    end
  end

  if pcall(require, "snacks") then
    vim.health.ok("snacks.nvim found")
  else
    vim.health.warn("snacks.nvim not found; falling back to vim.ui.select / vim.ui.input")
  end

  local mcp = require("agentic.mcp")
  vim.health.start("agentic.nvim: MCP (mcphub)")
  if not mcp.enabled() then
    vim.health.info("Off (`mcphub = false`)")
  elseif not pcall(require, "mcphub") then
    vim.health.warn("mcphub.nvim is not installed: sessions start without MCP servers")
  else
    local opts = mcp.hub_options()
    if opts.use_bundled_binary then
      vim.health.ok(("Bundled mcp-hub, run with %s: %s"):format(opts.cmd, opts.cmdArgs[1]))
    elseif vim.fn.executable("mcp-hub") == 1 then
      vim.health.ok("mcp-hub on PATH: " .. vim.fn.exepath("mcp-hub"))
    else
      vim.health.warn("mcp-hub is not built: run `:Lazy build mcphub.nvim` (needs `bun`)")
    end
    local st = require("mcphub").get_state()
    local hub = st.hub_instance
    if hub and hub.ready then
      vim.health.ok("mcp-hub is running; sessions get " .. mcp.endpoint())
    elseif st.setup_state == "in_progress" or st.setup_state == "completed" then
      vim.health.info("mcp-hub is starting; sessions get " .. mcp.endpoint() .. " once it answers")
    elseif st.setup_state == "failed" then
      vim.health.warn("mcphub's setup failed (see `:MCPHub`): sessions start without MCP servers")
    else
      vim.health.info("mcphub isn't set up yet; agentic's setup() starts it")
    end
  end

  vim.health.start("agentic.nvim: setup")
  if require("agentic").did_setup then
    vim.health.ok("setup() has been called")
  else
    vim.health.warn("setup() has not been called")
  end
end

return M

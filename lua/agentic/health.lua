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

  local indexer = require("agentic.indexer").command()[1]
  if vim.fn.executable(indexer) == 1 then
    vim.health.ok("agentic-indexer found (`:AgenticChanges`)")
  else
    vim.health.info(("`%s` not installed (optional): `:AgenticChanges` is unavailable"):format(indexer))
  end

  local mcp = require("agentic.mcp")
  vim.health.start("agentic.nvim: MCP (mcphub)")
  if not mcp.enabled() then
    vim.health.info("Off (`mcphub = false`)")
  elseif not mcp.hub() then
    vim.health.warn("Sessions start without MCP servers: " .. select(2, mcp.hub()))
  else
    local opts = mcp.hub_options()
    if opts.use_bundled_binary then
      vim.health.ok("Bundled mcp-hub: " .. require("mcphub.utils").get_bundled_mcp_path())
    elseif vim.fn.executable("mcp-hub") == 1 then
      vim.health.ok("mcp-hub on PATH: " .. vim.fn.exepath("mcp-hub"))
    else
      vim.health.warn("mcp-hub is not built: run `:Lazy build mcphub.nvim` (needs Node.js 22+ and npm)")
    end
    local st = require("mcphub").get_state()
    local hub = st.hub_instance
    if hub and hub.ready then
      vim.health.ok("mcp-hub is running; sessions reach it through this Neovim")
    elseif st.setup_state == "in_progress" or st.setup_state == "completed" then
      vim.health.info("mcp-hub isn't up (starting, or see `:MCPHub`); sessions get its tools once it is")
    elseif st.setup_state == "failed" then
      vim.health.warn("mcphub's setup failed (see `:MCPHub`): sessions only get mcphub's editor tools")
    else
      vim.health.info("mcphub isn't set up yet; agentic's setup() starts it")
    end
  end

  vim.health.start("agentic.nvim: secrets")
  local secrets = require("agentic.secrets")
  local commands = 0
  for provider, info in vim.spairs(config.options.providers or {}) do
    for name, value in vim.spairs(info.env or {}) do
      if secrets.is_spec(value) then
        commands = commands + 1
        vim.health.info(("%s: %s comes from `%s` when the agent starts"):format(provider, name, value.cmd[1]))
      end
    end
  end
  if commands == 0 then
    vim.health.info("No secret commands configured (`providers.<name>.env = { KEY = { cmd = { ... } } }`)")
  end
  local leaked = secrets.leaked_env()
  if #leaked > 0 then
    vim.health.warn(
      "Credential-like variables in Neovim's environment (every agent and its shell commands inherit them): "
        .. table.concat(leaked, ", ")
    )
  else
    vim.health.ok("No credential-like variables in Neovim's environment")
  end
  local servers = vim.fs.joinpath(vim.env.XDG_CONFIG_HOME or vim.fs.joinpath(vim.env.HOME or "~", ".config"), "mcphub", "servers.json")
  local hits = secrets.scan_file(servers)
  if #hits > 0 then
    vim.health.warn(
      ("%s has literal-looking keys on line(s) %s: use `${cmd: ...}` instead"):format(servers, table.concat(hits, ", "))
    )
  end

  vim.health.start("agentic.nvim: skills")
  local skills = require("agentic.skills")
  local list = skills.list()
  vim.health.info(("%d skill%s in %s"):format(#list, #list == 1 and "" or "s", skills.dir()))
  local problems = 0
  for _, st in ipairs(skills.status()) do
    if st.state == "conflict" then
      problems = problems + 1
      vim.health.warn(("%s: %s exists and isn't agentic's link"):format(st.provider, st.target))
    elseif st.state == "missing" then
      problems = problems + 1
      vim.health.info(("%s: %s isn't linked yet (`:AgenticSkills sync`)"):format(st.provider, st.skill))
    end
  end
  if #list > 0 and problems == 0 then
    vim.health.ok("All skills linked for the installed agents")
  end

  vim.health.start("agentic.nvim: setup")
  if require("agentic").did_setup then
    vim.health.ok("setup() has been called")
  else
    vim.health.warn("setup() has not been called")
  end
end

return M

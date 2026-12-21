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

  if require("agentic").did_setup then
    vim.health.ok("setup() has been called")
  else
    vim.health.warn("setup() has not been called")
  end
end

return M

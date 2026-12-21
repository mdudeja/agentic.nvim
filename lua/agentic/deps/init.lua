-- Completion, snippets, autopairs and Copilot NES are editor preferences and
-- belong to the user's config (e.g. nvimine). Only agentic's own needs live here.

--- Installs mcp-hub into mcphub's bundled dir with bun (upstream's
--- `bundled_build.lua` uses npm). Produces
--- `bundled/mcp-hub/node_modules/.bin/mcp-hub`, the path mcphub's
--- `use_bundled_binary` looks for.
---@param plugin { dir: string }
local function build_mcp_hub(plugin)
  local defaults = require("agentic.config").defaults().mcphub or {}
  local runner = defaults.runner or "bun"
  if vim.fn.executable(runner) ~= 1 then
    error("agentic: `" .. runner .. "` is needed to build mcp-hub")
  end
  local dir = vim.fs.joinpath(plugin.dir, "bundled", "mcp-hub")
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")
  for _, cmd in ipairs({
    { runner, "init", "-y" },
    { runner, "add", "mcp-hub@" .. (defaults.mcp_hub_version or "4.2.1") },
  }) do
    -- lazy.nvim runs build steps in its own task; waiting here is expected.
    local res = vim.system(cmd, { cwd = dir, text = true }):wait()
    if res.code ~= 0 then
      error(("agentic: `%s` failed: %s"):format(table.concat(cmd, " "), res.stderr))
    end
  end
end

return {
  {
    -- Powers the Agentic context pickers and prompts.
    "folke/snacks.nvim",
    priority = 1000,
    lazy = false,
    opts = {},
  },
  {
    -- MCP for every agent (see `mcphub` in the config). No `opts`/`config`:
    -- agentic's setup() calls mcphub's setup().
    "ravitemer/mcphub.nvim",
    lazy = true,
    dependencies = { "nvim-lua/plenary.nvim" },
    build = build_mcp_hub,
  },

  -- -------------------------------------------------------------------------
  -- agentic.nvim integrations. `optional = true`: each only applies when the
  -- plugin is installed by some other spec.
  -- -------------------------------------------------------------------------
  {
    -- `@` mentions in the composer.
    "saghen/blink.cmp",
    optional = true,
    opts = function(_, opts)
      opts.sources = opts.sources or {}
      opts.sources.providers = opts.sources.providers or {}
      opts.sources.providers.agentic = { name = "Agentic", module = "agentic.cmp.blink" }
      opts.sources.per_filetype = opts.sources.per_filetype or {}
      opts.sources.per_filetype.agentic_input = { "agentic", "buffer" }

      -- In the composer the menu opens by itself only for `@` mentions and
      -- leading `/` commands; elsewhere the user's setting applies.
      opts.completion = opts.completion or {}
      opts.completion.menu = opts.completion.menu or {}
      local auto_show = opts.completion.menu.auto_show
      opts.completion.menu.auto_show = function(ctx, items)
        if vim.bo.filetype == "agentic_input" then
          return require("agentic.cmp.blink").auto_show()
        end
        if type(auto_show) == "function" then
          return auto_show(ctx, items)
        end
        return auto_show ~= false
      end
    end,
  },
  {
    -- Renders markdown files, and the transcript (`markdown = true`, the
    -- default).
    "MeanderingProgrammer/render-markdown.nvim",
    optional = true,
    ft = { "markdown", "agentic" },
    opts = function(_, opts)
      opts.file_types = opts.file_types or { "markdown" }
      if not vim.tbl_contains(opts.file_types, "agentic") then
        table.insert(opts.file_types, "agentic")
      end
    end,
  },
  {
    -- Transcript + composer as a right-hand sidebar.
    "folke/edgy.nvim",
    optional = true,
    opts = function(_, opts)
      opts.right = opts.right or {}
      -- Bars come from lualine's `agentic` extension (or agentic's fallback).
      table.insert(opts.right, { ft = "agentic", title = "Agentic", size = { width = 0.33 }, wo = { winbar = false } })
      table.insert(opts.right, { ft = "agentic_input", title = "Prompt", size = { height = 0.2 }, wo = { winbar = false } })
      return opts
    end,
  },
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      opts.extensions = opts.extensions or {}
      if not vim.tbl_contains(opts.extensions, "agentic") then
        table.insert(opts.extensions, "agentic")
      end
      -- The extension draws the agentic windows' bars; don't hide them.
      local disabled = vim.tbl_get(opts, "options", "disabled_filetypes", "statusline")
      if type(disabled) == "table" then
        opts.options.disabled_filetypes.statusline = vim.tbl_filter(function(ft)
          return ft ~= "agentic" and ft ~= "agentic_input"
        end, disabled)
      end
    end,
  },
  {
    "folke/which-key.nvim",
    optional = true,
    opts = function(_, opts)
      opts.spec = opts.spec or {}
      table.insert(opts.spec, { "<leader>a", group = "agentic" })
    end,
  },
}

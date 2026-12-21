---@class Agentic.config.provider_info
---@field name string
---@field icon string
---@field cmd string[]? -- command that starts the agent (ACP over stdio); overrides the built-in one
---@field env table<string, string>? -- extra environment for the agent

---@class Agentic.config.win.size
---@field width number?
---@field height number?

---@alias Agentic.config.provider "copilot" | "opencode" | "gemini" | "codex" | "claude" | "echo"
---@alias Agentic.config.win.position "floating" | "top" | "bottom" | "left" | "right" | "topright" | "below"

---@class Agentic.config.win: vim.api.keyset.win_config
---@field ft string?
---@field enter boolean?
---@field resize boolean?
---@field stack boolean?
---@field fixbuf boolean?
---@field size Agentic.config.win.size?
---@field position Agentic.config.win.position?
---@field relative "editor" | "win" | "cursor"?
---@field split "left" | "right" | "top" | "bottom" | "below"?
---@field anchor string? -- view name to align a floating window to (same column/width)
---@field border string? -- float border style (e.g. "rounded", "single"); floats only
---@field title string? -- float / split title
---@field padding integer? -- left/right breathing room inside the window

---@class Agentic.config
---@field debug boolean?
---@field provider Agentic.config.provider
---@field providers table<Agentic.config.provider, Agentic.config.provider_info>?
---@field root string? -- workspace root; defaults to the cwd
---@field server { root: string? }? -- deprecated: `server.root` is read as `root`
---@field win Agentic.config.win?
---@field views table<string, Agentic.config.win>?
---@field auto_context boolean?
---@field markdown boolean? -- highlight the transcript as markdown (and let render-markdown.nvim render it)
---@field resume_last_session boolean?
---@field composer_keys table<string, string|string[]|false>?
---@field keys table<string, { action: string|fun(self: Agentic.ui.main), desc: string, mode: string|string[] }>?

--- The config module (the options themselves are `Agentic.config`).
---@class Agentic.config.module
---@field options Agentic.config
local M = {}

---@type Agentic.config
local defaults = {
  -- Debug mode: surfaces extra diagnostics in the log buffer / notifications.
  debug = false,

  -- Default provider. Its agent CLI is started directly and spoken to over
  -- ACP; `echo` is the scripted test agent in tests/fixtures.
  provider = "echo",

  -- On startup (and after switching provider), continue the most recent
  -- session for the workspace instead of creating a new one each time.
  resume_last_session = true,

  -- Known providers and their statusline icons. Add `cmd = { ... }` (and
  -- `env = { ... }`) to an entry to start its agent differently.
  providers = {
    copilot = { name = "Copilot", icon = "󰚩" },
    opencode = { name = "OpenCode", icon = "󰅶" },
    gemini = { name = "Gemini", icon = "󰫢" },
    codex = { name = "Codex", icon = "󰭎" },
    claude = { name = "Claude", icon = "󰾴" },
    echo = { name = "Echo", icon = "󰓃" },
  },

  -- Workspace root the agent works in. nil => the cwd.
  root = nil,

  win = {
    ft = "agentic",
    style = "minimal",
  },

  -- Default layout: a right-hand sidebar (transcript above, composer below).
  -- These are plain splits, so edgy.nvim can manage them when installed. Set
  -- `relative = "editor"` (plus `position`/`border`/`title`) for floats.
  views = {
    main = {
      ft = "agentic",
      fixbuf = true,
      split = "right",
      enter = true,
      resize = true,
      stack = true,
      padding = 1,
      size = {
        width = 0.33,
      },
    },
    chat = {
      ft = "agentic_input",
      fixbuf = true,
      -- Split from the transcript window so it shares its column.
      anchor = "main",
      split = "below",
      enter = true,
      resize = true,
      stack = true,
      padding = 1,
      size = {
        height = 0.2,
      },
    },
  },

  -- Show the transcript as markdown: tree-sitter highlighting, plus
  -- render-markdown.nvim when it's set up for the `agentic` filetype (see
  -- `agentic.deps`).
  markdown = true,

  -- Attach the file you were last editing (or the selection you opened the UI
  -- with) to every prompt, shown as a "(current)" chip. `<C-x>` in the
  -- composer skips it for one prompt.
  auto_context = true,

  -- Composer (prompt buffer) keys. Set any entry to `false` to disable it.
  composer_keys = {
    submit = { "<CR>", "<C-s>" }, -- normal + insert
    cycle_mode = "<S-Tab>", -- normal + insert (defers to the completion menu)
    pick_model = "<C-o>", -- normal + insert
    pick_mode = "<M-m>", -- normal + insert
    pick_setting = "<M-o>", -- normal + insert: any agent setting (effort, fast mode, …)
    sessions = "<M-s>", -- normal + insert: sessions view
    pick_provider = "<M-p>", -- normal + insert: switch provider
    commands = "/", -- normal: pick an agent slash command (insert mode: type `/` for completion)
    toggle_auto_context = "<C-x>", -- normal + insert: skip/restore the current file for one prompt
    cancel_turn = "<C-c>", -- normal + insert: stop the running turn (when idle: clear contexts / leave insert)
    clear_contexts = "<C-c>", -- normal
    help = "?", -- normal
    close = "q", -- normal
  },

  keys = {
    { ["<leader>ct"] = { action = "toggle", desc = "Toggle Agentic UI", mode = { "n" } } },
  },
}

function M.setup(options)
  M.options = vim.tbl_deep_extend("force", defaults, options or {})
end

--- Resolves the configured workspace root (falls back to cwd).
---@return string
function M.root()
  -- `server.root` is the old spelling, from when a server ran the agent.
  local server = M.options.server or {}
  local root = M.options.root or server.root or vim.fn.getcwd() --[[@as string]]
  return vim.fn.fnamemodify(root, ":p")
end

---@param provider string?
---@return Agentic.config.provider_info
function M.provider_info(provider)
  provider = provider or M.options.provider
  return (M.options.providers or {})[provider] or { name = provider or "unknown", icon = "" }
end

---@return string[]
function M.provider_names()
  return vim.tbl_keys(M.options.providers or {})
end

return M

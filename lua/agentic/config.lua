---@class Agentic.config.provider_info
---@field name string
---@field icon string
---@field cmd string[]? -- command that starts the agent (ACP over stdio); overrides the built-in one
---@field env table<string, string|Agentic.secrets.spec>? -- extra environment for the agent; `{ cmd = { ... } }` values are secret commands, run when it starts

---@class Agentic.config.win.size
---@field width number?
---@field height number?
---@field max_height (number|false)? -- how far the composer grows with its text (splits only); false: it doesn't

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

---@class Agentic.config.indexer
---@field cmd string[]? -- the agentic-indexer CLI
---@field timeout_ms integer?
---@field direction ("dependencies-first"|"entry-first")? -- initial reading order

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
---@field mcphub Agentic.config.mcphub|false? -- MCP through mcphub.nvim (`false` turns it off)
---@field checkpoints Agentic.config.checkpoints|false? -- git snapshot before each turn (`false` turns it off)
---@field stats Agentic.config.stats? -- `:AgenticStats` and the token log
---@field notify Agentic.config.notify|false? -- turn-end and waiting notifications (`false` turns them off)
---@field skills Agentic.config.skills? -- one skills directory linked into every agent's
---@field handoff Agentic.config.handoff? -- `:AgenticHandoff` limits
---@field indexer Agentic.config.indexer? -- agentic-indexer, for `:AgenticChanges`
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
        -- Grows with the prompt up to this much of the editor's height.
        max_height = 0.5,
      },
    },
  },

  -- Show the transcript as markdown: tree-sitter highlighting, plus
  -- render-markdown.nvim when it's set up for the `agentic` filetype (see
  -- `agentic.deps`).
  markdown = true,

  -- MCP through mcphub.nvim: agentic starts mcphub (unless your own spec set
  -- it up) and gives every session its bridge to this Neovim (see
  -- `agentic.mcp`). `mcphub = false` turns this off. `opts` is merged over what agentic
  -- passes to mcphub's setup().
  mcphub = {
    enabled = true,
    port = 37373,
    wait_ms = 5000,
    opts = {},
  },

  -- Before each turn, snapshot the working tree into git (reflog of `ref`;
  -- your index, stash and branches are untouched), for review and rollback.
  -- Only in git repositories. `checkpoints = false` turns it off.
  checkpoints = {
    enabled = true,
    ref = "refs/agentic/checkpoints",
    exclude = { ":(exclude,glob)**/.agentic/**" },
    keep = 200, -- newest kept for each checkout; older ones are pruned every `prune_every` turns
    prune_every = 20,
    identity = { name = "agentic", email = "agentic@localhost" },
    title_max = 72,
  },

  -- `:AgenticStats`: each turn's token usage is logged to the workspace's
  -- `.agentic/tokens.jsonl`. `providers.<name>` (a table, or false to hide)
  -- is merged over the built-in stats commands (see `agentic.stats`).
  stats = {
    days = 7,
    timeout_ms = 15000,
    token_log = true,
    providers = {},
  },

  -- Notifications. While Neovim isn't focused (as the terminal reports it),
  -- a turn ending and the agent waiting for an answer send a system
  -- notification; while it is, only turns of `min_seconds` or more are
  -- reported, in the editor. `method`: "auto" (notify-send with a desktop
  -- session, else the terminal's OSC 777), "system", "terminal", "none", or
  -- fun(title, body, kind). `when = "always"` notifies even when focused.
  -- `notify = false` turns them off.
  notify = {
    enabled = true,
    method = "auto",
    when = "unfocused",
    turn_end = true,
    waiting = true,
    min_seconds = 30,
  },

  -- One skills directory (each skill a directory with SKILL.md), symlinked
  -- into every installed agent's own skills directory at startup. `targets`
  -- maps a provider to its skills directory (false skips it). `sources` are
  -- skill collections `:AgenticSkills adopt` offers to link in, one by one.
  skills = {
    dir = "{xdg_config}/agentic/skills",
    link = true,
    targets = {},
    sources = {},
  },

  -- `:AgenticHandoff`: how much of the transcript and diff the notes keep.
  handoff = {
    max_transcript_chars = 60000,
    max_diff_bytes = 60000,
  },

  -- `:AgenticChanges`: the agentic-indexer CLI, and the reading order it
  -- starts with ("dependencies-first" or "entry-first").
  indexer = {
    cmd = { "agentic-indexer" },
    timeout_ms = 60000,
    direction = "dependencies-first",
  },

  -- Attach the file you were last editing (or the selection you opened the UI
  -- with) to every prompt, shown as a "(current)" chip. `<C-x>` in the
  -- composer skips it for one prompt.
  auto_context = true,

  -- Composer (prompt buffer) keys. Set any entry to `false` to disable it.
  composer_keys = {
    submit = { "<CR>", "<C-s>" }, -- normal + insert: send; during a turn, into it (or queue, when the agent can't)
    queue = "<M-q>", -- normal + insert: during a turn, send once it ends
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

--- A copy of the defaults (before the user's options).
---@return Agentic.config
function M.defaults()
  return vim.deepcopy(defaults)
end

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

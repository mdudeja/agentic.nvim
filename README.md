# agentic.nvim

A Neovim client for AI coding agents that speak the Agent Client Protocol
(ACP): Claude, Codex, Gemini, Copilot, OpenCode, and an `echo` test agent.

```
agentic.nvim  ⇄  agent CLI (claude-agent-acp / codex-acp / gemini --acp / …)
```

The plugin starts the agent's CLI itself and speaks ACP to it over stdio, from
Lua, without blocking the editor. It provides the UI (transcript + composer),
the editor **context provider** (selections, files, buffers, scope, workspace,
keymaps, diagnostics), and answers the agent's requests (permissions,
questions, file reads and writes, terminals).

## Requirements

- Neovim `>= 0.11` (uses `vim.json`, extmarks, `vim.text.diff`). Run
  `:checkhealth agentic` to verify the version, the agent CLIs and dependencies.
- One or more ACP agent CLIs on your `PATH`: `claude-agent-acp`, `codex-acp`,
  `gemini` (run as `gemini --acp`), `copilot` (`copilot --acp`), `opencode`
  (`opencode acp`). Set `providers.<name>.cmd` to start one differently.
- [snacks.nvim](https://github.com/folke/snacks.nvim) for pickers/prompts
  (falls back to `vim.ui.select`/`vim.ui.input` if absent).
- Optional: [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim) for MCP
  servers (see [MCP](#mcp)): 7.2 or later, with Node.js 22+ and npm.

## Install

With `lazy.nvim`:

```lua
{
  "you/agentic.nvim",
  dependencies = { "folke/snacks.nvim" },
  opts = {
    provider = "claude", -- default provider
    -- root = nil, -- workspace root; defaults to the Neovim cwd
  },
  keys = {
    { ["<leader>ct"] = { action = "toggle", mode = { "n", "v" }, desc = "Toggle Agentic UI" } },
  },
}
```

## Usage

1. `:AgenticToggle` (or `<leader>at`) opens the transcript and composer as a
   right-hand sidebar. The default provider's agent is started automatically
   (signing in first if it asks), and the workspace's most recent session is
   continued (or a new one created if there is none; see
   `resume_last_session`). Start a fresh one any time with `<leader>an`.
2. Type a prompt in the composer and press `<CR>` to send it. While it is
   empty, the composer shows a hint with the main keys.
3. Attached context shows as chips under the prompt (`󰈙 chat.lua:10-20`,
   `󰈙 README.md`, ` 3 diagnostics`) and is listed under your message in the
   transcript once sent.

### Adding context

**Automatically:** the file you were last editing is attached to every prompt
and shown as a `(current)` chip. Its contents come from the buffer, so unsaved
edits are included. If you open the UI from visual mode (`<leader>at` or
`<leader>av`), only the selected lines are attached instead, for that one
prompt. Press `<C-x>` in the composer to leave the current file out of the next
prompt (the chip shows `(off)`), or set `auto_context = false` to turn this off
entirely.

**While typing (insert mode):** type `@` to open a completion menu (needs
[blink.cmp](https://github.com/saghen/blink.cmp), see
[Integrations](#integrations)):

| Mention | Attaches |
|---------|----------|
| `@path/to/file` | the whole file |
| `@path/to/file:10-20` / `@file:7` | just those lines |
| `@selection` | your last visual selection (inserted as `@file:start-end`) |
| `@diagnostics` | all current diagnostics |
| `@workspace` | a workspace file outline |
| `@keymaps` | your normal-mode keymaps |
| `@image` / `@link` | opens an image picker / URL input |

Mentions are plain text: they stay in the prompt, are highlighted when they
resolve, and are read when you send (unsaved buffer contents win over disk).
`foo@bar.com` and unknown `@names` are left alone.

**Agent commands:** many agents (e.g. OpenCode) advertise slash commands per
session; the transcript notes how many. Type `/` at the start of the prompt to
complete them (blink.cmp), or press `/` in normal mode (or `:AgenticCommands`)
for a picker. The command is inserted as `/name ` and sent as part of the
prompt, with anything you type after it as its input.

**Pickers (normal mode in the composer):**

| Key | Picks |
|-----|-------|
| `:` | files (multi-select) |
| `,` | buffers (multi-select) |
| `@s` | tree-sitter scope (function/class) |
| `@v` | the last visual selection |
| `@w` / `@W` | workspace outline (cached / rebuilt) |
| `@k` | your normal-mode keymaps |
| `@d` | diagnostics |
| `@i` | an image (base64 inline) |
| `@l` | a URL |
| `<C-c>` | clear picker-staged contexts |

From visual mode anywhere, `<leader>av` (or `<leader>at`) opens the composer
with the selection attached, ready for your question. To start the prompt with
a slash command too, such as a skill you use often, map it with `keys`:

```lua
keys = {
  {
    ["<leader>ae"] = {
      mode = "v",
      desc = "Agentic: Explain selection",
      action = function() require("agentic.context").global_visual_prompt("explain-code") end,
    },
  },
},
```

### Composer keys

| Key | Mode | Action |
|-----|------|--------|
| `<CR>` / `<C-s>` | n, i | send (`<CR>` accepts the completion item instead while the menu is open) |
| `<C-c>` | n, i | cancel the running turn (when idle: clears staged contexts in normal mode, leaves insert mode in insert mode) |
| `<C-x>` | n, i | leave the current file/selection out of the next prompt (press again to restore) |
| `<S-Tab>` | n, i | cycle mode (selects the previous item while the completion menu is open) |
| `<C-o>` | n, i | pick model |
| `<M-m>` | n, i | pick mode |
| `<M-o>` | n, i | pick any agent setting (reasoning effort, fast mode, collaboration mode, …) |
| `<M-s>` | n, i | sessions view |
| `<M-p>` | n, i | switch provider |
| `/` | n | pick one of the agent's slash commands (in insert mode, typing `/` at the start of the prompt completes them) |
| `?` | n | show all composer keys (which-key, or a small float) |
| `q` | n | close the UI |

The transcript is shown as markdown: headings, emphasis, code, links, lists,
tables and fenced code blocks are highlighted with Neovim's tree-sitter (code
blocks in any language you have a parser for). With
[render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim)
installed and `import = "agentic.deps"`, it's rendered too, and re-rendered as
the agent streams. Set `markdown = false` to show plain text.

In the transcript, `gf` or `<CR>` opens the file under the cursor (e.g. a
`󰈙 path` line the agent sent) in your editor window, and `gx` opens web links.
The transcript and composer windows are `winfixbuf`, so other buffers can't
replace them.

Rebind or disable (`false`) any of these via `composer_keys`. Globally:
`<leader>am` model, `<leader>ao` mode, `<leader>ac` agent settings,
`<leader>as` sessions, `<leader>ap` provider, `<leader>an` new session,
`<leader>ax` cancel the running turn, `<leader>ad` review, `<leader>ar`
changes in reading order, `<leader>aD` checkpoints, `<leader>ah` handoff,
`<leader>ag` commit message, `<leader>ai` issues dashboard, `<leader>aS` stats.

`:help agentic` has all of this inside Neovim (`:h :AgenticHandoff`,
`:h agentic-notify`, …).

### Sessions

`:AgenticSessions`, `<leader>as`, `<M-s>` in the composer, or clicking the
session name in lualine opens a picker of the workspace's sessions, current
first, with a details pane listing what you can do. It starts with the active
agent's sessions; `<C-a>` toggles to every agent's.

- The active agent's sessions come from the agent itself (ACP `session/list`),
  so sessions started outside Neovim show up too.
- Other agents' sessions come from agentic's record of the sessions it started
  or opened (the workspace's `.agentic/sessions.json`), so
  the picker opens instantly. `:AgenticSessions!` also asks every installed
  agent for its own list (it starts each CLI briefly; for Gemini it runs
  `gemini --list-sessions`, which may summarise the previous session with a
  small model call).
- Everything agentic stores lives in the workspace's `.agentic/` directory:
  the session record, the model last picked for each agent
  (`defaults.json`), and the token log (`tokens.jsonl`). When agentic creates `.agentic/`, it adds a `.gitignore` of `*` inside it.

| Key | Action |
|-----|--------|
| `<CR>` | switch to the session (loads its history into the transcript, or resumes it); another agent's session switches to that agent first |
| `<a-n>` | new session |
| `<a-r>` | rename |
| `<a-d>` | delete (asks first) |
| `<C-a>` | toggle all agents / the active agent |

How rename and delete work depends on the agent:

| Agent | Rename | Delete |
|-------|--------|--------|
| Claude, Codex | the agent (`session/set_title`) | the agent (`session/delete`) |
| OpenCode | in agentic only | the agent |
| Copilot | in agentic only | with Copilot's own `/session delete` command |
| Gemini | in agentic only | `gemini --delete-session <id>` |

"In agentic only" means the name shows in agentic (picker and statusline) but
not in the agent's own CLI. Another agent's session can be renamed that way;
switch to its agent to delete it. Until an agent names a session, its first
prompt is the name. On startup (`resume_last_session`), only a session agentic
started or opened is continued; sessions only the agent knows are left to the
picker. Without snacks, `vim.ui.select` picks the session and then the action.

### Reviewing changes and rolling back

Before each of your turns, in a git repository, a checkpoint snapshots the
whole working tree into git: tracked files, plus untracked files that aren't
ignored. It's a commit in the reflog of `refs/agentic/checkpoints`, so it
doesn't touch your index, stash or branches, and the prompt is sent once it's
taken. The newest 200 of each checkout are kept (`checkpoints.keep`);
`checkpoints = false` turns them off. Two things build on these checkpoints:

- **Review.** When a turn changes files, the transcript ends the turn with
  `N files changed (+a/-r) — <CR> to review`. That covers every change made
  on disk, whether the agent asked permission or not, and whether it came
  from an edit tool, a shell command or a formatter. `:AgenticReview`
  (`<leader>ad`) opens the same review for the latest turn.
- **Rollback.** Each turn's `## You` header shows `↺ <CR> to roll back`.
  Pressing `<CR>` there, or picking a checkpoint in `:AgenticCheckpoints`
  (`<leader>aD`), restores the workspace to how it was before that turn.
  Files created since are deleted. A backup checkpoint is recorded first,
  and it appears in the same picker, so a rollback can be undone.

#### Git worktrees

An agent may work in a git worktree while Neovim is open in the main checkout,
so each turn snapshots every checkout of the repository.

- The transcript gets a review line for each checkout that changed, such as
  `2 files changed (+4/-2) in feat/x`.
- `:AgenticReview`, `:AgenticChanges` and `<CR>` on a `## You` header go to the
  checkout that changed, and ask when there are several. `:AgenticCheckpoints`
  always asks which checkout's list to open.
- A rollback names the checkout it is about to change, and a checkpoint is only
  ever restored into the checkout it was taken of.
- A worktree added during a turn is compared with the commit it was added at.
  Rolling it back restores its files; commits stay on its branch.

Changes made in another worktree while a turn runs, by you or another agent,
show up under that turn too: only their place is known, not their author.

Keys in the review window:

| Key | Action |
|-----|--------|
| `a` / `r` | Accept / reject the hunk under the cursor |
| `A` / `R` | Accept / reject the whole file |
| `]h` `[h` / `]f` `[f` | Next / previous hunk / file |
| `<Tab>` | Switch between whole files (the default: every line, changes marked `-`/`+`) and just the hunks with 2 lines of context |
| `<CR>` | Open the file in a new tab beside its checkpoint version, in diff mode (`do`, `dp`, `]c`; `q` in the checkpoint side closes the tab) |
| `<C-l>` | Reload the list |
| `q` / `<Esc>` | Close |

The changes are already on disk, so accepting just hides a hunk.

Rejecting a hunk writes the checkpoint's lines back into the file and saves
it. If the file's buffer has unsaved changes, the hunk is reverted in the
buffer only. Rejecting a file restores it, or deletes it if the turn created
it. New, deleted and binary files are reviewed as a whole.

Permission requests, edits included, use a plain picker. Review what an edit
did after the turn instead.

### Changes in reading order

`:AgenticChanges` (`<leader>ar`) lists what the latest turn changed, in the
order to read it: each file before the files that use it, with the
declarations that changed, how the files are linked, and the tests to run.
Without a checkpoint it shows uncommitted changes, and `:AgenticChanges main`
(any branch, tag or commit) everything since then. The list stays open while
you read:

| Key | Action |
|-----|--------|
| `<CR>` | Open the file, or go to the declaration (a removed one is shown in the diff) |
| `d` | Diff the file against the revision, in a new tab |
| `]f` `[f` | Next / previous file |
| `<Tab>` | Flip the order: dependencies first / entry points first |
| `<C-q>` | Send the list to the quickfix list, in the same order |
| `<C-l>` / `q` | Reload / close |

It needs the `agentic-indexer` CLI on your `PATH` (or `indexer.cmd`) and an
initialised workspace (`agentic-indexer init`). Files are read from disk, so
save your own edits first. In a git worktree the main checkout's setup is
used, so it needs no `agentic-indexer init`.

### Commit messages and the issues dashboard

Two shortcuts for skills in
[agentic-skills](https://github.com/mdudeja/agentic-skills). Add that repo to
`skills.sources` and pick them in `:AgenticSkills adopt` (see [Skills](#handoff-skills-and-secrets)).

- **`:AgenticCommitMessage`** (`<leader>ag`) sends `/commit-message`: the agent
  drafts a message from the staged changes, or from everything uncommitted when
  nothing is staged, and leaves the commit to you. Text after the command says
  what to mention: `:AgenticCommitMessage closes L-007`.
- **`:AgenticDashboard`** (`<leader>ai`) opens the `issues` skill's dashboard in
  your browser: what needs you, what is running, and what is ready to build. No
  agent is involved. It needs Python 3.9 or newer, and stops when you quit Neovim
  or run `:AgenticDashboard stop`.

### Commands

| Command | Purpose |
|---------|---------|
| `:AgenticToggle` | Open/close the UI |
| `:AgenticProviders` / `:AgenticProvider [name]` | Provider picker (active first, live agents marked) / switch directly. Switching resets the transcript and continues that provider's last session |
| `:AgenticTerminals` | Show the agent's terminal (a picker when there are several) |
| `:AgenticCancel` | Cancel the running turn (the agent stops; pending permission prompts are rejected) |
| `:AgenticCommands` | Pick an agent slash command (inserted as `/name ` at the start of the prompt) |
| `:AgenticNewSession [name]` | New session |
| `:AgenticSessions[!]` | Sessions view (switch, rename, delete); `!` also asks every installed agent |
| `:AgenticRenameSession [name]` | Rename active session |
| `:AgenticDeleteSession` | Delete active session |
| `:AgenticModel` / `:AgenticMode [next]` | Pick model / pick (or cycle) mode |
| `:AgenticSettings [id]` | Pick any setting the agent exposes, then its value (each with the agent's description); with an id (completed), go straight to that setting |
| `:AgenticStats [provider] [days]` | Usage stats: each agent's own stats command where it has one (`opencode stats`, `ccusage` for Claude when installed), the `/usage`-style command to send otherwise, and the tokens logged in this workspace (`.agentic/tokens.jsonl`) per agent and model |
| `:AgenticHandoff [provider]` | Continue this session's task on another agent (or a fresh session of this one): saves handoff notes to `.agentic/handoffs/`, opens a new session there with the notes attached and the prompt filled in |
| `:AgenticSkills [sync \| new [name] \| adopt]` | The shared skills and their links into each agent; `sync` creates missing links, `new` creates a skill, `adopt` makes an agent's, a collection's or the repo's skills global |
| `:AgenticCommitMessage [note]` | Draft a commit message (needs the `commit-message` skill) |
| `:AgenticDashboard [stop]` | Open the issues dashboard in the browser, or stop it (needs the `issues` skill) |
| `:AgenticContexts` / `:AgenticClearContexts` | Inspect/clear staged context |
| `:AgenticReview [sha]` | Review the changes since the latest turn checkpoint, or since the checkpoint `sha` |
| `:AgenticChanges [rev]` | Changed files in reading order, with the changed declarations and tests to run, since the latest turn or since `rev` (needs `agentic-indexer`) |
| `:AgenticCheckpoints` / `:AgenticRollback [sha]` | Checkpoint picker: `<CR>` rolls back, `<C-r>` reviews / roll back to `sha` directly |
| `:AgenticLog` | Open the log buffer (includes the agent's stderr) |
| `:AgenticDispose` | Stop the agent |

## How it works

The plugin is an ACP client. It starts the provider's agent CLI as a job and
exchanges newline-delimited JSON-RPC 2.0 with it over stdio
(`lua/agentic/acp/`). Nothing waits synchronously: every request takes a
callback, and messages are handled in the order they arrive, so a prompt's
result never overtakes the updates streamed before it.

- `acp/jsonrpc.lua`: the stdio connection (requests, responses, notifications).
- `acp/agent.lua`: start, `initialize` and sign-in; sessions (`new`, `load`,
  `resume`, `list`, `delete`, `set_title`); prompts and cancelling; config
  options; tool-call tracking.
- `rpc/api.lua`: the calls the UI makes, each with a `cb(result, err)`.

The agent's `session/update` notifications (`agent_message_chunk`,
`agent_thought_chunk`, `tool_call`, `plan`, `usage_update`,
`config_option_update`, `available_commands_update`, …) are rendered into the
transcript by `lua/agentic/ui/render.lua`. Only the active session's updates
are shown.

The agent's requests are answered in the editor:

- **`session/request_permission`**: a picker of the agent's options. The tool
  call is completed from the session's earlier `tool_call` updates (some agents
  send only its id).
- **`elicitation/create`**: a form is asked one field at a time; choice fields
  also accept a typed answer, which goes where each agent expects it.
- **`fs/read_text_file`** / **`fs/write_text_file`**: buffer-aware. A read sees
  an open buffer's unsaved text, and a write goes into the open buffer and
  saves it. A read or write outside the workspace (symlinks resolved) asks
  first: allow once, allow for the rest of the session (that directory, for
  that kind of access), or deny. This only covers files the agent accesses
  through the editor; agents that use their own file tools or a shell are
  governed by their own permission modes.
- **`terminal/*`**: the command runs in an agent shell. The first command
  opens a hidden terminal running your shell; later ones reuse it while it is
  idle, and another one opens only when commands overlap. With snacks.nvim
  these are `Snacks.terminal`s, so they show/hide with your other terminals;
  `:AgenticTerminals` opens one (a picker when there are several) either way.
  Each command shows as `$ <command>` plus its output (stdout and stderr; the
  command's output is piped, so it is not a TTY), and `kill` sends it Ctrl-C
  without closing the shell.

### Modules

```
lua/lualine/          lualine `agentic` component + extension
lua/agentic/
  init.lua            setup()
  config.lua          defaults + provider config
  state.lua           plugin state singleton
  commands.lua        user commands
  keymaps.lua         global + composer keymaps
  autocmds.lua        resize/visibility/lifecycle
  acp/                ACP client: jsonrpc, agent, permission, elicitation, fs,
                      terminal, content (contexts → prompt blocks), questions,
                      events, async, records (session record), listing (other
                      agents' sessions), checkpoints (git)
  rpc/api.lua         the calls the UI makes
  checkpoints.lua     turn checkpoints in the transcript (rollback, review line)
  handoff.lua         :AgenticHandoff
  indexer.lua         runs the agentic-indexer CLI
  dashboard.lua       :AgenticDashboard (the issues skill's page)
  skills.lua          shared skills directory (sync, new, adopt)
  secrets.lua         secret commands for agents' environments
  notify.lua          turn-end / waiting notifications
  mcp.lua             mcphub's bridge for sessions
  stats.lua           :AgenticStats and the token log
  context/init.lua    EditorContext provider (pickers → staged contexts)
  context/mentions.lua  `@` mention parsing/resolution
  cmp/blink.lua       blink.cmp source for `@` mentions
  deps/init.lua       lazy.nvim specs: snacks, mcphub + optional integrations
  ui/
    main.lua          transcript buffer + agent event wiring
    chat.lua          composer/input buffer
    render.lua        session-update → transcript rendering
    markdown.lua      transcript as markdown (tree-sitter, render-markdown.nvim)
    question.lua      questions (permissions, forms, sign-in choice)
    terminal.lua      agent shells for terminal requests
    review.lua        review of a checkpoint's changes
    changes.lua       :AgenticChanges (reading order from agentic-indexer)
    checkpoints.lua   checkpoint picker
    log.lua           log buffer
    settings.lua      agent config option pickers (model, mode, any other) and mode cycling
    sessions.lua      sessions view (capability-aware actions)
    providers.lua     provider picker and switching
    slash.lua         agent slash commands
    scratch.lua       report windows (stats, skills)
    statusline.lua    status parts + fallback winbar when lualine isn't set up
    win.lua           window base (split + floating views, padding, borders)
doc/agentic.txt       :help agentic
```

## Integrations

`lua/agentic/deps/init.lua` ships `optional = true` lazy.nvim specs. With
`import = "agentic.deps"` they extend these plugins when you already have them:

- **blink.cmp**: registers the `agentic` source and limits the composer
  (`agentic_input`) to `{ "agentic", "buffer" }`. In the composer the menu
  auto-opens only while typing an `@` mention or a leading `/` command, even if
  you keep `auto_show = false` elsewhere; ordinary words don't pop it up.
- **render-markdown.nvim**: loads it for markdown files and the transcript,
  and adds the `agentic` filetype to its `file_types` (keeping `markdown`), so
  the transcript is rendered as markdown too.
- **edgy.nvim**: docks the transcript and composer in the right edgebar.
- **lualine.nvim**: enables the `agentic` extension. It draws the statusline
  (title · provider · model · mode · contexts · status · session) and a header
  per window: the transcript shows session and status, the composer shows model,
  mode and context count. Clicking model or mode opens its picker; clicking the
session opens the sessions view. While a turn runs, a `󰓛 stop` button
appears; clicking it cancels the turn.
- **which-key.nvim**: adds the `<leader>a` group and a composer `@` group.

Not using `import`? Configure them yourself:

```lua
-- render-markdown.nvim
file_types = { "markdown", "agentic" }
-- blink.cmp
sources = {
  providers = { agentic = { name = "Agentic", module = "agentic.cmp.blink" } },
  per_filetype = { agentic_input = { "agentic", "buffer" } },
}
-- in the composer, open the menu by itself only for `@` / `/` (manual elsewhere)
completion = { menu = { auto_show = function()
  return vim.bo.filetype == "agentic_input" and require("agentic.cmp.blink").auto_show()
end } }
-- lualine
extensions = { "agentic" }
-- or place components anywhere:
lualine_x = { { "agentic", item = "model" }, { "agentic", item = "mode" } }
-- items: title, provider, model, mode, status, session, context, usage, cancel
-- (`cancel` is a stop button shown while a turn runs; click it to cancel)
```

Without lualine (or without the extension), agentic falls back to its own
winbar: a title, `<icon> Provider model (mode)`, a status dot, and the session,
plus a clickable `󰓛 stop` button while a turn runs.

## Handoff, skills and secrets

**Handoff.** `:AgenticHandoff [provider]` (`<leader>ah`) moves the current task
to another agent, for example when one is out of quota. The notes hold the
conversation (from the transcript, so it works even if the agent died), the
files changed since the session's first checkpoint and their diff. They're
saved in `.agentic/handoffs/`; then a new session opens on the target agent with
the notes attached and the prompt filled in, ready to send. `:AgenticReview
<sha>` (the sha is in the notification) reviews the whole task across both
sessions.

**Skills.** Put each skill, a directory with a `SKILL.md`, in
`~/.config/agentic/skills` (`skills.dir`). At startup agentic symlinks each one
into every installed agent's own skills directory (`~/.claude/skills`,
`~/.codex/skills`, `~/.gemini/skills`, `~/.copilot/skills`,
`~/.config/opencode/skills`), so all agents share them. It links only into
agents whose config directory exists, never replaces anything that isn't its
own link, and removes its links when a skill is deleted. `:AgenticSkills`
shows the state; `skills.link = false` turns the linking off.

- `:AgenticSkills new [name]` creates `<name>/SKILL.md` in the shared
  directory from a template and opens it; saving links it into every agent.
- `:AgenticSkills adopt` picks up skills made elsewhere, for example by an
  agent's skill creator. It offers real skill directories in each agent's own
  skills directory and in the current repo's (`.claude/skills`,
  `.codex/skills`, `.gemini/skills`, `.github/skills`, `.opencode/skills`,
  `.agentic/skills`; `skills.project_dirs`). Pick the ones to make global;
  the picker returns with the rest until you close it. An agent's skill is
  moved and linked back. A repo's skill is copied (the repo keeps its own) or
  moved out of the repo, as you choose; nothing is linked inside a repo, since
  a committed link to your home directory breaks for others. A name the
  shared directory already has is never overwritten.
- `skills.sources` lists skill collections, such as a cloned repo's `skills/`
  directory: `sources = { "~/src/my-skills/skills" }`. `adopt` offers their
  skills too, including ones grouped in subdirectories
  (`skills/engineering/tdd`), and links the ones you pick instead of copying them, so they
  follow changes to the collection. Nothing is linked until you pick it.

**Secrets.** A provider's `env` value can be a command instead of a string.
It runs each time that agent starts, and its output goes only into the agent's
environment, never into Neovim's:

```lua
providers = {
  claude = { env = { ANTHROPIC_API_KEY = { cmd = { "pass", "show", "api/anthropic" } } } },
}
```

If the command fails, the agent doesn't start and the error names the variable
(never the output). `:checkhealth agentic` lists the secret commands and warns
about credential-like variables in Neovim's environment (every agent and its
shell commands inherit them) and literal keys in mcphub's `servers.json`.

## Notifications

While Neovim isn't focused, agentic sends a system notification when a turn
ends (one you cancelled isn't reported) and when the agent is waiting for you:
a permission request, a question, a form, a sign-in choice. Waiting is
announced once per absence; more questions while you're away don't add more.
While Neovim has focus, only turns of 30 s or more (`notify.min_seconds`) are
reported, in the editor.

- How: `notify.method = "auto"` uses `notify-send` when there's a desktop
  session (not over SSH), else the terminal's notification escape code
  (OSC 777: Ghostty, kitty, WezTerm, foot, …). Force one with `"system"` or
  `"terminal"`, or pass `function(title, body, kind)`. Inside tmux the escape
  code needs `set -g allow-passthrough on`.
- Focus comes from the terminal's focus reports (`FocusLost` /
  `FocusGained`). If your terminal doesn't send them, set
  `notify.when = "always"`.
- `notify = false` turns notifications off.

## MCP

MCP servers come from [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim)
7.2 or later. Its mcp-hub runs every server in `~/.config/mcphub/servers.json`,
and agentic gives each session it starts or opens, for every agent, mcphub's
bridge: a small stdio MCP server that relays to this Neovim over a private
socket. Through it the agent gets the servers' tools and mcphub's editor tools
(unsaved buffers, diagnostics, LSP queries, diff review).

- `import = "agentic.deps"` installs mcphub.nvim and builds the mcp-hub version
  it needs into its `bundled/` directory (Node.js 22+ and npm). agentic's
  `setup()` then starts it, unless your own spec already set mcphub up.
- An agent's first tool listing waits up to `mcphub.wait_ms` (5 s) for an
  mcp-hub that is still starting; servers that come up later are announced to
  the agent.
- A project can have its own servers in `.mcphub/servers.json` (or
  `.vscode/mcp.json`, `.cursor/mcp.json`; see mcphub's workspaces). mcphub shows
  the file and asks before using it, and again when it changes. Sessions follow
  the hub Neovim is on, so `:cd` into another project changes the tools of open
  sessions too.
- Neovim stops the hubs it used when it exits, unless another editor or MCP
  client is connected to them.
- To hide the editor tools, set `mcphub = { opts = { bridge = {
  exclude_servers = { "neovim", "mcphub" } } } }`.
- `mcphub = false` turns this off. `mcphub.opts` is merged over what agentic
  passes to mcphub's `setup()`. Manage the servers themselves with `:MCPHub`.

## NES (Next Edit Suggestions)

agentic.nvim doesn't do NES. Copilot NES works independently through
[sidekick.nvim](https://github.com/folke/sidekick.nvim), set up in your own
config. Only sidekick's NES is needed alongside agentic; its AI CLI features are
optional, and its suggested `<leader>a…` keymaps overlap agentic's.

## Development

```bash
make test          # plenary/busted suite (ACP backend, context, mentions, UI)
stylua --check lua # formatting
```

`tests/fixtures/echo_agent.lua` is a scripted ACP agent (the `echo` provider),
run as `nvim --clean -l`. A prompt starting with `/<scenario>` runs that
scenario: `/help` lists them (`/permission`, `/question`, `/elicitation`,
`/terminal`, `/write_file`, `/read_file`, `/slow`, `/plan`, `/usage`, …).
`ECHO_STUB_DELAY_MS` scales its pauses.

## Configuration reference

```lua
require("agentic").setup({
  debug = false,
  provider = "echo",
  providers = {
    -- Each entry may also set `cmd = { ... }` and `env = { ... }` to start
    -- its agent differently.
    copilot = { name = "Copilot", icon = "" },
    opencode = { name = "OpenCode", icon = "" },
    gemini = { name = "Gemini", icon = "" },
    codex = { name = "Codex", icon = "" },
    claude = { name = "Claude", icon = "" },
    echo = { name = "Echo", icon = "" },
  },
  root = nil, -- workspace root; defaults to the cwd
  views = {
    -- A right-hand sidebar of plain splits (edgy manages them if present).
    -- `chat` is split from `main`, so it shares its column.
    main = { split = "right", padding = 1, size = { width = 0.33 } },
    chat = { anchor = "main", split = "below", padding = 1, size = { height = 0.2 } },
  },
  markdown = true, -- show the transcript as markdown (render-markdown.nvim too)
  auto_context = true, -- attach the current file / opening selection
  resume_last_session = true, -- continue the last session on startup / provider switch
  mcphub = { -- or false
    port = 37373, -- the global mcp-hub's port
    wait_ms = 5000, -- how long an agent's first tool listing waits for a starting mcp-hub
    opts = {}, -- merged over what agentic passes to mcphub's setup()
  },
  checkpoints = { -- or false
    keep = 200, -- newest kept, pruned every `prune_every` turns
    prune_every = 20,
    exclude = { ":(exclude,glob)**/.agentic/**" }, -- pathspecs never snapshotted
  },
  notify = { -- or false
    method = "auto", -- "system" (notify-send), "terminal" (OSC 777), "none", or fun(title, body, kind)
    when = "unfocused", -- or "always"
    turn_end = true,
    waiting = true, -- permission requests, questions, forms
    min_seconds = 30, -- while focused, report turns at least this long in the editor
  },
  skills = {
    dir = "~/.config/agentic/skills", -- one directory per skill, with SKILL.md
    link = true, -- symlink them into each installed agent's skills directory
    targets = {}, -- per provider: its skills directory, or false to skip it
    sources = {}, -- skill collections `:AgenticSkills adopt` offers to link in
  },
  handoff = { max_transcript_chars = 60000, max_diff_bytes = 60000 },
  indexer = { -- :AgenticChanges
    cmd = { "agentic-indexer" },
    timeout_ms = 60000,
    direction = "dependencies-first", -- or "entry-first"
  },
  stats = {
    days = 7, -- default period for :AgenticStats
    token_log = true, -- log each turn's tokens to .agentic/tokens.jsonl
    providers = {}, -- per agent: { cmd = { ... } } (`$DAYS`, `$SINCE`), { interactive = "/usage" }, or false
  },
  composer_keys = {
    submit = { "<CR>", "<C-s>" },
    cycle_mode = "<S-Tab>",
    pick_model = "<C-o>",
    pick_mode = "<M-m>",
    pick_setting = "<M-o>",
    sessions = "<M-s>",
    pick_provider = "<M-p>",
    commands = "/",
    toggle_auto_context = "<C-x>",
    cancel_turn = "<C-c>",
    clear_contexts = "<C-c>",
    help = "?",
    close = "q",
  },
  keys = {}, -- extra global keymaps
})
```

For **floats** instead of splits, set `relative = "editor"` plus `position`
(`topright`, `right`, `below`, `floating`, …), `border` and `title` on each
view; `chat` with `anchor = "main"` and `position = "below"` docks under the
transcript.

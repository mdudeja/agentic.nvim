<div align="center">

# agentic.nvim

**Your coding agents. Your editor. Your control.**

Bring Claude Code, Codex, Gemini CLI, GitHub Copilot and OpenCode into one Neovim interface. Understand agent-generated changes, review them in dependency order, and roll back a turn when needed.

[![Neovim 0.12+](https://img.shields.io/badge/Neovim-0.12%2B-57A143?logo=neovim&logoColor=white)](#requirements)
[![Agent Client Protocol](https://img.shields.io/badge/protocol-ACP-89b4fa)](https://agentclientprotocol.com)
[![MIT license](https://img.shields.io/badge/license-MIT-cba6f7)](LICENSE)

[Install](#install) · [Quick start](#quick-start) · [Features](#features) · [Keys](#keys) · [Commands](#commands) · [Configuration](#configuration) · [Integrations](#integrations) · [Help](#help)

</div>

![A Python file next to the agentic sidebar: Claude has finished a turn, reports that 11 tests pass, and the transcript offers a review of the 2 files it changed](docs/images/hero.png)

agentic.nvim is a Lua Neovim plugin built around the [Agent Client Protocol (ACP)](https://agentclientprotocol.com/). It starts the agent's own CLI and uses its existing authentication rather than requiring a separate backend server. Switch providers, share skills and MCP tools, and manage the work without leaving your editor.

## Why agentic.nvim?

- **Know where to start reading.** With agentic-indexer, read changed files in [review order](#review-in-reading-order), inspect changed declarations and identify relevant tests.
- **Review what really changed.** Inspect the actual on-disk diff, including changes made through shell commands and formatters, and accept or reject individual hunks.
- **Keep control of your work.** Git-backed checkpoints capture the working tree before prompts and support rollback without using your ordinary stash or changing your branches.
- **Switch agents without starting from scratch.** [Hand off a task](#hand-a-task-to-another-agent) with its conversation and changes, even if the original agent stopped.
- **Share your development context.** Attach selections, unsaved buffers, diagnostics, images and workspace outlines.
- **Configure once.** Share Agent [Skills](#skills-and-mcp-for-every-agent) and MCP servers across supported providers.

## Requirements

- Neovim 0.12 or later.
- At least one configured and authenticated ACP agent CLI on your `PATH`, signed in:

| Agent | Command | Install |
| --- | --- | --- |
| Claude | `claude-agent-acp` | `npm i -g @agentclientprotocol/claude-agent-acp` |
| Codex | `codex-acp` | `npm i -g @agentclientprotocol/codex-acp` |
| Gemini | `gemini --acp` | `npm i -g @google/gemini-cli` |
| Copilot | `copilot --acp` | `npm i -g @github/copilot` |
| OpenCode | `opencode acp` | `npm i -g opencode-ai` |

- git for review, checkpoints and rollback.
- A [Nerd Font](https://www.nerdfonts.com/) for icons.
- Recommended: [agentic-indexer](https://github.com/mdudeja/agentic-indexer) for [reviewing in reading order](#review-in-reading-order).
- Optional: Node.js 22 or later for MCP integration via mcphub.nvim.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "mdudeja/agentic.nvim",
  lazy = false,
  import = "agentic.deps", -- snacks.nvim, mcphub.nvim and optional integrations
  opts = {
    provider = "claude", -- or "codex", "gemini", "copilot", "opencode". Default provider. Can be changed in each session.
  },
}
```

Run `:checkhealth agentic` to verify the Neovim version, available agent CLIs and optional dependencies.

<details>
<summary>Minimal install and manual integrations</summary>

```lua
{
  "mdudeja/agentic.nvim",
  lazy = false,
  dependencies = { "folke/snacks.nvim" },
  opts = { provider = "claude", mcphub = false },
}
```

Without snacks.nvim, the plugin falls back to native Neovim pickers.

If you don't import the optional dependency specs, configure existing plugins yourself:

```lua
-- render-markdown.nvim
file_types = { "markdown", "agentic" }

-- blink.cmp
sources = {
  providers = { agentic = { name = "Agentic", module = "agentic.cmp.blink" } },
  per_filetype = { agentic_input = { "agentic", "buffer" } },
}
completion = { menu = { auto_show = function()
  return vim.bo.filetype == "agentic_input" and require("agentic.cmp.blink").auto_show()
end } }

-- lualine.nvim
extensions = { "agentic" }
-- or use individual components:
lualine_x = { { "agentic", item = "model" }, { "agentic", item = "mode" } }
```

</details>

## Quick start

1. Press `<leader>at` to open the sidebar. Your configured agent starts and resumes the most recent workspace session when available.
2. Enter a prompt and press `<CR>`. The last active file is attached automatically, including unsaved content.
3. When the turn finishes, press `<leader>ad` to review its changes. With agentic-indexer installed, use `<leader>ar` to see the recommended reading order.

You don't have to wait for a turn to finish: press `<CR>` to send a message into it, for example to answer a question or correct its course, or `<M-q>` to queue the message until the turn ends. Claude Code, Codex and OpenCode take messages mid-turn; for other agents, `<CR>` queues too.

To ask about a particular block of code, select it and press `<leader>av`. Press `?` in the composer's normal mode for key hints.

## Features

### Review in reading order

An agent can change a dozen files in a minute, and a diff lists them alphabetically. `<leader>ar` lists them in the order that makes sense to read: each file comes before the files that use it, so you know what `show()` does now before you reach the code that calls it.

![The changes list: money.py comes first with a changed function signature, then the two files that use it and their test, and the tests to run at the end](docs/images/changes.png)

- See which functions, classes and fields were added, removed or changed, and which signatures.
- Press `<CR>` to jump to one, `d` for the file's diff, or `<C-q>` to send the list to quickfix.
- Press `<Tab>` to flip the order and start from the entry points.
- Review a whole branch the same way with `:AgenticChanges main`, whoever wrote it.

This needs [agentic-indexer](https://github.com/mdudeja/agentic-indexer#install), a code index that runs on your machine. Install it, then run `agentic-indexer init` once in each project.

### Review a turn, hunk by hunk

`<leader>ad` shows everything the last turn changed on disk.

| Key | Action |
| --- | --- |
| `a` / `r` | Accept / reject a hunk |
| `A` / `R` | Accept / reject an entire file |
| `<CR>` | Open a side-by-side diff |

Changes are already present on disk. Acceptance marks a reviewed change, and rejection restores the relevant content from the checkpoint. For an open buffer with unsaved edits, a hunk rejection updates that buffer rather than automatically saving it.

![The review window: a diff of statement.py with removed and added lines, and the review keys on top](docs/images/review.png)

### Roll back to any turn

In git repositories, agentic captures a checkpoint before sending a prompt. Checkpoints include tracked and non-ignored untracked files, without modifying the ordinary index, stash or branch history.

Use `<leader>aD` to choose a checkpoint, or press `<CR>` on a turn's `## You` header. A backup checkpoint is created before restoring the workspace, making the rollback itself reversible. Git worktrees are supported; the rollback applies to the checkout where the checkpoint was taken.

![The checkpoint picker: two turns on the left, and on the right the two files a rollback would change](docs/images/checkpoints.png)

### Switch agents, models and modes

- `<leader>ap` — choose an installed provider.
- `<leader>am` — select a model.
- `<leader>ao` — select a mode.
- `<leader>ac` — other provider settings, such as reasoning effort.
- `<leader>as` — manage known sessions, including sessions started through the agent's own CLI.

Feature availability depends on the selected agent and its ACP implementation.

![The provider picker, listing Claude, Codex, Copilot, Echo, Gemini and OpenCode](docs/images/providers.png)

### Give it the right context

With [blink.cmp](https://github.com/saghen/blink.cmp), type `@` to complete context mentions, or use the normal-mode pickers.

| Mention | Attaches |
| --- | --- |
| `@path/to/file` or `@file:10-20` | A file or specified lines |
| `@selection` | The last visual selection |
| `@diagnostics` | Current diagnostics |
| `@workspace` | Workspace file outline |
| `@image` / `@link` | An image or URL |

Type `/` at the beginning of the prompt for the selected agent's available slash commands.

### Hand a task to another agent

When one agent runs out of quota or you want another model to continue, run:

```vim
:AgenticHandoff codex
```

The plugin opens a new session with the conversation, changed files and diff attached, ready for you to send the prompt. The handoff works even if the first agent has stopped.

### Skills and MCP for every agent

**Shared skills:** put a skill in `~/.config/agentic/skills` once, and it's linked into every agent you have installed. Run `:AgenticSkills adopt` to adopt existing skills or choose ones from collections such as [agentic-skills](https://github.com/mdudeja/agentic-skills).

**Shared MCP tools:** With [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim), every agent can use configured MCP servers and editor tools, including diagnostics, LSP queries and unsaved buffers. Requires Node.js 22 or newer.

**Engineering workflows:** With the relevant [agentic-skills](https://github.com/mdudeja/agentic-skills) skills installed, open the issue dashboard with `:AgenticDashboard` or `<leader>ai`, and draft commit messages with `:AgenticCommitMessage` or `<leader>ag`.

### And more

- **Notifications** when a turn ends or the agent needs an answer while you're in another window.
- **Buffer-aware file access:** agents that read and write through the editor see your unsaved text, and need your permission outside the workspace.
- **Secrets from a password manager,** passed only to the agent's environment. See `:help agentic-secrets`.
- **Usage stats** per agent and model, with `<leader>aS`.

## Keys

| Key | Action | Key | Action |
| --- | --- | --- | --- |
| `<leader>at` | Toggle sidebar | `<leader>ad` | Review latest turn |
| `<leader>av` | Ask about selection | `<leader>ar` | Changes in reading order |
| `<leader>an` | New session | `<leader>aD` | Checkpoints / rollback |
| `<leader>as` | Sessions | `<leader>ah` | Agent handoff |
| `<leader>ap` | Switch agent | `<leader>ag` | Draft commit message |
| `<leader>am` | Pick model | `<leader>ai` | Issue dashboard |
| `<leader>ao` | Pick mode | `<leader>aS` | Usage statistics |
| `<leader>ac` | Agent settings | `<leader>ax` | Cancel turn |

The dashboard and commit-message bindings require the relevant [agentic-skills](https://github.com/mdudeja/agentic-skills) skills. Reading-order review requires [agentic-indexer](https://github.com/mdudeja/agentic-indexer).

<details>
<summary><b>Composer keys</b></summary>

| Key | Mode | Action |
|---|---|---|
| `<CR>`, `<C-s>` | n, i | send; during a turn, into that turn |
| `<M-q>` | n, i | queue: send once the running turn ends |
| `<C-c>` | n, i | cancel the running turn |
| `<C-x>` | n, i | leave the current file out of the next prompt |
| `<S-Tab>` | n, i | next mode |
| `<C-o>` | n, i | pick model |
| `<M-m>` | n, i | pick mode |
| `<M-o>` | n, i | agent settings |
| `<M-s>` | n, i | sessions |
| `<M-p>` | n, i | switch agent |
| `/` | n | the agent's slash commands |
| `:` | n | attach files |
| `,` | n | attach buffers |
| `@s` | n | attach a function or class |
| `@d` | n | attach diagnostics |
| `?` | n | show all keys |
| `q` | n | close |

Change or turn off the ones that aren't for attaching context with `composer_keys`. More in `:help agentic-keys`.

</details>

## Commands

| Command | What it does |
| --- | --- |
| `:AgenticToggle` | Open or close the sidebar |
| `:AgenticProvider [name]` | Switch providers |
| `:AgenticSessions[!]` | Open, rename or delete sessions; bang asks all installed agents |
| `:AgenticReview [sha]` | Review the latest turn or changes since a checkpoint |
| `:AgenticChanges [rev]` | Review changed files in reading order |
| `:AgenticCheckpoints` | Browse checkpoints, review or restore |
| `:AgenticHandoff [provider]` | Continue the task on another agent |
| `:AgenticSkills [sync\|new\|adopt]` | Manage shared skills |
| `:AgenticDashboard` | Open the issue dashboard (requires [agentic-skills](https://github.com/mdudeja/agentic-skills)) |
| `:AgenticCommitMessage` | Draft a commit message (requires [agentic-skills](https://github.com/mdudeja/agentic-skills)) |
| `:AgenticStats [provider] [days]` | Usage statistics |
| `:AgenticLog` | View the log, including agent errors |

See `:help agentic-commands` for the remaining commands and options.

## Configuration

The options you're most likely to change, with their defaults:

```lua
opts = {
  provider = "echo", -- scripted test agent; choose your own provider
  auto_context = true,
  resume_last_session = true,
  markdown = true,
  views = {
    main = { split = "right", size = { width = 0.33 } },
    chat = { anchor = "main", split = "below", size = { height = 0.2, max_height = 0.5 } },
  },
  checkpoints = { keep = 200 }, -- or false
  notify = { when = "unfocused", min_seconds = 30 }, -- or false
  skills = { sources = {} },
  mcphub = {}, -- or false
}
```

Every option, including floating windows, custom agent commands and extra keymaps, is in [`:help agentic-config`](doc/agentic.txt).

## Integrations

Optional integrations can be configured automatically through the `agentic.deps` lazy.nvim import. Each is set up when you have it installed.

| Plugin | Purpose |
| --- | --- |
| [snacks.nvim](https://github.com/folke/snacks.nvim) | Pickers and prompts; installed by import |
| [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim) | Shared MCP servers; installed by import |
| [blink.cmp](https://github.com/saghen/blink.cmp) | Context mentions and slash-command completion |
| [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) | Rendered transcript |
| [lualine.nvim](https://github.com/nvim-lualine/lualine.nvim) | Clickable provider, model, mode and status |
| [edgy.nvim](https://github.com/folke/edgy.nvim) | Sidebar docking |
| [which-key.nvim](https://github.com/folke/which-key.nvim) | Key hints |

agentic.nvim doesn't suggest edits as you type. For Copilot's next edit suggestions, use [sidekick.nvim](https://github.com/folke/sidekick.nvim) next to it.

## Related projects

- [agentic-indexer](https://github.com/mdudeja/agentic-indexer) — Local-first codebase intelligence over MCP and CLI; powers dependency-ordered review.
- [agentic-skills](https://github.com/mdudeja/agentic-skills) — Human-in-the-loop engineering workflows, parallel worktrees, issue management and learning-focused Agent Skills.

Both are optional and can be used independently of Neovim.

## Help

Run `:help agentic` for the full in-editor documentation, including installation, commands, configuration, keymaps, worktrees and integrations.

For implementation details, see [docs/architecture.md](docs/architecture.md).

## Contributing

Issues and pull requests are welcome. Run the tests and formatting checks before submitting:

```bash
make test
stylua --check lua
```

The architecture documentation explains how to test using the scripted `echo` agent without requiring a provider account.

## License

[MIT](LICENSE)

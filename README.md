<div align="center">

# agentic.nvim

**Claude, Codex, Gemini, Copilot and OpenCode in one Neovim sidebar.**<br>
Chat with a coding agent, see what it changed in the order to read it, and roll back any turn.

[![Neovim 0.12+](https://img.shields.io/badge/Neovim-0.12%2B-57A143?logo=neovim&logoColor=white)](#requirements)
[![Agent Client Protocol](https://img.shields.io/badge/protocol-ACP-89b4fa)](https://agentclientprotocol.com)
[![MIT license](https://img.shields.io/badge/license-MIT-cba6f7)](LICENSE)

[Install](#install) · [Quick start](#quick-start) · [Features](#features) · [Keys](#keys) · [Commands](#commands) · [Configuration](#configuration) · [Help](doc/agentic.txt)

</div>

![A Python file next to the agentic sidebar: Claude has finished a turn, reports that 11 tests pass, and the transcript offers a review of the 2 files it changed](docs/images/hero.png)

agentic.nvim is a Neovim plugin that talks to the coding agents you already use, over the [Agent Client Protocol](https://agentclientprotocol.com) (ACP). It starts the agent's own CLI and uses the login that CLI already has. There is no server to run, and it's all Lua.

## Why agentic.nvim

- **Know where to start reading.** After a big change, get the files in [review order](#review-in-reading-order): what everything else depends on comes first, and the tests to run come last.
- **One interface for every agent.** Switch agents with a key, or [hand a task over](#hand-a-task-to-another-agent) when one runs out of quota.
- **Every turn can be undone.** In a git repository, a checkpoint is taken before each prompt, without touching your index, stash or branches.
- **Review what really changed.** Accept or reject hunks from everything a turn did on disk, including shell commands and formatters.
- **It sees what you see.** Your current file or selection goes along with the prompt, unsaved edits included. Add other files, diagnostics or images with `@`.
- **Shared setup.** Your [skills](#skills-and-mcp-for-every-agent) and MCP servers work in every agent.

## Requirements

- Neovim 0.12 or later.
- At least one agent CLI on your `PATH`, signed in:

  | Agent | Command agentic runs | Install |
  |---|---|---|
  | Claude | `claude-agent-acp` | `npm i -g @agentclientprotocol/claude-agent-acp` |
  | Codex | `codex-acp` | `npm i -g @agentclientprotocol/codex-acp` |
  | Gemini | `gemini --acp` | `npm i -g @google/gemini-cli` |
  | Copilot | `copilot --acp` | `npm i -g @github/copilot` |
  | OpenCode | `opencode acp` | `npm i -g opencode-ai` |

- git, for checkpoints, review and rollback.
- Recommended: [agentic-indexer](https://github.com/mdudeja/agentic-indexer#install), for [reviewing in reading order](#review-in-reading-order).
- A [Nerd Font](https://www.nerdfonts.com), for the icons.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "mdudeja/agentic.nvim",
  lazy = false,
  import = "agentic.deps", -- snacks.nvim, mcphub.nvim and the integrations below
  opts = {
    provider = "claude", -- or "codex", "gemini", "copilot", "opencode"
  },
}
```

Then run `:checkhealth agentic`. It checks Neovim, the agent CLIs and the optional tools.

<details>
<summary><b>Without <code>import</code></b>: a minimal install, configuring the integrations yourself</summary>

```lua
{
  "mdudeja/agentic.nvim",
  lazy = false,
  dependencies = { "folke/snacks.nvim" }, -- pickers; without it, vim.ui.select
  opts = { provider = "claude", mcphub = false },
}
```

```lua
-- render-markdown.nvim
file_types = { "markdown", "agentic" }

-- blink.cmp
sources = {
  providers = { agentic = { name = "Agentic", module = "agentic.cmp.blink" } },
  per_filetype = { agentic_input = { "agentic", "buffer" } },
}
-- in the composer, open the menu by itself only for `@` and `/`
completion = { menu = { auto_show = function()
  return vim.bo.filetype == "agentic_input" and require("agentic.cmp.blink").auto_show()
end } }

-- lualine.nvim
extensions = { "agentic" }
-- or place components anywhere
lualine_x = { { "agentic", item = "model" }, { "agentic", item = "mode" } }
```

</details>

## Quick start

1. Press `<leader>at`. The sidebar opens and your agent starts. If you worked here before, your last session continues.
2. Type a prompt and press `<CR>`. The file you were editing is attached automatically.
3. When the turn ends, press `<leader>ar` to see what changed in reading order, or `<leader>ad` to accept and reject hunks.

To ask about specific code, select it and press `<leader>av`. Press `?` in the composer's normal mode to see every key.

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

`<leader>ad` shows everything the last turn changed on disk. Press `a` to accept a hunk, `r` to reject it, `A` or `R` for the whole file, and `<CR>` for a side-by-side diff.

![The review window: a diff of statement.py with removed and added lines, and the review keys on top](docs/images/review.png)

### Roll back to any turn

`<leader>aD` lists the checkpoints and what going back would change. You can also press `<CR>` on any `## You` header in the transcript. A backup is taken first, so a rollback can be undone too. Git worktrees are covered.

![The checkpoint picker: two turns on the left, and on the right the two files a rollback would change](docs/images/checkpoints.png)

### Switch agents, models and modes

`<leader>ap` switches the agent, `<leader>am` the model and `<leader>ao` the mode. `<leader>ac` has every other setting the agent offers, such as reasoning effort. `<leader>as` lists your sessions, including ones started in the agent's own CLI.

![The provider picker, listing Claude, Codex, Copilot, Echo, Gemini and OpenCode](docs/images/providers.png)

### Give it the right context

Type `@` in the composer (with [blink.cmp](https://github.com/saghen/blink.cmp)), or use the pickers in normal mode:

| Mention | Attaches |
|---|---|
| `@path/to/file`, `@file:10-20` | a file, or some of its lines |
| `@selection` | your last visual selection |
| `@diagnostics` | all current diagnostics |
| `@workspace` | an outline of the workspace's files |
| `@image`, `@link` | an image, or a URL |

Type `/` at the start of a prompt for the agent's own slash commands.

### Hand a task to another agent

`:AgenticHandoff codex` opens a Codex session with the conversation, the changed files and their diff attached, ready to send. It works even if the first agent has stopped.

### Skills and MCP for every agent

- **Skills:** put a skill in `~/.config/agentic/skills` once, and it's linked into every agent you have installed. `:AgenticSkills adopt` brings in skills you already have, or a collection such as [agentic-skills](https://github.com/mdudeja/agentic-skills).
- **MCP:** servers from [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim) reach every agent, along with editor tools for diagnostics, LSP and unsaved buffers. Needs Node.js 22 or later.

### And more

- **Notifications** when a turn ends or the agent needs an answer while you're in another window.
- **Buffer-aware file access:** agents that read and write through the editor see your unsaved text, and need your permission outside the workspace.
- **Secrets from a password manager,** passed only to the agent's environment. See `:help agentic-secrets`.
- **Usage stats** per agent and model, with `<leader>aS`.

## Keys

| Key | Action | Key | Action |
|---|---|---|---|
| `<leader>at` | open or close the sidebar | `<leader>ad` | review the last turn |
| `<leader>av` | ask about the selection | `<leader>ar` | changes in reading order |
| `<leader>an` | new session | `<leader>aD` | checkpoints, roll back |
| `<leader>as` | sessions | `<leader>ah` | hand off to another agent |
| `<leader>ap` | switch agent | `<leader>ag` | draft a commit message |
| `<leader>am` | pick model | `<leader>ai` | issues dashboard |
| `<leader>ao` | pick mode | `<leader>aS` | usage stats |
| `<leader>ac` | agent settings | `<leader>ax` | cancel the turn |

`<leader>ag` and `<leader>ai` need skills from [agentic-skills](https://github.com/mdudeja/agentic-skills).

<details>
<summary><b>Composer keys</b></summary>

| Key | Mode | Action |
|---|---|---|
| `<CR>`, `<C-s>` | n, i | send |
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
|---|---|
| `:AgenticToggle` | Open or close the sidebar |
| `:AgenticProvider [name]` | Switch agent |
| `:AgenticSessions[!]` | Switch, rename or delete sessions; `!` asks every installed agent |
| `:AgenticReview [sha]` | Review the last turn, or everything since a checkpoint |
| `:AgenticChanges [rev]` | Changes in reading order, since the last turn or a branch, tag or commit |
| `:AgenticCheckpoints` | Roll back to a checkpoint, or review since it |
| `:AgenticHandoff [provider]` | Continue the task on another agent |
| `:AgenticSkills [sync\|new\|adopt]` | Manage the shared skills |
| `:AgenticStats [provider] [days]` | Usage stats |
| `:AgenticLog` | The log, with the agent's error output |

The rest are in `:help agentic-commands`.

## Configuration

The options you're most likely to change, with their defaults:

```lua
opts = {
  provider = "echo", -- a scripted test agent, so set your own
  auto_context = true, -- attach the current file or selection
  resume_last_session = true, -- continue the last session on startup
  markdown = true, -- show the transcript as markdown
  views = {
    main = { split = "right", size = { width = 0.33 } },
    chat = { anchor = "main", split = "below", size = { height = 0.2 } },
  },
  checkpoints = { keep = 200 }, -- or false
  notify = { when = "unfocused", min_seconds = 30 }, -- or false
  skills = { sources = {} }, -- skill collections to adopt from
  mcphub = {}, -- or false
}
```

Every option, including floating windows, custom agent commands and extra keymaps, is in [`:help agentic-config`](doc/agentic.txt).

## Integrations

All optional. With `import = "agentic.deps"`, each is set up when you have it installed:

| Plugin | What it adds |
|---|---|
| [snacks.nvim](https://github.com/folke/snacks.nvim) | Pickers and prompts (installed by `import`) |
| [mcphub.nvim](https://github.com/ravitemer/mcphub.nvim) | MCP servers for every agent (installed by `import`) |
| [blink.cmp](https://github.com/saghen/blink.cmp) | `@` and `/` completion in the composer |
| [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) | A rendered transcript |
| [lualine.nvim](https://github.com/nvim-lualine/lualine.nvim) | Agent, model, mode and status, clickable |
| [edgy.nvim](https://github.com/folke/edgy.nvim) | Docks the sidebar |
| [which-key.nvim](https://github.com/folke/which-key.nvim) | Key hints |

agentic.nvim doesn't suggest edits as you type. For Copilot's next edit suggestions, use [sidekick.nvim](https://github.com/folke/sidekick.nvim) next to it.

## Contributing

Issues and pull requests are welcome. Run `make test` and `stylua --check lua` before you send one. [docs/architecture.md](docs/architecture.md) explains how the plugin works and how to try it with the scripted `echo` agent, without an account.

## License

[MIT](LICENSE)

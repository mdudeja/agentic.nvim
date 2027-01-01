# Architecture and development

For contributors. For using the plugin, see the [README](../README.md) and [`:help agentic`](../doc/agentic.txt).

## How it works

The plugin is an ACP client. It starts the provider's agent CLI as a job and
exchanges newline-delimited JSON-RPC 2.0 with it over stdio
(`lua/agentic/acp/`). Nothing waits synchronously: every request takes a
callback, and messages are handled in the order they arrive, so a prompt's
result never overtakes the updates streamed before it.

- `acp/jsonrpc.lua`: the stdio connection (requests, responses, notifications).
- `acp/agent.lua`: start, `initialize` and sign-in; sessions (`new`, `load`,
  `resume`, `list`, `delete`, `set_title`); prompts, steering and cancelling; config
  options; tool-call tracking.
- `rpc/api.lua`: the calls the UI makes, each with a `cb(result, err)`.

The agent's `session/update` notifications (`agent_message_chunk`,
`agent_thought_chunk`, `tool_call`, `plan`, `usage_update`,
`config_option_update`, `available_commands_update`, …) are rendered into the
transcript by `lua/agentic/ui/render.lua`. Only the active session's updates
are shown.

A message sent during a turn goes to the agent with the `_session/steering`
extension when `initialize` advertises it (`_meta.steering.supported`). Never
send a second `session/prompt` during a turn: Gemini aborts the running one and
OpenCode refuses. Other agents' messages, and any the turn didn't take
(`promptRequired`), wait in `state.queued` and `ui/chat.lua` sends them one per
turn.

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
    fit.lua           grows the composer with its text
    follow.lua        whether the transcript scrolls along with new output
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

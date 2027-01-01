-- A scripted ACP agent for tests and demos: `nvim --clean -l echo_agent.lua`.
--
-- Speaks ACP (JSON-RPC over stdio). A prompt starting with `/<scenario>`
-- runs that scenario (see `/help`); any other prompt is echoed back. Sessions
-- live in memory: `session/list` lists them and `session/load` replays them.
--
-- ECHO_STUB_DELAY_MS scales every pause (default 30 ms per streamed word).
-- ECHO_SEED_SESSIONS="id=title,id2=title2" starts with those sessions (in the
-- agent's cwd), as if made earlier.
-- ECHO_STEERING: `off` doesn't offer `_session/steering`, `idle` always answers
-- that no turn is running.

local uv = vim.uv
local E = vim.empty_dict
local DEFAULT_DELAY = 30
local SPEED = (tonumber(os.getenv("ECHO_STUB_DELAY_MS")) or DEFAULT_DELAY) / DEFAULT_DELAY
local PROMPT_TEXT = os.getenv("ECHO_PROMPT_TEXT") or "Echo summary chunk"
local CANCELLED = "__cancelled__"

local function write(msg)
  msg.jsonrpc = "2.0"
  io.stdout:write(vim.json.encode(msg) .. "\n")
  io.stdout:flush()
end

local function config_options()
  return {
    {
      id = "mode",
      category = "mode",
      name = "Mode",
      type = "select",
      currentValue = "mode1",
      options = { { name = "Mode 1", value = "mode1" }, { name = "Mode 2", value = "mode2" } },
    },
    {
      id = "model",
      category = "model",
      name = "Model",
      type = "select",
      currentValue = "model1",
      options = { { name = "Model 1", value = "model1" }, { name = "Model 2", value = "model2" } },
    },
    {
      id = "thought_level",
      category = "thought_level",
      name = "Thought Level",
      type = "select",
      currentValue = "medium",
      options = {
        { name = "Low", value = "low" },
        { name = "Medium", value = "medium" },
        { name = "High", value = "high" },
      },
    },
  }
end

---@class EchoSession
---@field id string
---@field cwd string
---@field title string?
---@field updatedAt string
---@field history table[]
---@field options table[]
---@field running thread?
---@field cancelled boolean
---@field mcpServers table[]?

---@type table<string, EchoSession>
local sessions = {}
local order = {}
local counter = 0

---@return string
local function now()
  return os.date("!%Y-%m-%dT%H:%M:%SZ") --[[@as string]]
end

local function next_id(prefix)
  counter = counter + 1
  return string.format("%s-%d-%d", prefix, os.time(), counter)
end

local function update(session, u)
  session.history[#session.history + 1] = u
  session.updatedAt = now()
  write({ method = "session/update", params = { sessionId = session.id, update = u } })
end

-- Requests to the client, answered asynchronously.
local pending = {}
local request_counter = 0

--- Inside a scenario coroutine: sends a request and waits for the reply.
--- `params` may be a JSON string, to fix the order of its keys on the wire.
local function request(method, params)
  request_counter = request_counter + 1
  local id = "echo-req-" .. request_counter
  local co = coroutine.running()
  pending[id] = function(result, err)
    local ok, e = coroutine.resume(co, result, err)
    if not ok and e ~= CANCELLED then
      io.stderr:write("scenario error: " .. tostring(e) .. "\n")
    end
  end
  if type(params) == "string" then
    io.stdout:write(
      string.format(
        '{"jsonrpc":"2.0","id":%s,"method":%s,"params":%s}\n',
        vim.json.encode(id),
        vim.json.encode(method),
        params
      )
    )
    io.stdout:flush()
  else
    write({ id = id, method = method, params = params })
  end
  local result, err = coroutine.yield()
  if err then
    error({ code = err.code, message = err.message }, 0)
  end
  return result
end

--- Inside a scenario coroutine: waits `ms` (scaled), failing if cancelled.
local function make_pause(session)
  return function(ms)
    if session.cancelled then
      error(CANCELLED, 0)
    end
    local co = coroutine.running()
    vim.defer_fn(function()
      coroutine.resume(co)
    end, math.max(0, math.floor(ms * SPEED)))
    coroutine.yield()
    if session.cancelled then
      error(CANCELLED, 0)
    end
  end
end

local SAMPLE_OLD = "function add(a, b) {\n  return a + b\n}\n"
local SAMPLE_NEW = "/** Adds two numbers. */\nfunction add(a: number, b: number): number {\n  return a + b\n}\n"
local MARKDOWN = [[## Echo stub: markdown

Here is a **bold** claim, some `inline code`, and a [link](https://agentclientprotocol.com).

1. First item
2. Second item
   - nested bullet

```typescript
function greet(name: string): string {
  return `Hello, ${name}!`
}
```

| Column | Value |
|--------|-------|
| alpha  | 1     |
| beta   | 2     |

> A blockquote to finish.
]]

local SCENARIOS = {}
local NAMES = {}

local function scenario(name, description, hint, run)
  SCENARIOS[name] = { description = description, hint = hint, run = run }
  NAMES[#NAMES + 1] = name
end

local function available_commands()
  local list = {}
  for _, name in ipairs(NAMES) do
    local s = SCENARIOS[name]
    list[#list + 1] = { name = name, description = s.description, input = s.hint and { hint = s.hint } or nil }
  end
  return { sessionUpdate = "available_commands_update", availableCommands = list }
end

--- Streams `text` as word-sized chunks.
local function stream(ctx, text, kind, delay)
  local message_id = next_id("msg")
  for piece in text:gmatch("%S+%s*") do
    ctx.update({
      sessionUpdate = kind or "agent_message_chunk",
      messageId = message_id,
      content = { type = "text", text = piece },
    })
    ctx.pause(delay or DEFAULT_DELAY)
  end
  local lead = text:match("^%s+")
  if lead and not text:match("%S") then
    ctx.update({
      sessionUpdate = kind or "agent_message_chunk",
      messageId = message_id,
      content = { type = "text", text = lead },
    })
  end
end

local function say(ctx, text)
  stream(ctx, text)
end

scenario("help", "List the available stub scenarios", nil, function(ctx)
  local lines = {}
  for _, name in ipairs(NAMES) do
    local s = SCENARIOS[name]
    lines[#lines + 1] = string.format("- `/%s%s` — %s", name, s.hint and (" " .. s.hint) or "", s.description)
  end
  say(ctx, "### Echo stub scenarios\n\n" .. table.concat(lines, "\n") .. "\n")
end)

scenario("commands", "Re-send the scenarios as ACP available commands", nil, function(ctx)
  ctx.update(available_commands())
  say(ctx, "Re-sent the stub scenarios as available commands.")
end)

scenario("markdown", "Stream a markdown-heavy agent message", nil, function(ctx)
  say(ctx, MARKDOWN)
end)

scenario("thought", "Stream agent thoughts, then an answer", nil, function(ctx)
  stream(
    ctx,
    "The user wants to see reasoning. I should think step by step, consider the options, and then answer concisely.",
    "agent_thought_chunk"
  )
  say(ctx, "Done thinking — here is the answer: **42**.")
end)

scenario("slow", "Stream a long message slowly (to test cancel)", "[seconds]", function(ctx)
  local seconds = tonumber(ctx.args[1]) or 15
  local words = math.max(1, math.floor(seconds * 1000 / 150 + 0.5))
  local parts = {}
  for i = 1, words do
    parts[i] = (i % 12 == 0) and ("word" .. i .. ".\n") or ("word" .. i)
  end
  stream(ctx, table.concat(parts, " "), "agent_message_chunk", 150)
end)

scenario("resource", "Send resource_link and embedded resource content blocks", nil, function(ctx)
  say(ctx, "Here are some references:\n")
  ctx.update({
    sessionUpdate = "agent_message_chunk",
    content = {
      type = "resource_link",
      uri = "file://" .. ctx.cwd .. "/README.md",
      name = "README.md",
      mimeType = "text/markdown",
    },
  })
  ctx.update({
    sessionUpdate = "agent_message_chunk",
    content = {
      type = "resource",
      resource = { uri = "file://" .. ctx.cwd .. "/example.ts", mimeType = "text/x-typescript", text = SAMPLE_NEW },
    },
  })
end)

scenario("tool_call", "A read tool call: pending → in_progress → completed", "[path]", function(ctx)
  local path = ctx.args[1] or (ctx.cwd .. "/README.md")
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = "Read " .. path,
    kind = "read",
    status = "pending",
    locations = { { path = path, line = 1 } },
    rawInput = { path = path },
  })
  ctx.pause(400)
  ctx.update({ sessionUpdate = "tool_call_update", toolCallId = id, status = "in_progress" })
  ctx.pause(800)
  ctx.update({
    sessionUpdate = "tool_call_update",
    toolCallId = id,
    status = "completed",
    content = { { type = "content", content = { type = "text", text = "(42 lines read)" } } },
    rawOutput = { lines = 42 },
  })
  say(ctx, "I read `" .. path .. "`.")
end)

scenario("tool_failed", "A tool call that fails", nil, function(ctx)
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = 'Search for "nonexistent_symbol"',
    kind = "search",
    status = "in_progress",
    rawInput = { query = "nonexistent_symbol" },
  })
  ctx.pause(700)
  ctx.update({
    sessionUpdate = "tool_call_update",
    toolCallId = id,
    status = "failed",
    content = { { type = "content", content = { type = "text", text = "Error: ripgrep exited with code 2" } } },
  })
  say(ctx, "The search failed, sorry.")
end)

scenario("tools", "Several concurrent tool calls of different kinds", nil, function(ctx)
  local ids = {}
  for _, kind in ipairs({ "read", "search", "fetch", "think", "execute" }) do
    local id = next_id("tool")
    ids[#ids + 1] = id
    ctx.update({
      sessionUpdate = "tool_call",
      toolCallId = id,
      title = "A " .. kind .. " tool",
      kind = kind,
      status = "in_progress",
    })
  end
  for _, id in ipairs(ids) do
    ctx.pause(500)
    ctx.update({ sessionUpdate = "tool_call_update", toolCallId = id, status = "completed" })
  end
  say(ctx, "All tools finished.")
end)

scenario("diff", "An edit tool call carrying a diff", "[path]", function(ctx)
  local path = ctx.args[1] or (ctx.cwd .. "/example.ts")
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = "Edit " .. path,
    kind = "edit",
    status = "in_progress",
    locations = { { path = path, line = 1 } },
  })
  ctx.pause(500)
  ctx.update({
    sessionUpdate = "tool_call_update",
    toolCallId = id,
    status = "completed",
    content = { { type = "diff", path = path, oldText = SAMPLE_OLD, newText = SAMPLE_NEW } },
  })
  say(ctx, "Added types and a doc comment.")
end)

scenario("permission", "Ask for permission before an edit; outcome drives the tool call", "[path]", function(ctx)
  local path = ctx.args[1] or (ctx.cwd .. "/example.ts")
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = "Edit " .. path,
    kind = "edit",
    status = "pending",
    locations = { { path = path } },
    content = { { type = "diff", path = path, oldText = SAMPLE_OLD, newText = SAMPLE_NEW } },
  })
  -- Like Codex, the request carries only the tool call id.
  local response = ctx.request("session/request_permission", {
    sessionId = ctx.sessionId,
    toolCall = { toolCallId = id },
    options = {
      { optionId = "allow-once", name = "Allow once", kind = "allow_once" },
      { optionId = "allow-always", name = "Always allow", kind = "allow_always" },
      { optionId = "reject-once", name = "Reject", kind = "reject_once" },
      { optionId = "reject-always", name = "Always reject", kind = "reject_always" },
    },
  })
  local outcome = response and response.outcome or {}
  if outcome.outcome == "cancelled" then
    return { stopReason = "cancelled" }
  end
  local allowed = tostring(outcome.optionId or ""):match("^allow") ~= nil
  ctx.update({ sessionUpdate = "tool_call_update", toolCallId = id, status = allowed and "completed" or "failed" })
  say(
    ctx,
    string.format(
      "Permission outcome: `%s` — %s.",
      tostring(outcome.optionId),
      allowed and "edit applied" or "edit skipped"
    )
  )
end)

scenario("read_file", "Ask the client to read a file (fs/read_text_file)", "<path> [line] [limit]", function(ctx)
  local path = ctx.args[1] or "README.md"
  local res = ctx.request("fs/read_text_file", {
    sessionId = ctx.sessionId,
    path = path,
    line = tonumber(ctx.args[2]),
    limit = tonumber(ctx.args[3]),
  })
  say(ctx, string.format("Read `%s`:\n\n```\n%s\n```\n", path, res.content))
end)

scenario("write_file", "Ask the client to write a file (fs/write_text_file)", "[path] [text...]", function(ctx)
  local path = ctx.args[1] or ".agentic/echo-stub.txt"
  local text = #ctx.args > 1 and (table.concat(ctx.args, " ", 2) .. "\n")
    or ("Written by the echo stub at " .. now() .. "\n")
  ctx.request("fs/write_text_file", { sessionId = ctx.sessionId, path = path, content = text })
  say(ctx, "Wrote `" .. path .. "`.")
end)

scenario("touch", "Write a workspace file directly, bypassing fs/write_text_file", "<path> [text...]", function(ctx)
  local path = ctx.args[1] or "echo-touched.txt"
  local text = #ctx.args > 1 and (table.concat(ctx.args, " ", 2) .. "\n")
    or ("Touched by the echo stub at " .. now() .. "\n")
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = "Write " .. path,
    kind = "edit",
    status = "in_progress",
    locations = { { path = path } },
    rawInput = { path = path },
  })
  local full = path:sub(1, 1) == "/" and path or (ctx.cwd .. "/" .. path)
  local fd = io.open(full, "w")
  if fd then
    fd:write(text)
    fd:close()
  end
  ctx.update({ sessionUpdate = "tool_call_update", toolCallId = id, status = "completed" })
  say(ctx, "Wrote `" .. path .. "` directly.")
end)

scenario("terminal", "Run a command in a client terminal, embedded in a tool call", "[command...]", function(ctx)
  local command, args = "echo", { "hello from the echo agent" }
  if #ctx.args > 0 then
    command, args = table.concat(ctx.args, " "), {}
  end
  local created =
    ctx.request("terminal/create", { sessionId = ctx.sessionId, command = command, args = args, cwd = ctx.cwd })
  local terminal_id = created.terminalId
  local id = next_id("tool")
  ctx.update({
    sessionUpdate = "tool_call",
    toolCallId = id,
    title = "Run " .. command,
    kind = "execute",
    status = "in_progress",
    content = { { type = "terminal", terminalId = terminal_id } },
    rawInput = { command = command, args = args },
  })
  local exit = ctx.request("terminal/wait_for_exit", { sessionId = ctx.sessionId, terminalId = terminal_id })
  local out = ctx.request("terminal/output", { sessionId = ctx.sessionId, terminalId = terminal_id })
  ctx.request("terminal/release", { sessionId = ctx.sessionId, terminalId = terminal_id })
  ctx.update({
    sessionUpdate = "tool_call_update",
    toolCallId = id,
    status = exit.exitCode == 0 and "completed" or "failed",
    rawOutput = { exitCode = exit.exitCode, output = out.output },
  })
  say(ctx, string.format("Command exited with `%s`.", tostring(exit.exitCode)))
end)

scenario("elicitation", "Ask for structured input (form elicitation)", nil, function(ctx)
  -- Literal JSON: the fields must reach the client in this order.
  local response = ctx.request(
    "elicitation/create",
    string.format(
      [[{"mode":"form","sessionId":%s,"message":"Tell me a bit about the project.","requestedSchema":{"type":"object","properties":{]]
        .. [["name":{"type":"string","title":"Project name"},]]
        .. [["stars":{"type":"integer","title":"Stars","description":"GitHub stars"},]]
        .. [["public":{"type":"boolean","title":"Public?"},]]
        .. [["tags":{"type":"array","title":"Tags","items":{"type":"string","enum":["lua","neovim","acp"]}}]]
        .. [[},"required":["name"]}}]],
      vim.json.encode(ctx.sessionId)
    )
  )
  say(
    ctx,
    string.format(
      "Elicitation `%s`:\n\n```json\n%s\n```\n",
      tostring(response.action),
      vim.json.encode(response.content or vim.NIL)
    )
  )
end)

scenario("question", "Ask a question with choices and a free-text companion (like Claude)", nil, function(ctx)
  local response = ctx.request("elicitation/create", {
    mode = "form",
    sessionId = ctx.sessionId,
    message = "One question for you",
    requestedSchema = {
      type = "object",
      properties = {
        color = {
          type = "string",
          description = "Which color should the button be?",
          oneOf = { { const = "red", title = "Red" }, { const = "blue", title = "Blue" } },
        },
        color_custom = { type = "string" },
      },
      required = { "color" },
    },
  })
  say(ctx, string.format("Answer `%s`: `%s`", tostring(response.action), vim.json.encode(response.content or vim.NIL)))
end)

scenario("elicitation_url", "Ask the user to visit a URL (URL elicitation)", nil, function(ctx)
  local elicitation_id = next_id("elicit")
  local response = ctx.request("elicitation/create", {
    mode = "url",
    sessionId = ctx.sessionId,
    elicitationId = elicitation_id,
    url = "https://agentclientprotocol.com/protocol/elicitation",
    message = "Please sign in to continue.",
  })
  if response.action == "accept" then
    write({ method = "elicitation/complete", params = { elicitationId = elicitation_id } })
  end
  say(ctx, string.format("URL elicitation `%s`.", tostring(response.action)))
end)

scenario("plan", "Send a plan and progress its entries", nil, function(ctx)
  local entries = {
    { content = "Read the relevant files", priority = "high", status = "pending" },
    { content = "Write the change", priority = "high", status = "pending" },
    { content = "Run the tests", priority = "medium", status = "pending" },
    { content = "Update the docs", priority = "low", status = "pending" },
  }
  local function send()
    ctx.update({ sessionUpdate = "plan", entries = vim.deepcopy(entries) })
  end
  send()
  for _, entry in ipairs(entries) do
    ctx.pause(600)
    entry.status = "in_progress"
    send()
    ctx.pause(600)
    entry.status = "completed"
    send()
  end
  say(ctx, "Plan complete.")
end)

scenario("usage", "Send growing context usage (usage_update)", nil, function(ctx)
  for _, used in ipairs({ 12000, 48000, 110000, 185000 }) do
    ctx.update({
      sessionUpdate = "usage_update",
      used = used,
      size = 200000,
      cost = { amount = used / 1e6, currency = "USD" },
    })
    ctx.pause(500)
  end
  say(ctx, "Context is nearly full.")
end)

scenario("env", "Say whether an environment variable is set, and its length", "<NAME>", function(ctx)
  local value = os.getenv(ctx.args[1] or "")
  say(ctx, value and ("set (%d chars)"):format(#value) or "unset")
end)

scenario("mcp", "Name the MCP servers this session was given", nil, function(ctx)
  local names = {}
  for _, server in ipairs(ctx.session.mcpServers or {}) do
    names[#names + 1] = string.format("%s %s %s", server.name, server.type or "stdio", server.url or server.command or "")
  end
  say(ctx, #names > 0 and ("MCP: " .. table.concat(names, ", ")) or "MCP: none")
end)

scenario("title", "Rename the session (session_info_update)", "[title...]", function(ctx)
  local title = #ctx.args > 0 and table.concat(ctx.args, " ") or ("Echo stub " .. os.date("%H:%M:%S"))
  ctx.session.title = title
  ctx.update({ sessionUpdate = "session_info_update", title = title, updatedAt = now() })
  say(ctx, string.format('Renamed the session to "%s".', title))
end)

scenario("mode", "Switch the mode from the agent side (current_mode_update)", "[modeId]", function(ctx)
  local mode = ctx.args[1] or "mode2"
  ctx.update({ sessionUpdate = "current_mode_update", currentModeId = mode })
  say(ctx, "Switched mode to `" .. mode .. "`.")
end)

scenario("config", "Change the model from the agent side (config_option_update)", nil, function(ctx)
  for _, op in ipairs(ctx.session.options) do
    if op.id == "model" then
      op.currentValue = "model2"
    end
  end
  ctx.update({ sessionUpdate = "config_option_update", configOptions = ctx.session.options })
  say(ctx, "Switched the model to `model2`.")
end)

scenario(
  "stop",
  "End the turn with a given stop reason",
  "<end_turn|max_tokens|max_turn_requests|refusal|cancelled>",
  function(ctx)
    local reason = ctx.args[1] or "max_tokens"
    say(ctx, "Stopping with `" .. reason .. "`.")
    return { stopReason = reason }
  end
)

scenario("error", "Fail the prompt with a JSON-RPC error", "[message...]", function(ctx)
  say(ctx, "Something is about to go wrong…")
  error(
    { code = -32603, message = #ctx.args > 0 and table.concat(ctx.args, " ") or "Echo stub: simulated agent error" },
    0
  )
end)

scenario("auth", "Require sign-in for the next new session", nil, function(ctx)
  _G.ECHO_NEEDS_AUTH, _G.ECHO_AUTHED = true, false
  say(ctx, "The next `session/new` will need a sign-in.")
end)

--- Finds `/<scenario> args...` in the prompt's text blocks.
local function parse(texts)
  for _, text in ipairs(texts) do
    local name, rest = vim.trim(text):match("^/(%w[%w_]*)%s*(.*)$")
    if name and SCENARIOS[name] then
      local args = {}
      for arg in rest:gmatch("%S+") do
        args[#args + 1] = arg
      end
      return SCENARIOS[name], args
    end
  end
end

local function run_prompt(id, session, texts)
  session.cancelled = false
  local function finish(reason)
    session.running = nil
    -- Every turn reports the same (fake) token usage.
    local usage = { inputTokens = 100, outputTokens = 20, cachedReadTokens = 50, totalTokens = 170 }
    write({ id = id, result = { stopReason = reason, usage = usage } })
  end

  local s, args = parse(texts)
  if not s then
    local message_id = next_id("msg")
    update(
      session,
      { sessionUpdate = "agent_message_chunk", messageId = message_id, content = { type = "text", text = PROMPT_TEXT } }
    )
    update(
      session,
      { sessionUpdate = "agent_message_chunk", messageId = message_id, content = { type = "text", text = " (end)" } }
    )
    return finish("end_turn")
  end

  local ctx = {
    sessionId = session.id,
    session = session,
    cwd = session.cwd,
    args = args,
    update = function(u)
      update(session, u)
    end,
    request = request,
    pause = make_pause(session),
  }
  local co = coroutine.create(function()
    local ok, result = pcall(s.run, ctx)
    if ok then
      return finish(result and result.stopReason or "end_turn")
    end
    session.running = nil
    if result == CANCELLED or session.cancelled then
      return write({ id = id, result = { stopReason = "cancelled" } })
    end
    local e = type(result) == "table" and result or { message = tostring(result) }
    write({ id = id, error = { code = e.code or -32603, message = e.message or "scenario failed" } })
  end)
  session.running = co
  coroutine.resume(co)
end

local function open(params, id)
  local session = sessions[id]
  if not session then
    session = {
      id = id,
      cwd = params.cwd or uv.cwd() or ".",
      history = {},
      options = config_options(),
      updatedAt = now(),
      cancelled = false,
    }
    sessions[id] = session
    order[#order + 1] = id
  end
  if params.cwd then
    session.cwd = params.cwd
  end
  session.mcpServers = params.mcpServers or session.mcpServers
  return session
end

for pair in (os.getenv("ECHO_SEED_SESSIONS") or ""):gmatch("[^,]+") do
  local id, title = pair:match("^([^=]+)=(.*)$")
  if id then
    local session = open({}, id)
    session.title = title
    session.history = { { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "seeded" } } }
  end
end

local HANDLERS = {}

HANDLERS["initialize"] = function()
  return {
    protocolVersion = 1,
    agentCapabilities = {
      loadSession = true,
      sessionCapabilities = { list = E(), delete = E(), resume = E(), title = E() },
      mcpCapabilities = { http = true, sse = false },
      promptCapabilities = { image = true, embeddedContext = true },
    },
    agentInfo = { name = "echo", version = "1" },
    _meta = os.getenv("ECHO_STEERING") ~= "off" and { steering = { supported = true } } or nil,
    authMethods = { { id = "echo-login", name = "Echo login", description = "Pretend to sign in" } },
  }
end

HANDLERS["authenticate"] = function()
  _G.ECHO_AUTHED = true
  return {}
end

HANDLERS["_session/steering"] = function(params)
  local session = sessions[params.sessionId]
  if not session then
    return nil, { code = -32002, message = "Session not found" }
  end
  if not session.running or os.getenv("ECHO_STEERING") == "idle" then
    return { outcome = "promptRequired", reason = "noRunningTurn" }
  end
  local text = params.prompt[#params.prompt].text
  return { outcome = "injected" }, function()
    update(session, {
      sessionUpdate = "agent_message_chunk",
      content = { type = "text", text = "[steered: " .. text .. "]" },
    })
  end
end

HANDLERS["session/new"] = function(params)
  if (_G.ECHO_NEEDS_AUTH or os.getenv("ECHO_NEEDS_AUTH") == "1") and not _G.ECHO_AUTHED then
    return nil, { code = -32000, message = "Authentication required" }
  end
  local session = open(params, next_id("echo-session"))
  return { sessionId = session.id, configOptions = session.options }, function()
    update(session, available_commands())
  end
end

HANDLERS["session/load"] = function(params)
  local session = sessions[params.sessionId]
  if not session then
    return nil, { code = -32002, message = "Session not found: " .. tostring(params.sessionId) }
  end
  session.cwd = params.cwd or session.cwd
  for _, u in ipairs(session.history) do
    write({ method = "session/update", params = { sessionId = session.id, update = u } })
  end
  return { configOptions = session.options }, function()
    update(session, available_commands())
  end
end

HANDLERS["session/resume"] = function(params)
  local session = sessions[params.sessionId]
  if not session then
    return nil, { code = -32002, message = "Session not found: " .. tostring(params.sessionId) }
  end
  return { configOptions = session.options }
end

HANDLERS["session/list"] = function(params)
  local list = {}
  for i = #order, 1, -1 do
    local s = sessions[order[i]]
    if s and (not params.cwd or params.cwd == s.cwd) then
      list[#list + 1] = { sessionId = s.id, cwd = s.cwd, title = s.title, updatedAt = s.updatedAt }
    end
  end
  return { sessions = list }
end

HANDLERS["session/delete"] = function(params)
  sessions[params.sessionId] = nil
  return {}
end

HANDLERS["session/set_title"] = function(params)
  local session = sessions[params.sessionId]
  if not session then
    return nil, { code = -32002, message = "Session not found" }
  end
  session.title = params.title
  return {}
end

HANDLERS["session/set_config_option"] = function(params)
  local session = sessions[params.sessionId]
  if not session then
    return nil, { code = -32002, message = "Session not found" }
  end
  for _, op in ipairs(session.options) do
    if op.id == params.configId then
      op.currentValue = params.value
    end
  end
  return { configOptions = session.options }
end

local function on_message(msg)
  local id, method, params = msg.id, msg.method, msg.params or {}

  if method == nil and id ~= nil then
    local cb = pending[id]
    pending[id] = nil
    if cb then
      cb(msg.result, msg.error)
    end
    return
  end

  if id == nil then
    if method == "session/cancel" then
      local session = sessions[params.sessionId]
      if session and session.running then
        session.cancelled = true
        -- A scenario waiting on the client (permission) is answered `cancelled`
        -- by the client; one pausing notices at its next pause.
      end
    end
    return
  end

  if method == "session/prompt" then
    local session = sessions[params.sessionId]
    if not session then
      return write({ id = id, error = { code = -32002, message = "Session not found" } })
    end
    local texts = {}
    for _, block in ipairs(params.prompt or {}) do
      if block.type == "text" then
        texts[#texts + 1] = block.text
      end
    end
    -- Echo back what was received, so tests can see the prompt as sent.
    update(
      session,
      { sessionUpdate = "user_message_chunk", content = { type = "text", text = table.concat(texts, "\n") } }
    )
    if not session.title then
      session.title = (texts[#texts] or ""):sub(1, 40)
    end
    return run_prompt(id, session, texts)
  end

  local handler = HANDLERS[method]
  if not handler then
    return write({ id = id, error = { code = -32601, message = "Method not found: " .. tostring(method) } })
  end
  local result, after = handler(params)
  if result == nil then
    return write({ id = id, error = after })
  end
  write({ id = id, result = next(result) and result or vim.empty_dict() })
  if type(after) == "function" then
    after()
  end
end

local stdin = assert(uv.new_pipe(false))
stdin:open(0)
local partial = ""
local done = false
stdin:read_start(function(err, chunk)
  if err or not chunk then
    done = true
    return
  end
  partial = partial .. chunk
  while true do
    local nl = partial:find("\n", 1, true)
    if not nl then
      break
    end
    local line = partial:sub(1, nl - 1)
    partial = partial:sub(nl + 1)
    if line ~= "" then
      vim.schedule(function()
        local ok, msg = pcall(vim.json.decode, line)
        if ok and type(msg) == "table" then
          local handled, e = pcall(on_message, msg)
          if not handled then
            io.stderr:write("echo agent: " .. tostring(e) .. "\n")
          end
        end
      end)
    end
  end
end)

while not done do
  vim.wait(1000, function()
    return done
  end)
end

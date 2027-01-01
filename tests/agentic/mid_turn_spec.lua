-- Sends messages from the composer while a turn runs, against the scripted
-- echo agent: into the turn (steering), or queued until it ends.

describe("messages during a turn", function()
  local api, agent, chat, state
  local sent -- what reached the agent: { method, text }

  local function wait(cond, what)
    assert(vim.wait(5000, cond, 5), "timed out waiting for " .. what)
  end

  local function composer()
    return table.concat(vim.api.nvim_buf_get_lines(state.chat_buffer, 0, -1, false), "\n")
  end

  local function transcript()
    return table.concat(vim.api.nvim_buf_get_lines(state.main_buffer, 0, -1, false), "\n")
  end

  local function submit(text, opts)
    vim.api.nvim_buf_set_lines(state.chat_buffer, 0, -1, false, vim.split(text, "\n"))
    chat:submit(opts)
  end

  local function idle()
    wait(function()
      return not state.streaming and #state.queued == 0 and not chat.settling
    end, "every turn to end")
  end

  ---@param steering string? ECHO_STEERING
  local function start(steering)
    vim.env.ECHO_STEERING = steering
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    require("agentic.config").setup({ root = root, provider = "echo", mcphub = false, auto_context = false })
    require("agentic.state").setup()
    state = require("agentic.state").get()
    agent = require("agentic.acp.agent")
    api = require("agentic.rpc.api")
    chat = require("agentic.ui.chat").get()
    state.update("chat_buffer", vim.api.nvim_create_buf(false, true))
    state.update("main_buffer", vim.api.nvim_create_buf(false, true))
    require("agentic.acp.events").on("session_update", function(d)
      if d.updateType == "available_commands_update" then
        state.update("available_commands", d.update.availableCommands)
      end
      require("agentic.ui.render").session_update(state.main_buffer, d.update)
    end)

    sent = {}
    local request = agent.request
    agent.request = function(method, params, cb)
      if method == "session/prompt" or method == "_session/steering" then
        sent[#sent + 1] = { method, params.prompt[#params.prompt].text }
      end
      request(method, params, cb)
    end

    api.init("echo", function()
      api.new_session()
    end)
    wait(function()
      return state.session_id ~= nil and #state.available_commands > 0
    end, "a session")
  end

  before_each(function()
    vim.env.ECHO_STUB_DELAY_MS = "5"
  end)

  after_each(function()
    agent.stop()
    vim.env.ECHO_STEERING = nil
    vim.env.ECHO_STUB_DELAY_MS = nil
  end)

  it("go into the turn", function()
    start()
    submit("/slow 2")
    submit("use tabs")
    assert.are.equal("", composer())
    idle()
    assert.are.same({ { "session/prompt", "/slow 2" }, { "_session/steering", "use tabs" } }, sent)
    assert.is_truthy(transcript():find("## You\nuse tabs", 1, true))
    assert.is_truthy(transcript():find("[steered: use tabs]", 1, true))
  end)

  it("wait for the prompt that starts the turn", function()
    start()
    local go
    api._checkpoint_turn = function(_, _, cb)
      go = cb
    end
    submit("/slow 1")
    submit("use tabs")
    assert.are.same({}, sent)
    go()
    idle()
    assert.are.same({ "session/prompt", "/slow 1" }, sent[1])
    assert.are.same({ "_session/steering", "use tabs" }, sent[2])
  end)

  it("are queued on request, and sent one per turn", function()
    start()
    submit("/slow 1")
    submit("first", { queue = true })
    submit("second", { queue = true })
    assert.are.equal(2, #state.queued)
    assert.is_truthy(require("agentic.ui.statusline").parts.status():find("2 queued", 1, true))
    assert.is_nil(transcript():find("first", 1, true))
    idle()
    assert.are.same({
      { "session/prompt", "/slow 1" },
      { "session/prompt", "first" },
      { "session/prompt", "second" },
    }, sent)
  end)

  it("queueing with no turn running just sends", function()
    start()
    submit("hello", { queue = true })
    assert.is_true(state.streaming)
    idle()
    assert.are.same({ { "session/prompt", "hello" } }, sent)
  end)

  it("are queued when the agent can't steer", function()
    start("off")
    submit("/slow 1")
    submit("use tabs")
    assert.are.equal(1, #state.queued)
    idle()
    assert.are.same({ { "session/prompt", "/slow 1" }, { "session/prompt", "use tabs" } }, sent)
  end)

  it("become a prompt when the turn didn't take them", function()
    start("idle")
    submit("/slow 1")
    submit("use tabs")
    idle()
    assert.are.same({
      { "session/prompt", "/slow 1" },
      { "_session/steering", "use tabs" },
      { "session/prompt", "use tabs" },
    }, sent)
    local _, shown = transcript():gsub("## You\nuse tabs", "")
    assert.are.equal(1, shown)
  end)

  it("queue slash commands, but not paths", function()
    start()
    submit("/slow 1")
    submit("/markdown")
    assert.are.equal(1, #state.queued)
    submit("/etc/hosts is the file")
    assert.are.equal(1, #state.queued)
    idle()
    assert.are.same({ "_session/steering", "/etc/hosts is the file" }, sent[2])
    assert.are.same({ "session/prompt", "/markdown" }, sent[3])
  end)

  it("go back to the composer when the turn is cancelled", function()
    start()
    submit("/slow 5")
    state.add_context({ type = "text", text = "x", label = "picked" })
    submit("first", { queue = true })
    submit("second", { queue = true })
    assert.are.equal(0, #state.contexts)
    vim.api.nvim_buf_set_lines(state.chat_buffer, 0, -1, false, { "typing" })
    chat:cancel_turn()
    idle()
    assert.are.equal("first\n\nsecond\n\ntyping", composer())
    assert.are.equal("picked", state.contexts[1].label)
    assert.are.equal(1, #sent)
  end)

  it("go back to the composer when the agent dies", function()
    start()
    submit("/slow 5")
    submit("first", { queue = true })
    vim.fn.jobstop(agent.state.conn.job)
    idle()
    assert.are.equal("first", composer())
  end)

  it("go back to the composer when the session changed meanwhile", function()
    start()
    submit("/slow 1")
    submit("first", { queue = true })
    state.update("session_id", "another")
    -- And nothing can be sent to the other session yet.
    submit("for the other one")
    assert.are.equal("for the other one", composer())
    idle()
    assert.are.equal("first\n\nfor the other one", composer())
    assert.are.equal(1, #sent)
  end)

  it("<M-q> queues", function()
    start()
    vim.api.nvim_set_current_buf(state.chat_buffer)
    chat:_bind_keys(state.chat_buffer)
    submit("/slow 1")
    vim.api.nvim_buf_set_lines(state.chat_buffer, 0, -1, false, { "later" })
    vim.api.nvim_feedkeys(vim.keycode("<M-q>"), "x", false)
    assert.are.equal("later", state.queued[1].text)
    idle()
  end)
end)

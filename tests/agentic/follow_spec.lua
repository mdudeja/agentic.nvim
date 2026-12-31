-- Exercises when the transcript scrolls along with new output. Runs in a child
-- Neovim, since scroll events only fire from a real input loop.

describe("transcript following", function()
  local child

  local function lua(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end

  --- Sends keys and waits until they, and the events they cause, are handled.
  local function input(keys)
    vim.rpcrequest(child, "nvim_input", keys)
    vim.wait(60)
  end

  local function wheel(direction, times)
    for _ = 1, times do
      local pos = lua("return vim.api.nvim_win_get_position(_G.main)")
      vim.rpcrequest(child, "nvim_input_mouse", "wheel", direction, "", 0, pos[1] + 2, pos[2] + 2)
    end
    vim.wait(60)
  end

  --- Streams `n` lines, as the agent would.
  local function stream(n)
    lua(
      [[
      for i = 1, ... do
        require("agentic.acp.events").emit("session_update", {
          sessionId = "s", updateType = "agent_message_chunk",
          update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "line " .. i .. "\n" } },
        })
      end]],
      n
    )
    vim.wait(60)
  end

  local function top()
    return lua([[return vim.fn.line("w0", _G.main)]])
  end

  local function at_end()
    return lua([[return vim.fn.line("w$", _G.main) == vim.api.nvim_buf_line_count(_G.buf)]])
  end

  before_each(function()
    child = vim.fn.jobstart(
      { vim.v.progpath, "--embed", "--headless", "--clean", "--cmd", "set rtp+=" .. vim.fn.getcwd() },
      { rpc = true }
    )
    lua([[
      vim.o.mouse = "a"
      vim.o.lines, vim.o.columns = 30, 80
      require("agentic.config").setup({})
      require("agentic.state").setup()
      require("agentic.autocmds").setup()
      _G.composer = vim.api.nvim_get_current_win()
      vim.cmd("botright vsplit | enew")
      _G.main, _G.buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
      vim.bo.buftype = "nofile"
      local state = require("agentic.state").get()
      state.main_window, state.main_buffer = _G.main, _G.buf
      require("agentic.ui.main").get():_bind_handlers()
      vim.api.nvim_set_current_win(_G.composer)
    ]])
    stream(100)
  end)

  after_each(function()
    vim.fn.jobstop(child)
  end)

  it("follows by default", function()
    assert.is_true(at_end())
    stream(20)
    assert.is_true(at_end())
  end)

  for _, mode in ipairs({ "normal", "insert" }) do
    it("stays put after the wheel scrolls up from the composer (" .. mode .. "), until back at the end", function()
      if mode == "insert" then
        input("i")
      end
      wheel("up", 3)
      local before = top()
      stream(20)
      assert.are.equal(before, top())
      wheel("down", 40)
      stream(20)
      assert.is_true(at_end())
    end)
  end

  it("resumes when the wheel only just reaches the end", function()
    wheel("up", 2)
    wheel("down", 2)
    assert.is_true(at_end())
    stream(20)
    assert.is_true(at_end())
  end)

  it("stays put after <C-u> in the transcript, until G", function()
    lua("vim.api.nvim_set_current_win(_G.main)")
    input("<C-u>")
    local before = top()
    stream(20)
    assert.are.equal(before, top())
    input("G")
    stream(20)
    assert.is_true(at_end())
  end)

  it("stays put when the cursor leaves the last line, until the window is left", function()
    lua("vim.api.nvim_set_current_win(_G.main)")
    input("kk")
    local before = top()
    stream(1)
    assert.are.equal(before, top())
    input("G")
    input("kk")
    lua("vim.api.nvim_set_current_win(_G.composer)")
    stream(20)
    assert.is_true(at_end())
  end)

  it("keeps following when the window is resized", function()
    lua("vim.cmd('botright 10split')")
    vim.wait(60)
    stream(5)
    assert.is_true(at_end())
  end)

  it("still doesn't follow after a resize while reading further up", function()
    wheel("up", 10)
    lua("vim.cmd('botright 10split')")
    vim.wait(60)
    -- Neovim itself may shift the view to keep the cursor in it.
    local before = top()
    stream(5)
    assert.are.equal(before, top())
  end)

  it("follows again when a prompt is sent", function()
    wheel("up", 5)
    lua([[require("agentic.ui.main").get():scroll_to_bottom()]])
    stream(20)
    assert.is_true(at_end())
  end)
end)

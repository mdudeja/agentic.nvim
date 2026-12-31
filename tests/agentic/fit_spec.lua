-- Exercises the composer growing with its text. Runs in a child Neovim, since
-- it depends on real typing and window events.

describe("composer height", function()
  local child

  local function lua(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end

  local function input(keys)
    vim.rpcrequest(child, "nvim_input", keys)
    vim.wait(80)
  end

  local function height()
    return lua("return vim.api.nvim_win_get_height(require('agentic.state').get().chat_window)")
  end

  local function top()
    return lua("return vim.fn.line('w0', require('agentic.state').get().chat_window)")
  end

  local edgy_dir = os.getenv("EDGY_DIR") or (vim.fn.stdpath("data") .. "/lazy/edgy.nvim")

  local function start(opts, edgy)
    child = vim.fn.jobstart(
      { vim.v.progpath, "--embed", "--headless", "--clean", "--cmd", "set rtp+=" .. vim.fn.getcwd() },
      { rpc = true }
    )
    lua(
      [[
      local opts, edgy = ...
      vim.o.lines, vim.o.columns = 50, 120
      if edgy then
        vim.opt.rtp:append(edgy)
        require("edgy").setup({ right = {
          { ft = "agentic", title = "Agentic", size = { width = 0.33 }, wo = { winbar = false } },
          { ft = "agentic_input", title = "Prompt", size = { height = 0.2 }, wo = { winbar = false } },
        } })
      end
      require("agentic.config").setup(opts)
      require("agentic.state").setup()
      require("agentic.autocmds").setup()
      vim.cmd("botright 50vsplit | enew")
      local state = require("agentic.state").get()
      state.main_window, state.main_buffer = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
      vim.bo.buftype, vim.bo.filetype = "nofile", "agentic"
      require("agentic.ui.main").get():update_opts("main")
      require("agentic.ui.chat").new()
    ]],
      opts or vim.empty_dict(),
      edgy
    )
    vim.wait(80)
  end

  after_each(function()
    vim.fn.jobstop(child)
  end)

  it("grows line by line, showing all the text, and shrinks back", function()
    start()
    local base = height()
    assert.are.equal(10, base)
    input("one<S-CR>two")
    assert.are.equal(base, height())
    input(("<C-j>x"):rep(12))
    local grown = height()
    assert.is_true(grown > base)
    assert.are.equal(1, top())
    input("<C-j>x")
    assert.are.equal(grown + 1, height())
    assert.are.equal(1, top())
    input("<BS><BS>")
    assert.are.equal(grown, height())
    lua("require('agentic.ui.chat').get():_clear() require('agentic.ui.chat').get():_refresh_chip()")
    assert.are.equal(base, height())
  end)

  it("counts wrapped lines", function()
    start()
    input(("word "):rep(150))
    assert.is_true(height() > 14)
  end)

  it("stops at the limit, keeping the cursor in view", function()
    start()
    input(("<C-j>x"):rep(60))
    assert.are.equal(25, height())
    assert.are.equal(61, lua("return vim.fn.line('w$')"))
  end)

  it("keeps a height set by hand", function()
    start()
    lua("vim.api.nvim_win_set_height(0, 20)")
    vim.wait(80)
    input(("<C-j>x"):rep(5))
    assert.are.equal(20, height())
  end)

  it("still fits after the editor is resized", function()
    start()
    input(("<C-j>x"):rep(15))
    local grown = height()
    lua("vim.o.lines = 60 vim.api.nvim_exec_autocmds('VimResized', {})")
    vim.wait(120)
    assert.are.equal(grown, height())
    input("<Esc>ggdG")
    assert.are.equal(12, height()) -- 20% of the new height
  end)

  it("shrinks back even if something else resized it while grown", function()
    start()
    input(("<C-j>x"):rep(15))
    lua("vim.api.nvim_win_set_height(0, 20)")
    vim.wait(80)
    input("<Esc>ggdG")
    assert.are.equal(10, height())
  end)

  it("grows under edgy without disturbing what is typed", function()
    if vim.fn.isdirectory(edgy_dir) == 0 then
      return pending("edgy.nvim isn't installed")
    end
    start(nil, edgy_dir)
    vim.wait(500) -- edgy's opening animation
    local base = height()
    local typed = { "" }
    for i = 1, 40 do
      typed[#typed + 1] = "n" .. i
      vim.rpcrequest(child, "nvim_input", "<C-j>n" .. i)
      vim.wait(20)
    end
    vim.wait(500)
    assert.are.same(typed, lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
    assert.are.equal(25, height())
    lua("require('agentic.ui.chat').get():_clear() require('agentic.ui.chat').get():_refresh_chip()")
    vim.wait(500)
    assert.are.equal(base, height())

    -- Also when the editor was resized in between.
    input(("<C-j>x"):rep(20))
    lua("vim.o.lines = 48 vim.api.nvim_exec_autocmds('VimResized', {})")
    vim.wait(500)
    assert.is_true(height() > base)
    input("<Esc>ggdG")
    vim.wait(500)
    assert.are.equal(base, height())
  end)

  it("stays fixed with max_height = false", function()
    start({ views = { chat = { size = { max_height = false } } } })
    input(("<C-j>x"):rep(30))
    assert.are.equal(10, height())
  end)
end)

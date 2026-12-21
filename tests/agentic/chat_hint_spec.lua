-- Exercises wrapping of the composer's placeholder hint.

describe("composer hint", function()
  local chat
  local state

  before_each(function()
    for _, mod in ipairs({ "agentic.state", "agentic.config", "agentic.util", "agentic.ui.chat" }) do
      package.loaded[mod] = nil
    end
    require("agentic.config").setup({})
    require("agentic.state").setup()
    state = require("agentic.state").get()
    chat = require("agentic.ui.chat")
  end)

  it("keeps one line when it fits", function()
    assert.are.equal(1, #chat.wrap_hint(1000))
  end)

  it("breaks only between segments and stays within the width", function()
    local lines = chat.wrap_hint(40)
    assert.is_true(#lines > 1)
    assert.are.equal("Ask anything…  @ context", lines[1])
    for _, line in ipairs(lines) do
      ---@diagnostic disable-next-line: redundant-parameter (luassert takes a message)
      assert.is_true(vim.fn.strdisplaywidth(line) <= 40, line)
      assert.is_nil(line:match("^ · ") or line:match(" · $"))
    end
    assert.are.equal("? keys", vim.split(lines[#lines], " · ")[#vim.split(lines[#lines], " · ")])
  end)

  it("renders the wrapped hint as an overlay plus virtual lines", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 0, col = 0, width = 30, height = 3 })
    vim.wo[win].number = false
    vim.wo[win].signcolumn = "no"
    state.update("chat_buffer", buf)
    state.update("chat_window", win)
    package.loaded["agentic.context"] = { auto_context = function() end }

    chat.get():_refresh_chip()

    local ns = vim.api.nvim_create_namespace("agentic_chip")
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    local overlay, extra = nil, {}
    for _, m in ipairs(marks) do
      if m[4].virt_text then
        overlay = m[4].virt_text[1][1]
      elseif m[4].virt_lines then
        extra = m[4].virt_lines or {}
      end
    end
    package.loaded["agentic.context"] = nil
    vim.api.nvim_win_close(win, true)

    local expected = chat.wrap_hint(30)
    assert.are.equal(expected[1], overlay)
    assert.are.equal(#expected - 1, #extra)
    assert.are.equal(expected[#expected], vim.tbl_get(extra, #extra, 1, 1))
  end)
end)

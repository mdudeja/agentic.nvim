-- The transcript is parsed and highlighted as markdown (unless turned off).

describe("transcript markdown", function()
  local function setup(opts)
    for _, mod in ipairs({ "agentic.ui.markdown", "agentic.config" }) do
      package.loaded[mod] = nil
    end
    require("agentic.config").setup(opts or {})
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "agentic"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "## Agent", "Some **bold** text and `code`." })
    require("agentic.ui.markdown").attach(buf)
    return buf
  end

  it("highlights the transcript as markdown, keeping its filetype", function()
    local buf = setup()
    assert.are.equal("agentic", vim.bo[buf].filetype)
    assert.is_truthy(vim.treesitter.highlighter.active[buf])
    -- Before 0.13 the text is only parsed when it is drawn.
    vim.api.nvim_win_set_buf(0, buf)
    vim.cmd("redraw!")
    -- `get_captures` is 0.13+; `get_captures_at_pos` before that.
    local ts = vim.treesitter
    ---@diagnostic disable-next-line: deprecated
    local found = ts.get_captures and ts.get_captures(buf, { 1, 12 }) or ts.get_captures_at_pos(buf, 1, 12)
    local captures = vim.tbl_map(function(c)
      return c.capture
    end, found)
    assert.is_true(vim.tbl_contains(captures, "markup.strong"))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("does nothing with markdown = false", function()
    local buf = setup({ markdown = false })
    assert.is_nil(vim.treesitter.highlighter.active[buf])
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("attaches once", function()
    local buf = setup()
    require("agentic.ui.markdown").attach(buf)
    assert.is_true(vim.b[buf].agentic_markdown)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

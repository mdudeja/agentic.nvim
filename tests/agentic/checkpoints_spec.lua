-- Exercises tying turn checkpoints to the transcript, and rolling back.

describe("checkpoints", function()
  local checkpoints
  local render
  local buf
  local listed
  local changed
  local restores
  local checkout

  local select = vim.ui.select
  --- Answers pickers in turn with the label that contains each of `answers`;
  --- returns what was asked.
  local function answering(answers)
    local asked = {}
    ---@diagnostic disable-next-line: duplicate-set-field (stubbed for the test)
    vim.ui.select = function(items, opts, on_choice)
      local labels = vim.tbl_map(opts.format_item or tostring, items)
      asked[#asked + 1] = { prompt = opts.prompt, labels = labels }
      local want = table.remove(answers, 1)
      for i, label in ipairs(labels) do
        if want and label:find(want, 1, true) then
          return on_choice(items[i])
        end
      end
      on_choice(nil)
    end
    return asked
  end

  after_each(function()
    vim.ui.select = select
  end)

  before_each(function()
    for _, mod in ipairs({
      "agentic.checkpoints",
      "agentic.ui.render",
      "agentic.rpc.api",
      "agentic.config",
      "agentic.state",
      "agentic.util",
    }) do
      package.loaded[mod] = nil
    end
    listed = { success = true, enabled = true, root = "/repo", checkpoints = {} }
    changed = { success = true, changed = {} }
    checkout = { success = true, root = "/repo", workspace = "/repo", name = "main", current = true, alone = true }
    restores = {}
    package.loaded["agentic.rpc.api"] = {
      list_checkpoints = function(_, _, cb)
        cb(listed)
      end,
      turn_changes = function(_, cb)
        cb(changed)
      end,
      checkpoint_checkout = function(_, cb)
        cb(checkout)
      end,
      restore_checkpoint = function(sha, paths, cb)
        restores[#restores + 1] = { sha = sha, paths = paths }
        cb({ success = true, backup = "backup000", restored = { "a.txt" }, deleted = {} })
      end,
    }
    require("agentic.config").setup({})
    require("agentic.state").setup()
    buf = vim.api.nvim_create_buf(false, true)
    require("agentic.state").get().update("main_buffer", buf)
    render = require("agentic.ui.render")
    render.reset(buf)
    checkpoints = require("agentic.checkpoints")
  end)

  local function last_line()
    return vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1]
  end

  it("marks the turn's header for rollback and offers a review of its changes", function()
    listed.checkpoints = {
      { sha = "bbbbbbbb2", kind = "turn", prompt = "queued next" },
      { sha = "aaaaaaaa1", kind = "turn", prompt = "fix the bug" },
    }
    local file = { path = "a.txt", status = "modified", added = 2, removed = 1, binary = false }
    changed.changed = { { sha = "aaaaaaaa1", name = "main", current = true, files = { file } } }

    local row = render.user_prompt(buf, "fix the bug\nplease", {})
    assert.are.equal("## You", vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1])

    checkpoints.after_turn(row, "fix the bug\nplease")

    -- The checkpoint whose prompt matches, not merely the newest.
    assert.are.same({ checkpoint = "aaaaaaaa1" }, render.target_at(buf, row))
    assert.are.equal("• 1 file changed (+2/-1) — <CR> to review", last_line())
    local notice_row = vim.api.nvim_buf_line_count(buf) - 1
    assert.are.same({ review = "aaaaaaaa1" }, render.target_at(buf, notice_row))
  end)

  it("adds no review line when nothing changed", function()
    listed.checkpoints = { { sha = "aaaaaaaa1", kind = "turn", prompt = "hi" } }
    local row = render.user_prompt(buf, "hi", {})
    local count = vim.api.nvim_buf_line_count(buf)

    checkpoints.after_turn(row, "hi")

    assert.are.same({ checkpoint = "aaaaaaaa1" }, render.target_at(buf, row))
    assert.are.equal(count, vim.api.nvim_buf_line_count(buf))
  end)

  it("does nothing when the hook is off", function()
    listed = { success = true, enabled = false, checkpoints = {} }
    local row = render.user_prompt(buf, "hi", {})
    local count = vim.api.nvim_buf_line_count(buf)

    checkpoints.after_turn(row, "hi")

    assert.is_nil(render.target_at(buf, row))
    assert.are.equal(count, vim.api.nvim_buf_line_count(buf))
  end)

  it("gives each changed checkout its own review line", function()
    listed.checkpoints = { { sha = "aaaaaaaa1", kind = "turn", prompt = "hi" } }
    local file = { path = "a.txt", status = "modified", added = 2, removed = 1, binary = false }
    changed.changed = {
      { sha = "aaaaaaaa1", name = "main", current = true, files = { file } },
      { sha = "cccccccc3", name = "feat/x", current = false, files = { file, file } },
    }
    checkpoints.after_turn(nil, "hi")

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local targets = {}
    for i, line in ipairs(lines) do
      if line:find("to review", 1, true) then
        targets[#targets + 1] = { line, render.target_at(buf, i - 1) }
      end
    end
    assert.are.same({
      { "• 1 file changed (+2/-1) — <CR> to review", { review = "aaaaaaaa1" } },
      { "• 2 files changed (+4/-2) in feat/x — <CR> to review", { review = "cccccccc3" } },
    }, targets)
  end)

  it("rolls a turn back in the checkout it changed, and names it", function()
    checkout =
      { success = true, root = "/repo/.worktrees/x", workspace = "", name = "feat/x", current = false, alone = false }
    local file = { path = "a.txt", status = "modified", added = 2, removed = 1, binary = false }
    local worktree = { sha = "cccccccc3", name = "feat/x", current = false, files = { file } }
    changed.changed = { worktree }
    local asked = answering({ "Roll back" })
    checkpoints.rollback_turn("aaaaaaaa1")
    assert.are.equal("Roll feat/x (/repo/.worktrees/x) back to checkpoint cccccccc?", asked[1].prompt)
    assert.are.same({ { sha = "cccccccc3" } }, restores)
    assert.is_truthy(last_line():find("Rolled feat/x back to cccccccc", 1, true))

    -- Two changed: asks which, and touches nothing when cancelled.
    restores = {}
    changed.changed = { { sha = "aaaaaaaa1", name = "main", current = true, files = { file } }, worktree }
    asked = answering({})
    checkpoints.rollback_turn("aaaaaaaa1")
    assert.are.same(
      { "main (this workspace): 1 file changed (+2/-1)", "feat/x: 1 file changed (+2/-1)" },
      asked[1].labels
    )
    assert.are.same({}, restores)

    -- None changed: says so instead of reporting an empty rollback.
    changed.changed = {}
    asked = answering({ "Roll back" })
    checkpoints.rollback_turn("aaaaaaaa1")
    assert.are.same({}, asked)
    assert.are.same({}, restores)
  end)

  it("rolls back only after confirming", function()
    answering({ "Cancel" })
    checkpoints.rollback("aaaaaaaa1")
    assert.are.same({}, restores)

    answering({ "Roll back" })
    checkpoints.rollback("aaaaaaaa1")

    assert.are.same({ { sha = "aaaaaaaa1" } }, restores)
    assert.is_truthy(last_line():find("Rolled back to aaaaaaaa: 1 restored, 0 deleted (backup backup00", 1, true))
  end)

  it("summarises changes", function()
    assert.are.equal(
      "2 files changed (+5/-3)",
      checkpoints.summary({ { added = 4, removed = 1 }, { added = 1, removed = 2 } })
    )
  end)
end)

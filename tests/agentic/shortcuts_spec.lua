-- Exercises the shortcuts for skills: `:AgenticCommitMessage` and
-- `:AgenticDashboard`, against a stub issues.py.

describe("skill shortcuts", function()
  local root, state, opened, notified
  local open, notify = vim.ui.open, vim.notify

  local function skill(dir, name)
    vim.fn.mkdir(dir .. "/" .. name .. "/scripts", "p")
    vim.fn.writefile({ "---", "name: " .. name, "---" }, dir .. "/" .. name .. "/SKILL.md")
    return dir .. "/" .. name
  end

  local function said(text)
    return vim.iter(notified):any(function(message)
      return message:find(text, 1, true) ~= nil
    end)
  end

  before_each(function()
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/work", "p")
    opened, notified = {}, {}
    vim.ui.open = function(address)
      opened[#opened + 1] = address
    end
    vim.notify = function(message)
      notified[#notified + 1] = message
    end
    require("agentic.config").setup({
      root = root .. "/work",
      skills = {
        dir = root .. "/shared",
        sources = { root .. "/collection" },
        targets = { claude = false, codex = false, gemini = false, copilot = false, opencode = false },
      },
    })
    require("agentic.state").setup()
    state = require("agentic.state").get()
  end)

  after_each(function()
    vim.ui.open, vim.notify = open, notify
  end)

  it("tells an adopted skill from one that is only in a collection", function()
    local skills = require("agentic.skills")
    local path = skill(root .. "/collection/group", "issues")
    assert.is_nil(skills.find("issues"))
    assert.are.equal(path, skills.find("issues", true))
    local shared = skill(root .. "/shared", "issues")
    assert.are.equal(shared, skills.find("issues"))
    assert.are.equal(shared, skills.find("issues", true))
  end)

  describe("dashboard", function()
    local dashboard

    --- A stub issues.py: `body` runs after it has written its pid.
    local function script(body)
      local path = skill(root .. "/shared", "issues") .. "/scripts/issues.py"
      vim.fn.writefile(
        vim.list_extend({
          "import os, sys, time",
          ("open(%q, 'a').write(' '.join([os.getcwd()] + sys.argv[1:]) + '\\n')"):format(root .. "/started"),
          ("open(%q, 'w').write(str(os.getpid()))"):format(root .. "/pid"),
        }, body),
        path
      )
    end

    local RUNS = {
      "print('Dashboard: http://127.0.0.1:4747/\\nIt runs until you stop it.', flush=True)",
      "time.sleep(30)",
    }

    before_each(function()
      dashboard = require("agentic.dashboard")
    end)
    after_each(function()
      dashboard.stop()
    end)

    it("starts once, opens the page each time, and stops", function()
      script(RUNS)
      dashboard.open()
      assert.is_true(vim.wait(5000, function()
        return #opened == 1
      end, 10))
      dashboard.open()
      assert.are.same({ "http://127.0.0.1:4747/", "http://127.0.0.1:4747/" }, opened)
      local cwd = vim.uv.fs_realpath(root .. "/work")
      assert.are.same({ cwd .. " dashboard --no-open" }, vim.fn.readfile(root .. "/started"))

      local pid = tonumber(vim.fn.readfile(root .. "/pid")[1]) --[[@as integer]]
      assert.are.equal(1, dashboard.stop())
      assert.is_true(vim.wait(5000, function()
        return vim.uv.kill(pid, 0) ~= 0
      end, 10))
      assert.are.equal(0, dashboard.stop())
      assert.is_false(said("stopped"))
    end)

    it("shows why the script gave up, and can start again", function()
      script({ "sys.exit('Not a git repository.')" })
      dashboard.open()
      assert.is_true(vim.wait(5000, function()
        return said("Not a git repository.")
      end, 10))
      assert.are.same({}, opened)
      script(RUNS)
      dashboard.open()
      assert.is_true(vim.wait(5000, function()
        return #opened == 1
      end, 10))
    end)

    it("says what is missing without the skill", function()
      dashboard.open()
      assert.is_true(said(":AgenticSkills adopt"))
    end)
  end)

  describe("commit message", function()
    local buf, sent, slash

    before_each(function()
      vim.cmd("tabnew")
      buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_win_set_buf(0, buf)
      state.update("chat_buffer", buf)
      state.update("chat_window", vim.api.nvim_get_current_win())
      state.update("is_visible", { main = true })
      state.update("agent_id", "claude")
      state.update("session_id", "s")
      sent = {}
      local chat = require("agentic.ui.chat")
      chat.submit = function()
        sent[#sent + 1] = { chat.get():_text(), state.auto_context_skip }
      end
      slash = require("agentic.ui.slash")
    end)
    after_each(function()
      vim.cmd("stopinsert")
      vim.cmd("silent! tabclose!")
    end)

    it("sends the command without the current file", function()
      slash.run("commit-message", "")
      assert.are.same({ { "/commit-message", true } }, sent)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
      slash.run("commit-message", "closes L-007")
      assert.are.equal("/commit-message closes L-007", sent[2][1])
    end)

    it("uses the name Codex lists its skills under", function()
      state.update("available_commands", { { name = "$commit-message", description = "" } })
      slash.run("commit-message")
      assert.are.equal("/$commit-message", sent[1][1])
    end)

    it("leaves a draft alone", function()
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "half a question" })
      slash.run("commit-message")
      assert.are.same({}, sent)
      assert.are.same({ "half a question" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      assert.is_true(said("draft"))
    end)

    it("only fills the prompt in while the agent is busy", function()
      state.update("streaming", true)
      slash.run("commit-message")
      assert.are.same({}, sent)
      assert.are.equal("/commit-message ", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
      assert.is_true(said("press <CR>"))
    end)

    it("says what is missing without the skill", function()
      require("agentic.commands").setup()
      vim.cmd("AgenticCommitMessage")
      assert.is_true(said(":AgenticSkills adopt"))
      skill(root .. "/shared", "commit-message")
      vim.cmd("AgenticCommitMessage closes L-007")
      assert.are.equal("/commit-message closes L-007", sent[1][1])
    end)
  end)
end)

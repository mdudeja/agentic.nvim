-- Drives the ACP backend (`rpc/api.lua` on `acp/agent.lua`) end to end against
-- the scripted echo agent (tests/fixtures/echo_agent.lua), as a real agent CLI.

describe("acp backend", function()
  local api, events, agent, state
  local root
  local updates, asked, terminal_requests

  --- Waits (in the test only) for `cond`.
  local function wait(cond, what)
    assert(vim.wait(5000, cond, 10), "timed out waiting for " .. (what or "condition"))
  end

  --- Calls `fn(cb)` and waits for `cb(result, err)`.
  ---@param fn fun(cb: fun(result: table?, err: table?))
  ---@return table result `{}` when there was none
  ---@return table? err
  local function call(fn)
    local done, result, err = false, nil, nil
    fn(function(r, e)
      done, result, err = true, r, e
    end)
    wait(function()
      return done
    end, "a reply")
    return result or {}, err
  end

  --- The text of every agent message chunk so far.
  local function said()
    local out = {}
    for _, d in ipairs(updates) do
      local u = d.update
      if d.updateType == "agent_message_chunk" and type(u.content) == "table" and u.content.type == "text" then
        out[#out + 1] = u.content.text
      end
    end
    return table.concat(out)
  end

  local function start(opts)
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    root = vim.fs.normalize(assert(vim.uv.fs_realpath(root)))
    require("agentic.config").setup(
      vim.tbl_deep_extend("force", { root = root, provider = "echo", mcphub = { enabled = false } }, opts or {})
    )
    require("agentic.state").setup()
    state = require("agentic.state").get()
    events = require("agentic.acp.events")
    agent = require("agentic.acp.agent")
    require("agentic.acp.records").reset()
    api = require("agentic.rpc.api")
    updates, asked, terminal_requests = {}, {}, {}
    events.on("session_update", function(d)
      updates[#updates + 1] = d
    end)
    events.on("question", function(q)
      asked[#asked + 1] = q
    end)
    events.on("terminal", function(t)
      terminal_requests[#terminal_requests + 1] = t
    end)
    local res, err = call(function(cb)
      api.init("echo", cb)
    end)
    assert.is_nil(err)
    assert.are.equal("echo", state.agent_id)
    assert.is_true(state.agent_capabilities.loadSession)
    return res
  end

  local function new_session()
    local res, err = call(function(cb)
      api.new_session(nil, cb)
    end)
    assert.is_nil(err)
    assert.is_truthy(res.sessionId)
    return res.sessionId
  end

  --- Sends a prompt; returns a function that waits for the turn's result
  --- (`{}` when there was none) and error.
  ---@return fun(): table, table?
  local function ask(text, contexts)
    local done, result, err = false, nil, nil
    api.ask(text, contexts or {}, function(r, e)
      done, result, err = true, r, e
    end)
    return function()
      wait(function()
        return done
      end, "the turn to end")
      return result or {}, err
    end
  end

  before_each(function()
    vim.env.ECHO_STUB_DELAY_MS = "1"
  end)

  after_each(function()
    if agent then
      agent.stop()
    end
  end)

  it("starts the agent, creates a session and streams a reply", function()
    start()
    new_session()
    local res, err = ask("hello")()
    assert.is_nil(err)
    assert.are.equal("end_turn", res.stopReason)
    assert.are.equal("Echo summary chunk (end)", said())
    assert.is_false(state.streaming)
    -- The agent's slash commands arrive after the session opens.
    wait(function()
      for _, d in ipairs(updates) do
        if d.updateType == "available_commands_update" then
          return true
        end
      end
    end, "available commands")
  end)

  describe("secrets", function()
    it("runs secret commands for the agent's environment only", function()
      start({ providers = { echo = { env = { ECHO_SECRET = { cmd = { "printf", "s3cret" } }, PLAIN = "x" } } } })
      new_session()
      ask("/env ECHO_SECRET")()
      assert.are.equal("set (6 chars)", said())
      assert(vim.env.ECHO_SECRET == nil, "never in Neovim's environment")
    end)

    it("fails to start when a secret command fails, naming the variable", function()
      for name in pairs(package.loaded) do
        if name:match("^agentic") then
          package.loaded[name] = nil
        end
      end
      require("agentic.config").setup({
        root = vim.fn.tempname(),
        provider = "echo",
        mcphub = false,
        providers = { echo = { env = { ECHO_SECRET = { cmd = { "false" } } } } },
      })
      require("agentic.state").setup()
      api = require("agentic.rpc.api")
      agent = require("agentic.acp.agent")
      local _, err = call(function(cb)
        api.init("echo", cb)
      end)
      assert.is_truthy(assert(err).message:match("^Secret for ECHO_SECRET: `false` exited with 1"))
      assert.is_false(agent.is_running())
    end)
  end)

  describe("notifications", function()
    local sent, notified

    --- Starts with notifications collected instead of shown.
    local function start_notify(notify_opts)
      start({ notify = vim.tbl_extend("force", {
        method = function(title, body, kind)
          sent[#sent + 1] = { title = title, body = body, kind = kind }
        end,
      }, notify_opts or {}) })
      require("agentic.notify").setup()
      notified = {}
      local util = require("agentic.util")
      ---@diagnostic disable-next-line: duplicate-set-field
      util.notify = function(msg)
        notified[#notified + 1] = msg
      end
    end

    before_each(function()
      sent = {}
    end)

    after_each(function()
      vim.api.nvim_exec_autocmds("FocusGained", {})
    end)

    it("sends a turn's end while Neovim isn't focused", function()
      start_notify()
      new_session()
      vim.api.nvim_exec_autocmds("FocusLost", {})
      ask("hello")()
      assert.are.equal(1, #sent)
      assert.are.same({ "Echo · " .. vim.fs.basename(root), "Turn finished after 0s", "turn_end" }, {
        sent[1].title,
        sent[1].body,
        sent[1].kind,
      })
    end)

    it("reports only long turns, in the editor, while focused", function()
      start_notify()
      new_session()
      ask("hello")()
      assert.are.same({}, sent)
      assert.are.same({}, notified)

      start_notify({ min_seconds = 0 })
      new_session()
      ask("hello")()
      assert.are.same({}, sent)
      assert.are.same({ "Turn finished after 0s" }, notified)
    end)

    it("doesn't report a turn you cancelled", function()
      start_notify()
      local sid = new_session()
      vim.api.nvim_exec_autocmds("FocusLost", {})
      vim.env.ECHO_STUB_DELAY_MS = "30"
      local finish = ask("/slow 5")
      wait(function()
        return #said() > 0
      end, "streaming to start")
      call(function(cb)
        api.cancel_turn(sid, cb)
      end)
      finish()
      assert.are.same({}, sent)
    end)

    it("announces a wait once per absence", function()
      start_notify({ turn_end = false })
      new_session()
      vim.api.nvim_exec_autocmds("FocusLost", {})
      local function permission(n)
        local finish = ask("/permission src/a.ts")
        wait(function()
          return #asked == n
        end, "the permission question")
        call(function(cb)
          api.answer(asked[n].questionId, "allow-once", cb)
        end)
        finish()
      end
      permission(1)
      assert.are.equal(1, #sent)
      assert.are.same({ "Waiting for you: permission for Edit src/a.ts", "waiting" }, { sent[1].body, sent[1].kind })
      permission(2)
      assert.are.equal(1, #sent, "a second wait in the same absence adds nothing")
      vim.api.nvim_exec_autocmds("FocusGained", {})
      vim.api.nvim_exec_autocmds("FocusLost", {})
      permission(3)
      assert.are.equal(2, #sent)
    end)

    it("builds the terminal escape code, wrapped for tmux", function()
      start_notify()
      local notify = require("agentic.notify")
      local tmux = vim.env.TMUX
      vim.env.TMUX = nil
      assert.are.equal("\27]777;notify;A, b;line one line two\27\\", notify.osc("A; b", "line one\nline two"))
      vim.env.TMUX = "/tmp/tmux-1/default,1,0"
      assert.are.equal("\27Ptmux;\27\27]777;notify;t;b\27\27\\\27\\", notify.osc("t", "b"))
      vim.env.TMUX = tmux
    end)
  end)

  describe("checkpoints", function()
    local function git(...)
      local out = vim.fn.system(vim.list_extend({ "git", "-C", root }, { ... }))
      assert(vim.v.shell_error == 0, out)
      return out
    end

    local function make_repo()
      git("init", "-q")
      git("config", "user.email", "test@example.com")
      git("config", "user.name", "test")
      vim.fn.writefile({ "one" }, root .. "/a.txt")
      git("add", "a.txt")
      git("commit", "-q", "-m", "init")
    end

    it("snapshots before each turn; lists, diffs, shows and restores (undoably)", function()
      start()
      make_repo()
      local sid = new_session()
      vim.fn.writefile({ "staged" }, root .. "/staged.txt")
      git("add", "staged.txt")
      local index_before = git("diff", "--cached", "--name-only")

      ask("/touch new.txt hi")()
      assert.are.equal(index_before, git("diff", "--cached", "--name-only"), "the user's index is untouched")
      vim.fn.writefile({ "two" }, root .. "/a.txt")

      local res = call(function(cb)
        api.list_checkpoints(sid, nil, cb)
      end)
      assert.is_true(res.enabled)
      assert.are.equal(root, res.root)
      assert.are.equal(1, #res.checkpoints)
      local c = res.checkpoints[1]
      assert.are.same({ "turn", "/touch new.txt hi", sid }, { c.kind, c.prompt, c.sessionId })
      assert.is_truthy(c.createdAt:match("^%d+%-%d+%-%d+T"))

      res = call(function(cb)
        api.checkpoint_changes(c.sha, cb)
      end)
      local status = {}
      for _, f in ipairs(res.files) do
        status[f.path] = f.status
      end
      assert.are.same({ ["a.txt"] = "modified", ["new.txt"] = "added" }, status)

      res = call(function(cb)
        api.checkpoint_file(c.sha, "a.txt", cb)
      end)
      assert.are.equal("one\n", res.content)
      res = call(function(cb)
        api.checkpoint_file(c.sha, "new.txt", cb)
      end)
      assert.is_nil(res.content)

      res = call(function(cb)
        api.restore_checkpoint(c.sha, nil, cb)
      end)
      assert.are.same({ { "a.txt" }, { "new.txt" } }, { res.restored, res.deleted })
      assert.are.same({ "one" }, vim.fn.readfile(root .. "/a.txt"))
      assert.are.equal(0, vim.fn.filereadable(root .. "/new.txt"))

      -- The backup undoes the rollback.
      local backup = res.backup
      res = call(function(cb)
        api.list_checkpoints(nil, nil, cb)
      end)
      assert.are.same({ "restore", backup }, { res.checkpoints[1].kind, res.checkpoints[1].sha })
      call(function(cb)
        api.restore_checkpoint(backup, nil, cb)
      end)
      assert.are.same({ "two" }, vim.fn.readfile(root .. "/a.txt"))
      assert.are.same({ "hi" }, vim.fn.readfile(root .. "/new.txt"))
    end)

    describe("with git worktrees", function()
      local tree

      --- A repository with the worktree `x`, a session, and `list(checkout)`.
      local function setup(opts)
        start(opts)
        make_repo()
        tree = root .. "/.worktrees/x"
        git("worktree", "add", "-q", "-b", "feat/x", tree)
        return new_session()
      end

      local function list(checkout, sid)
        return call(function(cb)
          api.list_checkpoints(sid, nil, cb, checkout)
        end).checkpoints
      end

      local function changed(sha)
        local res = call(function(cb)
          api.turn_changes(sha, cb)
        end)
        local out = {}
        for _, c in ipairs(res.changed) do
          local files = vim.tbl_map(function(f)
            return f.status .. " " .. f.path
          end, c.files)
          out[#out + 1] = { c.name, c.current, files }
        end
        return out, res.changed
      end

      it("snapshots each checkout, and shows and undoes what changed in a worktree", function()
        local sid = setup()
        ask("go")()
        vim.fn.writefile({ "agent" }, tree .. "/a.txt")
        vim.fn.writefile({ "new" }, tree .. "/new.txt")

        local own = list(nil, sid)
        assert.are.equal(1, #own)
        assert.are.equal(1, #list(tree, sid))
        local summary, checkouts = changed(own[1].sha)
        assert.are.same({ { "feat/x", false, { "modified a.txt", "added new.txt" } } }, summary)

        local res = call(function(cb)
          api.restore_checkpoint(checkouts[1].sha, nil, cb)
        end)
        assert.are.same({ { "a.txt" }, { "new.txt" } }, { res.restored, res.deleted })
        assert.are.same({ "one" }, vim.fn.readfile(tree .. "/a.txt"))
        -- The backup is the worktree's too.
        assert.are.equal(res.backup, list(tree)[1].sha)
        assert.are.equal(1, #list(nil))
      end)

      it("never lists or restores one checkout's checkpoint in another", function()
        setup()
        vim.fn.writefile({ "tree" }, tree .. "/a.txt")
        ask("go")()
        local theirs = list(tree)[1].sha
        for _, c in ipairs(list(nil)) do
          assert.are_not.equal(theirs, c.sha)
        end
        -- Through the API it goes to its own checkout.
        vim.fn.writefile({ "later" }, tree .. "/a.txt")
        call(function(cb)
          api.restore_checkpoint(theirs, nil, cb)
        end)
        assert.are.same({ "one" }, vim.fn.readfile(root .. "/a.txt"))
        assert.are.same({ "tree" }, vim.fn.readfile(tree .. "/a.txt"))
        -- The engine itself refuses.
        local checkpoints, message = require("agentic.acp.checkpoints"), nil
        require("agentic.acp.async").run(function()
          local _, err = pcall(checkpoints.restore, root, theirs)
          message = checkpoints.message(err)
        end)
        wait(function()
          return message ~= nil
        end, "the refusal")
        assert.is_truthy(message:find("is of another checkout", 1, true))
        assert.are.same({ "one" }, vim.fn.readfile(root .. "/a.txt"))
      end)

      it("compares a worktree added during the turn with the commit it started from", function()
        local sid = setup()
        ask("go")()
        local added = root .. "/.worktrees/y"
        git("worktree", "add", "-q", "-b", "feat/y", added)
        vim.fn.writefile({ "agent" }, added .. "/a.txt")
        git("-C", added, "commit", "-qam", "committed by the agent")
        vim.fn.writefile({ "new" }, added .. "/new.txt")

        local turn = list(nil, sid)[1]
        local summary, checkouts = changed(turn.sha)
        assert.are.same({ { "feat/y", false, { "modified a.txt", "added new.txt" } } }, summary)
        -- Asking again records nothing more.
        changed(turn.sha)
        assert.are.equal(1, #list(added))

        call(function(cb)
          api.restore_checkpoint(checkouts[1].sha, nil, cb)
        end)
        assert.are.same({ "one" }, vim.fn.readfile(added .. "/a.txt"))
        assert.are.equal(0, vim.fn.filereadable(added .. "/new.txt"))
      end)

      it("doesn't take a worktree for an earlier one of the same name", function()
        setup()
        vim.fn.writefile({ "first" }, tree .. "/a.txt")
        ask("go")()
        local old = list(tree)[1]
        git("worktree", "remove", "--force", tree)
        local _, gone = call(function(cb)
          api.checkpoint_changes(old.sha, cb)
        end)
        assert.is_truthy(assert(gone).message:find("no longer exists", 1, true))

        -- Checkpoint times have a resolution of a second.
        vim.wait(1100)
        git("branch", "-D", "feat/x")
        git("worktree", "add", "-q", "-b", "feat/x", tree)
        assert.are.same({}, list(tree))
        local _, err = call(function(cb)
          api.restore_checkpoint(old.sha, nil, cb)
        end)
        assert.is_truthy(assert(err).message:find("no longer exists", 1, true))
        assert.are.same({ "one" }, vim.fn.readfile(tree .. "/a.txt"))
      end)

      it("keeps the newest checkpoints of each checkout", function()
        setup({ checkpoints = { keep = 2, prune_every = 1 } })
        for _, prompt in ipairs({ "1", "2", "3" }) do
          ask(prompt)()
        end
        local function prompts(checkout)
          return vim.tbl_map(function(c)
            return c.prompt
          end, list(checkout))
        end
        assert.are.same({ "3", "2" }, prompts(nil))
        assert.are.same({ "3", "2" }, prompts(tree))
        local reflog = vim.split(vim.trim(git("reflog", "show", "refs/agentic/checkpoints")), "\n")
        assert.are.equal(4, #reflog)
      end)

      it("still offers checkpoints from before checkouts were recorded, in the main one", function()
        setup()
        local body = "old\n\nAgentic-Session: s\nAgentic-Kind: turn\nAgentic-Created: 2020-01-01T00:00:00Z\n"
        local sha = vim.trim(git("commit-tree", "HEAD^{tree}", "-m", body))
        git("update-ref", "--create-reflog", "-m", "x", "refs/agentic/checkpoints", sha)
        assert.are.equal(sha, list(nil)[1].sha)
        assert.are.same({}, list(tree))
        local res = call(function(cb)
          api.checkpoint_checkout(sha, cb)
        end)
        assert.are.same({ true, true, false }, { res.current, res.unlabelled, res.alone })
      end)
    end)

    it("restores only the given paths", function()
      start()
      make_repo()
      new_session()
      ask("/touch new.txt hi")()
      vim.fn.writefile({ "two" }, root .. "/a.txt")
      local list = call(function(cb)
        api.list_checkpoints(nil, nil, cb)
      end).checkpoints
      local res = call(function(cb)
        api.restore_checkpoint(list[1].sha, { "a.txt" }, cb)
      end)
      assert.are.same({ { "a.txt" }, {} }, { res.restored, res.deleted })
      assert.are.equal(1, vim.fn.filereadable(root .. "/new.txt"))
    end)

    it("refuses an unknown sha", function()
      start()
      make_repo()
      new_session()
      local _, err = call(function(cb)
        api.checkpoint_changes("deadbeef", cb)
      end)
      assert.is_truthy(assert(err).message:match("Not a checkpoint"))
    end)

    it("is unavailable outside a git repository, and the turn still runs", function()
      start()
      new_session()
      local res, err = ask("hello")()
      assert.is_nil(err)
      assert.are.equal("end_turn", res.stopReason)
      res = call(function(cb)
        api.list_checkpoints(nil, nil, cb)
      end)
      assert.is_false(res.enabled)
      assert.are.equal("Checkpoints need a git repository", res.reason)
    end)

    it("takes no snapshot when turned off", function()
      start({ checkpoints = false })
      make_repo()
      new_session()
      ask("hello")()
      local res = call(function(cb)
        api.list_checkpoints(nil, nil, cb)
      end)
      assert.is_false(res.enabled)
      assert.are.equal(1, #vim.split(vim.trim(git("log", "--all", "--format=%H")), "\n"))
    end)
  end)

  it("logs each turn's token usage and sums it in the stats", function()
    start()
    new_session()
    ask("hello")()
    ask("again")()
    local stats = require("agentic.stats")
    local file = root .. "/.agentic/tokens.jsonl"
    wait(function()
      return vim.fn.filereadable(file) == 1 and #vim.fn.readfile(file) == 2
    end, "two token log lines")
    local entry = vim.json.decode(vim.fn.readfile(file)[1])
    assert.are.same({ "echo", "Model 1", 100, 20, 50, 170 }, {
      entry.provider,
      entry.model,
      entry.input,
      entry.output,
      entry.cached_read,
      entry.total,
    })
    local lines = call(function(cb)
      stats.collect(root, "echo", 7, function(l)
        cb(l)
      end)
    end)
    local row = "| echo · Model 1 | 2 | 200 | 40 | 100 | 340 |"
    assert(vim.tbl_contains(lines, row), vim.inspect(lines))
  end)

  describe("mcphub", function()
    --- Stands in for mcphub.nvim.
    ---@param setup_state string
    ---@param acp_server (fun(): table?, string?)|nil
    local function stub_mcphub(setup_state, acp_server)
      package.loaded["mcphub"] = {
        get_state = function()
          return { setup_state = setup_state }
        end,
        acp_server = acp_server,
      }
    end

    local function bridge()
      return { name = "mcphub", command = "relay", args = { "sock" }, env = {} }
    end

    after_each(function()
      package.loaded["mcphub"] = nil
      package.loaded["mcphub.utils"] = nil
    end)

    it("gives new and reopened sessions mcphub's bridge, even while mcp-hub is starting", function()
      stub_mcphub("in_progress", bridge)
      start({ mcphub = { enabled = true } })
      local sid = new_session()
      ask("/mcp")()
      assert.are.equal("MCP: mcphub stdio relay", said())

      call(function(cb)
        api.load_session(sid, cb)
      end)
      updates = {} -- drop the replayed history
      ask("/mcp")()
      assert.are.equal("MCP: mcphub stdio relay", said())
    end)

    it("starts sessions without MCP when mcphub is too old, not set up, or its bridge fails", function()
      for _, case in ipairs({
        { "completed", nil },
        { "not_started", bridge },
        {
          "completed",
          function()
            return nil, "no socket"
          end,
        },
      }) do
        stub_mcphub(case[1], case[2])
        start({ mcphub = { enabled = true } })
        new_session()
        ask("/mcp")()
        assert.are.equal("MCP: none", said())
      end
    end)

    it("passes nothing when disabled", function()
      stub_mcphub("completed", bridge)
      start({ mcphub = { enabled = false } })
      new_session()
      ask("/mcp")()
      assert.are.equal("MCP: none", said())
    end)

    describe("on exit", function()
      local path, dir, procs

      --- Runs agentic's setup against a hub on `port`, then its exit hook.
      --- `health` is what the hub answers (nil: nothing). Returns whether the
      --- hub is still running.
      ---@param health table?
      ---@param opts { ready: boolean?, server_url: string? }?
      local function survives_exit(health, opts)
        opts = opts or {}
        local signal
        local hub = vim.system({ "sleep", "60" }, {}, function(res)
          signal = res.signal
        end)
        procs[#procs + 1] = hub
        if health then
          health.server_id = health.server_id or "mcp-hub"
          health.workspaces = { allActive = { ["4001"] = { pid = hub.pid } } }
        end
        vim.fn.writefile({ health and vim.json.encode(health) or "" }, dir .. "/health")
        local on = {}
        local st = { setup_state = "not_started", hub_instance = { ready = true }, current_hub = { port = 4001 } }
        package.loaded["mcphub"] = {
          get_state = function()
            return st
          end,
          acp_server = bridge,
          setup = function() end,
          on = function(event, cb)
            on[event] = cb
          end,
        }
        package.loaded["agentic.mcp"] = nil
        pcall(vim.api.nvim_del_augroup_by_name, "AgenticMcp")
        require("agentic.config").setup({ mcphub = { opts = { cmd = "x", server_url = opts.server_url } } })
        require("agentic.mcp").setup()
        if on.servers_updated then
          on.servers_updated()
        end
        if opts.ready == false then
          -- Moved to another hub since.
          st.current_hub = { port = 4002 }
        end
        pcall(vim.api.nvim_exec_autocmds, "VimLeavePre", { group = "AgenticMcp" })
        return not vim.wait(200, function()
          return signal == 15
        end, 5)
      end

      before_each(function()
        path, dir, procs = vim.env.PATH, vim.fn.tempname(), {}
        vim.fn.mkdir(dir, "p")
        vim.fn.writefile({ "#!/bin/sh", "cat '" .. dir .. "/health'" }, dir .. "/curl")
        vim.uv.fs_chmod(dir .. "/curl", 493)
        vim.env.PATH = dir .. ":" .. path
      end)

      after_each(function()
        vim.env.PATH = path
        pcall(vim.api.nvim_del_augroup_by_name, "AgenticMcp")
        for _, p in ipairs(procs) do
          p:kill(9)
        end
      end)

      it("stops a hub only this Neovim uses", function()
        assert.is_false(survives_exit({ activeClients = 1, mcpEndpoint = { activeClients = 0 } }))
      end)

      it("stops a hub it left for another project's, unless someone is on it", function()
        assert.is_false(survives_exit({ activeClients = 0, mcpEndpoint = { activeClients = 0 } }, { ready = false }))
        assert.is_true(survives_exit({ activeClients = 1, mcpEndpoint = { activeClients = 0 } }, { ready = false }))
      end)

      it("leaves a hub that another editor or MCP client uses", function()
        assert.is_true(survives_exit({ activeClients = 2, mcpEndpoint = { activeClients = 0 } }))
        assert.is_true(survives_exit({ activeClients = 1, mcpEndpoint = { activeClients = 1 } }))
      end)

      it("leaves a hub it can't be sure about, or a remote one", function()
        assert.is_true(survives_exit(nil))
        assert.is_true(survives_exit({ activeClients = 1 }))
        assert.is_true(survives_exit({ server_id = "other", activeClients = 1, mcpEndpoint = { activeClients = 0 } }))
        assert.is_true(
          survives_exit({ activeClients = 1, mcpEndpoint = { activeClients = 0 } }, { server_url = "https://hub" })
        )
      end)
    end)

    it("sets mcphub up with project configs on and the bundled mcp-hub when built, under your opts", function()
      local bin = vim.fn.tempname()
      package.loaded["mcphub.utils"] = {
        get_bundled_mcp_path = function()
          return bin
        end,
      }
      start({ mcphub = { port = 5, wait_ms = 7, opts = { bridge = { servers = { "x" } } } } })
      local mcp = require("agentic.mcp")
      local expected = {
        port = 5,
        workspace = { enabled = true },
        bridge = { startup_wait_ms = 7, servers = { "x" } },
      }
      assert.are.same(expected, mcp.hub_options())
      vim.fn.writefile({}, bin)
      expected.use_bundled_binary = true
      assert.are.same(expected, mcp.hub_options())
    end)
  end)

  it("sends contexts before the prompt text", function()
    start()
    new_session()
    ask("explain", { { type = "selection", text = "local x = 1" } })()
    local echoed
    for _, d in ipairs(updates) do
      if d.updateType == "user_message_chunk" then
        echoed = d.update.content.text
      end
    end
    assert.are.equal("[Selection]\nlocal x = 1\nexplain", echoed)
  end)

  it("asks permission with the tool call completed from earlier updates", function()
    start()
    new_session()
    local finish = ask("/permission src/a.ts")
    wait(function()
      return #asked == 1
    end, "the permission question")
    local q = asked[1]
    -- The request carried only the tool call id; the title came from `tool_call`.
    assert.is_truthy(q.question:find("^Permission Requested: Edit src/a.ts"))
    assert.are.same(
      { "allow-once", "allow-always", "reject-once", "reject-always" },
      vim.tbl_map(function(o)
        return o.id
      end, q.options)
    )
    call(function(cb)
      api.answer(q.questionId, "allow-once", cb)
    end)
    local res = finish()
    assert.are.equal("end_turn", res.stopReason)
    assert.is_truthy(said():find("Permission outcome: `allow%-once` — edit applied"))
  end)

  it("treats an unrecognised permission answer as a rejection", function()
    start()
    new_session()
    local finish = ask("/permission")
    wait(function()
      return #asked == 1
    end)
    api.answer(asked[1].questionId, "cancel")
    finish()
    assert.is_truthy(said():find("`reject%-once` — edit skipped"))
  end)

  it("cancels a running turn", function()
    start()
    local sid = new_session()
    vim.env.ECHO_STUB_DELAY_MS = "30"
    local finish = ask("/slow 5")
    wait(function()
      return #said() > 0
    end, "streaming to start")
    call(function(cb)
      api.cancel_turn(sid, cb)
    end)
    local res = finish()
    assert.are.equal("cancelled", res.stopReason)
  end)

  it("answers a pending permission `cancelled` when the turn is cancelled", function()
    start()
    local sid = new_session()
    local finish = ask("/permission")
    wait(function()
      return #asked == 1
    end)
    api.cancel_turn(sid)
    local res = finish()
    assert.are.equal("cancelled", res.stopReason)
    -- The withdrawn question can no longer be answered.
    local _, err = call(function(cb)
      api.answer(asked[1].questionId, "1", cb)
    end)
    assert.is_truthy(err)
  end)

  it("writes into an open buffer and saves it", function()
    start()
    new_session()
    local path = root .. "/notes.txt"
    vim.fn.writefile({ "old" }, path)
    vim.cmd.edit(vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    ask("/write_file notes.txt new text")()
    assert.are.same({ "new text" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.is_false(vim.bo[buf].modified)
    assert.are.same({ "new text" }, vim.fn.readfile(path))
    vim.cmd("bwipeout! " .. buf)
  end)

  it("writes a file that isn't open, creating its directory", function()
    start()
    new_session()
    ask("/write_file deep/dir/out.txt hi there")()
    assert.are.same({ "hi there" }, vim.fn.readfile(root .. "/deep/dir/out.txt"))
  end)

  describe("outside the workspace", function()
    local outside

    --- A directory outside the workspace holding `name` with `text`.
    local function outside_file(name, text)
      outside = outside
        or vim.fs.normalize(assert(vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/") or "/tmp")))
          .. "/agentic-outside-"
          .. tostring(vim.uv.hrtime())
      vim.fn.mkdir(outside, "p")
      vim.fn.writefile({ text }, outside .. "/" .. name)
      return outside .. "/" .. name
    end

    --- Answers the next question with the option `id`; returns the question.
    local function answer_next(id)
      local n = #asked + 1
      wait(function()
        return #asked >= n
      end, "a question")
      api.answer(asked[n].questionId, id)
      return asked[n]
    end

    after_each(function()
      if outside then
        vim.fn.delete(outside, "rf")
        outside = nil
      end
    end)

    it("asks before reading, and remembers 'allow for this session' per directory", function()
      start()
      new_session()
      local a = outside_file("a.txt", "secret a")
      local b = outside_file("b.txt", "secret b")

      local finish = ask("/read_file " .. a)
      local q = answer_next("session")
      finish()
      assert.is_truthy(q.question:find("wants to read outside the workspace", 1, true))
      assert.are.same(
        { "once", "session", "deny" },
        vim.tbl_map(function(o)
          return o.id
        end, q.options)
      )
      assert.is_truthy(said():find("secret a", 1, true))

      -- Same directory, same session: no question.
      local before = #asked
      ask("/read_file " .. b)()
      assert.are.equal(before, #asked)
      assert.is_truthy(said():find("secret b", 1, true))

      -- Reads were allowed, writes were not.
      finish = ask("/write_file " .. outside .. "/c.txt hi")
      answer_next("once")
      finish()
      assert.are.same({ "hi" }, vim.fn.readfile(outside .. "/c.txt"))
    end)

    it("asks again after 'allow once', and fails the request on deny", function()
      start()
      new_session()
      local a = outside_file("a.txt", "secret")

      local finish = ask("/read_file " .. a)
      answer_next("once")
      finish()
      finish = ask("/read_file " .. a)
      answer_next("deny")
      local _, err = finish()
      assert.is_truthy(tostring(assert(err).message):find("denied", 1, true))
    end)

    it("doesn't remember a session grant in a new session", function()
      start()
      new_session()
      local a = outside_file("a.txt", "secret")
      local finish = ask("/read_file " .. a)
      answer_next("session")
      finish()

      new_session()
      local before = #asked
      finish = ask("/read_file " .. a)
      answer_next("deny")
      finish()
      assert.are.equal(before + 1, #asked)
    end)

    it("treats a symlink inside the workspace that points outside as outside", function()
      start()
      new_session()
      local target = outside_file("key", "private key")
      assert(vim.uv.fs_symlink(target, root .. "/innocent.txt"))

      local finish = ask("/read_file innocent.txt")
      local q = answer_next("deny")
      finish()
      assert.is_truthy(q.question:find("links to " .. target, 1, true))
      assert.is_nil(said():find("private key", 1, true))
    end)

    it("doesn't ask inside the workspace", function()
      start()
      new_session()
      vim.fn.writefile({ "mine" }, root .. "/in.txt")
      ask("/read_file in.txt")()
      ask("/write_file sub/new.txt x")()
      assert.are.equal(0, #asked)
    end)
  end)

  it("reads what an open buffer holds, unsaved changes included", function()
    start()
    new_session()
    local path = root .. "/r.txt"
    vim.fn.writefile({ "on disk" }, path)
    vim.cmd.edit(vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "in buffer", "second" })
    ask("/read_file r.txt 2 1")()
    assert.is_truthy(said():find("```\nsecond\n```"))
    vim.cmd("bwipeout! " .. buf)
  end)

  it("offers a typed answer on agent questions and puts it in the companion field", function()
    start()
    new_session()
    local finish = ask("/question")
    wait(function()
      return #asked == 1
    end)
    local q = asked[1]
    assert.is_true(q.allowCustom)
    assert.is_truthy(q.question:find("^Which color should the button be%?"))
    api.answer(q.questionId, "green")
    finish()
    assert.is_truthy(said():find('"color_custom":"green"', 1, true))
  end)

  it("asks a form field by field, in the agent's order", function()
    start()
    new_session()
    local finish = ask("/elicitation")
    local answers = { "agentic", "12", "Yes", "lua, acp" }
    for i, answer in ipairs(answers) do
      wait(function()
        return #asked == i
      end, "form field " .. i)
      api.answer(asked[i].questionId, answer)
    end
    finish()
    assert.is_truthy(asked[1].question:find("^%(1/4%) Project name"))
    assert.is_false(asked[3].allowCustom)
    local json = said():match("```json\n(.-)\n```")
    assert.are.same({ name = "agentic", stars = 12, public = true, tags = { "lua", "acp" } }, vim.json.decode(json))
  end)

  it("runs agent commands through the editor's terminal requests", function()
    start()
    new_session()
    local finish = ask("/terminal")
    local function answer(request, params)
      wait(function()
        for _, t in ipairs(terminal_requests) do
          if t.request == request and not t.answered then
            t.answered = true
            api.terminal_response(t.params.requestId, { request = request, params = params(t.params) })
            return true
          end
        end
      end, "terminal " .. request)
    end
    answer("create", function(p)
      assert.are.equal("echo 'hello from the echo agent'", p.command)
      return { terminalId = p.terminalId }
    end)
    answer("wait_exit", function()
      return { exitStatus = { exitCode = 0 } }
    end)
    answer("get_output", function()
      return { stdout = "hello from the echo agent\n" }
    end)
    answer("release", function()
      return { success = true }
    end)
    finish()
    assert.is_truthy(said():find("Command exited with `0`"))
  end)

  it("lists, renames, loads and deletes sessions", function()
    start()
    local first = new_session()
    ask("first prompt")()
    local second = new_session()
    assert.are_not.equal(first, second)

    local res = call(function(cb)
      api.list_sessions(nil, cb)
    end)
    assert.are.equal(2, #res.sessions)

    call(function(cb)
      api.rename_session(first, "Renamed", cb)
    end)
    res = call(function(cb)
      api.list_sessions(nil, cb)
    end)
    local titles = {}
    for _, s in ipairs(res.sessions) do
      titles[s.sessionId] = s.title
    end
    assert.are.equal("Renamed", titles[first])

    -- Loading replays the history as session updates.
    updates = {}
    call(function(cb)
      api.load_session(first, cb)
    end)
    assert.are.equal(first, state.session_id)
    assert.are.equal("Echo summary chunk (end)", said())

    call(function(cb)
      api.delete_session(second, cb)
    end)
    res = call(function(cb)
      api.list_sessions(nil, cb)
    end)
    assert.are.equal(1, #res.sessions)
  end)

  it("drops updates from a session that is no longer active", function()
    start()
    local first = new_session()
    vim.env.ECHO_STUB_DELAY_MS = "30"
    local finish = ask("/slow 3")
    wait(function()
      return #said() > 0
    end)
    new_session()
    local before = #updates
    api.cancel_turn(first)
    finish()
    for i = before + 1, #updates do
      assert.are_not.equal(first, updates[i].sessionId)
    end
  end)

  describe("sessions across agents", function()
    local records

    --- `start` with every real agent CLI hidden, so nothing real is started.
    local function start_isolated(extra)
      local providers = {}
      for _, name in ipairs({ "claude", "codex", "gemini", "copilot", "opencode" }) do
        providers[name] = { cmd = { "no-such-agent-cli-" .. name } }
      end
      start(vim.tbl_deep_extend("force", { providers = providers }, extra or {}))
      records = require("agentic.acp.records")
    end

    local function list(opts)
      return call(function(cb)
        api.list_sessions(opts, cb)
      end).sessions
    end

    local function find(sessions, id)
      for _, s in ipairs(sessions) do
        if s.sessionId == id then
          return s
        end
      end
    end

    it("records sessions: unprompted when new, titled by the first prompt", function()
      start_isolated()
      local sid = new_session()
      assert.is_false(records.get(root, "echo", sid).prompted)
      ask("fix the flaky test\nmore details")()
      local r = records.get(root, "echo", sid)
      assert.is_true(r.prompted)
      assert.are.equal("fix the flaky test", r.title)
      -- Kept on disk.
      call(function(cb)
        records.flushed(root, cb)
      end)
      records.reset()
      assert.are.equal("fix the flaky test", records.get(root, "echo", sid).title)
      assert.are.equal(root .. "/.agentic/sessions.json", records.file(root))
      assert.are.same({ "*" }, vim.fn.readfile(root .. "/.agentic/.gitignore"))
    end)

    it("lists the active agent's sessions, and other agents' from the record with `all`", function()
      start_isolated()
      local sid = new_session()
      ask("hello")()
      records.touch(root, "codex", "codex-1", { title = "Codex work", prompted = true })

      local mine = list()
      assert.is_truthy(find(mine, sid))
      assert.is_nil(find(mine, "codex-1"))

      local everything = list({ all = true })
      local theirs = find(everything, "codex-1")
      assert.are.equal("codex", theirs.provider)
      assert.are.equal("Codex work", theirs.title)
      assert.are.same({ "agent", "record" }, find(everything, sid).sources)
    end)

    it("renames through the agent when it can, else only in the record", function()
      start_isolated()
      local sid = new_session()
      ask("hi")()
      call(function(cb)
        api.rename_session(sid, "Via the agent", cb)
      end)
      assert.are.equal("Via the agent", find(list(), sid).title)
      assert.is_nil(records.get(root, "echo", sid).custom_title)

      records.touch(root, "codex", "codex-1", { title = "Old" })
      call(function(cb)
        api.rename_session("codex-1", "Mine now", cb, "codex")
      end)
      assert.are.equal("Mine now", records.get(root, "codex", "codex-1").custom_title)
      assert.are.equal("Mine now", find(list({ all = true }), "codex-1").title)
    end)

    it("keeps a user-set title over the agent's later ones", function()
      start_isolated()
      local sid = new_session()
      records.touch(root, "echo", sid, { custom_title = "My name" })
      ask("/title Agent name")()
      assert.are.equal("Agent name", records.get(root, "echo", sid).title)
      assert.are.equal("My name", api.display_title(sid, "Agent name"))
    end)

    it("lists when agentic last used a session, which a title from the agent doesn't change", function()
      start_isolated()
      local sid = new_session()
      records.touch(root, "echo", sid, { updated = 1000 })
      require("agentic.acp.events").emit("session_update", {
        sessionId = sid,
        updateType = "session_info_update",
        update = { sessionUpdate = "session_info_update", title = "Named" },
      })
      assert.are.equal("Named", records.get(root, "echo", sid).title)
      assert.are.equal(1000, find(list(), sid).usedAt)
    end)

    it("deletes through the agent, and only the active agent's sessions", function()
      start_isolated()
      local sid = new_session()
      ask("hi")()
      call(function(cb)
        api.delete_session(sid, cb)
      end)
      assert.is_nil(records.get(root, "echo", sid))
      assert.is_nil(find(list(), sid))

      records.touch(root, "codex", "codex-1", {})
      local _, err = call(function(cb)
        api.delete_session("codex-1", cb, "codex")
      end)
      assert.is_truthy(assert(err).message:find("switch to Codex first", 1, true))
      assert.is_truthy(records.get(root, "codex", "codex-1"))
    end)

    it("asks other installed agents with `ask_agents`", function()
      start_isolated()
      local cmd = agent.command("echo")
      agent.stop()
      start_isolated({
        providers = {
          other = {
            name = "Other",
            icon = "",
            cmd = cmd,
            env = { ECHO_SEED_SESSIONS = "seed-1=From elsewhere" },
          },
        },
      })
      new_session()
      local everything = call(function(cb)
        api.list_sessions({ ask_agents = true }, cb)
      end)
      assert.is_nil(everything.error)
      local seeded = find(everything.sessions, "seed-1")
      assert.are.equal("other", seeded.provider)
      assert.are.equal("From elsewhere", seeded.title)
      -- Only the agent knows it.
      assert.are.same({ "agent" }, seeded.sources)
    end)

    it("stops trying to continue a session that won't open", function()
      start_isolated()
      records.touch(root, "echo", "gone", { prompted = true })
      local _, err = call(function(cb)
        api.load_session("gone", cb)
      end)
      assert.is_truthy(err)
      assert.is_false(records.get(root, "echo", "gone").prompted)
    end)
  end)

  it("sets config options and remembers the model for new sessions", function()
    start()
    local sid = new_session()
    local res = call(function(cb)
      api.list_config_options(sid, cb)
    end)
    assert.are.same(
      { "mode", "model", "thought_level" },
      vim.tbl_map(function(o)
        return o.id
      end, res.configOptions)
    )
    res = call(function(cb)
      api.set_config_option("model", "model2", sid, cb)
    end)
    assert.are.equal("model2", res.configOptions[2].currentValue)
    wait(function()
      return vim.fn.filereadable(agent.defaults_file(root)) == 1
    end, "the default model to be saved")

    local next_sid = new_session()
    res = call(function(cb)
      api.list_config_options(next_sid, cb)
    end)
    assert.are.equal("model2", res.configOptions[2].currentValue)
  end)

  it("signs in when the agent asks for it, then retries", function()
    start({ providers = { echo = { env = { ECHO_NEEDS_AUTH = "1" } } } })
    new_session()
  end)

  it("reports an agent that exits on its own", function()
    start()
    new_session()
    local exited
    events.on("agent_exit", function(d)
      exited = d
    end)
    vim.fn.jobstop(agent.state.conn.job)
    wait(function()
      return exited ~= nil
    end, "agent_exit")
    assert.is_nil(state.agent_id)
    assert.is_nil(state.session_id)
    assert.is_false(agent.is_running())
  end)

  it("fails cleanly when the agent CLI is missing", function()
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    require("agentic.config").setup({
      providers = { claude = { name = "Claude", icon = "", cmd = { "no-such-agent-cli" } } },
    })
    require("agentic.state").setup()
    api = require("agentic.rpc.api")
    agent = require("agentic.acp.agent")
    local _, err = call(function(cb)
      api.init("claude", cb)
    end)
    assert.is_truthy(assert(err).message:find("no%-such%-agent%-cli"))
  end)
end)

-- Exercises `:AgenticChanges` against a stub agentic-indexer that prints a
-- canned report.

describe("changes", function()
  local changes, root, notified, notify, checkpoints, changed, checkouts
  local args_file

  local function file(path, extra)
    return vim.tbl_extend("force", {
      path = path,
      status = "modified",
      generated = false,
      test = false,
      symbols = {},
      uses = {},
      usedBy = {},
      tests = {},
    }, extra or {})
  end

  --- Makes the stub CLI print `out` and exit with `code`.
  local function stub(out, code)
    vim.fn.writefile(vim.split(type(out) == "string" and out or vim.json.encode(out), "\n"), root .. "/out")
    vim.fn.writefile({
      "#!/bin/sh",
      ('printf "%%s\\n" "$@" > %s'):format(args_file),
      ("cat %s/out %s"):format(root, code and ">&2" or ""),
      "exit " .. (code or 0),
    }, root .. "/indexer")
    vim.fn.setfperm(root .. "/indexer", "rwxr-xr-x")
  end

  local function git(...)
    local res = vim
      .system({ "git", "-c", "user.name=t", "-c", "user.email=t@t", ... }, { cwd = root, text = true })
      :wait()
    assert.are.equal(0, res.code, res.stderr)
    return vim.trim(res.stdout)
  end

  local function wait_for(fn)
    assert.is_true(vim.wait(3000, fn, 10))
  end

  local function shown()
    return vim.bo.filetype == "agentic_changes"
  end

  local function press(keys)
    vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
  end

  local function go(text)
    vim.fn.cursor(1, 1)
    ---@diagnostic disable-next-line: redundant-parameter (luassert takes a message)
    assert.is_true(vim.fn.search("\\V" .. text) > 0, text)
  end

  before_each(function()
    for _, mod in ipairs({ "ui.changes", "ui.review", "indexer", "checkpoints", "rpc.api", "config", "state", "util" }) do
      package.loaded["agentic." .. mod] = nil
    end
    root = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/changes_" .. vim.uv.hrtime()
    vim.fn.mkdir(root, "p")
    args_file = root .. "/args"
    vim.fn.writefile({ "local gone", "local old" }, root .. "/a.lua")
    git("init", "-q")
    git("add", "a.lua")
    git("commit", "-qm", "base")
    vim.fn.writefile({ "", "local new", "" }, root .. "/a.lua")
    vim.fn.writefile({ "use(new)" }, root .. "/b.lua")

    checkpoints, changed, checkouts = {}, {}, {}
    package.loaded["agentic.rpc.api"] = {
      list_checkpoints = function(_, _, cb)
        cb({ enabled = true, root = root, checkpoints = checkpoints })
      end,
      turn_changes = function(_, cb)
        cb({ changed = changed })
      end,
      checkouts = function(cb)
        cb({ checkouts = checkouts })
      end,
    }
    require("agentic.config").setup({ root = root, indexer = { cmd = { root .. "/indexer" } } })
    require("agentic.state").setup()
    changes = require("agentic.ui.changes")
    notified, notify = {}, vim.notify
    ---@diagnostic disable-next-line: duplicate-set-field (stubbed for the test)
    vim.notify = function(msg)
      notified[#notified + 1] = msg
    end

    stub({
      version = 1,
      since = "HEAD",
      revision = git("rev-parse", "HEAD"),
      files = {
        file("a.lua", {
          order = 1,
          symbols = {
            { handle = "a.lua#gone", kind = "variable", change = "removed", line = 1 },
            { handle = "a.lua#new", kind = "variable", change = "added", line = 2 },
          },
          usedBy = { { path = "b.lua", symbols = { "new" } } },
        }),
        file("b.lua", { order = 2, status = "added", uses = { { path = "a.lua", symbols = { "new" } } } }),
      },
      other = { file("README.md", { order = vim.NIL }) },
      removed = { file("old.lua", { order = vim.NIL, status = "deleted" }) },
      testsToRun = { "tests/a_spec.lua" },
    })
  end)

  after_each(function()
    vim.notify = notify
    vim.cmd("silent! tabonly! | silent! only! | silent! enew! | silent! %bwipeout!")
    vim.fn.delete(root, "rf")
  end)

  it("leaves the sidebar as it was when the list closes", function()
    local function split(opts)
      return vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, opts)
    end
    local transcript = split({ split = "right", win = 0 })
    local composer = split({ split = "below", win = transcript, height = 6 })
    vim.wo[composer].winfixheight = true
    require("agentic.util").getState().update("chat_window", composer)
    local function layout()
      return {
        transcript = { vim.api.nvim_win_get_position(transcript)[1], vim.api.nvim_win_get_height(transcript) },
        composer = { vim.api.nvim_win_get_position(composer)[1], vim.api.nvim_win_get_height(composer) },
      }
    end
    local before = layout()
    for _, close in ipairs({ "q", ":q<CR>" }) do
      changes.open()
      wait_for(shown)
      press(close)
      vim.wait(50)
      assert.is_false(shown())
      assert.same(before, layout())
    end
  end)

  it("lists the files in reading order with their declarations and tests", function()
    changes.open()
    wait_for(shown)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert.are.equal("Changes since HEAD (uncommitted)  4 files", lines[1])
    assert.same({
      "Reading order (dependencies first)",
      " 1  M a.lua",
      "      - gone  variable",
      "      + new  variable",
      "      used by b.lua",
      " 2  A b.lua",
      "      uses a.lua",
      "",
      "Not linked to another changed file",
      "    M README.md",
      "",
      "Removed",
      "    D old.lua",
      "",
      "Tests to run",
      "    tests/a_spec.lua",
    }, vim.list_slice(lines, 4))
    assert.are.equal(5, vim.fn.line("."))
  end)

  it("compares with the latest turn, or with the revision given", function()
    checkpoints = {
      { sha = "bbbbbbbbbbbb", kind = "restore", prompt = "", createdAt = "" },
      { sha = "aaaaaaaaaaaa", kind = "turn", prompt = "fix it", createdAt = "" },
    }
    changes.open()
    wait_for(shown)
    assert.is_true(vim.tbl_contains(vim.fn.readfile(args_file), "--since=aaaaaaaaaaaa"))
    assert.truthy(vim.fn.getline(1):find('the turn "fix it" (aaaaaaaa)', 1, true))

    changes.open("main")
    wait_for(function()
      return vim.fn.getline(1):find("since main", 1, true) ~= nil
    end)
    assert.is_true(vim.tbl_contains(vim.fn.readfile(args_file), "--since=main"))
  end)

  it("is about the worktree the latest turn changed, and asks when unsure", function()
    local function cwd()
      return vim.iter(vim.fn.readfile(args_file)):find(function(arg)
        return vim.startswith(arg, "--cwd=")
      end)
    end
    local tree = root .. "/.worktrees/x"
    vim.fn.mkdir(tree, "p")
    local here = { root = root, workspace = root, name = "main", current = true, files = { {} } }
    local there = { root = tree, workspace = tree, name = "feat/x", current = false, sha = "cccccccccccc" }
    there.files = { { added = 1, removed = 0 } }
    checkpoints = { { sha = "aaaaaaaaaaaa", kind = "turn", prompt = "fix it", createdAt = "" } }
    changed, checkouts = { there }, { here, there }

    changes.open()
    wait_for(shown)
    assert.are.equal("--cwd=" .. tree, cwd())
    assert.is_true(vim.tbl_contains(vim.fn.readfile(args_file), "--since=cccccccccccc"))
    assert.truthy(vim.fn.getline(1):find('the turn "fix it" (aaaaaaaa) in feat/x', 1, true))

    -- Flipping the order stays in that worktree.
    vim.fn.delete(args_file)
    press("<Tab>")
    wait_for(function()
      return vim.fn.getline(4) == "Reading order (entry points first)"
    end)
    assert.are.equal("--cwd=" .. tree, cwd())

    -- With a revision and no changed checkout, the user picks.
    changed = {}
    here.files, there.files = nil, nil
    local select, labels = vim.ui.select, nil
    ---@diagnostic disable-next-line: duplicate-set-field (stubbed for the test)
    vim.ui.select = function(items, opts, on_choice)
      labels = vim.tbl_map(opts.format_item, items)
      on_choice(items[2])
    end
    changes.open("main")
    vim.ui.select = select
    assert.same({ "main (this workspace)", "feat/x" }, labels)
    wait_for(function()
      return vim.fn.getline(1):find("since main in feat/x", 1, true) ~= nil
    end)
    assert.are.equal("--cwd=" .. tree, cwd())
  end)

  it("opens a declaration in the editor and keeps the list", function()
    changes.open()
    wait_for(shown)
    local list = vim.api.nvim_get_current_win()
    go("+ new")
    press("<CR>")
    assert.are.equal(root .. "/a.lua", vim.api.nvim_buf_get_name(0))
    assert.are.equal(2, vim.fn.line("."))
    assert.is_true(vim.api.nvim_win_is_valid(list))
  end)

  it("shows a removed declaration in the diff", function()
    changes.open()
    wait_for(shown)
    go("- gone")
    press("<CR>")
    wait_for(function()
      return vim.fn.tabpagenr("$") == 2
    end)
    assert.is_true(vim.wo.diff)
    assert.same({ "local gone", "local old" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    press("q")
    assert.are.equal(1, vim.fn.tabpagenr("$"))
  end)

  it("flips the order in the same window", function()
    changes.open()
    wait_for(shown)
    local win = vim.api.nvim_get_current_win()
    press("<Tab>")
    wait_for(function()
      return vim.fn.getline(4) == "Reading order (entry points first)"
    end)
    assert.are.equal(win, vim.api.nvim_get_current_win())
    assert.is_true(vim.tbl_contains(vim.fn.readfile(args_file), "--direction=entry-first"))
  end)

  it("sends the list to quickfix in order, without what was removed", function()
    changes.open()
    wait_for(shown)
    press("<C-q>")
    local items = vim.tbl_map(function(item)
      return { vim.fs.basename(vim.api.nvim_buf_get_name(item.bufnr)), item.lnum, item.text }
    end, vim.fn.getqflist())
    assert.same({
      { "a.lua", 2, "added new (variable)" },
      { "b.lua", 1, "added" },
      { "README.md", 1, "modified" },
    }, items)
  end)

  it("reports messages and failures without opening a window", function()
    local function expect(text)
      notified = {}
      changes.open()
      wait_for(function()
        return #notified > 0
      end)
      ---@diagnostic disable-next-line: redundant-parameter (luassert takes a message)
      assert.truthy(notified[1]:find(text, 1, true), notified[1])
      assert.is_false(shown())
    end
    stub({ version = 1, since = "HEAD", message = "No changes since HEAD (abc)." })
    expect("No changes since HEAD (abc).")
    stub("No config at x. Run `agentic-indexer init`", 1)
    expect("Run `agentic-indexer init`")
    stub("not json")
    expect("not JSON")
    stub({ version = 2 })
    expect("unsupported changes format")
    vim.fn.delete(root .. "/indexer")
    expect("not found on PATH")
  end)

  it("falls back to the default command without an indexer config", function()
    for _, value in ipairs({ false, { cmd = {} } }) do
      require("agentic.config").setup({ root = root, indexer = value })
      assert.same({ "agentic-indexer" }, require("agentic.indexer").command())
    end
  end)
end)

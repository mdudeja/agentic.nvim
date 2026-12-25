-- Ported from agenticv2: skills linking and handoff notes.
describe("skills", function()
  local home, skills

  before_each(function()
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    home = vim.fn.tempname()
    vim.fn.mkdir(home .. "/canon/one", "p")
    vim.fn.writefile({ "---", "name: one", "description: The first skill", "---" }, home .. "/canon/one/SKILL.md")
    vim.fn.mkdir(home .. "/canon/notaskill", "p")
    vim.fn.mkdir(home .. "/claude", "p") -- installed: its config dir exists
    require("agentic.config").setup({
      skills = {
        dir = home .. "/canon",
        targets = {
          claude = home .. "/claude/skills",
          codex = home .. "/codex/skills", -- not installed
          gemini = false,
          copilot = false,
          opencode = false,
        },
      },
    })
    skills = require("agentic.skills")
  end)

  it("lists skills with their description", function()
    assert.are.same({ { name = "one", description = "The first skill", path = home .. "/canon/one" } }, skills.list())
  end)

  it("links into installed agents only, and removes stale links", function()
    local r = skills.sync()
    assert.are.same({ linked = 1, removed = 0, conflicts = {} }, r)
    assert.are.equal(home .. "/canon/one", vim.uv.fs_readlink(home .. "/claude/skills/one"))
    assert.are.equal(0, vim.fn.isdirectory(home .. "/codex"))
    assert.are.same({ { provider = "claude", skill = "one", target = home .. "/claude/skills/one", state = "linked" } }, skills.status())

    vim.fn.delete(home .. "/canon/one", "rf")
    r = skills.sync()
    assert.are.same({ linked = 0, removed = 1, conflicts = {} }, r)
    assert.is_nil(vim.uv.fs_lstat(home .. "/claude/skills/one"))
  end)

  it("never replaces something that isn't its link", function()
    vim.fn.mkdir(home .. "/claude/skills/one", "p")
    local r = skills.sync()
    assert.are.same({ home .. "/claude/skills/one" }, r.conflicts)
    assert.are.equal("directory", vim.uv.fs_lstat(home .. "/claude/skills/one").type)
  end)
end)

describe("skills: new and adopt", function()
  local home, repo, skills

  ---@param dir string
  ---@param description string
  local function skill(dir, description)
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "---", "description: " .. description, "---" }, dir .. "/SKILL.md")
  end

  before_each(function()
    for name in pairs(package.loaded) do
      if name:match("^agentic") then
        package.loaded[name] = nil
      end
    end
    home = vim.fn.tempname()
    repo = vim.fn.tempname()
    vim.fn.mkdir(home .. "/canon", "p")
    skill(home .. "/claude/skills/made-by-claude", "Claude made this")
    skill(home .. "/claude/skills/.trash", "hidden")
    skill(repo .. "/.claude/skills/repo-skill", "Lives in the repo")
    vim.fn.writefile({ "extra" }, repo .. "/.claude/skills/repo-skill/notes.md")
    skill(repo .. "/.agentic/skills/clash", "Same name as a shared one")
    skill(home .. "/canon/clash", "Already shared")
    skill(home .. "/collection/collected", "From a collection")
    require("agentic.config").setup({
      skills = {
        dir = home .. "/canon",
        targets = { claude = home .. "/claude/skills", codex = false, gemini = false, copilot = false, opencode = false },
        -- A missing directory is ignored.
        sources = { home .. "/collection/", home .. "/missing" },
      },
    })
    skills = require("agentic.skills")
  end)

  ---@param name string
  ---@return Agentic.skills.candidate
  local function candidate(name)
    for _, c in ipairs(skills.candidates(repo)) do
      if c.name == name then
        return c
      end
    end
    error("no candidate " .. name)
  end

  local function by_name(list)
    local out = {}
    for _, c in ipairs(list) do
      out[c.name] = { c.source, c.where, c.taken }
    end
    return out
  end

  it("offers agents' own skills, collections' and the repo's, marking names already shared", function()
    assert.are.same({
      ["made-by-claude"] = { "agent", "claude", false },
      ["repo-skill"] = { "repo", ".claude/skills", false },
      collected = { "collection", vim.fn.fnamemodify(home .. "/collection", ":~"), false },
      clash = { "repo", ".agentic/skills", true },
    }, by_name(skills.candidates(repo)))
  end)

  it("moves an agent's skill into the shared directory and links it back", function()
    local c = candidate("made-by-claude")
    assert.is_true(skills.adopt(c))
    assert.are.equal(1, vim.fn.filereadable(home .. "/canon/made-by-claude/SKILL.md"))
    assert.are.equal(home .. "/canon/made-by-claude", vim.uv.fs_readlink(home .. "/claude/skills/made-by-claude"))
    assert.is_nil(by_name(skills.candidates(repo))["made-by-claude"])
  end)

  it("links a collection's skill, leaving the collection as it was", function()
    assert.is_true(skills.adopt(candidate("collected")))
    assert.are.equal(home .. "/collection/collected", vim.uv.fs_readlink(home .. "/canon/collected"))
    assert.are.equal("directory", vim.uv.fs_lstat(home .. "/collection/collected").type)
    assert.are.equal(home .. "/canon/collected", vim.uv.fs_readlink(home .. "/claude/skills/collected"))
    assert.is_true(candidate("collected").taken)
  end)

  it("finds skills nested in a collection, but not inside a skill or a skipped directory", function()
    local col = home .. "/collection"
    skill(col .. "/engineering/tdd", "One level down")
    skill(col .. "/engineering/lua/plugins", "Two levels down")
    skill(col .. "/writing/tdd", "Same name, other category")
    skill(col .. "/engineering/tdd/examples/inner", "Part of a skill")
    skill(col .. "/node_modules/pkg/dep", "A dependency")
    skill(col .. "/.git/hidden", "Hidden")
    vim.uv.fs_symlink(col, col .. "/engineering/loop")
    -- Overlapping collections offer a skill once.
    require("agentic.config").options.skills.sources = { col, col .. "/engineering" }

    local paths = {}
    for _, c in ipairs(skills.candidates(repo)) do
      if c.source == "collection" then
        paths[#paths + 1] = c.path
        assert.are.equal(vim.fn.fnamemodify(vim.fs.dirname(c.path), ":~"), c.where)
      end
    end
    assert.are.same({
      col .. "/collected",
      col .. "/engineering/lua/plugins",
      col .. "/engineering/tdd",
      col .. "/writing/tdd",
    }, paths)

    assert.is_true(skills.adopt(candidate("tdd")))
    assert.are.equal(col .. "/engineering/tdd", vim.uv.fs_readlink(home .. "/canon/tdd"))
    assert.is_true(candidate("tdd").taken)
  end)

  it("offers a repo directory that is also a collection only as a collection", function()
    require("agentic.config").options.skills.sources = { repo .. "/.claude/skills" }
    local found = vim.tbl_filter(function(c)
      return c.name == "repo-skill"
    end, skills.candidates(repo))
    assert.are.equal(1, #found)
    assert.are.equal("collection", found[1].source)
  end)

  it("copies or moves a repo's skill, never linking inside the repo", function()
    local c = candidate("repo-skill")
    assert.is_true(skills.adopt(c, "copy"))
    assert.are.same({ "extra" }, vim.fn.readfile(home .. "/canon/repo-skill/notes.md"))
    assert.are.equal("directory", vim.uv.fs_lstat(repo .. "/.claude/skills/repo-skill").type)
    -- Linked into the agent's global directory like any shared skill.
    assert.are.equal(home .. "/canon/repo-skill", vim.uv.fs_readlink(home .. "/claude/skills/repo-skill"))

    vim.fn.delete(home .. "/canon/repo-skill", "rf")
    c = candidate("repo-skill")
    assert.is_true(skills.adopt(c, "move"))
    assert.is_nil(vim.uv.fs_lstat(repo .. "/.claude/skills/repo-skill"))
    assert.are.equal(1, vim.fn.filereadable(home .. "/canon/repo-skill/SKILL.md"))
  end)

  it("won't overwrite a shared skill with the same name", function()
    local c = candidate("clash")
    local ok, err = skills.adopt(c, "copy")
    assert.is_false(ok)
    assert.is_truthy(assert(err):find("already has a skill named clash"))
    assert.are.same({ "---", "description: Already shared", "---" }, vim.fn.readfile(home .. "/canon/clash/SKILL.md"))
  end)

  it("creates a skill from a template, without overwriting an existing one", function()
    local file = assert(skills.create("my-skill"))
    assert.are.equal(home .. "/canon/my-skill/SKILL.md", file)
    assert.are.equal("name: my-skill", vim.fn.readfile(file)[2])
    vim.fn.writefile({ "mine" }, file)
    skills.create("my-skill")
    assert.are.same({ "mine" }, vim.fn.readfile(file))
    local bad, err = skills.create("../escape")
    assert.is_nil(bad)
    assert.is_truthy(assert(err):find("Not a usable skill name"))
  end)
end)

describe("handoff", function()
  local handoff

  before_each(function()
    package.loaded["agentic.handoff"] = nil
    require("agentic.config").setup({})
    handoff = require("agentic.handoff")
  end)

  it("keeps the head and tail of long text", function()
    local text = string.rep("a", 50) .. string.rep("b", 50)
    local out = handoff.truncate(text, 20)
    assert.is_truthy(out:match("^aaaaaa\n\n%[… 80 characters omitted …%]\n\nb+$"))
    assert.are.equal(14, #out:match("b+$"))
    assert.are.equal("short", handoff.truncate("short", 20))
  end)

  it("takes the conversation from the transcript, without the help above it", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Echo", "", "help text", "", "## You", "fix it", "", "## Agent", "done" })
    assert.are.equal("## You\nfix it\n\n## Agent\ndone", handoff.transcript(buf))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Echo", "help only" })
    assert.are.equal("", handoff.transcript(buf))
  end)

  it("renders the notes with the changes since the first checkpoint", function()
    local text = handoff.render({
      from = "Claude",
      to = "Codex",
      transcript = "## You\nfix it",
      base = "0123456789abcdef",
      changes = { { path = "a.txt", status = "modified", added = 2, removed = 1, binary = false } },
      diff = "diff --git a/a.txt b/a.txt",
    })
    assert.is_truthy(text:find("^# Handoff from Claude to Codex\n"))
    assert.is_truthy(text:find("## Files changed since the session started (checkpoint 01234567)", 1, true))
    assert.is_truthy(text:find("- modified `a.txt` (+2/-1)", 1, true))
    assert.is_truthy(text:find("```diff\ndiff --git a/a.txt b/a.txt\n```", 1, true))
    assert.is_truthy(text:find("## Instructions", 1, true))
  end)
end)

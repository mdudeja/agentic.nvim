--- One skills directory for every agent, ported from agenticv2. Each skill (a
--- directory holding SKILL.md) in `skills.dir` is symlinked into each agent
--- CLI's own skills directory, so every agent sees the same skills.
---
--- Safety: links only into a CLI whose config directory exists, never
--- replaces a real file or directory, and removes only links that point into
--- `skills.dir`.
---@class Agentic.skills
local M = {}

---@class Agentic.config.skills
---@field dir string? -- the canonical skills directory
---@field link boolean? -- link skills into the agents' directories at startup
---@field targets table<string, string|false>? -- per provider: its skills directory (merged over the built-in ones)
---@field project_dirs string[]? -- skills directories inside a repo, offered by `:AgenticSkills adopt`
---@field sources string[]? -- skill collections (e.g. a cloned repo's `skills/`), offered by `:AgenticSkills adopt` as links

---@class Agentic.skills.skill
---@field name string
---@field description string?
---@field path string -- directory holding SKILL.md

---@class Agentic.skills.status
---@field provider string
---@field skill string
---@field target string -- the link's path in the agent's skills directory
---@field state "linked"|"missing"|"conflict"

--- Each agent CLI's skills directory.
---@type table<string, string>
M.targets = {
  claude = "~/.claude/skills",
  gemini = "~/.gemini/skills",
  codex = "~/.codex/skills",
  copilot = "~/.copilot/skills",
  opencode = "{xdg_config}/opencode/skills",
}

--- Where agents keep a repo's own skills (relative to the repo).
M.project_dirs = { ".claude/skills", ".codex/skills", ".gemini/skills", ".github/skills", ".opencode/skills",
  ".agentic/skills", ".agents/skills" }

---@param path string
---@return string
local function expand(path)
  local xdg = vim.env.XDG_CONFIG_HOME or vim.fs.joinpath(vim.env.HOME or "~", ".config")
  return vim.fs.normalize((path:gsub("{xdg_config}", xdg)))
end

---@return Agentic.config.skills
local function options()
  local opts = (require("agentic.config").options or {}).skills or {}
  return vim.tbl_extend(
    "keep",
    opts,
    { dir = "{xdg_config}/agentic/skills", link = true, targets = {}, project_dirs = M.project_dirs, sources = {} }
  )
end

--- The canonical skills directory.
---@return string
function M.dir()
  return expand(options().dir)
end

--- How many levels below a collection a skill can be (`<category>/<group>/<skill>`...).
local COLLECTION_DEPTH = 5

--- The skills in `dir`, down to `depth` levels (default 1: its direct
--- children). Doesn't look inside a skill, a hidden directory, `node_modules`
--- or a symlink.
---@param dir string
---@param depth integer?
---@return Agentic.skills.skill[]
local function scan(dir, depth)
  depth = depth or 1
  local out = {}
  if vim.fn.isdirectory(dir) == 0 then
    return out
  end
  for name, kind in vim.fs.dir(dir) do
    local path = vim.fs.joinpath(dir, name)
    local file = vim.fs.joinpath(path, "SKILL.md")
    if (kind == "directory" or kind == "link") and vim.fn.filereadable(file) == 1 then
      local description
      for _, line in ipairs(vim.fn.readfile(file, "", 30)) do
        description = description or line:match("^description:%s*(.+)$")
      end
      out[#out + 1] = { name = name, description = description, path = path }
    elseif depth > 1 and kind == "directory" and name ~= "node_modules" and not vim.startswith(name, ".") then
      vim.list_extend(out, scan(path, depth - 1))
    end
  end
  table.sort(out, function(a, b)
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.path < b.path
  end)
  return out
end

--- The skills in the canonical directory.
---@return Agentic.skills.skill[]
function M.list()
  return scan(M.dir())
end

--- Agents whose config directory exists, with their skills directory.
---@return { id: string, dir: string }[]
local function targets()
  local merged = vim.tbl_extend("force", M.targets, options().targets)
  local out = {}
  for id, path in vim.spairs(merged) do
    if path then
      local dir = expand(path)
      if vim.fn.isdirectory(vim.fs.dirname(dir)) == 1 then
        out[#out + 1] = { id = id, dir = dir }
      end
    end
  end
  return out
end

--- The directory of the skill called `name`: the shared one, else an agent's
--- own. With `anywhere`, also one in a collection (`skills.sources`) that isn't
--- adopted, which no agent has yet.
---@param name string
---@param anywhere boolean?
---@return string?
function M.find(name, anywhere)
  local places = { { M.dir(), 1 } }
  for _, target in ipairs(targets()) do
    places[#places + 1] = { target.dir, 1 }
  end
  for _, source in ipairs(anywhere and options().sources or {}) do
    places[#places + 1] = { expand(source), COLLECTION_DEPTH }
  end
  for _, place in ipairs(places) do
    for _, skill in ipairs(scan(place[1], place[2])) do
      if skill.name == name then
        return skill.path
      end
    end
  end
end

---@param path string
---@return string? link target, or nil when not a symlink
local function readlink(path)
  local stat = vim.uv.fs_lstat(path)
  if stat and stat.type == "link" then
    return vim.uv.fs_readlink(path)
  end
end

--- Per agent and skill: linked, missing, or blocked by something else there.
---@return Agentic.skills.status[]
function M.status()
  local out = {}
  local skills = M.list()
  for _, t in ipairs(targets()) do
    for _, skill in ipairs(skills) do
      local target = vim.fs.joinpath(t.dir, skill.name)
      local link = readlink(target)
      local state
      if link == skill.path then
        state = "linked"
      elseif link or vim.uv.fs_lstat(target) then
        state = "conflict"
      else
        state = "missing"
      end
      out[#out + 1] = { provider = t.id, skill = skill.name, target = target, state = state }
    end
  end
  return out
end

--- Creates missing links and removes stale ones (links into the canonical
--- directory whose skill is gone).
---@return { linked: integer, removed: integer, conflicts: string[] }
function M.sync()
  local result = { linked = 0, removed = 0, conflicts = {} }
  local canonical = M.dir()
  local present = {}
  for _, s in ipairs(M.list()) do
    present[s.path] = true
  end
  for _, st in ipairs(M.status()) do
    if st.state == "missing" then
      vim.fn.mkdir(vim.fs.dirname(st.target), "p")
      if vim.uv.fs_symlink(vim.fs.joinpath(canonical, st.skill), st.target) then
        result.linked = result.linked + 1
      end
    elseif st.state == "conflict" then
      result.conflicts[#result.conflicts + 1] = st.target
    end
  end
  for _, t in ipairs(targets()) do
    if vim.fn.isdirectory(t.dir) == 1 then
      for name in vim.fs.dir(t.dir) do
        local path = vim.fs.joinpath(t.dir, name)
        local link = readlink(path)
        if link and vim.startswith(link, canonical .. "/") and not present[link] then
          os.remove(path)
          result.removed = result.removed + 1
        end
      end
    end
  end
  return result
end

--- Links skills at startup when `skills.link` is on (quietly; conflicts are
--- reported by `:AgenticSkills` and the health check).
function M.setup()
  if not options().link then
    return
  end
  vim.schedule(function()
    local ok, result = pcall(M.sync)
    if not ok then
      require("agentic.ui.log").warn("Skills: " .. tostring(result))
    elseif result.linked > 0 or result.removed > 0 then
      require("agentic.ui.log").info(("Skills: %d linked, %d stale removed"):format(result.linked, result.removed))
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Creating and adopting skills
-- ---------------------------------------------------------------------------

--- A skill name usable as a directory name.
---@param name string
---@return boolean
function M.valid_name(name)
  return name:match("^[%w][%w%-_.]*$") ~= nil and not name:find("%.%.")
end

--- Creates `<dir>/<name>/SKILL.md` from a template (unless it exists) and
--- returns its path. Saving it links the skill into every agent.
---@param name string
---@return string? path, string? err
function M.create(name)
  if not M.valid_name(name) then
    return nil, "Not a usable skill name: " .. name
  end
  local dir = vim.fs.joinpath(M.dir(), name)
  local file = vim.fs.joinpath(dir, "SKILL.md")
  if vim.fn.filereadable(file) == 0 then
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({
      "---",
      "name: " .. name,
      "description: What this skill does, and when an agent should use it.",
      "---",
      "",
      "# " .. name,
      "",
      "Instructions for the agent.",
    }, file)
  end
  return file
end

---@class Agentic.skills.candidate
---@field name string
---@field path string -- the skill's directory
---@field description string?
---@field source "agent"|"repo"|"collection"
---@field where string -- the provider, the directory relative to the repo, or the directory in the collection holding the skill
---@field taken boolean -- the shared directory already has a skill with this name

--- Skills that aren't in the shared directory: real directories in an
--- agent's own skills directory, skills in the configured collections
--- (`skills.sources`, at any level down to COLLECTION_DEPTH), and skills in the repo's agent directories.
---@param root string the repository (or workspace) root
---@return Agentic.skills.candidate[]
function M.candidates(root)
  local shared = {}
  for _, s in ipairs(M.list()) do
    shared[s.name] = true
  end
  local out = {}
  local function add(skills, source, where)
    for _, s in ipairs(skills) do
      local real = vim.uv.fs_lstat(s.path)
      if real and real.type == "directory" and not vim.startswith(s.name, ".") then
        out[#out + 1] = {
          name = s.name,
          path = s.path,
          description = s.description,
          source = source,
          where = where,
          taken = shared[s.name] == true,
        }
      end
    end
  end
  for _, t in ipairs(targets()) do
    add(scan(t.dir), "agent", t.id)
  end
  local collected = {} -- by path: collections can overlap each other and the repo's directories
  for _, source in ipairs(options().sources or {}) do
    for _, s in ipairs(scan(expand(source), COLLECTION_DEPTH)) do
      if not collected[s.path] then
        collected[s.path] = true
        add({ s }, "collection", vim.fn.fnamemodify(vim.fs.dirname(s.path), ":~"))
      end
    end
  end
  root = vim.fs.normalize(root):gsub("/$", "")
  for _, rel in ipairs(options().project_dirs or {}) do
    local dir = vim.fs.joinpath(root, rel)
    -- A repo dir that is an agent's global dir (the repo is $HOME) isn't the repo's.
    local is_global = false
    for _, t in ipairs(targets()) do
      is_global = is_global or t.dir == dir
    end
    if not is_global then
      add(vim.tbl_filter(function(s)
        return not collected[s.path]
      end, scan(dir)), "repo", rel)
    end
  end
  return out
end

--- Copies directory `from` to `to` (files, subdirectories, symlinks).
---@param from string
---@param to string
local function copy_tree(from, to)
  vim.fn.mkdir(to, "p")
  for name, kind in vim.fs.dir(from) do
    local src, dst = vim.fs.joinpath(from, name), vim.fs.joinpath(to, name)
    if kind == "directory" then
      copy_tree(src, dst)
    elseif kind == "link" then
      local target = vim.uv.fs_readlink(src)
      if target then
        vim.uv.fs_symlink(target, dst)
      end
    else
      assert(vim.uv.fs_copyfile(src, dst), "could not copy " .. src)
    end
  end
end

--- Moves a directory (copying when it's on another filesystem).
---@param from string
---@param to string
local function move_tree(from, to)
  vim.fn.mkdir(vim.fs.dirname(to), "p")
  if vim.uv.fs_rename(from, to) then
    return
  end
  copy_tree(from, to)
  vim.fn.delete(from, "rf")
end

--- Puts a candidate in the shared directory. An agent's skill is moved and
--- replaced by a link, so that agent keeps it. A collection's skill is linked,
--- so it follows changes to the collection. A repo's skill is copied
--- (`how = "copy"`, the repo keeps its own) or moved out of the repo
--- (`how = "move"`); nothing is linked inside a repo.
---@param c Agentic.skills.candidate
---@param how "copy"|"move"?
---@return boolean ok, string? err
function M.adopt(c, how)
  if c.taken then
    return false, ("The shared directory already has a skill named %s"):format(c.name)
  end
  local dest = vim.fs.joinpath(M.dir(), c.name)
  local ok, err = pcall(function()
    if c.source == "agent" then
      move_tree(c.path, dest)
      assert(vim.uv.fs_symlink(dest, c.path), "could not link " .. c.path)
    elseif c.source == "collection" then
      vim.fn.mkdir(M.dir(), "p")
      assert(vim.uv.fs_symlink(c.path, dest), "could not link " .. dest)
    elseif how == "move" then
      move_tree(c.path, dest)
    else
      copy_tree(c.path, dest)
    end
  end)
  if not ok then
    return false, tostring(err)
  end
  M.sync()
  return true
end

---@param c Agentic.skills.candidate
---@return string
function M.label(c)
  local where = c.source == "agent" and (c.where .. "'s skills")
    or c.source == "collection" and c.where
    or ("repo " .. c.where)
  return ("%s  (%s)%s%s"):format(
    c.name,
    where,
    c.description and ("  " .. c.description) or "",
    c.taken and "  [name taken]" or ""
  )
end

--- `:AgenticSkills adopt`: pick skills to make global, one at a time; the
--- picker comes back with the rest until you close it.
---@param root string?
function M.pick_adopt(root)
  local util = require("agentic.util")
  root = root or require("agentic.config").root()
  local list = vim.tbl_filter(function(c)
    return not c.taken
  end, M.candidates(root))
  local taken = #M.candidates(root) - #list
  if #list == 0 then
    return util.notify(
      "No skills to adopt" .. (taken > 0 and (" (%d skipped: name already in the shared directory)"):format(taken) or "")
    )
  end
  util.select(list, { prompt = "Make a skill global", format_item = M.label }, function(c)
    if not c then
      return
    end
    local function done(ok, err)
      if not ok then
        util.notify("Could not adopt " .. c.name .. ": " .. tostring(err), vim.log.levels.ERROR)
      else
        util.notify(("%s is now shared by every agent (%s)"):format(c.name, vim.fs.joinpath(M.dir(), c.name)))
      end
      vim.schedule(function()
        M.pick_adopt(root)
      end)
    end
    if c.source ~= "repo" then
      return done(M.adopt(c))
    end
    local choices = { "Copy (the repo keeps its own)", "Move (remove it from the repo)", "Cancel" }
    util.select(choices, { prompt = ("%s is in the repo (%s)"):format(c.name, c.where) }, function(choice)
      if choice == choices[1] then
        done(M.adopt(c, "copy"))
      elseif choice == choices[2] then
        done(M.adopt(c, "move"))
      end
    end)
  end)
end

--- `:AgenticSkills new [name]`: creates the skill and opens its SKILL.md;
--- saving it links the skill into every agent.
---@param name string?
function M.new(name)
  local util = require("agentic.util")
  local function open(n)
    if not n or vim.trim(n) == "" then
      return
    end
    local file, err = M.create(vim.trim(n))
    if not file then
      return util.notify(tostring(err), vim.log.levels.ERROR)
    end
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    vim.api.nvim_create_autocmd("BufWritePost", {
      buffer = vim.api.nvim_get_current_buf(),
      group = vim.api.nvim_create_augroup("AgenticSkillNew", { clear = false }),
      callback = function()
        local r = M.sync()
        if r.linked > 0 then
          util.notify(("Skill %s linked into %d agent director%s"):format(vim.trim(n), r.linked,
            r.linked == 1 and "y" or "ies"))
        end
      end,
    })
    M.sync()
  end
  if name and name ~= "" then
    return open(name)
  end
  util.input({ prompt = "New skill name" }, open)
end

--- `:AgenticSkills [sync|new [name]|adopt]`
---@param action string?
---@param arg string?
function M.command(action, arg)
  local util = require("agentic.util")
  if action == "new" then
    return M.new(arg)
  elseif action == "adopt" then
    return M.pick_adopt()
  elseif action == "sync" then
    local r = M.sync()
    util.notify(
      ("Skills: %d linked, %d stale removed%s"):format(
        r.linked,
        r.removed,
        #r.conflicts > 0 and (", conflicts: " .. table.concat(r.conflicts, ", ")) or ""
      )
    )
    return
  end
  local lines = { "# Skills", "", "Directory: `" .. M.dir() .. "`", "" }
  local skills = M.list()
  if #skills == 0 then
    lines[#lines + 1] = "No skills yet: add a directory with a `SKILL.md` here."
  end
  for _, s in ipairs(skills) do
    lines[#lines + 1] = ("- **%s** %s"):format(s.name, s.description or "")
  end
  local status = M.status()
  if #status > 0 then
    vim.list_extend(lines, { "", "## Links", "" })
    for _, st in ipairs(status) do
      lines[#lines + 1] = ("- %s · %s: %s"):format(st.provider, st.skill, st.state)
    end
    vim.list_extend(lines, { "", "`:AgenticSkills sync` creates missing links." })
  end
  local adoptable = #M.candidates(require("agentic.config").root())
  if adoptable > 0 then
    vim.list_extend(lines, {
      "",
      ("%d skill%s outside this directory (an agent's own, a collection's, or this repo's): `:AgenticSkills adopt` makes them global.")
          :format(
            adoptable,
            adoptable == 1 and "" or "s"
          ),
    })
  end
  require("agentic.ui.scratch").open(lines)
end

return M

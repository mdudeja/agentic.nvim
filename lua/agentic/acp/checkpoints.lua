--- Git checkpoints, ported from agenticv2 (itself a port of the old server's
--- `checkpoints/git.ts`); the ref and commit format are unchanged, so earlier
--- checkpoints stay readable.
---
--- A checkpoint is a commit of the whole working tree (tracked files plus
--- untracked, non-ignored ones), recorded as one reflog entry of
--- `checkpoints.ref`. It is built with a private GIT_INDEX_FILE, so the
--- user's index, stash and HEAD are never touched. Metadata lives in commit
--- trailers (Agentic-Session / Agentic-Kind / Agentic-Created).
---
--- Every function here runs git without blocking, so it must be called inside
--- `agentic.acp.async.run`. Failures raise `{ code = "git", message = ... }`.
---@class Agentic.acp.checkpoints
local M = {}

local async = require("agentic.acp.async")

---@alias Agentic.acp.CheckpointKind "turn"|"restore"

---@class Agentic.acp.Checkpoint
---@field sha string
---@field sessionId string?
---@field kind Agentic.acp.CheckpointKind
---@field prompt string first non-blank prompt line ("" for backups)
---@field createdAt string ISO-8601 UTC

---@class Agentic.acp.Change
---@field path string repo-relative, "/"-separated
---@field status "added"|"modified"|"deleted"
---@field added integer
---@field removed integer
---@field binary boolean

---@class Agentic.acp.RestoreResult
---@field backup string checkpoint of the tree just before the restore
---@field restored string[]
---@field deleted string[]

---@class Agentic.config.checkpoints
---@field enabled boolean? -- snapshot the working tree before each turn
---@field ref string? -- the ref whose reflog holds the checkpoints
---@field exclude string[]? -- pathspecs never checkpointed
---@field keep integer? -- newest checkpoints kept
---@field prune_every integer? -- prune after this many turns
---@field identity { name: string, email: string }? -- author of checkpoint commits
---@field title_max integer? -- longest prompt line kept as the title

---@class Agentic.acp.checkpoints.options: Agentic.config.checkpoints
---@field enabled boolean
---@field ref string
---@field exclude string[]
---@field keep integer
---@field prune_every integer
---@field identity { name: string, email: string }
---@field title_max integer

---@return Agentic.acp.checkpoints.options
function M.options()
  local opts = (require("agentic.config").options or {}).checkpoints
  if opts == false then
    opts = { enabled = false }
  end
  opts = vim.tbl_extend("keep", opts or {}, {
    enabled = true,
    ref = "refs/agentic/checkpoints",
    exclude = { ":(exclude,glob)**/.agentic/**" },
    keep = 200,
    prune_every = 20,
    identity = { name = "agentic", email = "agentic@localhost" },
    title_max = 72,
  })
  -- agentic's own files are never checkpointed, whatever `exclude` says.
  local own = ":(exclude,glob)**/.agentic/**"
  if not vim.tbl_contains(opts.exclude, own) then
    opts.exclude = vim.list_extend(vim.deepcopy(opts.exclude), { own })
  end
  return opts
end

---@param message string
local function fail(message)
  error({ code = "git", message = message }, 0)
end

--- An error raised here, as a message.
---@param err any
---@return string
function M.message(err)
  if type(err) == "table" and err.message then
    return tostring(err.message)
  end
  return tostring(err)
end

---@class Agentic.acp.SystemResult
---@field code integer
---@field stdout string
---@field stderr string

--- Runs `cmd` and waits for it without blocking (inside `async.run`).
---@param cmd string[]
---@param opts? { cwd?: string, env?: table<string,string>, stdin?: string, text?: boolean }
---@return Agentic.acp.SystemResult
function M.system(cmd, opts)
  opts = opts or {}
  return async.await(function(done)
    local ok, err = pcall(vim.system, cmd, {
      cwd = opts.cwd,
      env = opts.env,
      stdin = opts.stdin,
      text = opts.text ~= false,
    }, function(res)
      vim.schedule(function()
        done({ code = res.code, stdout = res.stdout or "", stderr = res.stderr or "" })
      end)
    end)
    if not ok then
      done({ code = 127, stdout = "", stderr = tostring(err) })
    end
  end)
end

---@param root string
---@param args string[]
---@param opts? { env?: table<string,string>, stdin?: string, text?: boolean }
---@return Agentic.acp.SystemResult
local function git(root, args, opts)
  opts = opts or {}
  local cmd = { "git", "-c", "core.quotepath=off" }
  vim.list_extend(cmd, args)
  return M.system(cmd, { cwd = root, env = opts.env, stdin = opts.stdin, text = opts.text })
end

--- Like `git`, but fails on a non-zero exit and returns trimmed stdout.
---@return string
local function git_text(root, args, opts)
  local res = git(root, args, opts)
  if res.code ~= 0 then
    fail(("git %s failed: %s"):format(args[1], vim.trim(res.stderr)))
  end
  return vim.trim(res.stdout)
end

local function identity()
  local id = M.options().identity
  return {
    GIT_AUTHOR_NAME = id.name,
    GIT_AUTHOR_EMAIL = id.email,
    GIT_COMMITTER_NAME = id.name,
    GIT_COMMITTER_EMAIL = id.email,
  }
end

---@type table<string, string|false>
local toplevels = {}

--- The repository's top level, or nil outside a git work tree.
---@param cwd string
---@return string?
function M.toplevel(cwd)
  if toplevels[cwd] == nil then
    local res = git(cwd, { "rev-parse", "--show-toplevel" })
    toplevels[cwd] = res.code == 0 and vim.trim(res.stdout) or false
  end
  return toplevels[cwd] or nil
end

---@param cwd string
---@return string
local function repo(cwd)
  local top = M.toplevel(cwd)
  if not top then
    fail("Not a git repository: " .. cwd)
  end
  return top --[[@as string]]
end

---@param root string
---@return string?
local function head_sha(root)
  local res = git(root, { "rev-parse", "--verify", "-q", "HEAD" })
  return res.code == 0 and vim.trim(res.stdout) or nil
end

local counter = 0

--- Runs `fn(env)` with a throwaway index, so the real one is never touched.
---@param root string
---@param fn fun(env: table<string,string>): any
---@return any
local function with_temp_index(root, fn)
  counter = counter + 1
  local name = ("agentic-index-%d-%d-%d"):format(vim.uv.os_getpid(), vim.uv.hrtime(), counter)
  local path = git_text(root, { "rev-parse", "--git-path", name })
  if not vim.startswith(path, "/") then
    path = vim.fs.joinpath(root, path)
  end
  local ok, result = pcall(fn, { GIT_INDEX_FILE = path })
  os.remove(path)
  if not ok then
    error(result, 0)
  end
  return result
end

--- Tree id of the working tree as it is now (`.agentic/` excluded).
---@param root string
---@return string
function M.worktree_tree(root)
  root = repo(root)
  local head = head_sha(root)
  return with_temp_index(root, function(env)
    if head then
      git_text(root, { "read-tree", head }, { env = env })
    end
    local args = { "add", "-A", "--", "." }
    vim.list_extend(args, M.options().exclude)
    git_text(root, args, { env = env })
    return git_text(root, { "write-tree" }, { env = env })
  end)
end

--- A prompt's title: its first non-blank line, at most `title_max` characters.
---@param text string?
---@return string
function M.title(text)
  for line in vim.gsplit(text or "", "\n", { plain = true }) do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed:sub(1, M.options().title_max)
    end
  end
  return ""
end

--- Records the working tree as a checkpoint (clean trees too, so every turn
--- is a rollback target). Returns the commit sha.
---@param root string
---@param meta { session_id?: string, kind: Agentic.acp.CheckpointKind, prompt?: string }
---@return string
function M.snapshot(root, meta)
  root = repo(root)
  local tree = M.worktree_tree(root)
  local head = head_sha(root)
  local title = M.title(meta.prompt)
  local message = table.concat({
    title ~= "" and title or ("agentic " .. meta.kind .. " checkpoint"),
    "",
    "Agentic-Session: " .. (meta.session_id or ""),
    "Agentic-Kind: " .. meta.kind,
    "Agentic-Created: " .. os.date("!%Y-%m-%dT%H:%M:%SZ"),
    "",
  }, "\n")
  local args = { "commit-tree", "--no-gpg-sign", tree }
  if head then
    vim.list_extend(args, { "-p", head })
  end
  vim.list_extend(args, { "-F", "-" })
  local sha = git_text(root, args, { env = identity(), stdin = message })
  git_text(root, {
    "update-ref",
    "--create-reflog",
    "-m",
    "agentic checkpoint (" .. meta.kind .. ")",
    M.options().ref,
    sha,
  })
  return sha
end

---@param sha string
---@param body string
---@return Agentic.acp.Checkpoint?
local function parse(sha, body)
  local function trailer(name)
    local v = body:match("\n" .. name .. ": ?([^\n]*)")
    return v and vim.trim(v) or nil
  end
  local kind = trailer("Agentic%-Kind")
  if kind ~= "turn" and kind ~= "restore" then
    return nil
  end
  local first = body:match("^([^\n]*)") or ""
  local session = trailer("Agentic%-Session")
  return {
    sha = sha,
    sessionId = session ~= "" and session or nil,
    kind = kind,
    prompt = first == ("agentic " .. kind .. " checkpoint") and "" or first,
    createdAt = trailer("Agentic%-Created") or "",
  }
end

--- Checkpoints, newest first, optionally only one session's.
---@param root string
---@param opts? { session_id?: string, limit?: integer }
---@return Agentic.acp.Checkpoint[]
function M.list(root, opts)
  opts = opts or {}
  root = repo(root)
  local res = git(root, { "log", "-g", "--format=%H%x00%B%x1e", M.options().ref })
  if res.code ~= 0 then
    return {} -- no checkpoint recorded yet
  end
  local seen, out = {}, {}
  for record in vim.gsplit(res.stdout, "\30", { plain = true }) do
    local sha, body = record:gsub("^\n+", ""):match("^(%x+)%z(.*)$")
    if sha and not seen[sha] then
      seen[sha] = true
      local c = parse(sha, body)
      if c and (not opts.session_id or c.sessionId == opts.session_id) then
        out[#out + 1] = c
        if opts.limit and #out >= opts.limit then
          break
        end
      end
    end
  end
  return out
end

--- Fails unless `sha` is a recorded checkpoint; returns the full sha.
---@param root string
---@param sha string
---@return string
local function assert_checkpoint(root, sha)
  if type(sha) ~= "string" or not sha:match("^%x%x%x%x+$") or #sha > 64 then
    fail("Not a checkpoint: " .. tostring(sha))
  end
  local res = git(root, { "rev-parse", "--verify", "-q", sha .. "^{commit}" })
  local full = vim.trim(res.stdout)
  if res.code == 0 then
    for _, c in ipairs(M.list(root)) do
      if c.sha == full then
        return full
      end
    end
  end
  fail("Not a checkpoint: " .. sha)
  return "" -- unreachable
end

--- Rejects paths that would escape the repository; returns "/"-separated paths.
---@param paths string[]
---@return string[]
function M.check_paths(paths)
  return vim.tbl_map(function(path)
    local clean = vim.fs.normalize(path)
    if clean == "" or clean:sub(1, 1) == "/" or clean == ".." or vim.startswith(clean, "../") or clean:find("/%.%./") then
      fail("Path must be relative to the repository: " .. path)
    end
    return (clean:gsub("^%./", ""))
  end, paths)
end

---@param s string
---@return string[]
local function fields(s)
  return vim.split(s, "\0", { plain = true })
end

--- Files that differ between checkpoint `sha` and `to` (default: the live tree).
---@param root string
---@param sha string
---@param opts? { paths?: string[], to?: string }
---@return Agentic.acp.Change[]
function M.changes(root, sha, opts)
  opts = opts or {}
  root = repo(root)
  local from = assert_checkpoint(root, sha)
  local to = opts.to or M.worktree_tree(root)
  local pathspec = { "--" }
  vim.list_extend(pathspec, opts.paths and M.check_paths(opts.paths) or {})

  local function diff(kind)
    local args = { "diff", kind, "-z", "--no-renames", from, to }
    vim.list_extend(args, pathspec)
    local res = git(root, args)
    if res.code ~= 0 then
      fail("git diff failed: " .. res.stderr)
    end
    return res.stdout
  end

  local counts = {}
  for _, entry in ipairs(fields(diff("--numstat"))) do
    local added, removed, path = entry:match("^([%d-]+)\t([%d-]+)\t(.+)$")
    if path then
      counts[path] = {
        added = tonumber(added) or 0,
        removed = tonumber(removed) or 0,
        binary = added == "-",
      }
    end
  end

  local status = { A = "added", D = "deleted" }
  local parts = fields(diff("--name-status"))
  local out = {}
  for i = 1, #parts - 1, 2 do
    local code, path = parts[i], parts[i + 1]
    if code ~= "" and path ~= "" then
      local count = counts[path] or { added = 0, removed = 0, binary = false }
      out[#out + 1] = {
        path = path,
        status = status[code] or "modified",
        added = count.added,
        removed = count.removed,
        binary = count.binary,
      }
    end
  end
  return out
end

--- A file's content at checkpoint `sha` (`content = nil` when it didn't exist
--- or is binary).
---@param root string
---@param sha string
---@param path string
---@return { content: string?, binary: boolean }
function M.file_at(root, sha, path)
  root = repo(root)
  local from = assert_checkpoint(root, sha)
  local clean = M.check_paths({ path })[1]
  local res = git(root, { "show", from .. ":" .. clean }, { text = false })
  if res.code ~= 0 then
    return { content = nil, binary = false }
  end
  local binary = res.stdout:sub(1, 8192):find("\0", 1, true) ~= nil
  return { content = not binary and res.stdout or nil, binary = binary }
end

--- Unified diff from checkpoint `from` to `to` (default: the live tree).
---@param root string
---@param from string
---@param to? string
---@return string
function M.diff(root, from, to)
  root = repo(root)
  from = assert_checkpoint(root, from)
  to = to or M.worktree_tree(root)
  local res = git(root, { "diff", "--no-color", "--no-ext-diff", from, to })
  if res.code ~= 0 then
    fail("git diff failed: " .. res.stderr)
  end
  return res.stdout
end

--- Removes `dir` and its empty parents, stopping at `root`.
---@param root string
---@param dir string
local function remove_empty_dirs(root, dir)
  local current = dir
  while vim.startswith(current, root .. "/") do
    local ok = async.await(function(done)
      vim.uv.fs_rmdir(current, function(err)
        vim.schedule(function()
          done(not err)
        end)
      end)
    end)
    if not ok then
      return -- not empty (or gone)
    end
    current = vim.fs.dirname(current)
  end
end

--- Makes the working tree (or just `paths`) match checkpoint `sha`. Files
--- that differ are rewritten, files created since are deleted. A `restore`
--- checkpoint of the tree as it was is recorded first, so the rollback can
--- itself be undone.
---@param root string
---@param sha string
---@param opts? { paths?: string[], session_id?: string }
---@return Agentic.acp.RestoreResult
function M.restore(root, sha, opts)
  opts = opts or {}
  root = repo(root)
  local from = assert_checkpoint(root, sha)
  local backup = M.snapshot(root, { session_id = opts.session_id, kind = "restore" })
  local changed = M.changes(root, from, { paths = opts.paths, to = backup .. "^{tree}" })

  local restored, deleted = {}, {}
  for _, c in ipairs(changed) do
    table.insert(c.status == "added" and deleted or restored, c.path)
  end

  if #restored > 0 then
    with_temp_index(root, function(env)
      git_text(root, { "read-tree", from }, { env = env })
      git_text(root, { "checkout-index", "-f", "-z", "--stdin" }, { env = env, stdin = table.concat(restored, "\0") })
    end)
  end

  for _, path in ipairs(deleted) do
    local abs = vim.fs.joinpath(root, path)
    async.await(function(done)
      vim.uv.fs_unlink(abs, function()
        vim.schedule(done)
      end)
    end)
    remove_empty_dirs(root, vim.fs.dirname(abs))
  end

  return { backup = backup, restored = restored, deleted = deleted }
end

--- Deletes reflog entries beyond the newest `keep`.
---@param root string
---@param keep? integer default: checkpoints.keep
function M.prune(root, keep)
  root = repo(root)
  keep = math.max(keep or M.options().keep, 1)
  local ref = M.options().ref
  local res = git(root, { "reflog", "show", "--format=%H", ref })
  if res.code ~= 0 then
    return
  end
  local count = #vim.split(vim.trim(res.stdout), "\n", { trimempty = true })
  -- Highest index first, so the remaining indexes don't shift.
  for index = count - 1, keep, -1 do
    git_text(root, { "reflog", "delete", ("%s@{%d}"):format(ref, index) })
  end
end

--- Forgets cached toplevels (tests, a change of workspace).
function M.reset()
  toplevels = {}
end

return M

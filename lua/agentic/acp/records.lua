--- What agentic knows about the sessions it started or opened, per workspace:
--- which agent each belongs to, its title, a title the user set when the agent
--- can't rename sessions, and when it was last used. It lets the sessions
--- picker show every agent's sessions without starting each agent, and keeps
--- titles for agents without `session/set_title`.
---
--- Kept in the workspace, in `.agentic/sessions.json`.
---@class Agentic.acp.records
local M = {}

---@class Agentic.acp.Record
---@field provider string
---@field id string
---@field title string? -- the agent's title (or the first prompt)
---@field custom_title string? -- set by the user; wins over `title`
---@field created integer -- epoch seconds
---@field updated integer -- epoch seconds
---@field prompted boolean -- had at least one turn

--- The workspace's `.agentic` directory, where agentic keeps its files.
---@param root string
---@return string
function M.dir(root)
  return vim.fs.joinpath(vim.fs.normalize(root):gsub("/$", ""), ".agentic")
end

--- Calls `cb(dir)` once the workspace's `.agentic` directory exists. A new
--- one gets a `.gitignore` of `*`, so its contents stay out of the repository.
---@param root string
---@param cb fun(dir: string)
function M.ensure_dir(root, cb)
  local dir = M.dir(root)
  vim.uv.fs_stat(dir, function(stat_err)
    vim.schedule(function()
      if not stat_err then
        return cb(dir)
      end
      require("agentic.acp.fs").write_file(vim.fs.joinpath(dir, ".gitignore"), "*\n", function()
        cb(dir)
      end)
    end)
  end)
end

--- Writes `name` in the workspace's `.agentic` directory atomically.
---@param root string
---@param name string
---@param data string
---@param cb fun(err: string?)
function M.write(root, name, data, cb)
  M.ensure_dir(root, function(dir)
    require("agentic.acp.fs").write_file_atomic(vim.fs.joinpath(dir, name), data, cb)
  end)
end

--- Appends `data` to `name` in the workspace's `.agentic` directory.
---@param root string
---@param name string
---@param data string
---@param cb fun(err: string?)?
function M.append(root, name, data, cb)
  cb = cb or function() end
  M.ensure_dir(root, function(dir)
    vim.uv.fs_open(vim.fs.joinpath(dir, name), "a", 420, function(open_err, fd)
      if not fd then
        return vim.schedule(function()
          cb(open_err)
        end)
      end
      vim.uv.fs_write(fd, data, -1, function(write_err)
        vim.uv.fs_close(fd)
        vim.schedule(function()
          cb(write_err)
        end)
      end)
    end)
  end)
end

---@type table<string, table<string, Agentic.acp.Record>> per file: key → record
local cache = {}

---@param root string
---@return string
function M.file(root)
  return vim.fs.joinpath(M.dir(root), "sessions.json")
end

---@param provider string
---@param id string
---@return string
local function key(provider, id)
  return provider .. "\t" .. id
end

---@param root string
---@return table<string, Agentic.acp.Record>
local function load(root)
  local file = M.file(root)
  if cache[file] then
    return cache[file]
  end
  local records = {}
  local ok, lines = pcall(vim.fn.readfile, file)
  if ok then
    local decoded_ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
    for _, r in ipairs(decoded_ok and type(data) == "table" and data.sessions or {}) do
      if type(r) == "table" and type(r.provider) == "string" and type(r.id) == "string" then
        for k, v in pairs(r) do
          if v == vim.NIL then
            r[k] = nil
          end
        end
        records[key(r.provider, r.id)] = r
      end
    end
  end
  cache[file] = records
  return records
end

--- Per file: a write is in flight / another is needed after it. Writes are
--- asynchronous, so they're done one at a time, always with the latest data.
---@type table<string, { writing: boolean, dirty: boolean, waiters: fun()[] }>
local writes = {}

---@param root string
local function save(root)
  local file = M.file(root)
  local w = writes[file] or { writing = false, dirty = false, waiters = {} }
  writes[file] = w
  if w.writing then
    w.dirty = true
    return
  end
  w.writing, w.dirty = true, false
  local list = {}
  for _, r in pairs(load(root)) do
    list[#list + 1] = r
  end
  table.sort(list, function(a, b)
    return (a.updated or 0) > (b.updated or 0)
  end)
  M.write(root, "sessions.json", vim.json.encode({ sessions = list }), function()
    w.writing = false
    if w.dirty then
      return save(root)
    end
    local waiters = w.waiters
    w.waiters = {}
    for _, cb in ipairs(waiters) do
      cb()
    end
  end)
end

--- Calls `cb` once the workspace's record is on disk.
---@param root string
---@param cb fun()
function M.flushed(root, cb)
  local w = writes[M.file(root)]
  if not w or not w.writing then
    return cb()
  end
  table.insert(w.waiters, cb)
end

--- Creates or updates a record. `fields` may set `title`, `custom_title`
--- (`false` clears it), `prompted`, `updated` (defaults to now).
---@param root string
---@param provider string
---@param id string
---@param fields table?
---@return Agentic.acp.Record
function M.touch(root, provider, id, fields)
  local records = load(root)
  local now = os.time()
  local r = records[key(provider, id)]
  if not r then
    r = { provider = provider, id = id, created = now, updated = now, prompted = false }
    records[key(provider, id)] = r
  end
  for k, v in pairs(fields or {}) do
    if v == false and k == "custom_title" then
      r.custom_title = nil
    else
      r[k] = v
    end
  end
  if not (fields and fields.updated) then
    r.updated = now
  end
  save(root)
  return r
end

---@param root string
---@param provider string
---@param id string
---@return Agentic.acp.Record?
function M.get(root, provider, id)
  return load(root)[key(provider, id)]
end

---@param root string
---@param provider string
---@param id string
function M.remove(root, provider, id)
  local records = load(root)
  if records[key(provider, id)] then
    records[key(provider, id)] = nil
    save(root)
  end
end

--- The workspace's records (one provider's when given), newest first.
---@param root string
---@param provider string?
---@return Agentic.acp.Record[]
function M.list(root, provider)
  local out = {}
  for _, r in pairs(load(root)) do
    if not provider or r.provider == provider then
      out[#out + 1] = r
    end
  end
  table.sort(out, function(a, b)
    return (a.updated or 0) > (b.updated or 0)
  end)
  return out
end

--- The title to show: the user's, else the agent's.
---@param r Agentic.acp.Record?
---@return string?
function M.title(r)
  return r and (r.custom_title or r.title) or nil
end

--- Forgets the in-memory copies (tests).
function M.reset()
  cache = {}
end

return M

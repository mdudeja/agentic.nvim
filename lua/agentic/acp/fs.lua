--- `fs/read_text_file` and `fs/write_text_file`, aware of open buffers: a read
--- sees what the buffer holds (including unsaved changes), a write goes into the
--- buffer and saves it, so the editor never shows a stale copy. Files that
--- aren't open are read and written asynchronously.
---
--- Reads and writes outside the workspace (symlinks resolved) ask first: allow
--- once, allow for the rest of the session (that directory), or deny. This only
--- covers access the agent routes through the editor; agents that read or
--- write with their own tools are governed by their own permission modes.
---@class Agentic.acp.fs
local M = {}

local uv = vim.uv

--- Absolute, normalised path (relative paths are taken from `root`).
---@param path string
---@param root string
---@return string
function M.resolve(path, root)
  if path:match("^file://") then
    path = require("agentic.compat").uri_to_fname(path)
  end
  if not path:match("^/") and not path:match("^%a:[/\\]") then
    path = vim.fs.joinpath(root, path)
  end
  return vim.fs.normalize(path)
end

--- The loaded buffer showing `path`, if any.
---@param path string
---@return integer?
function M.buffer_for(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and vim.fs.normalize(name) == path then
        return buf
      end
    end
  end
end

---@param path string
---@param cb fun(data: string?, err: string?)
function M.read_file(path, cb)
  cb = vim.schedule_wrap(cb)
  uv.fs_open(path, "r", 438, function(open_err, fd)
    if not fd then
      return cb(nil, open_err)
    end
    uv.fs_fstat(fd, function(stat_err, stat)
      if not stat then
        uv.fs_close(fd)
        return cb(nil, stat_err)
      end
      uv.fs_read(fd, stat.size, 0, function(read_err, data)
        uv.fs_close(fd)
        cb(data, read_err)
      end)
    end)
  end)
end

---@param dir string
---@param cb fun(err: string?)
local function mkdir_p(dir, cb)
  uv.fs_stat(dir, function(_, stat)
    if stat then
      return cb(nil)
    end
    mkdir_p(vim.fs.dirname(dir), function(err)
      if err then
        return cb(err)
      end
      uv.fs_mkdir(dir, 493, function(mk_err)
        -- Another writer may have made it meanwhile.
        if mk_err and not tostring(mk_err):match("EEXIST") then
          return cb(mk_err)
        end
        cb(nil)
      end)
    end)
  end)
end

---@param path string
---@param data string
---@param cb fun(err: string?)
function M.write_file(path, data, cb)
  cb = vim.schedule_wrap(cb)
  mkdir_p(vim.fs.dirname(path), function(dir_err)
    if dir_err then
      return cb(dir_err)
    end
    uv.fs_open(path, "w", 420, function(open_err, fd)
      if not fd then
        return cb(open_err)
      end
      uv.fs_write(fd, data, 0, function(write_err)
        uv.fs_close(fd)
        cb(write_err)
      end)
    end)
  end)
end

--- Writes `data` to a temporary file next to `path`, then renames it over
--- `path`, so a reader never sees a half-written file.
---@param path string
---@param data string
---@param cb fun(err: string?)
function M.write_file_atomic(path, data, cb)
  local tmp = string.format("%s.%d.tmp", path, vim.uv.hrtime())
  M.write_file(tmp, data, function(err)
    if err then
      return cb(err)
    end
    vim.uv.fs_rename(tmp, path, function(rename_err)
      vim.schedule(function()
        if rename_err then
          pcall(vim.uv.fs_unlink, tmp)
        end
        cb(rename_err)
      end)
    end)
  end)
end

--- Lines `line` (1-based) .. `line + limit - 1` of `text`.
---@param text string
---@param line integer?
---@param limit integer?
---@return string
function M.slice(text, line, limit)
  if line == nil and limit == nil then
    return text
  end
  local lines = vim.split(text, "\n", { plain = true })
  local first = math.max((line or 1), 1)
  local last = limit and (first + limit - 1) or #lines
  return table.concat(vim.list_slice(lines, first, math.min(last, #lines)), "\n")
end

--- Whether `path` is inside `root` (or is `root`).
---@param path string
---@param root string
---@return boolean
function M.inside(path, root)
  root = vim.fs.normalize(root):gsub("/$", "")
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

--- `path` with symlinks resolved, so a link inside the workspace that points
--- outside it counts as outside. A path that doesn't exist yet is resolved
--- through its nearest existing parent.
---@param path string
---@return string
function M.real(path)
  local tail = {}
  local current = path
  while true do
    local real = vim.uv.fs_realpath(current)
    if real then
      for i = #tail, 1, -1 do
        real = real .. "/" .. tail[i]
      end
      return vim.fs.normalize(real)
    end
    local parent = vim.fs.dirname(current)
    if not parent or parent == current then
      return path
    end
    tail[#tail + 1] = vim.fs.basename(current)
    current = parent
  end
end

---@alias Agentic.acp.fs.access "read"|"write"

--- Directories the user allowed for the rest of a session, per ACP session
--- and per access: `allowed[session_id][access]` is a list of directories.
---@type table<string, table<Agentic.acp.fs.access, string[]>>
local allowed = {}

--- Forgets what was allowed for a session (all sessions when nil).
---@param session_id string?
function M.forget(session_id)
  if session_id then
    allowed[session_id] = nil
  else
    allowed = {}
  end
end

--- Lets `cb(true)` through for paths inside the workspace or in a directory
--- allowed earlier in the session; otherwise asks: allow once, allow for this
--- session (the file's directory), or deny.
---@param access Agentic.acp.fs.access
---@param path string absolute
---@param root string
---@param session_id string?
---@param cb fun(ok: boolean)
function M.guard(access, path, root, session_id, cb)
  local real = M.real(path)
  if M.inside(real, M.real(root)) then
    return cb(true)
  end
  local key = session_id or ""
  local dirs = (allowed[key] or {})[access] or {}
  for _, dir in ipairs(dirs) do
    if M.inside(real, dir) then
      return cb(true)
    end
  end

  local dir = vim.fs.dirname(real)
  local options = {
    { id = "once", label = "Allow once" },
    { id = "session", label = "Allow for this session", description = "anything in " .. dir },
    { id = "deny", label = "Deny" },
  }
  local verb = access == "read" and "read" or "write"
  local shown = real ~= path and string.format("%s\n(links to %s)", path, real) or path
  local questions = require("agentic.acp.questions")
  questions.ask({
    questionId = string.format("fs_outside_workspace_%s", verb),
    sessionId = session_id,
    summary = string.format("permission to %s %s (outside the workspace)", verb, path),
    question = string.format("The agent wants to %s outside the workspace (%s):\n%s\n\nAllow it?", verb, root, shown),
    options = options,
  }, function(answer)
    local choice = questions.resolve(answer, options)
    if choice == "session" then
      allowed[key] = allowed[key] or {}
      allowed[key][access] = allowed[key][access] or {}
      table.insert(allowed[key][access], dir)
    end
    cb(choice == "once" or choice == "session")
  end)
end

---@param params table
---@param root string
---@param respond Agentic.acp.respond
function M.read(params, root, respond)
  local path = M.resolve(params.path, root)
  local line = tonumber(params.line ~= vim.NIL and params.line or nil)
  local limit = tonumber(params.limit ~= vim.NIL and params.limit or nil)

  M.guard("read", path, root, params.sessionId, function(ok)
    if not ok then
      return respond(nil, { message = "Reading outside the workspace was denied: " .. path })
    end
    local buf = M.buffer_for(path)
    if buf then
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      if vim.bo[buf].eol then
        text = text .. "\n"
      end
      return respond({ content = M.slice(text, line, limit) })
    end

    M.read_file(path, function(data, err)
      if not data then
        return respond(nil, { message = string.format("Failed to read %s: %s", params.path, tostring(err)) })
      end
      respond({ content = M.slice(data, line, limit) })
    end)
  end)
end

--- Puts `content` into `buf` and saves it.
---@param buf integer
---@param content string
---@return boolean ok
---@return string? err
local function write_buffer(buf, content)
  local eol = content:sub(-1) == "\n"
  local lines = vim.split(eol and content:sub(1, -2) or content, "\n", { plain = true })
  local ok, err = pcall(function()
    local current = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    if not vim.deep_equal(current, lines) then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    end
    vim.bo[buf].eol = eol
    if not eol then
      vim.bo[buf].fixeol = false
    end
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent keepalt write!")
    end)
  end)
  return ok, (not ok) and tostring(err) or nil
end

---@param params table
---@param root string
---@param respond Agentic.acp.respond
function M.write(params, root, respond)
  local path = M.resolve(params.path, root)
  local content = type(params.content) == "string" and params.content or ""

  local function go()
    local buf = M.buffer_for(path)
    if buf then
      local ok, err = write_buffer(buf, content)
      if not ok then
        return respond(nil, { message = string.format("Failed to write %s: %s", params.path, err) })
      end
      return respond({})
    end
    M.write_file(path, content, function(err)
      if err then
        return respond(nil, { message = string.format("Failed to write %s: %s", params.path, tostring(err)) })
      end
      respond({})
    end)
  end

  M.guard("write", path, root, params.sessionId, function(ok)
    if not ok then
      return respond(nil, { message = "Writing outside the workspace was denied: " .. path })
    end
    go()
  end)
end

return M

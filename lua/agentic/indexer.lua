--- Runs the `agentic-indexer` CLI (`indexer` in the config) for its JSON
--- reports. Only `changes` is used, by `agentic.ui.changes`.
---@class Agentic.indexer
local M = {}

local config = require("agentic.config")

---@class Agentic.indexer.symbol
---@field handle string -- `path#Class.method`
---@field kind string
---@field change "added"|"removed"|"signature"|"body"
---@field line integer -- in the file now; in the old version for "removed"

---@class Agentic.indexer.link
---@field path string
---@field symbols string[]

---@class Agentic.indexer.file
---@field order integer? -- step in the reading order
---@field path string -- relative to the workspace root
---@field oldPath string?
---@field status "added"|"modified"|"deleted"|"renamed"
---@field generated boolean?
---@field test boolean?
---@field testOf string? -- the changed file this test is listed under
---@field symbols Agentic.indexer.symbol[]
---@field uses Agentic.indexer.link[]
---@field usedBy Agentic.indexer.link[]

---@class Agentic.indexer.changes
---@field version integer
---@field since string
---@field revision string? -- the commit `since` resolved to
---@field message string? -- set instead of the lists when there is nothing to show
---@field files Agentic.indexer.file[] -- in reading order
---@field other Agentic.indexer.file[] -- not linked to another changed file
---@field removed Agentic.indexer.file[]
---@field testsToRun string[]

--- The JSON format this reads.
local VERSION = 1

---@return Agentic.config.indexer
function M.options()
  return config.options.indexer or {}
end

--- The CLI's command line, without arguments.
---@return string[]
function M.command()
  local cmd = M.options().cmd
  return cmd and cmd[1] and cmd or { "agentic-indexer" }
end

--- What changed since `rev`, with the files in reading order.
---@param rev string
---@param direction "dependencies-first"|"entry-first"
---@param root string the workspace, or the same folder in another git worktree
---@param cb fun(report: Agentic.indexer.changes?, err: string?)
function M.changes(rev, direction, root, cb)
  local opts = M.options()
  local cmd = vim.list_extend({}, M.command())
  if vim.fn.executable(cmd[1]) ~= 1 then
    local message = ":AgenticChanges needs the agentic-indexer CLI, an optional separate install: "
      .. "`%s` not found on PATH (set `indexer.cmd` if it is elsewhere)"
    return cb(nil, message:format(cmd[1]))
  end
  vim.list_extend(cmd, {
    "changes",
    "--since=" .. rev,
    "--direction=" .. direction,
    "--format=json",
    "--cwd=" .. root,
  })
  local ok, err = pcall(vim.system, cmd, { cwd = root, text = true, timeout = opts.timeout_ms }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local reason = vim.trim(res.stderr or "")
        if res.code == 124 then
          reason = "timed out (`indexer.timeout_ms`)"
        elseif reason == "" then
          reason = "exited with code " .. res.code
        end
        return cb(nil, "agentic-indexer: " .. reason)
      end
      local decoded, report = pcall(vim.json.decode, res.stdout, { luanil = { object = true, array = true } })
      if not decoded or type(report) ~= "table" then
        return cb(nil, "agentic-indexer: the output is not JSON")
      end
      if report.version ~= VERSION then
        return cb(nil, ("agentic-indexer: unsupported changes format (version %s)"):format(tostring(report.version)))
      end
      cb(report)
    end)
  end)
  if not ok then
    cb(nil, "agentic-indexer: " .. tostring(err))
  end
end

return M

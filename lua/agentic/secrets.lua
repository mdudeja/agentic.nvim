--- Secrets from commands, ported from agenticv2. A secret is never stored and
--- never put in Neovim's environment: a provider's `env` value may be
--- `{ cmd = { "pass", "show", "api/anthropic" } }`, which runs each time that
--- agent starts, and the output goes only into the agent process's
--- environment.
---
--- The health check also warns about credential-like variables in Neovim's
--- environment (every agent and its shell commands inherit them) and literal
--- keys in mcphub's servers.json.
---@class Agentic.secrets
local M = {}

---@class Agentic.secrets.spec
---@field cmd string[] -- prints the secret on stdout

---@alias Agentic.secrets.value string|Agentic.secrets.spec

--- How long a secret command may take.
M.timeout_ms = 10000

--- Patterns of literal keys (`scan_file`).
M.key_patterns = { "sk%-[%w%-_]+", "ghp_%w+", "github_pat_[%w_]+", "AIza[%w%-_]+", "xox[bp]%-[%w%-]+" }

---@param v any
---@return boolean
function M.is_spec(v)
  return type(v) == "table" and type(v.cmd) == "table" and #v.cmd > 0
end

--- Runs a secret command. `cb(value)` or `cb(nil, err)`; errors never contain
--- the output.
---@param spec Agentic.secrets.spec
---@param cb fun(value: string?, err: string?)
function M.run(spec, cb)
  local ok, err = pcall(vim.system, spec.cmd, { text = true, timeout = M.timeout_ms }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        return cb(nil, ("`%s` exited with %d: %s"):format(spec.cmd[1], res.code, vim.trim(res.stderr or "")))
      end
      local value = vim.trim(res.stdout or "")
      if value == "" then
        return cb(nil, ("`%s` printed nothing"):format(spec.cmd[1]))
      end
      cb(value)
    end)
  end)
  if not ok then
    cb(nil, ("`%s` could not run: %s"):format(spec.cmd[1], tostring(err)))
  end
end

--- Resolves an `env` table whose values may be secret commands. `cb(env)`,
--- or `cb(nil, err)` naming the variable that failed.
---@param env table<string, Agentic.secrets.value>?
---@param cb fun(env: table<string, string>?, err: string?)
function M.resolve(env, cb)
  if type(env) ~= "table" then
    return cb(env)
  end
  local out, waiting, failed = {}, 1, nil
  local function done()
    waiting = waiting - 1
    if waiting == 0 then
      if failed then
        return cb(nil, failed)
      end
      cb(out)
    end
  end
  for name, value in pairs(env) do
    if M.is_spec(value) then
      waiting = waiting + 1
      M.run(value --[[@as Agentic.secrets.spec]], function(secret, err)
        if err then
          failed = failed or ("Secret for %s: %s"):format(name, err)
        else
          out[name] = secret
        end
        done()
      end)
    else
      out[name] = tostring(value)
    end
  end
  done()
end

--- Variables in Neovim's environment that look like credentials.
---@return string[] names
function M.leaked_env()
  local names = {}
  for name in pairs(vim.fn.environ()) do
    if name:match("_API_KEY$") or name:match("_TOKEN$") or name:match("_SECRET$") then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

--- Line numbers in `path` that hold a literal-looking key (lines that fetch
--- one with mcphub's `${cmd: ...}` are fine).
---@param path string
---@return integer[]
function M.scan_file(path)
  if vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local hits = {}
  for i, line in ipairs(vim.fn.readfile(path)) do
    if not line:find("${cmd:", 1, true) then
      for _, pattern in ipairs(M.key_patterns) do
        if line:find(pattern) then
          hits[#hits + 1] = i
          break
        end
      end
    end
  end
  return hits
end

return M

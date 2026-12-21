--- Callback flows written as straight-line code, without ever blocking Neovim:
--- `run` starts a coroutine, `await` suspends it until a callback fires.
---@class Agentic.acp.async
local M = {}

--- Runs `fn` in a coroutine. An error is passed to `on_error` (or logged).
---@param fn fun()
---@param on_error fun(err: string)?
function M.run(fn, on_error)
  local co = coroutine.create(fn)
  local function step(...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then
      if on_error then
        on_error(tostring(err))
      else
        require("agentic.ui.log").error(tostring(err))
      end
    end
  end
  M._steps = M._steps or setmetatable({}, { __mode = "k" })
  M._steps[co] = step
  step()
end

--- Waits for `start(done)` to call `done(...)`; returns what it was called with.
--- Only inside `run`.
---@param start fun(done: fun(...))
---@return ...
function M.await(start)
  local co = coroutine.running()
  local step = co and M._steps and M._steps[co]
  assert(step, "async.await outside async.run")
  local done, sync = false, true
  -- What `done` was called with, when it ran before `start` returned (LuaJIT
  -- has no `table.pack`).
  local values, count = {}, 0
  start(function(...)
    if done then
      return
    end
    done = true
    if sync then
      values, count = { ... }, select("#", ...)
    else
      step(...)
    end
  end)
  sync = false
  if done then
    return unpack(values, 1, count)
  end
  return coroutine.yield()
end

return M

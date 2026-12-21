-- `async.await` returns what the callback got, whether it fires before
-- `start` returns or later.

describe("acp.async", function()
  local async = require("agentic.acp.async")

  it("returns values from a callback that fires immediately (nil included)", function()
    local got
    async.run(function()
      got = { n = 3, async.await(function(done)
        done(1, nil, 3)
      end) }
    end)
    assert.are.same({ n = 3, 1, nil, 3 }, got)
  end)

  it("returns values from a callback that fires later", function()
    local got
    async.run(function()
      got = async.await(function(done)
        vim.schedule(function()
          done("later")
        end)
      end)
    end)
    assert.is_true(vim.wait(1000, function()
      return got ~= nil
    end))
    assert.are.equal("later", got)
  end)

  it("passes errors to on_error", function()
    local err
    async.run(function()
      error("boom")
    end, function(e)
      err = e
    end)
    assert.is_truthy(err:find("boom"))
  end)
end)

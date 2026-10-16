-- The stdout line splitter must reassemble lines that Neovim delivers split
-- across `on_stdout` callbacks.

describe("rpc.transport.line_splitter", function()
  local transport = require("agentic.rpc.transport")

  local function collect()
    local lines = {}
    return lines, transport.line_splitter(function(line)
      lines[#lines + 1] = line
    end)
  end

  it("emits complete lines from one chunk", function()
    local lines, feed = collect()
    feed(0, { '{"a":1}', '{"b":2}', "" })
    assert.are.same({ '{"a":1}', '{"b":2}' }, lines)
  end)

  it("joins a line split across chunks", function()
    local lines, feed = collect()
    feed(0, { '{"a":1}', '{"long":"ab' })
    assert.are.same({ '{"a":1}' }, lines)
    feed(0, { "cd" })
    feed(0, { 'ef"}', '{"c":3}', "" })
    assert.are.same({ '{"a":1}', '{"long":"abcdef"}', '{"c":3}' }, lines)
  end)

  it("flushes an unterminated last line at EOF", function()
    local lines, feed = collect()
    feed(0, { '{"a":1}', '{"tail":true}' })
    feed(0, { "" })
    assert.are.same({ '{"a":1}', '{"tail":true}' }, lines)
  end)
end)

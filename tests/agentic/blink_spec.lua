-- The composer's completion menu opens by itself only for mentions/commands.

describe("cmp.blink.auto_show", function()
  local blink = require("agentic.cmp.blink")

  it("opens for an @ mention under the cursor", function()
    assert.is_true(blink.auto_show("see @", { 1, 5 }))
    assert.is_true(blink.auto_show("@lua/agen", { 2, 9 }))
  end)

  it("opens for a leading / command on the first line only", function()
    assert.is_true(blink.auto_show("/rev", { 1, 4 }))
    assert.is_false(blink.auto_show("/rev", { 2, 4 }))
    assert.is_false(blink.auto_show("a /rev", { 1, 6 }))
  end)

  it("stays closed for ordinary words and mid-word @", function()
    assert.is_false(blink.auto_show("hello wor", { 1, 9 }))
    assert.is_false(blink.auto_show("mail me@ex", { 1, 10 }))
    assert.is_false(blink.auto_show("@file done", { 1, 10 }))
  end)
end)

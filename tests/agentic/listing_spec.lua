-- Gemini lists sessions only through its CLI; its output is parsed here.

describe("acp.listing", function()
  local listing = require("agentic.acp.listing")

  it("parses `gemini --list-sessions` output", function()
    local out = table.concat({
      "",
      "Available sessions for this project (3):",
      "  1. Fix the (flaky) test (2 hours ago) [11111111-2222-3333-4444-555555555555]",
      "  2. Add docs (just now, current) [aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee]",
      "  3. Old one (3 days ago) [99999999-8888-7777-6666-555555555555]",
      "",
    }, "\n")
    local now = os.time()
    local sessions = listing.parse_gemini(out)
    assert.are.equal(3, #sessions)
    assert.are.equal("Fix the (flaky) test", sessions[1].title)
    assert.are.equal("11111111-2222-3333-4444-555555555555", sessions[1].sessionId)
    assert.is_true(math.abs(sessions[1].updatedAt - (now - 7200)) <= 2)
    assert.are.equal("Add docs", sessions[2].title)
    assert.is_true(math.abs(sessions[2].updatedAt - now) <= 2)
    assert.is_true(math.abs(sessions[3].updatedAt - (now - 3 * 86400)) <= 2)
  end)

  it("ignores everything else", function()
    assert.are.same({}, listing.parse_gemini("No previous sessions found for this project."))
  end)

  it("reads relative times", function()
    assert.are.equal(0, listing.ago_seconds("just now"))
    assert.are.equal(60, listing.ago_seconds("1 minute ago"))
    assert.are.equal(3600, listing.ago_seconds("an hour ago"))
    assert.are.equal(14 * 86400, listing.ago_seconds("2 weeks ago"))
    assert.is_nil(listing.ago_seconds("sometime"))
  end)
end)

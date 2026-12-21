-- Exercises state list replacement and config-option lookups.

describe("state and settings", function()
  local state
  local settings

  before_each(function()
    for _, mod in ipairs({ "agentic.state", "agentic.config", "agentic.util", "agentic.ui.settings" }) do
      package.loaded[mod] = nil
    end
    require("agentic.config").setup({})
    require("agentic.state").setup()
    state = require("agentic.state").get()
    settings = require("agentic.ui.settings")
  end)

  it("replaces list values instead of merging them by index", function()
    state.update("config_options", { { id = "a" }, { id = "b" } })
    state.update("config_options", { { id = "c" } })
    assert.are.equal(1, #state.config_options)
    assert.are.equal("c", state.config_options[1].id)
  end)

  it("still deep-merges map values", function()
    state.update("is_visible", { main = true })
    state.update("is_visible", { chat = true })
    assert.is_true(state.is_visible.main)
    assert.is_true(state.is_visible.chat)
  end)

  it("finds options by category or id and names the current value", function()
    local opts = {
      {
        id = "x",
        category = "model",
        currentValue = "m2",
        options = { { value = "m1", name = "One" }, { value = "m2", name = "Two" } },
      },
      { id = "mode", currentValue = "plan", options = {} },
    }
    assert.are.equal("x", settings.find("model", opts).id)
    assert.are.equal("mode", settings.find("mode", opts).id)
    assert.is_nil(settings.find("effort", opts))
    assert.are.equal("Two", settings.current_name(opts[1]))
    assert.are.equal("plan", settings.current_name(opts[2]))
  end)

  describe("agent-specific options", function()
    -- Trimmed from what Codex sends: more options than model/mode, shared
    -- categories, null descriptions.
    local codex = {
      {
        id = "mode",
        name = "Mode",
        category = "mode",
        type = "select",
        currentValue = "agent",
        options = {
          { value = "read-only", name = "Read-only", description = "Requires approval" },
          { value = "agent", name = "Auto review", description = "Only ask when unsafe" },
        },
      },
      {
        id = "collaboration_mode",
        name = "Collaboration mode",
        description = "How Codex collaborates",
        category = "collaboration_mode",
        type = "select",
        currentValue = "default",
        options = {
          { value = "default", name = "Default", description = vim.NIL },
          { value = "plan", name = "Plan", description = "Plan before making changes" },
        },
      },
      {
        id = "reasoning_effort",
        name = "Reasoning effort",
        category = "thought_level",
        type = "select",
        currentValue = "low",
        options = { { value = "low", name = "Low" }, { value = "high", name = "High" } },
      },
      {
        id = "fast-mode",
        name = "Fast mode",
        category = "model_config",
        type = "select",
        currentValue = "off",
        options = { { value = "off", name = "Off" }, { value = "on", name = "On" } },
      },
    }

    it("finds mode by its category, not a lookalike option", function()
      assert.are.equal("mode", settings.find("mode", codex).id)
      assert.are.equal("fast-mode", settings.find_id("fast-mode", codex).id)
      assert.are.equal("reasoning_effort", settings.find("thought_level", codex).id)
    end)

    it("flattens grouped choices and offers On/Off for booleans", function()
      local grouped = {
        currentValue = "b",
        options = {
          { group = "g1", name = "G1", options = { { value = "a", name = "A" } } },
          { group = "g2", name = "G2", options = { { value = "b", name = "B" } } },
        },
      }
      assert.are.same(
        { "a", "b" },
        vim.tbl_map(function(c)
          return c.value
        end, settings.choices(grouped))
      )
      assert.are.equal("B", settings.current_name(grouped))
      local bool = settings.choices({ type = "boolean", currentValue = true })
      assert.are.same({ true, false }, { bool[1].value, bool[2].value })
    end)

    it("aligns labels and drops null or empty descriptions", function()
      assert.is_nil(settings.description(vim.NIL))
      assert.is_nil(settings.description("  "))
      assert.are.equal("a b", settings.description("a\n  b"))
      local lines = settings.align({
        { cols = { "Mode", "Auto review" }, description = "Approval preset" },
        { cols = { "Reasoning effort", "Low" } },
      })
      assert.are.equal("Mode              Auto review  Approval preset", lines[1])
      assert.are.equal("Reasoning effort  Low", lines[2])
    end)

    it("picks any option from the settings list and sets it by id", function()
      state.update("session_id", "s1")
      state.update("config_options", vim.deepcopy(codex))
      local api = require("agentic.rpc.api")
      local util = require("agentic.util")
      local orig_set, orig_select, orig_notify = api.set_config_option, util.select, util.notify
      local prompts, labels, sent = {}, {}, nil
      ---@diagnostic disable-next-line: duplicate-set-field (stubbed for the test)
      util.select = function(items, opts, on_choice)
        prompts[#prompts + 1] = opts.prompt
        labels[#labels + 1] = vim.tbl_map(opts.format_item, items)
        -- First the option list (pick reasoning effort), then its values (pick High).
        on_choice(items[#prompts == 1 and 3 or 2])
      end
      api.set_config_option = function(id, value, session_id, cb)
        sent = { id, value, session_id }
        cb({ success = true })
      end
      ---@diagnostic disable-next-line: duplicate-set-field (stubbed for the test)
      util.notify = function() end

      settings.pick()

      api.set_config_option, util.select, util.notify = orig_set, orig_select, orig_notify
      assert.are.same({ "Agent settings", "Reasoning effort" }, prompts)
      assert.are.equal("Collaboration mode  Default      How Codex collaborates", labels[1][2])
      assert.are.same({ "● Low", "  High" }, labels[2])
      assert.are.same({ "reasoning_effort", "high", "s1" }, sent)
      assert.are.equal("high", settings.find_id("reasoning_effort").currentValue)
    end)
  end)
end)

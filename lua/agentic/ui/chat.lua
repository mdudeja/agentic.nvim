--- Composer (input) buffer.
---
--- A small editable scratch buffer where the user types a prompt. `<CR>` sends
--- the text with the staged contexts: as a prompt, or during a turn into it
--- (queued until it ends when the agent can't take it); `<C-c>` clears staged contexts; `q`
--- in normal mode closes the whole UI. Context picker keymaps are attached via
--- `agentic.keymaps.attach` (buffer-local to this buffer).
---@class Agentic.ui.chat: Agentic.ui.win
---@field settling boolean? -- a turn ended and its changes are still being worked out
local M = {}
M.__index = M
setmetatable(M, { __index = require("agentic.ui.win") })

local util = require("agentic.util")
local api = require("agentic.rpc.api")

local instance = nil

---@return Agentic.ui.chat
function M.get()
    if instance then
        return instance
    end
    instance = setmetatable({}, M)
    return instance
end

---@param opts Agentic.config.win?
---@return Agentic.ui.chat?
function M.new(opts)
    local self = M.get()
    self:update_opts("chat", opts)

    local state = util.getState()
    local bufnr

    if self.opts.fixbuf and state.chat_buffer and vim.api.nvim_buf_is_valid(state.chat_buffer) then
        bufnr = state.chat_buffer
    else
        bufnr = self:create_buf()
    end

    if not bufnr then
        util.notify("Failed to create composer buffer", vim.log.levels.ERROR)
        return nil
    end

    state.update("chat_buffer", bufnr)
    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].bufhidden = "hide"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].modifiable = true
    vim.bo[bufnr].filetype = self.opts.ft or "agentic_input"
    pcall(vim.api.nvim_buf_set_name, bufnr, "agentic://input")

    if not self:valid("chat") then
        local win_opts = self:compute_win_opts(self.opts)
        local winnr = self:create_win(bufnr, self.opts.enter, win_opts)
        state.update("chat_window", winnr)
        if winnr and vim.api.nvim_win_is_valid(winnr) then
            vim.wo[winnr].wrap = true
            vim.wo[winnr].number = false
            vim.wo[winnr].relativenumber = false
            vim.wo[winnr].cursorline = false
            vim.wo[winnr].statuscolumn = ""
            vim.wo[winnr].spell = false
            vim.wo[winnr].list = false
            vim.wo[winnr].winfixheight = true
            require("agentic.ui.statusline").refresh("chat")
        end
    end

    self:_bind_keys(bufnr)
    require("agentic.keymaps").attach(bufnr)
    self:_watch(bufnr)
    self:_refresh_chip()

    if vim.api.nvim_get_current_buf() ~= bufnr then
        vim.api.nvim_set_current_win(state.chat_window)
    end
    vim.cmd("startinsert!")

    return self
end

---@param keys string|string[]|false|nil
---@return string[]
local function key_list(keys)
    if not keys then
        return {}
    end
    return type(keys) == "table" and keys or { keys }
end

---@param bufnr integer
function M:_bind_keys(bufnr)
    local opts = { buffer = bufnr, silent = true, nowait = true }
    local keys = require("agentic.config").options.composer_keys or {}
    local settings = require("agentic.ui.settings")

    ---@param modes string|string[]
    ---@param lhs string|string[]|false|nil
    ---@param fn function
    ---@param desc string
    local function bind(modes, lhs, fn, desc)
        for _, key in ipairs(key_list(lhs)) do
            vim.keymap.set(modes, key, fn, vim.tbl_extend("force", opts, { desc = desc }))
        end
    end

    bind({ "n", "i" }, keys.submit, function()
        -- With the completion menu open, <CR> picks the item (e.g. an `@`
        -- mention) instead of sending the prompt.
        local ok, blink = pcall(require, "blink.cmp")
        if ok and blink.is_menu_visible() then
            blink.select_and_accept()
            return
        end
        M.get():submit()
    end, "Send prompt")

    bind({ "n", "i" }, keys.queue, function()
        M.get():submit({ queue = true })
    end, "Send once the running turn ends")

    bind({ "n", "i" }, keys.toggle_auto_context, function()
        local state = util.getState()
        state.update("auto_context_skip", not state.auto_context_skip)
        M.get():_refresh_chip()
    end, "Toggle current file/selection for this prompt")

    bind({ "n", "i" }, keys.cycle_mode, function()
        -- Let an open completion menu keep <S-Tab> for selecting the previous item.
        local ok, blink = pcall(require, "blink.cmp")
        if ok and blink.is_menu_visible() then
            blink.select_prev()
            return
        end
        settings.cycle_mode()
    end, "Cycle mode")

    bind({ "n", "i" }, keys.pick_model, settings.pick_model, "Pick model")
    bind({ "n", "i" }, keys.pick_mode, settings.pick_mode, "Pick mode")
    bind({ "n", "i" }, keys.pick_setting, function()
        settings.pick()
    end, "Pick agent setting")
    bind({ "n", "i" }, keys.sessions, function()
        require("agentic.ui.sessions").open()
    end, "Sessions")
    bind({ "n", "i" }, keys.pick_provider, function()
        require("agentic.ui.providers").open()
    end, "Pick provider")
    bind("n", keys.commands, function()
        require("agentic.ui.slash").pick()
    end, "Agent commands")

    local function clear_contexts()
        util.getState().clear_contexts()
        M.get():_refresh_chip()
        util.notify("Contexts cleared")
    end
    bind("n", keys.clear_contexts, clear_contexts, "Clear staged contexts")

    -- Bound after `clear_contexts`: they share `<C-c>` by default, and with no
    -- turn running the key keeps its usual meaning.
    for _, lhs in ipairs(key_list(keys.cancel_turn)) do
        local shares_clear = vim.tbl_contains(key_list(keys.clear_contexts), lhs)
        bind({ "n", "i" }, lhs, function()
            if util.getState().streaming then
                M.get():cancel_turn()
            elseif vim.fn.mode() == "i" then
                vim.cmd("stopinsert")
            elseif shares_clear then
                clear_contexts()
            end
        end, shares_clear and "Cancel running turn / clear staged contexts" or "Cancel running turn")
    end

    bind("n", keys.close, function()
        require("agentic.ui.main").get():hide()
    end, "Close Agentic")

    bind("n", keys.help, function()
        M.get():help()
    end, "Show composer keys")

    vim.keymap.set("n", "i", function()
        vim.cmd("startinsert!")
    end, vim.tbl_extend("force", opts, { desc = "Insert" }))
end

--- Shows the composer's buffer-local keys: which-key when available, else a
--- small float.
function M:help()
    local ok, wk = pcall(require, "which-key")
    if ok and wk.show then
        wk.show({ global = false })
        return
    end
    local lines = {}
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do
        if map.desc then
            lines[#lines + 1] = string.format(" %-8s %s ", vim.fn.keytrans(map.lhs), map.desc)
        end
    end
    table.sort(lines)
    lines[#lines + 1] = " insert: @ to mention files, buffers, selection, diagnostics… "
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local width = 0
    for _, l in ipairs(lines) do
        width = math.max(width, vim.fn.strdisplaywidth(l))
    end
    local win = vim.api.nvim_open_win(buf, true, {
        relative = "cursor",
        row = 1,
        col = 0,
        width = width,
        height = #lines,
        style = "minimal",
        border = "rounded",
        title = " Composer keys ",
    })
    for _, key in ipairs({ "q", "<Esc>", "?" }) do
        vim.keymap.set("n", key, function()
            pcall(vim.api.nvim_win_close, win, true)
        end, { buffer = buf, nowait = true })
    end
end

--- Re-renders decorations whenever the prompt text changes.
---@param bufnr integer
function M:_watch(bufnr)
    local group = vim.api.nvim_create_augroup("AgenticComposer" .. bufnr, { clear = true })
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter" }, {
        group = group,
        buffer = bufnr,
        callback = function()
            M.get():_refresh_chip()
        end,
    })
    -- Re-wrap the placeholder hint when the composer changes width.
    vim.api.nvim_create_autocmd("WinResized", {
        group = group,
        callback = function()
            local win = util.getState().chat_window
            if win and vim.tbl_contains(vim.v.event.windows or {}, win) then
                M.get():_refresh_chip()
            end
        end,
    })
    -- edgy restores an old scroll position when it resizes windows.
    vim.api.nvim_create_autocmd("WinScrolled", {
        group = group,
        callback = function()
            local win = util.getState().chat_window
            local size = M.get().opts and M.get().opts.size
            if win and size and size.max_height and vim.v.event[tostring(win)] then
                require("agentic.ui.fit").fill(win)
            end
        end,
    })
end

--- Reads the composer text as a single string.
---@return string
function M:_text()
    local state = util.getState()
    if not state.chat_buffer or not vim.api.nvim_buf_is_valid(state.chat_buffer) then
        return ""
    end
    local lines = vim.api.nvim_buf_get_lines(state.chat_buffer, 0, -1, false)
    return vim.trim(table.concat(lines, "\n"))
end

function M:_clear()
    local state = util.getState()
    if state.chat_buffer and vim.api.nvim_buf_is_valid(state.chat_buffer) then
        vim.api.nvim_buf_set_lines(state.chat_buffer, 0, -1, false, {})
    end
end

--- Deduplicates contexts by label, keeping the first.
---@param list table[]
---@return table[]
local function dedupe(list)
    local out, seen = {}, {}
    for _, ctx in ipairs(list) do
        local key = ctx.label or ctx.text
        if not seen[key] then
            seen[key] = true
            out[#out + 1] = ctx
        end
    end
    return out
end

--- Contexts the next prompt will carry: the implicit current file/selection
--- (unless skipped), those staged via pickers, and the ones resolved from `@`
--- mentions in the text.
---@param text string
---@return table[]
function M:_contexts(text)
    local state = util.getState()
    local list = {}
    if not state.auto_context_skip then
        list[#list + 1] = require("agentic.context").auto_context()
    end
    vim.list_extend(list, state.contexts or {})
    return dedupe(vim.list_extend(list, require("agentic.context.mentions").resolve(text)))
end

--- Display-only version of `_contexts` (no file reads), for the chips. The
--- auto context is included even when skipped, so it can be shown struck out.
---@param text string
---@return table[]
function M:_chip_contexts(text)
    local mentions = require("agentic.context.mentions")
    local list = { require("agentic.context").auto_context(true) }
    vim.list_extend(list, util.getState().contexts or {})
    for _, m in ipairs(mentions.parse(text)) do
        list[#list + 1] = mentions.describe(m)
    end
    return dedupe(list)
end

local HINT = {
    "Ask anything…",
    "@ context",
    "C-x current file",
    "S-Tab/M-m mode",
    "C-o model",
    "M-o agent settings",
    "? keys",
}

--- Wraps the hint segments into lines no wider than `width`, breaking only
--- between segments (virtual text does not wrap on its own).
---@param width integer
---@return string[]
function M.wrap_hint(width)
    local lines = {}
    local line = HINT[1]
    for i = 2, #HINT do
        local sep = i == 2 and "  " or " · "
        local candidate = line .. sep .. HINT[i]
        if vim.fn.strdisplaywidth(candidate) <= width then
            line = candidate
        else
            lines[#lines + 1] = line
            line = HINT[i]
        end
    end
    lines[#lines + 1] = line
    return lines
end

--- Usable text width of the composer window (excluding sign/number columns).
---@return integer
local function text_width()
    local win = util.getState().chat_window
    if not win or not vim.api.nvim_win_is_valid(win) then
        return math.huge
    end
    local info = vim.fn.getwininfo(win)[1]
    return vim.api.nvim_win_get_width(win) - (info and info.textoff or 0)
end

--- Redraws the composer decorations:
---   * a placeholder hint while the prompt is empty;
---   * highlights on recognised `@` mentions;
---   * one chip per attached context *below* the last line (virtual lines
---     above line 1 are not displayed unless the window is scrolled).
function M:_refresh_chip()
    local state = util.getState()
    local bufnr = state.chat_buffer
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end

    local ns = vim.api.nvim_create_namespace("agentic_chip")
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)

    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local text = table.concat(lines, "\n")

    -- Virtual lines below the last line: hint continuation, then the chips.
    -- One extmark carries them all so their order is fixed.
    local below = {}
    if vim.trim(text) == "" then
        local hint = M.wrap_hint(text_width())
        vim.api.nvim_buf_set_extmark(bufnr, ns, 0, 0, {
            virt_text = { { hint[1], "AgenticHint" } },
            virt_text_pos = "overlay",
        })
        for i = 2, #hint do
            below[#below + 1] = { { hint[i], "AgenticHint" } }
        end
    end

    local mentions = require("agentic.context.mentions")
    for i, line in ipairs(lines) do
        for _, m in ipairs(mentions.parse_line(line)) do
            pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, i - 1, m.col, {
                end_col = m.finish,
                hl_group = "AgenticMention",
            })
        end
    end

    for _, msg in ipairs(state.queued) do
        local line = "󰔛 queued: " .. msg.text:gsub("%s+", " ")
        local width = math.min(text_width(), 200)
        if vim.fn.strdisplaywidth(line) > width then
            line = vim.fn.strcharpart(line, 0, math.max(width - 1, 0)) .. "…"
        end
        below[#below + 1] = { { line, "AgenticHint" } }
    end

    local context = require("agentic.context")
    local contexts = self:_chip_contexts(text)
    local skipped = contexts[1] and contexts[1].auto and state.auto_context_skip
    state.update("context_count", #contexts - (skipped and 1 or 0))
    if #contexts > 0 then
        local chips = { { "  ", "AgenticChipSep" } }
        for i, ctx in ipairs(contexts) do
            local icon, icon_hl = context.icon(ctx)
            if i > 1 then
                chips[#chips + 1] = { "  ", "AgenticChipSep" }
            end
            if ctx.auto and skipped then
                chips[#chips + 1] = { icon .. " " .. context.label(ctx), "AgenticChipOff" }
            else
                chips[#chips + 1] = { icon .. " ", icon_hl or "AgenticChip" }
                chips[#chips + 1] = { context.label(ctx), ctx.auto and "AgenticChipAuto" or "AgenticChip" }
            end
            if ctx.auto then
                chips[#chips + 1] = { skipped and " (off)" or " (current)", "AgenticChipSep" }
            end
        end
        below[#below + 1] = {}
        below[#below + 1] = chips
    end
    if #below > 0 then
        vim.api.nvim_buf_set_extmark(bufnr, ns, #lines - 1, 0, { virt_lines = below })
    end

    -- Keep the statusline's context count in sync.
    pcall(require("agentic.ui.statusline").refresh, "chat")

    -- Last: the chips count towards the height.
    if self.opts then
        require("agentic.ui.fit").update(state.chat_window, self.opts)
    end
end

--- A composed message, taken out of the composer.
---@class Agentic.ui.chat.Message
---@field text string
---@field contexts table[] -- everything it carries
---@field staged table[] -- the contexts picked by hand (to put back in the composer)
---@field session_id string -- session it was written for

--- Takes the message out of the composer, leaving it empty.
---@param text string
---@return Agentic.ui.chat.Message
function M:_take(text)
    local state = util.getState()
    local msg = {
        text = text,
        contexts = self:_contexts(text),
        staged = vim.list_extend({}, state.contexts or {}),
        session_id = state.session_id,
    }
    self:_clear()
    state.clear_contexts()
    -- A selection is a one-off; the current file keeps attaching.
    state.update("current_selection", nil)
    state.update("auto_context_skip", false)
    self:_refresh_chip()
    return msg
end

--- Puts messages that weren't sent back in the composer, above what is typed
--- there now.
---@param messages Agentic.ui.chat.Message[]
function M:_restore(messages)
    local state = util.getState()
    local buf = state.chat_buffer
    if #messages == 0 or not buf or not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    local texts = {}
    for _, msg in ipairs(messages) do
        texts[#texts + 1] = msg.text
        for _, ctx in ipairs(msg.staged) do
            state.add_context(ctx)
        end
    end
    local typed = self:_text()
    if typed ~= "" then
        texts[#texts + 1] = typed
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(table.concat(texts, "\n\n"), "\n", { plain = true }))
    self:_refresh_chip()
    util.notify("Unsent messages are back in the prompt")
end

--- Empties the queue into the composer.
function M:_restore_queued()
    local state = util.getState()
    local queued = state.queued
    state.update("queued", {})
    self:_restore(queued)
end

---@param msg Agentic.ui.chat.Message
function M:_enqueue(msg)
    local state = util.getState()
    state.update("queued", vim.list_extend(vim.list_extend({}, state.queued), { msg }))
    self:_refresh_chip()
end

--- Sends the next queued message, unless a turn is running (its end calls
--- this again).
function M:_send_queued()
    local state = util.getState()
    local msg = state.queued[1]
    if not msg or state.streaming or self.settling then
        return
    end
    if msg.session_id ~= state.session_id then
        -- The user moved to another session: theirs to decide.
        return self:_restore_queued()
    end
    state.update("queued", vim.list_slice(state.queued, 2))
    self:_refresh_chip()
    self:_prompt(msg)
end

--- Whether `text` starts with one of the agent's slash commands (rather than,
--- say, a path).
---@param text string
---@return boolean
local function is_command(text)
    local name = text:match("^/(%S+)")
    return name ~= nil
        and vim.iter(util.getState().available_commands or {}):any(function(cmd)
            return cmd.name == name
        end)
end

--- Shows a sent message in the transcript.
---@param msg Agentic.ui.chat.Message
---@return integer? row its `## You` header
local function echo(msg)
    local main = util.getState().main_buffer
    if not main or not vim.api.nvim_buf_is_valid(main) then
        return nil
    end
    local row = require("agentic.ui.render").user_prompt(main, msg.text, msg.contexts)
    require("agentic.ui.main").get():scroll_to_bottom()
    return row
end

--- The contexts as sent: `auto` is a local display marker, not part of the
--- EditorContext schema.
---@param msg Agentic.ui.chat.Message
---@return table[]
local function payload(msg)
    return vim.tbl_map(function(ctx)
        local copy = vim.deepcopy(ctx)
        copy.auto = nil
        return copy
    end, msg.contexts)
end

--- Sends the composer's text: as a prompt or, during a turn, into that turn.
--- It is queued until the turn ends when `opts.queue` asks for that, when the
--- agent can't take messages mid-turn, and for slash commands (agents only run
--- those between turns).
---@param opts? { queue: boolean? }
function M:submit(opts)
    local state = util.getState()
    local text = self:_text()

    if text == "" then
        util.notify("Nothing to send", vim.log.levels.WARN)
        return
    end

    if not state.agent_id then
        util.notify("Agent not ready yet — starting…", vim.log.levels.WARN)
        return
    end

    if state.streaming then
        if not state.session_id or state.turn_session ~= state.session_id then
            util.notify("A turn is still running in another session", vim.log.levels.WARN)
            return
        end
        local queue = (opts and opts.queue) or is_command(text) or not api.can_steer()
        local msg = self:_take(text)
        if queue then
            self:_enqueue(msg)
        else
            self:_steer(msg)
        end
        return
    end

    if not state.session_id then
        util.notify("No active session — creating one…", vim.log.levels.WARN)
        api.new_session(nil, function(res, err)
            if err or not res then
                util.notify("Failed to create session", vim.log.levels.ERROR)
                return
            end
            M.get():submit()
        end)
        return
    end

    if self.settling and #state.queued > 0 then
        -- Between two turns: keep the order.
        self:_enqueue(self:_take(text))
        return
    end
    self:_prompt(self:_take(text))
end

--- Sends a message into the running turn.
---@param msg Agentic.ui.chat.Message
function M:_steer(msg)
    api.steer(msg.text, payload(msg), function(res, err)
        if err or not res then
            util.notify("Could not send the message: " .. tostring(err and err.message), vim.log.levels.ERROR)
            self:_restore({ msg })
        elseif res.outcome == "withdrawn" then
            self:_restore({ msg })
        elseif res.outcome == "promptRequired" then
            -- The turn ended first, or is at a point where it takes nothing in.
            self:_enqueue(msg)
            self:_send_queued()
        elseif util.getState().session_id == msg.session_id then
            local row = echo(msg)
            if row then
                require("agentic.ui.render").hint(util.getState().main_buffer, row, "  ↳ sent during the turn")
            end
        end
    end)
end

--- Starts a turn with a message.
---@param msg Agentic.ui.chat.Message
function M:_prompt(msg)
    local prompt_row = echo(msg)
    self.settling = false

    api.ask(msg.text, payload(msg), function(_, err)
        if err then
            util.notify("ask failed: " .. tostring(err.message), vim.log.levels.ERROR)
            local main = util.getState().main_buffer
            if main and vim.api.nvim_buf_is_valid(main) then
                require("agentic.ui.render").notice(main, "ask failed: " .. tostring(err.message), "error")
            end
            self:_restore_queued()
        end
        -- Ties the turn's checkpoint to its prompt and offers a review of
        -- what changed (when checkpoints are on). A queued message waits for
        -- that, so its turn's changes don't count towards this one's.
        self.settling = true
        require("agentic.checkpoints").after_turn(prompt_row, msg.text, function()
            self.settling = false
            self:_send_queued()
        end)
        -- Return focus to the composer for the next prompt, unless that is
        -- already waiting.
        local chat_window = util.getState().chat_window
        if #util.getState().queued == 0 and chat_window and vim.api.nvim_win_is_valid(chat_window) then
            vim.api.nvim_set_current_win(chat_window)
            vim.cmd("startinsert!")
        end
    end)
end

--- Stops the running turn; queued messages go back to the composer. The
--- pending `ask` completes once the agent stops.
function M:cancel_turn()
    local state = util.getState()
    if not state.streaming then
        util.notify("No turn is running", vim.log.levels.WARN)
        return
    end
    api.cancel_turn(state.session_id, function(result, err)
        if not util.ok(result, err) then
            return
        end
        local main = state.main_buffer
        if main and vim.api.nvim_buf_is_valid(main) then
            require("agentic.ui.render").notice(main, "turn cancelled", "warn")
        end
        -- Stopping the agent shouldn't set it off again.
        self:_restore_queued()
    end)
end

--- Appends staged-context feedback (called by the context provider).
---@param label string
function M:flash(label)
    util.notify("Added context: " .. label)
    self:_refresh_chip()
end

return M

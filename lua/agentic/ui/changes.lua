--- `:AgenticChanges`: what changed since a revision (default: the latest
--- turn's checkpoint), as `agentic-indexer changes` reports it. The files are
--- in reading order, each before the files that use it, with the declarations
--- that changed and the tests to run. In a repository with git worktrees it
--- is about the checkout the latest turn changed.
---
--- The list is a split that stays open while files are read from it:
---
---   <CR>    open the file or declaration under the cursor
---   d       diff the file against the revision, in a new tab
---   ]f [f   next / previous file
---   <Tab>   dependencies first / entry points first
---   <C-q>   send the list to the quickfix list
---   <C-l>   reload;  q  close
---@class Agentic.ui.changes
local M = {}

local config = require("agentic.config")
local indexer = require("agentic.indexer")
local util = require("agentic.util")

local ns = vim.api.nvim_create_namespace("agentic_changes")

--- Links named on a "used by" / "uses" line before "+N more".
local MAX_LINKS = 4

local STATUS = {
  added = { "A", "Added" },
  modified = { "M", "Changed" },
  deleted = { "D", "Removed" },
  renamed = { "R", "Changed" },
}
local CHANGE = {
  added = { "+", "Added" },
  removed = { "-", "Removed" },
  signature = { "~", "Changed" },
  body = { "~", "Changed" },
}

---@class Agentic.changes.row
---@field path string
---@field file Agentic.indexer.file? -- nil for a test that didn't change
---@field symbol Agentic.indexer.symbol?

---@class Agentic.changes.state
---@field rev string
---@field title string
---@field direction "dependencies-first"|"entry-first"
---@field root string -- the workspace the report is for
---@field report Agentic.indexer.changes
---@field buf integer
---@field win integer
---@field rows table<integer, Agentic.changes.row> -- by 1-based line
---@field file_rows integer[]

---@type Agentic.changes.state?
local current

--- Only the newest request may show its result.
local request = 0

---@param symbol Agentic.indexer.symbol
---@return string
local function symbol_name(symbol)
  return symbol.handle:match("#(.*)$") or symbol.handle
end

---@param links Agentic.indexer.link[]
---@return string
local function link_names(links)
  local names = {}
  for i = 1, math.min(#links, MAX_LINKS) do
    names[i] = links[i].path
  end
  if #links > MAX_LINKS then
    names[#names + 1] = ("+%d more"):format(#links - MAX_LINKS)
  end
  return table.concat(names, ", ")
end

--- The report as lines of `{ text, highlight? }` chunks, and what each line
--- stands for.
---@param report Agentic.indexer.changes
---@param title string
---@param direction string
---@return [string, string?][][] lines
---@return table<integer, Agentic.changes.row> rows
---@return integer[] file_rows
function M.layout(report, title, direction)
  local lines, rows, file_rows = {}, {}, {}

  ---@param chunks [string, string?][]
  ---@param row Agentic.changes.row?
  local function add(chunks, row)
    lines[#lines + 1] = chunks
    rows[#lines] = row
  end

  ---@param file Agentic.indexer.file
  local function add_file(file)
    local nested = file.testOf ~= nil
    local pad = nested and "      " or "    "
    local status = STATUS[file.status] or STATUS.modified
    local chunks = {
      { nested and "    " or ("%2s  "):format(file.order or ""), "Number" },
      { status[1] .. " ", status[2] },
      { file.path, "Directory" },
    }
    if file.oldPath then
      chunks[#chunks + 1] = { "  from " .. file.oldPath, "Comment" }
    end
    if file.test then
      chunks[#chunks + 1] = { "  test", "Comment" }
    end
    if file.generated then
      chunks[#chunks + 1] = { "  generated", "Comment" }
    end
    add(chunks, { path = file.path, file = file })
    file_rows[#file_rows + 1] = #lines

    for _, symbol in ipairs(file.symbols) do
      local change = CHANGE[symbol.change] or CHANGE.body
      add({
        { pad .. "  " },
        { change[1] .. " ", change[2] },
        { symbol_name(symbol) },
        { "  " .. symbol.kind .. (symbol.change == "signature" and ", signature changed" or ""), "Comment" },
      }, { path = file.path, file = file, symbol = symbol })
    end
    -- A nested test is under the file it uses already.
    if not nested then
      for _, link in ipairs({ { "used by ", file.usedBy }, { "uses ", file.uses } }) do
        if #link[2] > 0 then
          add({ { pad .. "  " .. link[1] .. link_names(link[2]), "Comment" } }, { path = file.path, file = file })
        end
      end
    end
  end

  ---@param heading string
  ---@param files Agentic.indexer.file[]
  local function section(heading, files)
    if #files > 0 then
      add({ { "" } })
      add({ { heading, "Title" } })
      vim.iter(files):each(add_file)
    end
  end

  local total = #report.files + #report.other + #report.removed
  add({
    { "Changes since " .. title, "Title" },
    { ("  %d file%s"):format(total, total == 1 and "" or "s"), "Comment" },
  })
  add({
    {
      "<CR> open · d diff · ]f [f files · <Tab> flip order · <C-q> quickfix · <C-l> reload · q close",
      "Comment",
    },
  })
  section(
    direction == "entry-first" and "Reading order (entry points first)" or "Reading order (dependencies first)",
    report.files
  )
  section(#report.files > 0 and "Not linked to another changed file" or "Files", report.other)
  section("Removed", report.removed)
  if #report.testsToRun > 0 then
    add({ { "" } })
    add({ { "Tests to run", "Title" } })
    for _, path in ipairs(report.testsToRun) do
      add({ { "    " }, { path, "Directory" } }, { path = path })
    end
  end
  return lines, rows, file_rows
end

---@param st Agentic.changes.state
local function render(st)
  local layout, rows, file_rows = M.layout(st.report, st.title, st.direction)
  st.rows, st.file_rows = rows, file_rows
  local lines, marks = {}, {}
  for i, chunks in ipairs(layout) do
    local text = ""
    for _, chunk in ipairs(chunks) do
      -- A path or name can't break the line it is on.
      local part = chunk[1]:gsub("\n", " ")
      if chunk[2] then
        marks[#marks + 1] = { i - 1, #text, #text + #part, chunk[2] }
      end
      text = text .. part
    end
    lines[i] = text
  end

  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, lines)
  vim.bo[st.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(st.buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
end

---@param st Agentic.changes.state
---@return Agentic.changes.row?
local function at_cursor(st)
  return st.rows[vim.api.nvim_win_get_cursor(st.win)[1]]
end

---@param win integer
---@param line integer?
local function go_to(win, line)
  if line then
    line = math.max(1, math.min(line, vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))))
    vim.api.nvim_win_set_cursor(win, { line, 0 })
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! zvzz")
    end)
  end
end

--- Diffs a file against the revision in a new tab. `line` is in the old
--- version.
---@param st Agentic.changes.state
---@param row Agentic.changes.row
---@param line integer?
local function diff(st, row, line)
  local file = row.file
  if not file or file.status == "deleted" then
    util.notify(file and "This file was deleted" or "This file didn't change", vim.log.levels.WARN)
    return
  end
  local abs = vim.fs.joinpath(st.root, file.path)
  ---@param base string[]
  local function show(base)
    local name = ("agentic://changes/%s/%s"):format(st.report.revision:sub(1, 8), file.oldPath or file.path)
    go_to(require("agentic.ui.review").split(abs, base, name), line)
  end
  if file.status == "added" then
    return show({})
  end
  local object = ("%s:./%s"):format(st.report.revision, file.oldPath or file.path)
  vim.system({ "git", "show", object }, { cwd = st.root }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        util.notify("git show: " .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
        return
      end
      if res.stdout:find("\0", 1, true) then
        util.notify("No text diff for a binary file", vim.log.levels.WARN)
        return
      end
      local base = vim.split(res.stdout, "\n", { plain = true })
      if base[#base] == "" then
        base[#base] = nil
      end
      show(base)
    end)
  end)
end

--- Opens a row's file in the editor window, at the declaration if it is one.
--- A removed declaration is shown in the diff, where it still exists.
---@param st Agentic.changes.state
---@param row Agentic.changes.row
local function open_row(st, row)
  if row.file and row.file.status == "deleted" then
    util.notify("This file was deleted", vim.log.levels.WARN)
    return
  end
  if row.symbol and row.symbol.change == "removed" then
    return diff(st, row, row.symbol.line)
  end
  local abs = vim.fs.joinpath(st.root, row.path)
  if vim.fn.filereadable(abs) == 0 then
    util.notify("No such file: " .. row.path .. " (<C-l> reloads the list)", vim.log.levels.WARN)
    return
  end
  local win = util.editor_window()
  vim.api.nvim_set_current_win(win)
  vim.cmd.edit(vim.fn.fnameescape(abs))
  go_to(win, row.symbol and row.symbol.line)
end

--- The changes as quickfix items, in reading order: an item per changed
--- declaration, or one for the file when it has none.
---@param report Agentic.indexer.changes
---@param root string
---@return vim.quickfix.entry[]
function M.quickfix_items(report, root)
  local items = {}
  for _, files in ipairs({ report.files, report.other }) do
    for _, file in ipairs(files) do
      local abs = vim.fs.joinpath(root, file.path)
      local before = #items
      for _, symbol in ipairs(file.symbols) do
        if symbol.change ~= "removed" then
          local text = ("%s %s (%s)"):format(symbol.change, symbol_name(symbol), symbol.kind)
          items[#items + 1] = { filename = abs, lnum = symbol.line, text = text }
        end
      end
      if #items == before then
        items[#items + 1] = { filename = abs, lnum = 1, text = file.status }
      end
    end
  end
  return items
end

---@param st Agentic.changes.state
---@param dir 1|-1
local function jump(st, dir)
  local row = vim.api.nvim_win_get_cursor(st.win)[1]
  local target
  for _, r in ipairs(st.file_rows) do
    if dir > 0 and r > row then
      target = r
      break
    elseif dir < 0 and r < row then
      target = r
    end
  end
  if target then
    vim.api.nvim_win_set_cursor(st.win, { target, 0 })
  end
end

---@param st Agentic.changes.state
local function set_keys(st)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = st.buf, nowait = true, desc = desc })
  end
  ---@param fn fun(st: Agentic.changes.state, row: Agentic.changes.row)
  local function on_row(fn)
    return function()
      local row = at_cursor(st)
      if row then
        fn(st, row)
      end
    end
  end

  map("<CR>", on_row(open_row), "Open file or declaration")
  map(
    "d",
    on_row(function(_, row)
      diff(st, row)
    end),
    "Diff against the revision"
  )
  map("]f", function()
    jump(st, 1)
  end, "Next file")
  map("[f", function()
    jump(st, -1)
  end, "Previous file")
  map("<Tab>", function()
    local other = st.direction == "entry-first" and "dependencies-first" or "entry-first"
    M.show(st.rev, st.title, other, st.root)
  end, "Flip the reading order")
  map("<C-q>", function()
    local items = M.quickfix_items(st.report, st.root)
    if #items == 0 then
      util.notify("Only removed files: nothing for the quickfix list", vim.log.levels.WARN)
      return
    end
    vim.fn.setqflist({}, " ", { title = "Changes since " .. st.title, items = items })
    vim.api.nvim_win_close(st.win, true)
    vim.cmd("botright copen")
  end, "Send to the quickfix list")
  map("<C-l>", function()
    M.show(st.rev, st.title, st.direction, st.root)
  end, "Reload")
  map("q", function()
    vim.api.nvim_win_close(st.win, true)
  end, "Close")
end

--- Keeps the composer's height and place when the list `win` closes. The list
--- squeezes it, and closing a full-width split leaves a `winfixheight` window
--- drawn over the one above it (Neovim 0.13.0); setting its height makes
--- Neovim place it again.
---@param win integer
---@param composer integer?
---@param height integer? the composer's, before the list opened
local function restore_composer(win, composer, height)
  if not composer or not height then
    return
  end
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    -- Scheduled: the window is still there during `WinClosed`.
    callback = vim.schedule_wrap(function()
      if vim.api.nvim_win_is_valid(composer) then
        require("agentic.compat").win_set_height(composer, height)
      end
    end),
  })
end

--- The composer's window and height, when it is a split in this tab.
---@return integer?
---@return integer?
local function composer_split()
  local win = util.getState().chat_window --[[@as integer?]]
  if
    win
    and vim.api.nvim_win_is_valid(win)
    and vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
    and vim.api.nvim_win_get_config(win).relative == ""
  then
    return win, vim.api.nvim_win_get_height(win)
  end
end

--- Opens the split, or reuses it when it is in this tab.
---@return integer buf
---@return integer win
---@return boolean created
local function window()
  local st = current
  if st and vim.api.nvim_buf_is_valid(st.buf) and vim.api.nvim_win_is_valid(st.win) then
    if vim.api.nvim_win_get_tabpage(st.win) == vim.api.nvim_get_current_tabpage() then
      vim.api.nvim_set_current_win(st.win)
      return st.buf, st.win, false
    end
    vim.api.nvim_win_close(st.win, true)
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "agentic_changes"
  local composer, height = composer_split()
  local win = vim.api.nvim_open_win(buf, true, {
    split = "below",
    win = -1,
    height = math.max(10, math.floor(vim.o.lines * 0.35)),
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  vim.wo[win].winfixheight = true
  vim.wo[win].winfixbuf = true
  restore_composer(win, composer, height)
  return buf, win, true
end

--- Fetches the changes since `rev` and shows them.
---@param rev string
---@param title string? how the revision is named in the list
---@param direction ("dependencies-first"|"entry-first")?
---@param root string? default: the workspace
function M.show(rev, title, direction, root)
  direction = direction or indexer.options().direction or "dependencies-first"
  request = request + 1
  local id = request
  root = root or config.root()
  indexer.changes(rev, direction, root, function(report, err)
    if id ~= request then
      return
    end
    if not report then
      util.notify(err or "agentic-indexer failed", vim.log.levels.ERROR)
      return
    end
    if report.message then
      util.notify(report.message)
      return
    end
    local buf, win, created = window()
    local st = created and { buf = buf, win = win } or assert(current) --[[@as Agentic.changes.state]]
    st.rev, st.title, st.direction, st.root, st.report = rev, title or rev, direction, root, report
    current = st
    render(st)
    if created then
      set_keys(st)
    end
    if st.file_rows[1] then
      vim.api.nvim_win_set_cursor(win, { st.file_rows[1], 0 })
    end
  end)
end

--- Shows the changes since `rev`; without one, since the latest turn's
--- checkpoint, or uncommitted changes when there is none.
---
--- In a repository with git worktrees, the checkout shown is the one the
--- latest turn changed. When there are several, or a `rev` is given and the
--- turn changed none, it asks.
---@param rev string?
function M.open(rev)
  local checkpoints = require("agentic.checkpoints")
  checkpoints.latest_changes(function(turn, changed)
    ---@param c Agentic.api.checkout?
    local function show(c, since, title)
      local place = c and checkpoints.place(c) or ""
      M.show(since, title .. place, nil, c and not c.current and c.workspace or nil)
    end
    if turn and not rev then
      local prompt = turn.prompt ~= "" and (' "%s"'):format(turn.prompt) or ""
      local title = ("the turn%s (%s)"):format(prompt, checkpoints.short(turn.sha))
      if #changed == 0 then
        return show(nil, turn.sha, title)
      end
      return checkpoints.choose(
        changed,
        "Changes in which checkout?",
        function(c) ---@param c Agentic.checkpoint.changed
          show(c, c.sha, title)
        end
      )
    end

    local since, title = rev or "HEAD", rev or "HEAD (uncommitted)"
    if #changed > 0 then
      checkpoints.choose(changed, "Changes in which checkout?", function(c)
        show(c, since, title)
      end)
      return
    end
    require("agentic.rpc.api").checkouts(function(result)
      local checkouts = result and result.checkouts or {}
      if #checkouts <= 1 then
        return show(nil, since, title)
      end
      checkpoints.choose(checkouts, "Changes in which checkout?", function(c)
        show(c, since, title)
      end)
    end)
  end)
end

--- Branches and tags for the command's completion.
---@param lead string
---@return string[]
function M.complete(lead)
  local cmd = { "git", "for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes", "refs/tags" }
  local ok, proc = pcall(vim.system, cmd, { cwd = config.root(), text = true })
  local res = ok and proc:wait(1000) or { code = 1 }
  local refs = { "HEAD" }
  if res.code == 0 then
    vim.list_extend(refs, vim.split(res.stdout, "\n", { trimempty = true }))
  end
  return vim.tbl_filter(function(ref)
    return vim.startswith(ref, lead)
  end, refs)
end

return M

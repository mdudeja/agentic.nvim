--- Editor contexts (selection, file, diagnostics, image, link, …) to ACP
--- content blocks for `session/prompt`.
---@class Agentic.acp.content
local M = {}

local fs = require("agentic.acp.fs")

local MIME = {
  png = "image/png",
  jpg = "image/jpeg",
  jpeg = "image/jpeg",
  gif = "image/gif",
  webp = "image/webp",
  svg = "image/svg+xml",
  pdf = "application/pdf",
  wav = "audio/wav",
  mp3 = "audio/mpeg",
  json = "application/json",
  md = "text/markdown",
  html = "text/html",
  css = "text/css",
  js = "text/javascript",
  ts = "text/x-typescript",
}

---@param path string
---@return string
function M.mime(path)
  local ext = (path:match("%.([%w]+)$") or ""):lower()
  return MIME[ext] or "text/plain"
end

---@param mime string
---@return boolean
function M.is_text(mime)
  return mime:match("^text/") ~= nil
    or mime == "application/json"
    or mime == "image/svg+xml"
    or mime:match("%+xml$") ~= nil
    or mime:match("javascript") ~= nil
end

---@param v any
---@return any
local function val(v)
  if v == vim.NIL then
    return nil
  end
  return v
end

---@param ctx table
---@return table?
local function annotations(ctx)
  local a = val(ctx.annotations)
  if type(a) ~= "table" then
    return nil
  end
  return { audience = val(a.audience), priority = val(a.priority) }
end

---@param block table
---@param ann table?
---@return table
local function annotate(block, ann)
  if ann then
    block.annotations = ann
  end
  return block
end

--- A file as an embedded resource: text inline, anything else base64.
---@param uri string
---@param mime string?
---@param ann table?
---@param cb fun(block: table?, err: string?)
function M.embedded(uri, mime, ann, cb)
  local path = uri:match("^file://") and require("agentic.compat").uri_to_fname(uri) or uri
  local file_uri = uri:match("^file://") and uri or require("agentic.compat").uri_from_fname(path)
  mime = mime or M.mime(path)
  fs.read_file(path, function(data, err)
    if not data then
      return cb(nil, err)
    end
    local resource = { uri = file_uri, mimeType = mime }
    if M.is_text(mime) then
      resource.text = data
    else
      resource.blob = vim.base64.encode(data)
    end
    cb(annotate({ type = "resource", resource = resource }, ann))
  end)
end

local LABELED = {
  text = true,
  selection = true,
  file = true,
  workspace = true,
  keymaps = true,
  diagnostics = true,
}

--- The blocks for one context.
---@param ctx table
---@param cb fun(blocks: table[])
function M.blocks(ctx, cb)
  local ann = annotations(ctx)
  local text = type(val(ctx.text)) == "string" and ctx.text or ""
  local meta = type(val(ctx.metadata)) == "table" and ctx.metadata or {}
  local kind = ctx.type

  if LABELED[kind] then
    local label = kind:sub(1, 1):upper() .. kind:sub(2)
    -- Say where the code is from, so the agent can open the file around it.
    local name = val(meta.name)
    if (kind == "selection" or kind == "file") and name then
      local first, last = val(meta.start), val(meta["end"])
      label = label .. ": " .. name .. (first and last and (":%d-%d"):format(first, last) or "")
    end
    return cb({ annotate({ type = "text", text = string.format("[%s]\n%s", label, text) }, ann) })
  end

  local function from_uri(uri, mime)
    M.embedded(uri, mime, ann, function(block)
      -- An unreadable file degrades to its text rather than failing the prompt.
      cb({ block or { type = "text", text = text ~= "" and text or uri } })
    end)
  end

  if kind == "image" or kind == "audio" then
    local data, uri, mime = val(meta.data), val(meta.uri), val(meta.mimetype)
    if data then
      local block = { type = kind, data = data, mimeType = mime or (kind == "image" and "image/png" or "audio/wav") }
      if kind == "image" and uri then
        block.uri = uri
      end
      return cb({ annotate(block, ann) })
    elseif uri then
      return from_uri(uri, mime)
    end
    return cb({ { type = "text", text = text } })
  end

  if kind == "link" then
    local uri = val(meta.uri)
    if not uri then
      return cb({ { type = "text", text = text } })
    end
    if uri:match("^file://") or uri:match("^/") then
      return from_uri(uri, val(meta.mimetype))
    end
    return cb({
      annotate({
        type = "resource_link",
        uri = uri,
        name = val(meta.name) or uri,
        title = val(meta.title),
        description = val(meta.description),
        mimeType = val(meta.mimetype),
        size = val(meta.size),
      }, ann),
    })
  end

  cb(text ~= "" and { { type = "text", text = text } } or {})
end

--- The prompt: every context's blocks (in order), then the text.
---@param text string
---@param contexts table[]
---@param cb fun(blocks: table[])
function M.prompt(text, contexts, cb)
  local parts, remaining = {}, #contexts
  local function finish()
    local blocks = {}
    for i = 1, #contexts do
      vim.list_extend(blocks, parts[i] or {})
    end
    blocks[#blocks + 1] = { type = "text", text = text }
    cb(blocks)
  end
  if remaining == 0 then
    return finish()
  end
  for i, ctx in ipairs(contexts) do
    M.blocks(ctx, function(blocks)
      parts[i] = blocks
      remaining = remaining - 1
      if remaining == 0 then
        finish()
      end
    end)
  end
end

return M

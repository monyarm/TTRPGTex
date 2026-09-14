-- pdf.lua
-- Minimal, dependency-light PDF reader/writer for the ttrpg-core form-filling
-- pipeline.
--
-- Scope (deliberately narrow):
--   * Parse classic xref tables, xref streams, and hybrid files.
--   * Parse object streams (/ObjStm).
--   * FlateDecode (+ PNG/TIFF predictor) streams via LuaTeX's zlib.
--   * Walk AcroForm field trees, resolving fully-qualified field names.
--   * Append incremental updates (no full re-serialisation of the source).
--
-- The object model is a small tagged-table representation:
--   number / boolean        -> raw Lua values
--   null                    -> { __pdf = "null" }
--   name                    -> { __pdf = "name",  v = "Foo" }
--   string                  -> { __pdf = "string", v = "<bytes>" }
--   array                   -> { __pdf = "array", v = { ... } }
--   dict                    -> { __pdf = "dict",  v = { ["Foo"] = obj } }
--   indirect reference      -> { __pdf = "ref", num = N, gen = G }
--
-- Designed to be loaded by both LuaTeX (dofile) and plain Lua 5.3+.

local zlib = require("zlib")

local M = {}

-- ── Constructors / predicates ────────────────────────────────────────────────

M.null = { __pdf = "null" }

function M.name(v)   return { __pdf = "name",   v = v } end
function M.str(v)    return { __pdf = "string", v = v or "" } end
function M.arr(v)    return { __pdf = "array",  v = v or {} } end
function M.dict(v)   return { __pdf = "dict",   v = v or {} } end
function M.ref(n, g) return { __pdf = "ref", num = n, gen = g or 0 } end

function M.is_null(o)   return type(o) == "table" and o.__pdf == "null" end
function M.is_name(o)   return type(o) == "table" and o.__pdf == "name" end
function M.is_string(o) return type(o) == "table" and o.__pdf == "string" end
function M.is_array(o)  return type(o) == "table" and o.__pdf == "array" end
function M.is_dict(o)   return type(o) == "table" and o.__pdf == "dict" end
function M.is_ref(o)    return type(o) == "table" and o.__pdf == "ref" end
function M.is_native(o) return type(o) == "number" or type(o) == "boolean" or M.is_null(o) end

-- Dict/array accessors with reference transparency handled by the caller.

function M.dget(dict, key)
  if not M.is_dict(dict) then return nil end
  return dict.v[key]
end

-- Dict lookup that resolves indirect references to a side table `seen`.
function M.dres(doc, dict, key)
  return M.resolve(doc, M.dget(dict, key))
end

function M.alength(arr)
  if not M.is_array(arr) then return 0 end
  return #arr.v
end

-- ── Text helpers ──────────────────────────────────────────────────────────────

local function is_ws(c)
  return c == " " or c == "\0" or c == "\t" or c == "\r" or c == "\n" or c == "\f"
end

local function is_delim(c)
  return c == "(" or c == ")" or c == "<" or c == ">" or c == "[" or c == "]"
      or c == "{" or c == "}" or c == "/" or c == "%"
end

local function is_regular(c)
  return c ~= "" and not is_ws(c) and not is_delim(c)
end

local function trim(s)
  return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

M.trim = trim

-- ── Parser ────────────────────────────────────────────────────────────────────

local Parser = {}
Parser.__index = Parser

local function new_parser(s, pos)
  return setmetatable({ s = s, n = #s, pos = pos or 1 }, Parser)
end

function Parser:peek()
  return self.s:sub(self.pos, self.pos)
end

function Parser:skip_ws()
  local s, n = self.s, self.n
  local i = self.pos
  while i <= n do
    local c = s:sub(i, i)
    if is_ws(c) then
      i = i + 1
    elseif c == "%" then
      -- comment to end of line
      local nl = s:find("[\r\n]", i)
      i = nl and nl + 1 or (n + 1)
    else
      break
    end
  end
  self.pos = i
end

function Parser:read_name()
  -- self.pos points at '/'
  local s, n = self.s, self.n
  local i = self.pos + 1
  local out = {}
  while i <= n do
    local c = s:sub(i, i)
    if is_regular(c) then
      if c == "#" then
        local hex = s:sub(i + 1, i + 2)
        if hex:match("^[0-9A-Fa-f][0-9A-Fa-f]$") then
          out[#out + 1] = string.char(tonumber(hex, 16))
          i = i + 3
        else
          out[#out + 1] = "#"
          i = i + 1
        end
      else
        out[#out + 1] = c
        i = i + 1
      end
    else
      break
    end
  end
  self.pos = i
  return M.name(table.concat(out))
end

function Parser:read_literal_string()
  -- self.pos points at '('
  local s, n = self.s, self.n
  local i = self.pos + 1
  local depth = 1
  local out = {}
  while i <= n do
    local c = s:sub(i, i)
    if c == "\\" then
      local e = s:sub(i + 1, i + 1)
      if e == "n" then out[#out + 1] = "\n"; i = i + 2
      elseif e == "r" then out[#out + 1] = "\r"; i = i + 2
      elseif e == "t" then out[#out + 1] = "\t"; i = i + 2
      elseif e == "b" then out[#out + 1] = "\b"; i = i + 2
      elseif e == "f" then out[#out + 1] = "\f"; i = i + 2
      elseif e == "(" or e == ")" or e == "\\" then out[#out + 1] = e; i = i + 2
      elseif e == "\r" then i = i + 2; if s:sub(i, i) == "\n" then i = i + 1 end
      elseif e == "\n" then i = i + 2
      elseif e:match("[0-7]") then
        local oct = s:sub(i + 1, i + 3):match("^[0-7]+")
        out[#out + 1] = string.char(tonumber(oct, 8) % 256)
        i = i + 1 + #oct
      else
        out[#out + 1] = e
        i = i + 2
      end
    elseif c == "(" then
      depth = depth + 1
      out[#out + 1] = c
      i = i + 1
    elseif c == ")" then
      depth = depth - 1
      if depth == 0 then
        i = i + 1
        break
      end
      out[#out + 1] = c
      i = i + 1
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  self.pos = i
  return M.str(table.concat(out))
end

function Parser:read_hex_string()
  -- self.pos points at '<' (not '<<')
  local s, n = self.s, self.n
  local i = self.pos + 1
  local hex = {}
  while i <= n and s:sub(i, i) ~= ">" do
    local c = s:sub(i, i)
    if c:match("[0-9A-Fa-f]") then hex[#hex + 1] = c end
    i = i + 1
  end
  i = i + 1 -- skip '>'
  if #hex % 2 == 1 then hex[#hex + 1] = "0" end
  local out = {}
  for j = 1, #hex, 2 do
    out[#out + 1] = string.char(tonumber(hex[j] .. hex[j + 1], 16))
  end
  self.pos = i
  return M.str(table.concat(out))
end

function Parser:read_array()
  local i = self.pos + 1 -- skip '['
  local out = {}
  while true do
    local p = new_parser(self.s, i)
    p:skip_ws()
    if p:peek() == "]" then
      i = p.pos + 1
      break
    end
    if p.pos > p.n then break end
    local obj = p:parse_value()
    if obj == nil then break end
    out[#out + 1] = obj
    i = p.pos
  end
  self.pos = i
  return M.arr(out)
end

function Parser:read_dict()
  local i = self.pos + 2 -- skip '<<'
  local out = {}
  while true do
    local p = new_parser(self.s, i)
    p:skip_ws()
    if p.s:sub(p.pos, p.pos + 1) == ">>" then
      i = p.pos + 2
      break
    end
    if p.pos > p.n then break end
    local key = p:parse_value()
    if not M.is_name(key) then break end
    p:skip_ws()
    local val = p:parse_value()
    if val == nil then break end
    out[key.v] = val
    i = p.pos
  end
  self.pos = i
  return M.dict(out)
end

function Parser:read_token()
  self:skip_ws()
  local s, n = self.s, self.n
  local i = self.pos
  local start = i
  while i <= n and is_regular(s:sub(i, i)) do i = i + 1 end
  self.pos = i
  return s:sub(start, i - 1)
end

function Parser:parse_value()
  self:skip_ws()
  local c = self:peek()
  if c == "" then return nil end
  if c == "/" then return self:read_name() end
  if c == "(" then return self:read_literal_string() end
  if c == "[" then return self:read_array() end
  if c == "<" then
    if self.s:sub(self.pos, self.pos + 1) == "<<" then return self:read_dict() end
    return self:read_hex_string()
  end
  if c == "]" or c == ">" or c == ")" then return nil end

  local tok = self:read_token()
  if tok == "true" then return true end
  if tok == "false" then return false end
  if tok == "null" then return M.null end
  local num = tonumber(tok)
  if num ~= nil then
    -- Possible indirect reference: "num gen R"
    local save = self.pos
    self:skip_ws()
    local save2 = self.pos
    local gen_tok = self:read_token()
    local gen = tonumber(gen_tok)
    if gen ~= nil and gen == math.floor(gen) then
      self:skip_ws()
      local r_tok = self:read_token()
      if r_tok == "R" then
        return M.ref(num, gen)
      end
    end
    self.pos = save
    if num == math.floor(num) and tostring(num):match("^-?%d+$") then
      return num
    end
    return num
  end
  -- Unknown bareword: treat as null-ish name-like string.
  return M.name(tok)
end

-- ── Stream / predictor decoding ───────────────────────────────────────────────

local function paeth(a, b, c)
  local p = a + b - c
  local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)
  if pa <= pb and pa <= pc then return a end
  if pb <= pc then return b end
  return c
end

local function apply_png_predictor(data, columns)
  local out = {}
  local rowlen = columns
  local i = 1
  local prev = {}
  for j = 1, rowlen do prev[j] = 0 end
  while i <= #data do
    local ft = data:byte(i)
    i = i + 1
    local row = {}
    for j = 1, rowlen do
      local raw = data:byte(i + j - 1) or 0
      local left = row[j - 1] or 0
      local up = prev[j] or 0
      local ul = prev[j - 1] or 0
      local val
      if ft == 0 then val = raw
      elseif ft == 1 then val = (raw + left) % 256
      elseif ft == 2 then val = (raw + up) % 256
      elseif ft == 3 then val = (raw + math.floor((left + up) / 2)) % 256
      elseif ft == 4 then val = (raw + paeth(left, up, ul)) % 256
      else val = raw end
      row[j] = val
    end
    i = i + rowlen
    for j = 1, rowlen do out[#out + 1] = string.char(row[j]) end
    prev = row
  end
  return table.concat(out)
end

local function apply_tiff_predictor(data, columns, colors, bpc)
  -- Horizontal differencing, samples of size bpc bits.
  if bpc ~= 8 then return data end
  local out = {}
  local rowlen = columns
  local i = 1
  while i <= #data do
    local row = {}
    for j = 1, rowlen do
      local raw = data:byte(i + j - 1) or 0
      local left = (j > colors) and row[j - colors] or 0
      row[j] = (raw + left) % 256
    end
    i = i + rowlen
    for j = 1, rowlen do out[#out + 1] = string.char(row[j]) end
  end
  return table.concat(out)
end

local function decode_stream(doc, dict, raw)
  local filter = M.resolve(doc, M.dget(dict, "Filter"))
  local parms = M.resolve(doc, M.dget(dict, "DecodeParms"))
  if parms == nil then parms = M.null end

  local filters = {}
  if M.is_name(filter) then filters = { filter.v }
  elseif M.is_array(filter) then
    for _, f in ipairs(filter.v) do
      if M.is_name(f) then filters[#filters + 1] = f.v end
    end
  end

  local data = raw
  local parm_list = {}
  if M.is_array(parms) then parm_list = parms.v
  elseif M.is_dict(parms) then parm_list = { parms } end

  for idx, f in ipairs(filters) do
    if f == "FlateDecode" or f == "Fl" then
      local ok, inflated = pcall(zlib.decompress, data)
      if not ok then
        -- Try raw inflate variants; zlib.decompress handles zlib-wrapped data.
        error("pdf: FlateDecode failed: " .. tostring(inflated))
      end
      data = inflated
      local dp = parm_list[idx] or parm_list[1]
      if M.is_dict(dp) then
        local pred = M.resolve(doc, M.dget(dp, "Predictor"))
        pred = type(pred) == "number" and pred or 1
        if pred and pred >= 10 then
          local columns = M.resolve(doc, M.dget(dp, "Columns"))
          local colors = M.resolve(doc, M.dget(dp, "Colors"))
          local bpc = M.resolve(doc, M.dget(dp, "BitsPerComponent"))
          columns = type(columns) == "number" and columns or 1
          colors = type(colors) == "number" and colors or 1
          bpc = type(bpc) == "number" and bpc or 8
          data = apply_png_predictor(data, columns)
        elseif pred == 2 then
          local columns = M.resolve(doc, M.dget(dp, "Columns"))
          local colors = M.resolve(doc, M.dget(dp, "Colors"))
          local bpc = M.resolve(doc, M.dget(dp, "BitsPerComponent"))
          columns = type(columns) == "number" and columns or 1
          colors = type(colors) == "number" and colors or 1
          bpc = type(bpc) == "number" and bpc or 8
          data = apply_tiff_predictor(data, columns, colors, bpc)
        end
      end
    elseif f == "ASCIIHexDecode" then
      local hex = data:gsub("%s", ""):gsub(">.*$", "")
      local out = {}
      if #hex % 2 == 1 then hex = hex .. "0" end
      for j = 1, #hex, 2 do out[#out + 1] = string.char(tonumber(hex:sub(j, j + 1), 16)) end
      data = table.concat(out)
    else
      -- Unsupported filter: return as-is.
    end
  end
  return data
end

-- Exposed for tools/tests.
function M.decode_stream(doc, dict, raw)
  return decode_stream(doc, dict, raw)
end

-- ── Document ──────────────────────────────────────────────────────────────────

local Doc = {}
Doc.__index = Doc

-- Standalone reference resolver usable as M.resolve(doc, obj).
function M.resolve(doc, obj)
  return doc:resolve(obj)
end

function M.load(path)
  local f, err = io.open(path, "rb")
  if not f then error("pdf: cannot open '" .. path .. "': " .. tostring(err)) end
  local buf = f:read("*a")
  f:close()
  return M.load_string(buf, path)
end

function M.load_string(buf, path)
  local doc = setmetatable({
    path = path,
    buf = buf,
    xref = {},        -- objnum -> {type=1,off,gen} | {type=2,stream,idx}
    seenxref = {},    -- objnum set during xref merge
    cache = {},       -- objnum -> parsed object
    objstms = {},     -- objstm objnum -> {first=, count=, offsets={}}
    trailer = nil,
    version = buf:sub(1, 8),
  }, Doc)

  -- Locate the LAST startxref (incremental updates leave earlier ones behind).
  local last_sx = nil
  do
    local init = 1
    while true do
      local s = buf:find("startxref", init, true)
      if not s then break end
      last_sx = s
      init = s + 1
    end
  end
  local start_off
  if last_sx then
    local numstr = buf:match("%d+", buf:find("%d", last_sx + #"startxref"))
    start_off = tonumber(numstr)
  end
  if not start_off then
    error("pdf: could not find startxref in '" .. tostring(path) .. "'")
  end

  local trailer_acc = M.dict({})
  doc:read_xref_chain(start_off, trailer_acc, {})

  -- Fill trailer defaults from the accumulation.
  doc.trailer = trailer_acc
  doc.last_startxref = start_off
  return doc
end

function Doc:read_xref_chain(offset, trailer_acc, visited)
  local guard = 0
  while offset and offset > 0 and not visited[offset] do
    visited[offset] = true
    guard = guard + 1
    if guard > 200 then break end

    local sec = self:parse_xref_section(offset)
    if not sec then break end

    -- Merge trailer keys (newest wins).
    for k, v in pairs(sec.dict.v) do
      if trailer_acc.v[k] == nil then trailer_acc.v[k] = v end
    end

    -- Hybrid reference: an /XRefStm inside a classic trailer section.
    local xstm = sec.dict.v["XRefStm"]
    if type(xstm) == "number" then
      self:read_xref_chain(xstm, trailer_acc, visited)
    end

    local prev = sec.dict.v["Prev"]
    if M.is_ref(prev) then prev = self:resolve(prev) end
    offset = type(prev) == "number" and prev or nil
  end
end

-- Parses a classic xref table or an xref stream at `offset`.
-- Returns { dict = <trailer or stream dict> } or nil.
function Doc:parse_xref_section(offset)
  -- Skip to object or 'xref' keyword.
  local buf = self.buf
  local p = new_parser(buf, offset + 1)
  p:skip_ws()
  if buf:sub(p.pos, p.pos + 3) == "xref" then
    local i = p.pos + 4
    local trailer = nil
    while true do
      local p2 = new_parser(buf, i)
      p2:skip_ws()
      local c = p2:peek()
      if c == "" then break end
      if buf:sub(p2.pos, p2.pos + 6) == "trailer" then
        local p3 = new_parser(buf, p2.pos + 7)
        trailer = p3:parse_value()
        i = p3.pos
        break
      end
      local start = tonumber(p2:read_token())
      local count = tonumber(p2:read_token())
      if not start or not count then break end
      local j = p2.pos
      for k = 0, count - 1 do
        local line = new_parser(buf, j)
        line:skip_ws()
        local off = tonumber(line:read_token())
        local gen = tonumber(line:read_token())
        local typ = line:read_token()
        j = line.pos
        if off and typ == "n" and off > 0 then
          local num = start + k
          if not self.seenxref[num] then
            self.seenxref[num] = true
            self.xref[num] = { type = 1, off = off, gen = gen or 0 }
          end
        end
      end
      i = j
    end
    if trailer and M.is_dict(trailer) then
      return { dict = trailer }
    end
    return nil
  end

  -- Otherwise: indirect object that should be an /XRef stream.
  local obj = self:parse_indirect_at(p.pos - 1)
  if not obj or not M.is_dict(obj.obj) then return nil end
  local dict = obj.obj
  local raw = self:raw_stream_bytes(p.pos - 1, dict, obj.stream_start)
  if not raw then return nil end
  local data = decode_stream(self, dict, raw)

  local W = M.resolve(self, M.dget(dict, "W"))
  local sizes = {}
  if M.is_array(W) then
    for _, w in ipairs(W.v) do sizes[#sizes + 1] = tonumber(w) or 0 end
  end
  local Index = M.resolve(self, M.dget(dict, "Index"))
  local index = {}
  if M.is_array(Index) then
    local a = Index.v
    for j = 1, #a, 2 do
      index[#index + 1] = tonumber(a[j]) or 0
      index[#index + 1] = tonumber(a[j + 1]) or 0
    end
  else
    local size = M.resolve(self, M.dget(dict, "Size"))
    index = { 0, tonumber(size) or 0 }
  end

  local pos = 1
  for j = 1, #index, 2 do
    local start, count = index[j], index[j + 1]
    for k = 0, count - 1 do
      local fields = {}
      for fi, w in ipairs(sizes) do
        local chunk = data:sub(pos, pos + w - 1)
        pos = pos + w
        local v = 0
        for bi = 1, #chunk do v = v * 256 + chunk:byte(bi) end
        fields[fi] = v
      end
      local ftype = sizes[1] and sizes[1] > 0 and fields[1] or 1
      local num = start + k
      if not self.seenxref[num] then
        if ftype == 1 then
          self.seenxref[num] = true
          self.xref[num] = { type = 1, off = fields[2], gen = fields[3] or 0 }
        elseif ftype == 2 then
          self.seenxref[num] = true
          self.xref[num] = { type = 2, stream = fields[2], idx = fields[3] or 0 }
        end
      end
    end
  end
  return { dict = dict }
end

-- Parses "N G obj <object>" at byte offset; returns {num,gen,obj,stream_start}.
function Doc:parse_indirect_at(offset)
  local buf = self.buf
  local p = new_parser(buf, offset + 1)
  p:skip_ws()
  local numtok = p:read_token()
  local num = tonumber(numtok)
  if not num then return nil end
  p:skip_ws()
  local gen = tonumber(p:read_token())
  p:skip_ws()
  local kw = p:read_token()
  if kw ~= "obj" then return nil end
  local before = p.pos
  local obj = p:parse_value()
  p:skip_ws()
  local stream_start = nil
  if M.is_dict(obj) then
    -- Detect "stream" keyword.
    if buf:sub(p.pos, p.pos + 5) == "stream" then
      stream_start = p.pos + 6
    end
  end
  return { num = num, gen = gen or 0, obj = obj, stream_start = stream_start, end_pos = p.pos, before = before }
end

-- Extracts raw (still encoded) stream bytes for an indirect object at offset.
function Doc:raw_stream_bytes(offset, dict, stream_start)
  local buf = self.buf
  local i = stream_start
  -- Skip EOL after 'stream'
  if buf:sub(i, i) == "\r" then i = i + 1 end
  if buf:sub(i, i) == "\n" then i = i + 1 end

  local len = M.resolve(self, M.dget(dict, "Length"))
  if type(len) == "number" and len >= 0 then
    local data = buf:sub(i, i + len - 1)
    return data
  end
  -- Fallback: scan for 'endstream'.
  local e = buf:find("endstream", i, true)
  if not e then return nil end
  local data = buf:sub(i, e - 1)
  data = data:gsub("[\r\n]+$", "")
  return data
end

function Doc:resolve(obj)
  if M.is_ref(obj) then
    return self:getnum(obj.num)
  end
  return obj
end

function Doc:getnum(num)
  if self.cache[num] ~= nil then return self.cache[num] end
  local entry = self.xref[num]
  if not entry then
    self.cache[num] = nil
    return nil
  end
  local obj
  if entry.type == 1 then
    local parsed = self:parse_indirect_at(entry.off)
    if parsed then obj = parsed.obj end
  elseif entry.type == 2 then
    obj = self:get_from_objstm(entry.stream, entry.idx)
  end
  self.cache[num] = obj
  return obj
end

-- Returns the object at index `idx` within object stream `stmnum`.
function Doc:get_from_objstm(stmnum, idx)
  local offsets = self.objstms[stmnum]
  if not offsets then
    local stm = self:getnum(stmnum)
    if not M.is_dict(stm) then return nil end
    -- Find stream_start for this object stream.
    local entry = self.xref[stmnum]
    local raw
    if entry and entry.type == 1 then
      local parsed = self:parse_indirect_at(entry.off)
      if parsed and parsed.stream_start then
        raw = self:raw_stream_bytes(entry.off, stm, parsed.stream_start)
      end
    end
    if not raw then return nil end
    local data = decode_stream(self, stm, raw)
    local n = M.resolve(self, M.dget(stm, "N")) or 0
    local first = M.resolve(self, M.dget(stm, "First")) or 0
    local header = data:sub(1, first)
    local pairs_list = {}
    for a, b in header:gmatch("(%d+)%s+(%d+)") do
      pairs_list[#pairs_list + 1] = { tonumber(a), tonumber(b) }
    end
    offsets = { data = data, first = first, pairs = pairs_list }
    self.objstms[stmnum] = offsets
  end
  local pair = offsets.pairs[idx + 1]
  if not pair then return nil end
  local start = offsets.first + pair[2] + 1
  local nextpair = offsets.pairs[idx + 2]
  local stop = nextpair and (offsets.first + nextpair[2]) or #offsets.data
  local body = offsets.data:sub(start, stop)
  local p = new_parser(body, 1)
  return p:parse_value()
end

-- Resolves an object that may be a stream: returns (dict, decoded_bytes|nil).
function Doc:stream(obj)
  obj = self:resolve(obj)
  if not M.is_dict(obj) then return nil, nil end
  local entry_num = nil
  -- We need the object number to read raw bytes. Recover by reverse lookup.
  for num, o in pairs(self.cache) do
    if o == obj then entry_num = num break end
  end
  if not entry_num then return obj, nil end
  local entry = self.xref[entry_num]
  if not entry or entry.type ~= 1 then return obj, nil end
  local parsed = self:parse_indirect_at(entry.off)
  if not parsed or not parsed.stream_start then return obj, nil end
  local raw = self:raw_stream_bytes(entry.off, obj, parsed.stream_start)
  if not raw then return obj, nil end
  return obj, decode_stream(self, obj, raw)
end

-- ── Object serialisation ──────────────────────────────────────────────────────

local function escape_name(s)
  return (s:gsub("[^%w%-%+%._~]", function(c)
    return string.format("#%02X", c:byte())
  end))
end

function M.serialize(obj)
  if obj == nil then return "null" end
  local t = type(obj)
  if t == "number" then
    if obj == math.floor(obj) and math.abs(obj) < 1e15 then
      return string.format("%d", obj)
    end
    return string.format("%.6f", obj):gsub("0+$", ""):gsub("%.$", "")
  elseif t == "boolean" then
    return obj and "true" or "false"
  end
  if not M.is_native(obj) then
    local tag = obj.__pdf
    if tag == "null" then return "null"
    elseif tag == "name" then return "/" .. escape_name(obj.v)
    elseif tag == "ref" then return obj.num .. " " .. obj.gen .. " R"
    elseif tag == "string" then
      local v = obj.v
      if v:match("^[%c%z]") or v:find("[\128-\255]") then
        return "<" .. (v:gsub(".", function(c) return string.format("%02x", c:byte()) end)) .. ">"
      end
      return "(" .. (v:gsub("\\", "\\\\"):gsub("%(", "\\("):gsub("%)", "\\)")) .. ")"
    elseif tag == "array" then
      local parts = {}
      for _, item in ipairs(obj.v) do parts[#parts + 1] = M.serialize(item) end
      return "[ " .. table.concat(parts, " ") .. " ]"
    elseif tag == "dict" then
      local keys = {}
      for k in pairs(obj.v) do keys[#keys + 1] = k end
      table.sort(keys)
      local parts = {}
      for _, k in ipairs(keys) do
        parts[#parts + 1] = "/" .. escape_name(k) .. " " .. M.serialize(obj.v[k])
      end
      return "<< " .. table.concat(parts, " ") .. " >>"
    end
  end
  return "null"
end

-- Serialise an indirect object (may be a stream when `stream_data` given).
function M.serialize_indirect(num, obj, stream_data)
  if stream_data ~= nil then
    local dict = obj
    local d = {}
    if M.is_dict(dict) then
      for k, v in pairs(dict.v) do d[k] = v end
    end
    d["Length"] = #stream_data
    local body = M.serialize(M.dict(d))
    return num .. " 0 obj\n" .. body .. "\nstream\n" .. stream_data .. "\nendstream\nendobj\n"
  end
  return num .. " 0 obj\n" .. M.serialize(obj) .. "\nendobj\n"
end

-- ── Incremental update ────────────────────────────────────────────────────────

-- changes: array of { num = N, obj = <object>, stream = "<bytes>"|nil }
-- Returns new bytes.
function M.incremental_update(doc, changes)
  local out = { doc.buf }
  -- Ensure the source ends with a newline before appending.
  if not doc.buf:match("[\r\n]$") then out[#out + 1] = "\n" end

  local maxnum = 0
  for num in pairs(doc.xref) do if num > maxnum then maxnum = num end end

  local offsets = {}
  for _, ch in ipairs(changes) do
    local off = 0
    for _, part in ipairs(out) do off = off + #part end
    offsets[ch.num] = off
    out[#out + 1] = M.serialize_indirect(ch.num, ch.obj, ch.stream)
    if ch.num > maxnum then maxnum = ch.num end
  end

  -- Old startxref (for /Prev).
  local old_start = doc.last_startxref

  local xref_off = 0
  for _, part in ipairs(out) do xref_off = xref_off + #part end

  local nums = {}
  for num in pairs(offsets) do nums[#nums + 1] = num end
  table.sort(nums)

  local xref_lines = { "xref", "0 1", "0000000000 65535 f " }
  for _, num in ipairs(nums) do
    xref_lines[#xref_lines + 1] = num .. " 1"
    xref_lines[#xref_lines + 1] = string.format("%010d 00000 n ", offsets[num])
  end
  out[#out + 1] = table.concat(xref_lines, "\n") .. "\n"

  local root = doc.trailer.v["Root"]
  local info = doc.trailer.v["Info"]
  local trailer = { Size = maxnum + 1, Root = root }
  if info then trailer.Info = info end
  if old_start then trailer.Prev = old_start end
  out[#out + 1] = "trailer\n" .. M.serialize(M.dict(trailer)) .. "\n"
  out[#out + 1] = "startxref\n" .. xref_off .. "\n%%EOF\n"

  return table.concat(out)
end

-- ── AcroForm field walking ────────────────────────────────────────────────────

-- Returns the AcroForm dictionary (resolved) or nil.
function Doc:acroform()
  local root = self:resolve(self.trailer.v["Root"])
  if not M.is_dict(root) then return nil end
  return self:resolve(M.dget(root, "AcroForm"))
end

-- Depth-first walk of the field tree.
-- visitor(field_dict, full_name, parent_prefix, objnum)
function Doc:walk_fields(acroform, visitor)
  local fields = self:resolve(M.dget(acroform, "Fields"))
  local function walk(ref, prefix)
    local objnum = M.is_ref(ref) and ref.num or nil
    local node = self:resolve(ref)
    if not M.is_dict(node) then return end
    local t = self:resolve(M.dget(node, "T"))
    local name = prefix
    if M.is_string(t) then
      name = (prefix == "") and t.v or (prefix .. "." .. t.v)
    end
    visitor(node, name, prefix, objnum)
    local kids = self:resolve(M.dget(node, "Kids"))
    if M.is_array(kids) then
      for _, kid in ipairs(kids.v) do
        walk(kid, name)
      end
    end
  end
  if M.is_array(fields) then
    for _, f in ipairs(fields.v) do walk(f, "") end
  end
end

-- Returns the calculation-order array of field refs/objects, if any.
function Doc:calc_order(acroform)
  local co = self:resolve(M.dget(acroform, "CO"))
  local out = {}
  if M.is_array(co) then
    for _, item in ipairs(co.v) do out[#out + 1] = self:resolve(item) end
  end
  return out
end

-- Returns an array of pages: { ref = <ref>, num = <objnum>, dict = <dict> },
-- in document order (depth-first over the /Pages tree).
function Doc:pages()
  local root = self:resolve(self.trailer.v["Root"])
  local pages = {}
  local function walk(ref)
    local node = self:resolve(ref)
    if not M.is_dict(node) then return end
    local typ = self:resolve(M.dget(node, "Type"))
    if M.is_name(typ) and typ.v == "Page" then
      pages[#pages + 1] = { ref = ref, num = M.is_ref(ref) and ref.num or nil, dict = node }
      return
    end
    local kids = self:resolve(M.dget(node, "Kids"))
    if M.is_array(kids) then
      for _, kid in ipairs(kids.v) do walk(kid) end
    end
  end
  if root then walk(M.dget(root, "Pages")) end
  return pages
end

-- Follows /Parent from an annotation/field dict to build its full field name.
function Doc:field_name_for_annot(dict)
  local parts = {}
  local cur = dict
  local guard = 0
  while M.is_dict(cur) and guard < 64 do
    guard = guard + 1
    local t = self:resolve(M.dget(cur, "T"))
    if M.is_string(t) then table.insert(parts, 1, t.v) end
    local parent = M.dget(cur, "Parent")
    if parent == nil then break end
    cur = self:resolve(parent)
  end
  return table.concat(parts, ".")
end

-- Resolves the effective /Resources for a page by walking up /Parent.
function Doc:effective_resources(page_dict)
  local cur = page_dict
  local guard = 0
  while M.is_dict(cur) and guard < 64 do
    guard = guard + 1
    local res = self:resolve(M.dget(cur, "Resources"))
    if M.is_dict(res) then return res end
    local parent = M.dget(cur, "Parent")
    if parent == nil then break end
    cur = self:resolve(parent)
  end
  return nil
end

return M

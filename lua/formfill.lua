-- formfill.lua
-- Generic AcroForm pipeline for the ttrpg publishing engine.
--
--   1. Load a JSON document and map it to PDF form field values (driver).
--   2. Execute the form's OWN Calculate JavaScript against those values.
--   3. Emit two PDFs:
--        <stem>-interactive.pdf  live AcroForm, /V set, JS preserved
--        <stem>-print.pdf        values baked into page content (static)
--
-- Sheet-specific behaviour lives in a registered "driver" (see coc7-pulp.lua).

local pdf = require("pdfkit")
local lfs = require("lfs")
local utils = require("utils")

local M = {}

-- ── Driver registry ───────────────────────────────────────────────────────────

local drivers = {}

-- Form-value typography defaults.
M.default_field_size = 10
M.top_pad = 3

function M.register_driver(name, drv)
  drv.name = name
  drivers[name] = drv
end

function M.driver(name)
  return drivers[name]
end

function M.configure_driver(name, opts)
  local d = drivers[name]
  if not d then return end
  if d.configure then d.configure(opts)
  else for k, v in pairs(opts) do d[k] = v end end
end

-- ── JSON loading (dkjson via kpse, matching parser.lua) ───────────────────────

local function load_dkjson()
  local ok, mod = pcall(require, "dkjson")
  if ok and mod and type(mod.decode) == "function" then return mod.decode end
  -- TeX Live ships lualibs rather than dkjson; match parser.lua's fallback.
  local ok_lualibs = pcall(require, "lualibs")
  if ok_lualibs and utilities and utilities.json and type(utilities.json.tolua) == "function" then
    local tolua = utilities.json.tolua
    return function(src)
      local okd, data = pcall(tolua, src)
      if okd then return data end
      return nil, nil, data
    end
  end
  local ok_kpse, p = pcall(kpse.find_file, "dkjson.lua", "lua")
  if ok_kpse and p then
    local json = dofile(p)
    if json and type(json.decode) == "function" then return json.decode end
  end
  error("formfill: no JSON decoder available (dkjson/lualibs)")
end

function M.load_json(path)
  utils.force_tex_input_record(path)
  local f, err = io.open(path, "r")
  if not f then error("formfill: cannot open '" .. path .. "': " .. tostring(err)) end
  local src = f:read("*a")
  f:close()
  local decode = load_dkjson()
  local data, _, derr = decode(src)
  if not data then
    local cleaned = src:gsub(",(%s*[}%]])", "%1")
    data, _, derr = decode(cleaned)
  end
  if not data then
    error("formfill: JSON decode error in '" .. path .. "': " .. tostring(derr))
  end
  return data
end

-- ── Text sanitising (UTF-8 → PDF text bytes) ──────────────────────────────────

local UNICODE_MAP = {
  ["\226\128\152"] = "'", ["\226\128\153"] = "'", ["\226\128\156"] = '"',
  ["\226\128\157"] = '"', ["\226\128\147"] = "-", ["\226\128\148"] = "-",
  ["\226\128\166"] = "...", ["\226\128\162"] = "-", ["\194\160"] = " ",
  ["\195\169"] = "\233", ["\195\168"] = "\232", ["\195\160"] = "\224",
  ["\195\182"] = "\246", ["\195\188"] = "\252", ["\195\164"] = "\228",
  ["\195\159"] = "\223",
}

local function to_pdf_text(s)
  s = tostring(s)
  for k, v in pairs(UNICODE_MAP) do s = s:gsub(k, v) end
  -- Drop any remaining non-Latin1 bytes (approximate to "?").
  s = s:gsub("[\194-\244][\128-\191]*", "?")
  return s
end

local function pdf_string(s)
  s = to_pdf_text(s)
  if s:find("[%c]") then
    return "<" .. (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) .. ">"
  end
  return "(" .. (s:gsub("\\", "\\\\"):gsub("%(", "\\("):gsub("%)", "\\)")) .. ")"
end

-- ── Number / value helpers ────────────────────────────────────────────────────

local function literal(v)
  if v == nil then return "" end
  if type(v) == "number" then
    if v == math.floor(v) then return string.format("%d", v) end
    return tostring(v)
  end
  return tostring(v)
end

local function truthy(v)
  if v == nil then return false end
  local s = tostring(v):lower():gsub("^%s+", ""):gsub("%s+$", "")
  return s ~= "" and s ~= "off" and s ~= "false" and s ~= "0" and s ~= "no"
end

-- ── Calc-model extraction ─────────────────────────────────────────────────────

-- Returns { docjs = "...", calcs = {name=src}, co = {names}, fields = {...} }.
function M.extract_calc(doc)
  local acro = doc:acroform()
  if not acro then error("formfill: document has no AcroForm") end

  local docjs_parts = {}
  local root = doc:resolve(doc.trailer.v["Root"])
  local names = doc:resolve(pdf.dget(root, "Names"))
  local jsn = names and doc:resolve(pdf.dget(names, "JavaScript"))
  local arr = jsn and doc:resolve(pdf.dget(jsn, "Names"))
  if pdf.is_array(arr) then
    for i = 1, #arr.v do
      local r = doc:resolve(arr.v[i])
      if pdf.is_dict(r) then
        local js = doc:resolve(pdf.dget(r, "JS"))
        if pdf.is_string(js) then
          docjs_parts[#docjs_parts + 1] = js.v
        else
          local _, sb = doc:stream(js)
          if sb then docjs_parts[#docjs_parts + 1] = sb end
        end
      end
    end
  end

  local name_by_obj = {}
  local calcs = {}
  local fields = {}
  doc:walk_fields(acro, function(dict, name, _prefix, objnum)
    if objnum then name_by_obj[objnum] = name end
    local entry = fields[name]
    if not entry then
      entry = { name = name, nums = {}, rect = nil, da = nil, ft = nil }
      fields[name] = entry
    end
    if objnum then entry.nums[#entry.nums + 1] = objnum end
    local ft = doc:resolve(pdf.dget(dict, "FT"))
    if pdf.is_name(ft) then entry.ft = ft.v end
    local da = doc:resolve(pdf.dget(dict, "DA"))
    if pdf.is_string(da) then entry.da = da.v end
    local rect = doc:resolve(pdf.dget(dict, "Rect"))
    if pdf.is_array(rect) and #rect.v == 4 then
      local r = {}
      for i = 1, 4 do r[i] = tonumber(doc:resolve(rect.v[i])) or 0 end
      entry.rect = r
    end
    local aa = doc:resolve(pdf.dget(dict, "AA"))
    local c = aa and doc:resolve(pdf.dget(aa, "C"))
    if pdf.is_dict(c) then
      local js = doc:resolve(pdf.dget(c, "JS"))
      if pdf.is_string(js) then calcs[name] = js.v
      else local _, sb = doc:stream(js); if sb then calcs[name] = sb end end
    end
  end)

  local co = {}
  local coarr = doc:resolve(pdf.dget(acro, "CO"))
  if pdf.is_array(coarr) then
    for _, ref in ipairs(coarr.v) do
      local o = doc:resolve(ref)
      local nm = pdf.is_ref(ref) and name_by_obj[ref.num]
      if nm then co[#co + 1] = nm end
    end
  end

  return { docjs = table.concat(docjs_parts, "\n"), calcs = calcs, co = co, fields = fields, acro = acro }
end

-- ── Running the sheet's Calculate JS through Node ─────────────────────────────

local function temp_dir()
  local dir = "build/ttrpg-formfill"
  utils.ensure_dir(dir)
  return dir
end

function M.run_calc(model, values, opts)
  opts = opts or {}
  local node = opts.node or "node"
  local script = opts.runner
  if not script then
    script = (ttrpg_lib_dir or ".") .. "/js/acroform_calc.mjs"
  end
  local dir = temp_dir()
  local model_path = dir .. "/model.json"
  local result_path = dir .. "/result.json"

  local function esc(s)
    return (tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"')
      :gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t"):gsub("%c", ""))
  end

  local out = { '{"docjs":"' .. esc(model.docjs .. "\n" .. (opts.calc_prelude or "")) .. '",' }
  out[#out + 1] = '"co":['
  for i, n in ipairs(model.co) do
    out[#out + 1] = (i > 1 and "," or "") .. '"' .. esc(n) .. '"'
  end
  out[#out + 1] = '],"calcs":{'
  local first = true
  for n, src in pairs(model.calcs) do
    out[#out + 1] = (first and "" or ",") .. '"' .. esc(n) .. '":"' .. esc(src) .. '"'
    first = false
  end
  out[#out + 1] = '},"fields":{'
  first = true
  for n, v in pairs(values) do
    out[#out + 1] = (first and "" or ",") .. '"' .. esc(n) .. '":"' .. esc(literal(v)) .. '"'
    first = false
  end
  out[#out + 1] = "}}"

  local mf = io.open(model_path, "w")
  if not mf then error("formfill: cannot write " .. model_path) end
  mf:write(table.concat(out))
  mf:close()

  local cmd = string.format("%s %q < %q > %q", node, script, model_path, result_path)
  local ok = os.execute(cmd)
  if ok ~= true and ok ~= 0 then
    io.stderr:write("formfill: node calc runner failed (is node installed?)\n")
    return values
  end

  local rf = io.open(result_path, "r")
  if not rf then return values end
  local res = rf:read("*a")
  rf:close()
  local decode = load_dkjson()
  local parsed = decode(res)
  if parsed and parsed.fields then
    return parsed.fields, parsed.passes
  end
  return values
end

-- ── Static output (bake values into page content) ─────────────────────────────

local function max_objnum(doc)
  local maxnum = 0
  for n in pairs(doc.xref) do if n > maxnum then maxnum = n end end
  local size = doc.trailer.v["Size"]
  if type(size) == "number" then maxnum = math.max(maxnum, size - 1) end
  return maxnum
end

local function inherit(doc, dict, key)
  local cur = dict
  local guard = 0
  while pdf.is_dict(cur) and guard < 64 do
    guard = guard + 1
    local v = pdf.dget(cur, key)
    if v ~= nil then return v end
    local p = pdf.dget(cur, "Parent")
    if p == nil then break end
    cur = doc:resolve(p)
  end
  return nil
end

local function parse_da_size(da)
  if not da then return nil end
  local n = tostring(da):match("([%d%.]+)%s+Tf")
  local v = tonumber(n)
  if v and v > 0 then return v end
  return nil
end

local function draw_text(x, y, size, text)
  return string.format("BT /ttrpgF %s Tf 0 g 1 0 0 1 %.2f %.2f Tm %s Tj ET",
    string.format("%.2f", size), x, y, pdf_string(text))
end

-- Greedy word-wrap using an average Helvetica advance (~0.5 em).
local function wrap_text(text, width, size)
  local maxchars = math.max(1, math.floor(width / math.max(size * 0.5, 1)))
  local out = {}
  for para in (text .. "\n"):gmatch("([^\n]*)\n") do
    if para == "" then
      out[#out + 1] = ""
    else
      local cur = ""
      for word in para:gmatch("%S+") do
        if cur == "" then
          cur = word
        elseif #cur + 1 + #word <= maxchars then
          cur = cur .. " " .. word
        else
          out[#out + 1] = cur
          cur = word
        end
      end
      if cur ~= "" then out[#out + 1] = cur end
    end
  end
  if #out == 0 then out[1] = "" end
  return out
end

-- PNG signature (8 bytes).
local PNG_SIG = "\137\80\78\71\13\10\26\10"

local function is_png(data)
  return #data >= 8 and data:sub(1, 8) == PNG_SIG
end

-- Convert a PNG file to JPEG via ImageMagick; returns temp path or nil.
local function png_to_jpeg(png_path)
  local tmp = os.tmpname() .. ".jpg"
  local cmd = string.format('convert "%s" -quality 95 "%s" 2>/dev/null', png_path, tmp)
  local ok = os.execute(cmd)
  if ok and lfs.attributes(tmp, "size") then return tmp end
  return nil
end

-- JPEG dimensions/components straight from the SOF marker.
local function jpeg_info(data)
  if data:sub(1, 2) ~= "\255\216" then return nil end
  local i, n = 3, #data
  while i + 3 <= n do
    if data:byte(i) ~= 0xFF then
      i = i + 1
    else
      local marker = data:byte(i + 1)
      if marker == 0xD8 or marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7) then
        i = i + 2
      elseif marker >= 0xC0 and marker <= 0xCF
        and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
        local h = data:byte(i + 5) * 256 + data:byte(i + 6)
        local w = data:byte(i + 7) * 256 + data:byte(i + 8)
        return w, h, data:byte(i + 9)
      else
        i = i + 2 + (data:byte(i + 2) * 256 + data:byte(i + 3))
      end
    end
  end
  return nil
end

-- Reads an image (JPEG or PNG) and returns (image-dict, bytes, width, height)
-- for DCTDecode embedding.  PNGs are converted to JPEG via ImageMagick first.
local function embed_image(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()

  -- Convert PNG to JPEG on the fly.
  local tmp_jpeg
  if is_png(data) then
    tmp_jpeg = png_to_jpeg(path)
    if not tmp_jpeg then return nil end
    f = io.open(tmp_jpeg, "rb")
    data = f:read("*a")
    f:close()
  end

  local w, h, comp = jpeg_info(data)
  if not w then
    if tmp_jpeg then os.remove(tmp_jpeg) end
    return nil
  end
  local cs = comp == 1 and "DeviceGray" or (comp == 4 and "DeviceCMYK" or "DeviceRGB")
  local dict = pdf.dict({
    Type = pdf.name("XObject"),
    Subtype = pdf.name("Image"),
    Width = w,
    Height = h,
    ColorSpace = pdf.name(cs),
    BitsPerComponent = 8,
    Filter = pdf.name("DCTDecode"),
  })
  if tmp_jpeg then os.remove(tmp_jpeg) end
  return dict, data, w, h
end

-- ── Optional-content stripping ────────────────────────────────────────────────
-- graphicx/pdf inclusion drops OCG state, so hidden layers (e.g. the pale
-- background) would render in the book. Bake the default visibility into the
-- content stream by removing marked-content sections whose OCG is OFF.

local function hidden_ocgs(doc)
  local hidden = {}
  local root = doc:resolve(doc.trailer.v["Root"])
  local ocp = root and doc:resolve(pdf.dget(root, "OCProperties"))
  local d = ocp and doc:resolve(pdf.dget(ocp, "D"))
  if not d then return hidden end
  local function add_list(list)
    list = doc:resolve(list)
    if pdf.is_array(list) then
      for _, r in ipairs(list.v) do
        local o = doc:resolve(r)
        if pdf.is_ref(r) then hidden[r.num] = true end
      end
    end
  end
  add_list(pdf.dget(d, "OFF"))
  -- Auto-state (AS) entries with an explicit /State /OFF.
  local as = doc:resolve(pdf.dget(d, "AS"))
  if pdf.is_array(as) then
    for _, entry in ipairs(as.v) do
      local e = doc:resolve(entry)
      local st = e and doc:resolve(pdf.dget(e, "State"))
      if pdf.is_name(st) and st.v == "OFF" then
        add_list(pdf.dget(e, "OCGs"))
      end
    end
  end
  return hidden
end

local function page_properties(doc, page)
  local res = doc:effective_resources(page.dict)
  local props = res and doc:resolve(pdf.dget(res, "Properties"))
  local map = {}
  if pdf.is_dict(props) then
    for name, v in pairs(props.v) do
      if pdf.is_ref(v) then map[name] = v.num end
    end
  end
  return map
end

local function page_content(doc, page)
  local raw = pdf.dget(page.dict, "Contents")
  local refs = {}
  if pdf.is_ref(raw) then
    refs = { raw }
  else
    local arr = doc:resolve(raw)
    if pdf.is_array(arr) then
      for _, r in ipairs(arr.v) do refs[#refs + 1] = r end
    end
  end
  local parts = {}
  for _, r in ipairs(refs) do
    local _, bytes = doc:stream(r)
    if bytes then parts[#parts + 1] = bytes end
  end
  return table.concat(parts, "\n")
end

-- Returns the index of the matching EMC for a marked-content section opened at
-- `from`, skipping strings, hex strings, dicts and comments.
local function match_emc(content, from)
  local i, n, depth = from, #content, 1
  while i <= n do
    local c = content:sub(i, i)
    if c == "(" then
      local d = 1
      i = i + 1
      while i <= n and d > 0 do
        local ch = content:sub(i, i)
        if ch == "\\" then i = i + 2
        elseif ch == "(" then d = d + 1; i = i + 1
        elseif ch == ")" then d = d - 1; i = i + 1
        else i = i + 1 end
      end
    elseif c == "<" then
      if content:sub(i, i + 1) == "<<" then
        local d = 1
        i = i + 2
        while i <= n and d > 0 do
          local two = content:sub(i, i + 1)
          if two == "<<" then d = d + 1; i = i + 2
          elseif two == ">>" then d = d - 1; i = i + 2
          else i = i + 1 end
        end
      else
        i = (content:find(">", i + 1, true) or n) + 1
      end
    elseif c == "%" then
      i = (content:find("\n", i, true) or n) + 1
    elseif c:match("[%a]") then
      local e = i
      while e <= n and content:sub(e, e):match("[%a]") do e = e + 1 end
      local word = content:sub(i, e - 1)
      if word == "BDC" or word == "BMC" then
        depth = depth + 1
      elseif word == "EMC" then
        depth = depth - 1
        if depth == 0 then return e - 1 end
      end
      i = e
    else
      i = i + 1
    end
  end
  return nil
end

local function strip_hidden_oc(content, hidden, propmap)
  local out, pos, n = {}, 1, #content
  while pos <= n do
    local s, e, prop = content:find("/OC%s+(/[%w#%._%-]+)%s+BDC", pos)
    if not s then
      out[#out + 1] = content:sub(pos)
      break
    end
    out[#out + 1] = content:sub(pos, s - 1)
    local emc_end = match_emc(content, e + 1)
    local name = prop:sub(2)
    local ocg = propmap[name]
    local hide = ocg and hidden[ocg]
    if not hide then
      -- Keep the body, but drop the /OC ... BDC and EMC markers. Recurse so
      -- nested hidden sections are handled too.
      local body = content:sub(e + 1, (emc_end and emc_end - 3) or n)
      out[#out + 1] = strip_hidden_oc(body, hidden, propmap)
    end
    pos = (emc_end or e) + 1
  end
  return table.concat(out)
end

function M.print_bytes(doc, model, values, images)
  local pages = doc:pages()
  local changes = {}
  local nextnum = max_objnum(doc) + 1

  local fontnum = nextnum
  nextnum = nextnum + 1
  changes[#changes + 1] = {
    num = fontnum,
    obj = pdf.dict({
      Type = pdf.name("Font"),
      Subtype = pdf.name("Type1"),
      BaseFont = pdf.name("Helvetica"),
      Encoding = pdf.name("WinAnsiEncoding"),
    }),
  }
  local fontref = pdf.ref(fontnum, 0)

  local hidden = hidden_ocgs(doc)

  for _, page in ipairs(pages) do
    local annots = doc:resolve(pdf.dget(page.dict, "Annots"))
    local ops = {}
    local page_images = {}
    if pdf.is_array(annots) then
      for _, aref in ipairs(annots.v) do
        local annot = doc:resolve(aref)
        if pdf.is_dict(annot) then
          local sub = doc:resolve(pdf.dget(annot, "Subtype"))
          if pdf.is_name(sub) and sub.v == "Widget" then
            local name = doc:field_name_for_annot(annot)
            local rect = doc:resolve(pdf.dget(annot, "Rect"))
            if pdf.is_array(rect) and #rect.v == 4 then
              local x1 = tonumber(doc:resolve(rect.v[1])) or 0
              local y1 = tonumber(doc:resolve(rect.v[2])) or 0
              local x2 = tonumber(doc:resolve(rect.v[3])) or 0
              local y2 = tonumber(doc:resolve(rect.v[4])) or 0
              local w, h = x2 - x1, y2 - y1

              local image_path = images and images[name]
              if image_path then
                local idict, idata, iw, ih = embed_image(image_path)
                if idict then
                  local imnum = nextnum
                  nextnum = nextnum + 1
                  changes[#changes + 1] = { num = imnum, obj = idict, stream = idata }
                  local imname = "ttrpgIm" .. imnum
                  page_images[#page_images + 1] = { name = imname, ref = pdf.ref(imnum, 0) }
                  local scale = math.min(w / iw, h / ih)
                  local dw, dh = iw * scale, ih * scale
                  local img_offset = 0.5  -- shift portrait down slightly
                  ops[#ops + 1] = string.format(
                    "q %.3f 0 0 %.3f %.3f %.3f cm /%s Do Q",
                    dw, dh, x1 + (w - dw) / 2, y1 + (h - dh) / 2 - img_offset, imname)
                end
              else
                local val = values[name]
                if val ~= nil and literal(val) ~= "" then
                  local ft = doc:resolve(inherit(doc, annot, "FT"))
                  local da = doc:resolve(inherit(doc, annot, "DA"))
                  local text = literal(val)
                  if pdf.is_name(ft) and ft.v == "Btn" then
                    if truthy(val) then
                      local size = math.min(14, h * 0.7)
                      ops[#ops + 1] = draw_text(x1 + w * 0.4, y1 + h * 0.25, size, "X")
                    end
                  else
                    local fs = parse_da_size(pdf.is_string(da) and da.v or nil)
                    local ff = doc:resolve(inherit(doc, annot, "Ff"))
                    local multiline = (type(ff) == "number" and math.floor(ff / 4096) % 2 == 1)
                      or text:find("\n") ~= nil
                    local q = doc:resolve(inherit(doc, annot, "Q"))
                    local qv = (type(q) == "number") and q or 0
                    if multiline then
                      -- Consistent size, wrapped rows, top-aligned with padding.
                      local size = fs or M.default_field_size
                      local lines = wrap_text(text, w - 4, size)
                      local lineh = size * 1.2
                      local top = y2 - M.top_pad - size
                      for li, l in ipairs(lines) do
                        local tx = x1 + 2
                        if qv == 1 then tx = x1 + (w - #l * size * 0.5) / 2 end
                        if qv == 2 then tx = x2 - 2 - #l * size * 0.5 end
                        ops[#ops + 1] = draw_text(tx, top - (li - 1) * lineh, size, l)
                      end
                    else
                      local byh = h * 0.68
                      local byw = (w - 3) / math.max(#text * 0.5, 1)
                      local size = math.min(fs or 12, byh, math.max(byw, 5))
                      if size < 5 then size = 5 end
                      local tx = x1 + 1.5
                      if qv == 1 then tx = x1 + (w - #text * size * 0.5) / 2 end
                      if qv == 2 then tx = x2 - 1.5 - #text * size * 0.5 end
                      local ty = y1 + (h - size) * 0.5 + size * 0.22
                      ops[#ops + 1] = draw_text(tx, ty, size, text)
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    local original = page_content(doc, page)
    local stripped = strip_hidden_oc(original, hidden, page_properties(doc, page))
    local body = stripped
    if #ops > 0 then
      body = (body ~= "" and body .. "\n" or "") .. table.concat(ops, "\n")
    end

    -- Merge effective resources + our font.
    local res = doc:effective_resources(page.dict)
    local newres = {}
    if res then for k, v in pairs(res.v) do newres[k] = v end end
    local fonts = {}
    local f = newres["Font"]
    if f then
      local fr = doc:resolve(f)
      if pdf.is_dict(fr) then for k, v in pairs(fr.v) do fonts[k] = v end end
    end
    fonts["ttrpgF"] = fontref
    newres["Font"] = pdf.dict(fonts)

    if #page_images > 0 then
      local xobjects = {}
      local x = newres["XObject"]
      if x then
        local xr = doc:resolve(x)
        if pdf.is_dict(xr) then for k, v in pairs(xr.v) do xobjects[k] = v end end
      end
      for _, im in ipairs(page_images) do xobjects[im.name] = im.ref end
      newres["XObject"] = pdf.dict(xobjects)
    end

    local newpage = {}
    for k, v in pairs(page.dict.v) do newpage[k] = v end
    newpage["Resources"] = pdf.dict(newres)
    newpage["Annots"] = pdf.arr({})
    if body ~= original then
      local newref = pdf.ref(nextnum, 0)
      changes[#changes + 1] = {
        num = nextnum,
        obj = pdf.dict({ Length = #body }),
        stream = body,
      }
      nextnum = nextnum + 1
      newpage["Contents"] = newref
    end
    changes[#changes + 1] = { num = page.num, obj = pdf.dict(newpage) }
  end

  -- Drop the AcroForm and optional-content config from the catalog (hidden
  -- layers are already stripped from the content streams).
  local rootref = doc.trailer.v["Root"]
  if pdf.is_ref(rootref) then
    local root = doc:getnum(rootref.num)
    if pdf.is_dict(root) then
      local new = {}
      for k, v in pairs(root.v) do
        if k ~= "AcroForm" and k ~= "OCProperties" then new[k] = v end
      end
      changes[#changes + 1] = { num = rootref.num, obj = pdf.dict(new) }
    end
  end

  return pdf.incremental_update(doc, changes)
end

-- ── Top-level render ──────────────────────────────────────────────────────────

local function write_file(path, data)
  local dir = path:match("^(.*)/[^/]*$")
  if dir then utils.ensure_dir(dir) end
  local f, err = io.open(path, "wb")
  if not f then error("formfill: cannot write '" .. path .. "': " .. tostring(err)) end
  f:write(data)
  f:close()
end

-- render(driver_name, stem [, overrides]) -> { pdf, pages, fields }
function M.render(driver_name, stem, overrides)
  local drv = drivers[driver_name]
  if not drv then error("formfill: unknown driver '" .. tostring(driver_name) .. "'") end

  local datadir = drv.datadir or "data/pregen"
  local json_path = datadir .. "/" .. stem .. ".json"
  if drv.resolve_json then json_path = drv.resolve_json(stem) end

  local template = drv.template
  if type(template) == "function" then template = template() end
  if not template then error("formfill: driver '" .. driver_name .. "' has no template") end
  utils.force_tex_input_record(template)

  local doc = pdf.load(template)
  local model = M.extract_calc(doc)

  local json = M.load_json(json_path)
  local values = {}
  if drv.map then values = drv.map(json) or {} end
  if overrides then
    for k, v in pairs(overrides) do values[k] = v end
  end

  local computed = M.run_calc(model, values, drv)

  local images = drv.images and drv.images(json) or nil

  local outdir = drv.outdir or ("build/" .. (drv.name or "sheets"))
  local out_path = outdir .. "/" .. stem .. ".pdf"
  write_file(out_path, M.print_bytes(doc, model, computed, images))

  return { pdf = out_path, pages = #doc:pages(), fields = computed }
end

-- ── TeX emission ──────────────────────────────────────────────────────────────

local function emit_sheet_tex(result)
  if type(tex) ~= "table" or type(tex.sprint) ~= "function" then return end
  local path = result.pdf:gsub("\\", "/")
  -- Insert as PDF pages (not an image), sized to leave a small margin that is
  -- smaller than the book margins because the sheet has its own.
  tex.sprint("\\includepdf[pages=-,width=\\ttrpgSheetWidth]{" .. path .. "}")
end

function M.render_and_emit_tex(driver, stem, overrides)
  local result = M.render(driver, stem, overrides)
  emit_sheet_tex(result)
  return result
end

function M.render_all_tex(driver)
  local d = drivers[driver]
  if not d then error("formfill: unknown driver '" .. tostring(driver) .. "'") end
  local stems = {}
  if d.list_pregens then stems = d.list_pregens() end
  local results = {}
  for _, s in ipairs(stems) do
    results[#results + 1] = M.render_and_emit_tex(driver, s)
  end
  return results
end

return M

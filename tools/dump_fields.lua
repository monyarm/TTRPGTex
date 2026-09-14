-- dump_fields.lua
-- Development utility: print the AcroForm field inventory of a PDF, including
-- fully-qualified names, types, current values, widgets, and Calculate scripts.
--
-- Usage:
--   luatex --luaonly tools/dump_fields.lua <file.pdf> [--js] [--json]

local here = arg and arg[0] and arg[0]:match("^(.*)/[^/]*$") or "."
local pdf = dofile(here .. "/../lua/pdfkit.lua")

local path = arg and arg[1]
if not path then
  io.stderr:write("usage: dump_fields.lua <file.pdf> [--js] [--json]\n")
  os.exit(1)
end
local show_js = false
local want_json = false
for i = 2, #(arg or {}) do
  if arg[i] == "--js" then show_js = true end
  if arg[i] == "--json" then want_json = true end
end

local doc = pdf.load(path)
local acro = doc:acroform()
if not acro then
  print("no AcroForm")
  os.exit(0)
end

local function field_type(dict)
  local ft = doc:resolve(pdf.dget(dict, "FT"))
  return pdf.is_name(ft) and ft.v or "?"
end

local function str_value(v)
  v = doc:resolve(v)
  if pdf.is_string(v) then return v.v end
  if pdf.is_name(v) then return v.v end
  if type(v) == "number" or type(v) == "boolean" then return tostring(v) end
  if pdf.is_null(v) then return "<null>" end
  return nil
end

local function js_sources(dict)
  local out = {}
  local aa = doc:resolve(pdf.dget(dict, "AA"))
  if pdf.is_dict(aa) then
    for _, key in ipairs({ "K", "F", "V", "C" }) do
      local act = doc:resolve(pdf.dget(aa, key))
      if pdf.is_dict(act) then
        local s = doc:resolve(pdf.dget(act, "S"))
        if pdf.is_name(s) and s.v == "JavaScript" then
          local js = doc:resolve(pdf.dget(act, "JS"))
          if pdf.is_string(js) then
            out[#out + 1] = { key, js.v }
          else
            local sd, sb = doc:stream(js)
            if sb then out[#out + 1] = { key, sb } else out[#out + 1] = { key, "<stream>" } end
          end
        end
      end
    end
  end
  return out
end

local fields = {}
doc:walk_fields(acro, function(dict, name, prefix)
  local entry = {
    name = name,
    ft = field_type(dict),
    value = str_value(pdf.dget(dict, "V")),
    dv = str_value(pdf.dget(dict, "DV")),
    flag = doc:resolve(pdf.dget(dict, "Ff")),
    has_kids = pdf.is_array(doc:resolve(pdf.dget(dict, "Kids"))),
    js = js_sources(dict),
  }
  local da = doc:resolve(pdf.dget(dict, "DA"))
  if pdf.is_string(da) then entry.da = da.v end
  local rect = doc:resolve(pdf.dget(dict, "Rect"))
  if pdf.is_array(rect) then
    local r = {}
    for _, n in ipairs(rect.v) do r[#r + 1] = tonumber(doc:resolve(n)) end
    entry.rect = r
  end
  fields[#fields + 1] = entry
end)

if want_json then
  local function esc(s) return (tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")) end
  print("{")
  print('  "count": ' .. #fields .. ",")
  print('  "fields": [')
  for i, f in ipairs(fields) do
    local js = {}
    for _, j in ipairs(f.js) do js[#js + 1] = string.format('{"key":"%s","src":"%s"}', esc(j[1]), esc(j[2])) end
    print(string.format(
      '    {"name":"%s","ft":"%s","value":%s,"da":%s,"rect":%s,"js":[%s]}%s',
      esc(f.name), esc(f.ft),
      f.value ~= nil and ('"' .. esc(f.value) .. '"') or "null",
      f.da and ('"' .. esc(f.da) .. '"') or "null",
      f.rect and ("[" .. table.concat(f.rect, ",") .. "]") or "null",
      table.concat(js, ","),
      i < #fields and "," or ""
    ))
  end
  print("  ]")
  print("}")
else
  print(("#fields: %d"):format(#fields))
  for _, f in ipairs(fields) do
    print(("%-40s ft=%-4s val=%-12s da=%s"):format(
      f.name, f.ft, tostring(f.value), tostring(f.da)))
    if show_js then
      for _, j in ipairs(f.js) do
        print("      [" .. j[1] .. "] " .. j[2]:gsub("\n", "\n      "))
      end
    end
  end
end

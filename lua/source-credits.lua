local lfs = require("lfs")
local utils = require("utils")

local M = {}

local function add_spec(value, set)
  if type(value) == "number" then
    set[math.floor(value)] = true
  elseif type(value) == "table" then
    for _, item in ipairs(value) do
      add_spec(item, set)
    end
  elseif type(value) == "string" then
    for part in value:gmatch("[^,]+") do
      part = part:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^#", "")
      local low, high = part:match("^(%d+)%s*[%-–]%s*(%d+)$")
      if low then
        low, high = tonumber(low), tonumber(high)
        if low > high then low, high = high, low end
        for number = low, high do set[number] = true end
      elseif part:match("^%d+$") then
        set[tonumber(part)] = true
      end
    end
  end
end

function M.normalize_spec(spec)
  local set = {}
  add_spec(spec, set)
  local values = {}
  for value in pairs(set) do values[#values + 1] = value end
  table.sort(values)
  return values
end

function M.format_spec(spec)
  local values = M.normalize_spec(spec)
  if #values == 0 then return "" end
  local parts, index = {}, 1
  while index <= #values do
    local low, high = values[index], values[index]
    while values[index + 1] == high + 1 do
      high = values[index + 1]
      index = index + 1
    end
    if high > low then
      parts[#parts + 1] = low .. "--" .. high
    else
      parts[#parts + 1] = tostring(low)
    end
    index = index + 1
  end
  return table.concat(parts, ",")
end

local function copy_value(value)
  if type(value) ~= "table" then return value end
  local copy = {}
  for key, item in pairs(value) do copy[key] = copy_value(item) end
  return copy
end

local function has_value(value)
  return value ~= nil and tostring(value) ~= ""
end

local function source_key(record)
  if has_value(record.id) then return "id:" .. tostring(record.id) end
  if has_value(record.title) then return "title:" .. tostring(record.title) end
  return nil
end

local function record_spec(record, primary, legacy)
  local value = record[primary]
  if value == nil then value = record[legacy] end
  if value == nil then return nil end
  local normalized = M.normalize_spec(value)
  if #normalized > 0 then return normalized end
  return copy_value(value)
end

local function normalize_record(record)
  local normalized = {}
  for key, value in pairs(record) do normalized[key] = copy_value(value) end
  local issues = record_spec(record, "issue", "issues")
  local dates = record_spec(record, "date", "years")
  if issues and #issues > 0 then
    normalized.issue = issues
    if record.issues ~= nil then normalized.issues = issues end
  end
  if dates and #dates > 0 then
    normalized.date = dates
    if record.years ~= nil then normalized.years = dates end
  end
  if record.creators ~= nil then
    local creators = type(record.creators) == "table" and record.creators or { record.creators }
    normalized.creators = copy_value(creators)
  end
  return normalized
end

local function merge_text(left, right)
  if not has_value(left) then return right end
  if not has_value(right) or tostring(left) == tostring(right) then return left end
  return tostring(left) .. "; " .. tostring(right)
end

local function merge_arrays(left, right)
  local seen, result = {}, {}
  local function add(value)
    local key = type(value) .. ":" .. tostring(value)
    if not seen[key] then
      seen[key] = true
      result[#result + 1] = value
    end
  end
  for _, list in ipairs({ left or {}, right or {} }) do
    if type(list) == "table" then
      for _, value in ipairs(list) do add(value) end
    elseif has_value(list) then
      add(list)
    end
  end
  return result
end

local function union_creators(left, right)
  return merge_arrays(left, right)
end

local function merge_metadata(left, right)
  if type(left) == "table" or type(right) == "table" then
    return merge_arrays(left, right)
  end
  return merge_text(left, right)
end

local function merge_spec_values(left, right)
  local normalized = M.normalize_spec({ left or {}, right or {} })
  if #normalized > 0 then return normalized end
  if type(left) == "table" or type(right) == "table" then
    return merge_arrays(left, right)
  end
  return merge_text(left, right)
end

local function merge_record(target, incoming)
  if incoming.issue then
    target.issue = merge_spec_values(target.issue, incoming.issue)
    if target.issues ~= nil or incoming.issues ~= nil then target.issues = target.issue end
  end
  if incoming.date then
    target.date = merge_spec_values(target.date, incoming.date)
    if target.years ~= nil or incoming.years ~= nil then target.years = target.date end
  end
  if incoming.creators then target.creators = union_creators(target.creators, incoming.creators) end
  for key, value in pairs(incoming) do
    if key ~= "issue" and key ~= "issues" and key ~= "date" and key ~= "years" and key ~= "creators" then
      if key == "rights" or key == "notes" then
        target[key] = merge_metadata(target[key], value)
      elseif not has_value(target[key]) then
        target[key] = copy_value(value)
      end
    end
  end
end

function M.merge_records(records)
  local merged, by_key, by_title = {}, {}, {}
  for _, record in ipairs(records or {}) do
    if type(record) == "table" then
      local key = source_key(record)
      if key then
        local normalized = normalize_record(record)
        local existing = by_key[key]
        if not existing and has_value(record.title) then
          local title_record = by_title[tostring(record.title)]
          if title_record and (not has_value(record.id) or not has_value(title_record.id)) then
            existing = title_record
          end
        end
        if existing then
          merge_record(existing, normalized)
          by_key[key] = existing
        else
          by_key[key] = normalized
          merged[#merged + 1] = normalized
        end
        if has_value(normalized.title) then by_title[tostring(normalized.title)] = existing or normalized end
      end
    end
  end
  table.sort(merged, function(left, right)
    return tostring(left.title or left.id or "") < tostring(right.title or right.id or "")
  end)
  return merged
end

local function json_decoder()
  local ok, mod = pcall(require, "dkjson")
  if ok and mod and type(mod.decode) == "function" then return mod.decode end
  local ok_lualibs, lualibs = pcall(require, "lualibs")
  local utilities = _G.utilities or (ok_lualibs and lualibs and lualibs.utilities)
  if utilities and utilities.json and type(utilities.json.tolua) == "function" then
    return utilities.json.tolua
  end
  local path = kpse and kpse.find_file and kpse.find_file("dkjson.lua", "lua") or nil
  if not path then return nil end
  local decoder = dofile(path)
  return decoder and decoder.decode
end

local function decode(source)
  local decoder = json_decoder()
  if not decoder then return nil end
  local ok, value = pcall(decoder, source)
  if ok then return value end
  return nil
end

local function each_json(dir, callback)
  local attr = lfs.attributes(dir)
  if not attr or attr.mode ~= "directory" then
    io.stderr:write("source-credits: '" .. dir .. "' is not a directory\n")
    return
  end
  utils.force_tex_input_record(dir)

  local function walk(path)
    local ok, iter, object = pcall(lfs.dir, path)
    if not ok then return end
    local names = {}
    for name in iter, object do
      if not name:match("^%.") then names[#names + 1] = name end
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local child = utils.path_join(path, name)
      local child_attr = lfs.attributes(child)
      if child_attr then
        if child_attr.mode == "directory" then
          walk(child)
        elseif child_attr.mode == "file" and name:match("%.json$") then
          utils.force_tex_input_record(child)
          local handle = io.open(child, "r")
          if handle then
            local source = handle:read("*a")
            handle:close()
            local data = decode(source)
            if type(data) == "table" then callback(data, child) end
          end
        end
      end
    end
  end

  walk(dir)
end

local function record_list(value)
  if type(value) ~= "table" then return {} end
  if value[1] ~= nil then return value end
  return { value }
end

local function extract_records(data, field, fallback)
  if type(data) ~= "table" then return {} end
  local value = data[field]
  if value == nil and fallback and field == "sources" then value = data.comics end
  if value == nil and fallback and field == "comics" then value = data.sources end
  if value == nil and fallback and data[1] ~= nil then value = data end
  return record_list(value)
end

-- entry_credits(json_path, field) → the credit records declared by one entry.
--
-- Unlike collect_records this reads a single JSON file (typically the entry
-- currently being typeset, named by \currentsource) and does not merge.
function M.entry_credits(json_path, field)
  if not json_path or json_path == "" then return {} end
  local handle = io.open(json_path, "r")
  if not handle then return {} end
  local text = handle:read("*a")
  handle:close()
  utils.force_tex_input_record(json_path)
  local data = decode(text)
  if type(data) ~= "table" then return {} end
  return extract_records(data, field or "source", false)
end

function M.collect_records(dirs_csv, field, fallback)
  local records = {}
  field = field or "sources"
  if fallback == nil then fallback = true end
  for dir in tostring(dirs_csv or ""):gmatch("[^,]+") do
    dir = dir:gsub("^%s+", ""):gsub("%s+$", "")
    if dir ~= "" then
      each_json(dir, function(data)
        for _, record in ipairs(extract_records(data, field, fallback)) do
          records[#records + 1] = record
        end
      end)
    end
  end
  return M.merge_records(records)
end

local TEX_MAP = {
  ["\\"] = "\\textbackslash{}", ["&"] = "\\&", ["%"] = "\\%",
  ["#"] = "\\#", ["_"] = "\\_", ["$"] = "\\$",
  ["{"] = "\\{", ["}"] = "\\}", ["~"] = "\\textasciitilde{}",
  ["^"] = "\\textasciicircum{}",
}

local function tex_escape(value)
  local source = tostring(value or "")
  local escaped = {}
  for index = 1, #source do
    local character = source:sub(index, index)
    escaped[#escaped + 1] = TEX_MAP[character] or character
  end
  return table.concat(escaped)
end

local function list_text(value, separator)
  if type(value) ~= "table" then return tostring(value or "") end
  local values = {}
  for _, item in ipairs(value) do values[#values + 1] = tostring(item) end
  return table.concat(values, separator or ", ")
end

local function emit(value)
  tex.sprint(value)
end

local function record_spec_text(record, field, legacy)
  local value = record[field]
  if value == nil then value = record[legacy] end
  local normalized = M.normalize_spec(value)
  if #normalized > 0 then return M.format_spec(normalized) end
  return list_text(value, ", ")
end

-- credit_text(record, include_metadata) → TeX fragment for one credit, with no
-- paragraph break of its own.
--
-- Shape: \textbf{Title} \textit{kind} #issues (dates), creators, publisher
function M.credit_text(record, include_metadata)
  local slash = string.char(92)
  local line = slash .. "textbf{" .. tex_escape(record.title) .. "}"
  if include_metadata and has_value(record.kind) then
    line = line .. " " .. slash .. "textit{" .. tex_escape(record.kind) .. "}"
  end
  local issues = record_spec_text(record, "issue", "issues")
  local dates = record_spec_text(record, "date", "years")
  if issues ~= "" then line = line .. " " .. slash .. "#" .. tex_escape(issues) end
  if dates ~= "" then line = line .. " (" .. tex_escape(dates) .. ")" end
  if include_metadata and has_value(record.creators) then
    line = line .. ", " .. tex_escape(list_text(record.creators, " & "))
  end
  if include_metadata and has_value(record.publisher) then
    line = line .. ", " .. tex_escape(record.publisher)
  end
  return line
end

-- credit_line(record, include_metadata) → standalone paragraph for one credit.
function M.credit_line(record, include_metadata)
  return "\\noindent" .. M.credit_text(record, include_metadata) .. "\\par"
end

-- credit_summary(records, include_metadata, separator) → one TeX fragment
-- holding every credit, separated by `separator` ("; " reads best inline).
function M.credit_summary(records, include_metadata, separator)
  local parts = {}
  for _, record in ipairs(records or {}) do
    parts[#parts + 1] = M.credit_text(record, include_metadata)
  end
  return table.concat(parts, separator or "; ")
end

local function render_credit_line(record, include_metadata)
  emit(M.credit_line(record, include_metadata))
end

function M.render_credits(dirs_csv, field, heading, include_metadata, fallback)
  local records = M.collect_records(dirs_csv, field or "sources", fallback)
  if #records == 0 then return end
  local slash = string.char(92)
  emit(slash .. "section*{" .. tex_escape(heading or "Source Credits") .. "}")
  for _, record in ipairs(records) do
    render_credit_line(record, include_metadata ~= false)
  end
end

local function render_detail(label, value)
  local slash = string.char(92)
  emit(slash .. "noindent " .. label .. ": " .. tex_escape(value) .. slash .. "par")
end

function M.render_bibliography(dirs_csv, field, heading)
  local records = M.collect_records(dirs_csv, field or "sources")
  if #records == 0 then return end
  local slash = string.char(92)
  if heading and heading ~= "" then
    emit(slash .. "chapter{" .. tex_escape(heading) .. "}")
  end
  for _, record in ipairs(records) do
    emit(slash .. "noindent" .. slash .. "textbf{" .. tex_escape(record.title) .. "}" .. slash .. "par")
    if has_value(record.id) then render_detail("Identifier", record.id) end
    if has_value(record.kind) then render_detail("Kind", record.kind) end
    if has_value(record.creators) then render_detail("Creators", list_text(record.creators, " & ")) end
    if has_value(record.publisher) then render_detail("Publisher", record.publisher) end
    local issues = record_spec_text(record, "issue", "issues")
    local dates = record_spec_text(record, "date", "years")
    if issues ~= "" then render_detail("Issue", issues) end
    if dates ~= "" then render_detail("Date", dates) end
    if has_value(record.rights) then render_detail("Rights", list_text(record.rights, "; ")) end
    if has_value(record.notes) then render_detail("Notes", list_text(record.notes, "; ")) end
  end
end

return M

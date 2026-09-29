-- Shared Appendix N recommendations renderer.
local M = {}

local function json_decoder()
  local ok, json = pcall(require, "dkjson")
  if ok and json and type(json.decode) == "function" then return json.decode end
  local ok_lualibs = pcall(require, "lualibs")
  if ok_lualibs and utilities and utilities.json and
      type(utilities.json.tolua) == "function" then
    return function(source)
      local value, position, err = utilities.json.tolua(source)
      return value, position, err
    end
  end
  local path = kpse.find_file("dkjson.lua", "lua")
  if not path then error("recommendations: no JSON decoder available") end
  return dofile(path).decode
end

local function trim(value)
  return tostring(value or ""):match("^%s*(.-)%s*$")
end

local function values(value)
  if type(value) == "table" then
    if value[1] ~= nil then return value end
    return { value }
  end
  if value == nil or trim(value) == "" then return {} end
  return { value }
end

local function credit(item)
  local people, studios = {}, {}
  for _, person in ipairs(values(item.creator)) do people[#people + 1] = trim(person) end
  for _, studio in ipairs(values(item.studio)) do studios[#studios + 1] = trim(studio) end
  local result = table.concat(people, " & ")
  if result ~= "" and #studios > 0 then result = result .. " / " end
  return result .. table.concat(studios, " / ")
end

local function texescape(value)
  local text = tostring(value or "")
  local replacements = {
    ["\\"] = "\\textbackslash{}", ["%"] = "\\%", ["#"] = "\\#",
    ["&"] = "\\&", ["_"] = "\\_", ["$"] = "\\$",
    ["{"] = "\\{", ["}"] = "\\}",
  }
  text = text:gsub("[\\%%#&_${}]", replacements)
  return text:gsub("[\r\n]", " ")
end

local function list_entries(entries)
  local result = {}
  if type(entries) ~= "table" then return result end
  if entries[1] ~= nil then
    for _, entry in ipairs(entries) do
      if type(entry) == "table" and entry.label then
        result[#result + 1] = { label = entry.label, description = entry.description }
      elseif type(entry) == "string" then
        result[#result + 1] = { label = entry }
      end
    end
  else
    for label, description in pairs(entries) do
      result[#result + 1] = { label = label, description = description }
    end
    table.sort(result, function(a, b) return tostring(a.label) < tostring(b.label) end)
  end
  return result
end

local function works(item)
  local raw = item.works
  if raw == nil then return {} end
  if type(raw) == "string" then return {{ title = raw }} end
  if type(raw) == "table" and raw.title then return { raw } end
  local result = {}
  for _, work in ipairs(raw) do
    result[#result + 1] = type(work) == "table" and work or { title = work }
  end
  return result
end

local function has_notes(work)
  return work.entries ~= nil or type(work.description) == "string" or
    type(work.description) == "table" or type(work.notes) == "string"
end

local function emit(text)
  tex.sprint(text)
end

local function render_work(work)
  emit("\\noindent\\hangafter=1\\hangindent=1em\\textit{" .. texescape(work.title or "") .. "}\\par")
  for _, entry in ipairs(list_entries(work.entries)) do
    local text = "\\textit{" .. texescape(entry.label) .. "}"
    if entry.description and trim(entry.description) ~= "" then
      text = text .. ": " .. texescape(entry.description)
    end
    emit("\\noindent\\hangafter=1\\hangindent=2em\\hspace*{1em}" .. text .. "\\par")
  end
  if type(work.description) == "string" then
    emit("\\noindent\\hangafter=1\\hangindent=2em\\hspace*{1em}" .. texescape(work.description) .. "\\par")
  elseif type(work.description) == "table" then
    for _, line in ipairs(work.description) do
      emit("\\noindent\\hangafter=1\\hangindent=2em\\hspace*{1em}" .. texescape(line) .. "\\par")
    end
  end
  if work.notes then
    emit("\\noindent\\hangafter=1\\hangindent=2em\\hspace*{1em}" .. texescape(work.notes) .. "\\par")
  end
end

function M.render(path)
  local file = assert(io.open(path, "rb"), "recommendations: cannot open " .. path)
  local source = file:read("*a")
  file:close()
  require("utils").force_tex_input_record(path)
  local data, _, err = json_decoder()(source)
  if not data then error("recommendations: " .. tostring(err)) end

  local viewing, inspiration = {}, {}
  for _, item in ipairs(data) do
    for _, work in ipairs(works(item)) do
      local target = has_notes(work) and viewing or inspiration
      target[#target + 1] = { owner = credit(item), work = work }
    end
  end
  local sort_groups = function(a, b) return a.owner < b.owner end
  table.sort(viewing, sort_groups)
  table.sort(inspiration, sort_groups)

  if #viewing > 0 then
    emit("\\section*{Recommended Viewing}")
    for _, item in ipairs(viewing) do
      emit("\\noindent\\textbf{" .. texescape(item.owner) .. "}\\par")
      render_work(item.work)
    end
  end
  if #inspiration > 0 then
    emit("\\section*{Further Inspiration}")
    for _, item in ipairs(inspiration) do
      emit("{\\noindent\\hangafter=1\\hangindent=1.5em\\textbullet\\ " ..
        texescape(item.owner) .. ". \\textit{" .. texescape(item.work.title or "") .. "}\\par}")
    end
  end
end

return M

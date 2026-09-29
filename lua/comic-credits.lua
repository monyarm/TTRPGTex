local source_credits
if type(ttrpg_load_module) == "function" then
  source_credits = ttrpg_load_module("source-credits")
else
  source_credits = require("source-credits")
end

local M = {}

function M.format_spec(spec)
  return source_credits.format_spec(spec)
end

function M.collect(dirs_csv)
  local order, titles = {}, {}
  local records = source_credits.collect_records(dirs_csv, "comics", false)
  for _, record in ipairs(records) do
    local title = tostring(record.title or "")
    if title ~= "" then
      if not titles[title] then
        titles[title] = { issues = {}, years = {} }
        order[#order + 1] = title
      end
      for _, issue in ipairs(source_credits.normalize_spec(record.issue or record.issues)) do
        titles[title].issues[issue] = true
      end
      for _, year in ipairs(source_credits.normalize_spec(record.date or record.years)) do
        titles[title].years[year] = true
      end
    end
  end
  table.sort(order)
  return order, titles
end

function M.render(dirs_csv)
  return source_credits.render_credits(dirs_csv, "comics", "Comic Sources", false, false)
end

return M

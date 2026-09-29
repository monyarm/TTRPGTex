local utils = require("utils")

local M = {}

local function read_colors(filename)
  local colors = {}
  utils.force_tex_input_record(filename)

  local file = io.open(filename, "r")
  if not file then
    return colors
  end

  for line in file:lines() do
    local name, color = line:match("([^,]+),([^,]+)")
    if name and color then
      colors[name:gsub("^%s*(.-)%s*$", "%1")] = color:gsub("^%s*(.-)%s*$", "%1")
    end
  end

  file:close()
  return colors
end

function M.make_callback(colors_file, title_function)
  local colors = read_colors(colors_file or "colors.csv")

  return function(chapter_folder, data_path)
    local title = title_function
      and title_function(chapter_folder, data_path)
      or utils.clean_folder_name(chapter_folder)
    local color = colors[chapter_folder] or colors[title] or "black"

    return "\\def\\currentchaptercolor{" .. color .. "}\n"
      .. "\\chapter[\\textcolor{" .. color .. "}{\\textbullet} " .. title .. "]{}\n"
      .. "\\def\\currentchaptername{" .. title .. "}\n"
  end
end

return M

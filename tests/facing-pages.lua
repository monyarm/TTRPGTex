local aux_path = assert(arg[1], "usage: texlua tests/facing-pages.lua <aux> <log>")
local log_path = assert(arg[2], "usage: texlua tests/facing-pages.lua <aux> <log>")

local aux_file = assert(io.open(aux_path, "r"), "cannot open aux file")
local aux = aux_file:read("*a")
aux_file:close()
local labels = {}
for line in aux:gmatch("[^\r\n]+") do
  local name = line:match([[\newlabel{([^{}]+)}]])
  local page = line:match("{(%d+)}")
  if name and page then labels[name] = page end
end

assert(labels["facing:occupied-even"] == "2", "fixture must occupy an even page")
assert(labels["facing:spread-left"] == "4", "facing spread must advance from an occupied even page")
assert(labels["facing:spread-right"] == "5", "facing spread must continue on the odd page")
assert(labels["facing:even-fresh"] == "6", "even-page helper must advance from an occupied odd page")
assert(labels["facing:even-noop"] == "8", "even-page helper must not insert a blank page when already empty")

local log_file = assert(io.open(log_path, "r"), "cannot open log file")
local log = log_file:read("*a")
log_file:close()
local pages = log:match("Output written on .-%((%d+) pages?")
assert(pages == "8", "facing-page smoke fixture must produce exactly eight pages")

print("facing-pages: labels 2/4/5/6/8 and eight-page log ok")

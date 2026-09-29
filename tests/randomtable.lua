local source = debug.getinfo(1, "S").source
local root = source:sub(2):match("^(.*)/tests/[^/]+$") or "."
if root == "." then root = require("lfs").currentdir() end
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
if kpse and type(kpse.set_program_name) == "function" then kpse.set_program_name("texlua") end
package.loaded.utils = dofile(root .. "/lua/utils.lua")

local ok, randomtable = pcall(dofile, root .. "/lua/randomtable.lua")
assert(ok, "randomtable module must load: " .. tostring(randomtable))

local function capture(path, option)
  local output = {}
  tex = tex or {}
  local old_print = tex.print
  tex.print = function(value) output[#output + 1] = value end
  local generated, err = pcall(randomtable.generate, path, option)
  tex.print = old_print
  return generated, err, output
end

local generated, err, output = capture(root .. "/tests/fixtures/randomtable/dn.csv")
assert(generated, tostring(err))
assert(table.concat(output, "\n") == table.concat({
  [[\begin{tabularx}{\linewidth}{|c|X|c|}]],
  [[\hline]],
  [[\textbf{d4} & \textbf{Name} & \textbf{Detail} \\]],
  [[\hline]],
  [[1 & Alpha & A \\]],
  [[2-3 & Beta & B \\]],
  [[4 & Gamma & C \\]],
  [[\hline]],
  [[\end{tabularx}]]
}, "\n"), "legacy dN output must remain unchanged")

local expected_labels = {
  "11", "12", "13", "14", "15", "16",
  "21", "22", "23", "24", "25", "26",
  "31", "32", "33", "34", "35", "36",
  "41", "42", "43", "44", "45", "46",
  "51", "52", "53", "54", "55", "56",
  "61", "62", "63", "64", "65", "66"
}
generated, err, output = capture(root .. "/tests/fixtures/randomtable/d66.csv", "die=d66")
assert(generated, tostring(err))
assert(#output == 42, "d66 must render all 36 rows")
assert(output[1] == [[\begin{tabularx}{\linewidth}{|c|X|c|}]], "d66 must use a die and result columns")
assert(output[3] == [[\textbf{d66} & \textbf{Result} & \textbf{Detail} \\]], "d66 must retain result headers")
for index, label in ipairs(expected_labels) do
  assert(output[index + 4] == label .. " & Result-" .. label .. " & Detail-" .. label .. [[ \\]], "d66 rows must be numerically sorted")
end

generated, err, output = capture(root .. "/tests/fixtures/randomtable/d66-single.csv", "die=d66")
assert(generated, tostring(err))
assert(#output == 42, "single-result d66 must render all 36 rows")
assert(output[1] == [[\begin{tabularx}{\linewidth}{|c|X|}]], "single-result d66 must use one result column")
for index, label in ipairs(expected_labels) do
  assert(output[index + 4] == label .. " & Result-" .. label .. [[ \\]], "single-result d66 rows must be numerically sorted")
end

local function expect_error(fixture, option, message)
  local succeeded, failure = capture(root .. "/tests/fixtures/randomtable/" .. fixture, option)
  assert(not succeeded, fixture .. " must be rejected")
  assert(tostring(failure):find(message, 1, true), fixture .. " must report " .. message)
end

expect_error("d66-missing-field.csv", "die=d66", "row 2, column 2")
expect_error("d66-invalid.csv", "die=d66", "row 2, column 2")
expect_error("d66-ragged-short.csv", "die=d66", "row 2 has 3 fields; expected 4")
expect_error("d66-ragged-long.csv", "die=d66", "row 2 has 4 fields; expected 3")
expect_error("d66-incomplete.csv", "die=d66", "all 36 combinations")
expect_error("d66-duplicate.csv", "die=d66", "duplicate combination 11")
expect_error("d66-no-result.csv", "die=d66", "at least one result column")
expect_error("d66.csv", "die=d65", "unsupported option 'die=d65'")

print("randomtable: legacy dN, deterministic d66, and validation ok")

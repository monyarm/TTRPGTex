local source = debug.getinfo(1, "S").source
local root = source:sub(2):match("^(.*)/tests/[^/]+$") or "."
if root == "." then root = require("lfs").currentdir() end
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
if kpse and type(kpse.set_program_name) == "function" then kpse.set_program_name("texlua") end
package.loaded.utils = dofile(root .. "/lua/utils.lua")

local ok, credits = pcall(dofile, root .. "/lua/source-credits.lua")
assert(ok, "source-credits module must load: " .. tostring(credits))
assert(type(credits.normalize_spec) == "function", "normalize_spec must be available")

local got = credits.normalize_spec("4-2, 2, #7, 9-8")
local expected = { 2, 3, 4, 7, 8, 9 }
assert(#got == #expected, "normalization must return every value")
for index, value in ipairs(expected) do
  assert(got[index] == value, "normalization must sort and expand ranges")
end

assert(type(credits.format_spec) == "function", "format_spec must be available")
assert(credits.format_spec("4-2,2,#7,9-8") == "2--4,7--9", "formatting must use compact TeX ranges")

assert(type(credits.merge_records) == "function", "merge_records must be available")
local merged = credits.merge_records({
  {
    id = "shared",
    kind = "comic",
    title = "Shared Title",
    issue = "2-4,6",
    date = "1940-1941",
    publisher = "Example Press",
    creators = { "Ada Writer" },
    rights = "permission",
    notes = "first appearance"
  },
  {
    id = "shared",
    kind = "comic",
    title = "Shared Title",
    issue = { "5", "7" },
    date = "1942",
    creators = { "Bo Artist" }
  },
  {
    title = "Legacy Title",
    issues = "1,3-4",
    years = 1940
  }
})
local by_id = {}
for _, record in ipairs(merged) do by_id[record.id or record.title] = record end
assert(#merged == 2, "duplicate records must merge by stable identity")
assert(table.concat(by_id.shared.issue, ",") == "2,3,4,5,6,7", "issue ranges must merge")
assert(table.concat(by_id.shared.date, ",") == "1940,1941,1942", "year ranges must merge")
assert(by_id.shared.publisher == "Example Press", "publisher metadata must survive")
assert(by_id.shared.creators[2] == "Bo Artist", "creator metadata must survive")
assert(by_id.shared.rights == "permission", "explicit rights must survive")
assert(by_id.shared.notes == "first appearance", "notes must survive")
assert(table.concat(by_id["Legacy Title"].issue, ",") == "1,3,4", "legacy issues must normalize")
assert(table.concat(by_id["Legacy Title"].date, ",") == "1940", "legacy years must normalize")
assert(by_id["Legacy Title"].rights == nil, "missing rights must not be inferred")

local authoritative = credits.merge_records({
  {
    id = "authoritative",
    title = "Authority",
    issue = "A&B",
    issues = "99",
    date = "Spring 2020",
    years = 1999,
    rights = { "A", "B" },
    notes = { "first" }
  },
  {
    id = "authoritative",
    title = "Authority",
    issue = "C&D",
    date = "Summer 2021",
    years = 2001,
    rights = { "B", "C" },
    notes = { "second" }
  }
})
assert(#authoritative == 1, "canonical precedence cases must merge")
local authoritative_record = authoritative[1]
assert(authoritative_record.issue == "A&B; C&D", "canonical issue must override legacy issues")
assert(authoritative_record.date == "Spring 2020; Summer 2021", "canonical date must override legacy years")
assert(table.concat(authoritative_record.rights, ",") == "A,B,C", "rights arrays must merge deterministically")
assert(table.concat(authoritative_record.notes, ",") == "first,second", "notes arrays must merge deterministically")

assert(type(credits.collect_records) == "function", "collect_records must be available")
local collected = credits.collect_records(root .. "/tests/fixtures/source-credits", "sources")
local by_title = {}
for _, record in ipairs(collected) do by_title[record.title] = record end
assert(by_title["Other Book"].kind == "book", "canonical sources must be collected")
assert(by_title["Other Book"].rights == "Example Press license", "typed metadata must be retained")
assert(by_title["Text Book"].date == "Spring 2020", "textual dates must be retained")
assert(table.concat(by_title["Legacy Title"].issue, ",") == "1,3,4", "legacy fallback must be collected")
assert(table.concat(by_title["Shared Title"].issue, ",") == "2,3,4,5,6,7", "fallback records must merge by title")
local legacy_only = credits.collect_records(root .. "/tests/fixtures/source-credits", "comics", false)
assert(#legacy_only == 2, "comic collection must ignore bare canonical arrays")

assert(type(credits.render_credits) == "function", "render_credits must be available")
assert(type(credits.render_bibliography) == "function", "render_bibliography must be available")
local output = {}
tex = tex or {}
local old_sprint = tex.sprint
tex.sprint = function(value) output[#output + 1] = value end
credits.render_credits(root .. "/tests/fixtures/source-credits", "sources", "Source Credits")
credits.render_bibliography(root .. "/tests/fixtures/source-credits", "sources", "Source Bibliography")
tex.sprint = old_sprint
local rendered = table.concat(output, "\n")
assert(rendered:find("\\section*{Source Credits}", 1, true), "source credits must emit a section")
assert(rendered:find("Shared Title", 1, true), "source credits must include titles")
assert(rendered:find("#2--7", 1, true), "source credits must include merged issues")
assert(rendered:find("1940--1942", 1, true), "source credits must include merged years")
assert(rendered:find("Spring 2020", 1, true), "textual dates must render")
assert(rendered:find("#A\\&B", 1, true), "textual issues must be TeX-escaped")
assert(rendered:find("Spring\\_2020", 1, true), "textual dates must be TeX-escaped")
assert(rendered:find("\\chapter{Source Bibliography}", 1, true), "bibliography must emit a chapter")
assert(rendered:find("Example Press license", 1, true), "bibliography must include explicit rights")
assert(rendered:find("\\noindent Issue", 1, true), "bibliography details must be separated from TeX commands")
assert(not rendered:find("public domain", 1, true), "rights must not be inferred")

package.loaded["source-credits"] = credits
local comic_ok, comic = pcall(dofile, root .. "/lua/comic-credits.lua")
assert(comic_ok, "comic compatibility module must load: " .. tostring(comic))
assert(comic.format_spec("4-2,2") == "2--4", "comic formatter must remain compatible")
local comic_order, comic_titles = comic.collect(root .. "/tests/fixtures/source-credits")
assert(table.concat(comic_order, ",") == "Legacy Title,Shared Title", "comic collector must retain title ordering")
assert(comic_titles["Shared Title"].issues[7] == true, "comic collector must merge legacy issues")
assert(comic_titles["Shared Title"].years[1942] == true, "comic collector must merge legacy years")
local comic_output = {}
tex = tex or {}
tex.sprint = function(value) comic_output[#comic_output + 1] = value end
comic.render(root .. "/tests/fixtures/source-credits")
tex.sprint = old_sprint
local comic_rendered = table.concat(comic_output, "\n")
assert(not comic_rendered:find("Other Book", 1, true), "comic renderer must not consume canonical-only records")

print("source-credits: normalization, merge, collection, rendering, and compatibility ok")

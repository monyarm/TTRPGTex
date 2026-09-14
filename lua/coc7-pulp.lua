-- coc7-pulp.lua
-- Driver for the Chaosium Call of Cthulhu 7e (Pulp) autocalc investigator
-- sheet. Maps the library's friendly pregen JSON schema onto the sheet's
-- AcroForm field names and registers with formfill.
--
-- The sheet's own Calculate JavaScript is executed by formfill, so derived
-- fields (half/fifth, HP, MP, Move, Build, Damage Bonus, SAN) are NOT set here.
--
-- Pregen JSON schema (see data/pregen/*.json):
--
--   attributes   raw rolled values (pre-×5); the driver multiplies by 5
--   luck         starting Luck as shown on the sheet (or {"starting": n})
--   sanity       optional starting SAN override; otherwise calculated from POW
--   talents      array of strings
--   skills       { occupation = {name = points}, archetype = {...},
--                  personal = {...} } where points are allocated on top of the
--                  skill's base %. The personal pool (INT×2) is validated.
--
-- Weapons default ammo/malfunction to "-" when omitted.

local M = {}

M.datadir = "data/pregen"
M.outdir = "build/pulp"
M.attr_multiplier = 5
-- Placeholder used for image fields until real portraits are supplied.
M.placeholder_image = "img/placeholder.jpg"

-- The published sheet's Calculate actions call updateSanityInsane(), but the
-- function was never shipped in its document JavaScript. Without it every
-- script that calls it aborts before its later updates run. Provide the
-- intended behaviour (insanity threshold = current SAN / 5).
M.calc_prelude = [[
function updateSanityInsane() {
  var insane = this.getField("attribute_sanity_insane");
  var current = this.getField("attribute_sanity_current");
  if (!insane) return;
  if (!current || current.value === "") { insane.value = ""; return; }
  var v = parseInt(current.value, 10);
  insane.value = isNaN(v) ? "" : Math.floor(v / 5);
}
]]

function M.template()
  local dir = ttrpg_lib_dir or "."
  local p = dir .. "/templates/CoC7_Investigator_Sheet_Pulp_autocalc.pdf"
  local f = io.open(p, "rb")
  if f then f:close(); return p end
  -- Fall back to kpse (TEXINPUTS includes _library//).
  local ok_kpse, p = pcall(kpse.find_file, "CoC7_Investigator_Sheet_Pulp_autocalc.pdf")
  if ok_kpse and p then return p end
  return "templates/CoC7_Investigator_Sheet_Pulp_autocalc.pdf"
end

local function warn(msg)
  if type(texio) == "table" and texio.write_nl then
    texio.write_nl("coc7-pulp: " .. msg)
  else
    io.stderr:write("coc7-pulp: " .. msg .. "\n")
  end
end

-- Fixed skill display name -> sheet slug (field is "skill_" .. slug).
local FIXED = {
  ["Accounting"] = "accounting",
  ["Appraise"] = "appraise",
  ["Archaeology"] = "archaeology",
  ["Charm"] = "charm",
  ["Climb"] = "climb",
  ["Credit Rating"] = "credit_rating",
  ["Cthulhu Mythos"] = "cthulhu_mythos",
  ["Disguise"] = "disguise",
  ["Dodge"] = "dodge",
  ["Drive Auto"] = "drive_auto",
  ["Electrical Repair"] = "electrical_repair",
  ["Fast Talk"] = "fast_talk",
  ["Fighting (Brawl)"] = "fighting_brawl",
  ["Firearms (Handgun)"] = "firearms_handgun",
  ["Firearms (Rifle/Shotgun)"] = "firearms_rifle_shotgun",
  ["First Aid"] = "first_aid",
  ["History"] = "history",
  ["Intimidate"] = "intimidate",
  ["Jump"] = "jump",
  ["Language (Own)"] = "language_own",
  ["Law"] = "law",
  ["Library Use"] = "library_use",
  ["Listen"] = "listen",
  ["Locksmith"] = "locksmith",
  ["Mechanical Repair"] = "mechanical_repair",
  ["Medicine"] = "medicine",
  ["Natural World"] = "natural_world",
  ["Navigate"] = "navigate",
  ["Occult"] = "occult",
  ["Persuade"] = "persuade",
  ["Pilot"] = "pilot",
  ["Psychoanalysis"] = "psychoanalysis",
  ["Psychology"] = "psychology",
  ["Ride"] = "ride",
  ["Sleight of Hand"] = "sleight_of_hand",
  ["Spot Hidden"] = "spot_hidden",
  ["Stealth"] = "stealth",
  ["Survival"] = "survival",
  ["Swim"] = "swim",
  ["Throw"] = "throw",
  ["Track"] = "track",
  ["Computer Use"] = "computer_use",
  ["Demolitions"] = "demolitions",
  ["Diving"] = "diving",
  ["Read Lips"] = "read_lips",
}

-- Static base percentages (as printed on the sheet). Attribute-derived bases
-- (Dodge, Language (Own)) are computed per character.
local BASE = {
  accounting = 5, appraise = 5, archaeology = 1, art_craft = 5, charm = 15,
  climb = 20, computer_use = 0, credit_rating = 0, cthulhu_mythos = 0,
  demolitions = 1, disguise = 5, diving = 1, drive_auto = 20,
  electrical_repair = 10, fast_talk = 5, firearms_handgun = 20,
  firearms_rifle_shotgun = 25, first_aid = 30, history = 5, intimidate = 15,
  jump = 20, language_other = 1, law = 5, library_use = 20, listen = 20,
  locksmith = 1, mechanical_repair = 10, medicine = 1, natural_world = 10,
  navigate = 10, occult = 5, persuade = 10, pilot = 1, psychoanalysis = 1,
  psychology = 10, read_lips = 1, ride = 5, science = 1, sleight_of_hand = 10,
  spot_hidden = 25, stealth = 20, survival = 10, swim = 20, throw = 20,
  track = 10, fighting_brawl = 25,
  -- variable-slot skills
  fighting = 0, firearms = 0, custom = 0,
}

-- Multi-slot skills: a display-name prefix identifies the base; the character
-- name is taken from the trailing "(...)".
local SLOT_DEFS = {
  { pattern = "art/craft", slug = "art_craft", count = 2 },
  { pattern = "artcraft", slug = "art_craft", count = 2 },
  { pattern = "fighting", slug = "fighting", count = 1 },
  { pattern = "firearms", slug = "firearms", count = 1 },
  { pattern = "language (other)", slug = "language_other", count = 2 },
  { pattern = "language other", slug = "language_other", count = 2 },
  { pattern = "science", slug = "science", count = 3 },
  { pattern = "custom", slug = "custom", count = 3 },
}

-- Bases used by multi-slot skills; excluded when seeding fixed skill values.
local SLOT_BASE = {
  art_craft = true, science = true, language_other = true,
  fighting = true, firearms = true, custom = true,
}

local ATTRIBUTES = { "str", "con", "dex", "int", "siz", "pow", "app", "edu" }

local function normalize_key(k)
  return tostring(k):lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

-- True when `pat` begins a component of `nk` (not merely a prefix of a word),
-- so "fighting (axe)" matches but "fighting_brawl" does not.
local function starts_component(nk, pat)
  if nk:sub(1, #pat) ~= pat then return false end
  local nxt = nk:sub(#pat + 1, #pat + 1)
  return nxt == "" or nxt == " " or nxt == "(" or nxt == "/"
end

local function trailing_name(key)
  local name = key:match("%(([^()]*)%)%s*$")
  if name and name ~= "" then return name end
  return nil
end

-- Resolves a skill display name to { slug, name?, slot? }.
local function resolve_skill(key)
  if FIXED[key] then return { slug = FIXED[key] } end
  local nk = normalize_key(key)
  for _, s in ipairs(SLOT_DEFS) do
    if starts_component(nk, s.pattern) then
      return { slug = s.slug, name = trailing_name(key), slot = true }
    end
  end
  local slug = nk:gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return { slug = slug }
end

local function base_for_slug(slug, ctx)
  if slug == "dodge" then return math.floor(ctx.dex / 2) end
  if slug == "language_own" then return ctx.edu end
  return BASE[slug:gsub("_%d+$", "")] or 0
end

local function set_talents(out, talents)
  if type(talents) == "table" then
    out["investigator_talents"] = table.concat(talents, "\n")
  elseif talents ~= nil then
    out["investigator_talents"] = tostring(talents)
  end
end

local function set_skills(out, skills, ctx)
  local lists = { "occupation", "archetype", "personal" }

  -- Assign shared slot indices deterministically across all three lists, so a
  -- skill referenced in two lists resolves to the same field.
  local all_keys = {}
  for _, list in ipairs(lists) do
    for k in pairs(skills[list] or {}) do all_keys[#all_keys + 1] = k end
  end
  table.sort(all_keys)

  local slot_counter, slot_of = {}, {}
  for _, key in ipairs(all_keys) do
    local r = resolve_skill(key)
    if r.slot then
      slot_counter[r.slug] = (slot_counter[r.slug] or 0) + 1
      slot_of[key] = slot_counter[r.slug]
    end
  end

  local points, names = {}, {}
  local function accumulate(list_name)
    for key, val in pairs(skills[list_name] or {}) do
      local r = resolve_skill(key)
      local field = "skill_" .. r.slug
      if r.slot then field = field .. "_" .. (slot_of[key] or 1) end
      if r.name then names[field] = r.name end
      local n = tonumber(val)
      if n then points[field] = (points[field] or 0) + n end
    end
  end
  for _, list in ipairs(lists) do accumulate(list) end

  -- Seed every fixed (non-slot) skill with its base so unallocated skills still
  -- show a value. Slot skills only appear when allocated.
  for slug, base in pairs(BASE) do
    if not SLOT_BASE[slug] and base > 0 then
      local field = "skill_" .. slug
      if points[field] == nil then points[field] = 0 end
    end
  end
  for _, field in ipairs({ "skill_dodge", "skill_language_own" }) do
    if points[field] == nil and base_for_slug(field:gsub("^skill_", ""), ctx) > 0 then
      points[field] = 0
    end
  end

  for field, pts in pairs(points) do
    local slug = field:gsub("^skill_", "")
    out[field] = tostring(base_for_slug(slug, ctx) + pts)
  end
  for field, name in pairs(names) do out[field .. "_name"] = name end

  -- Personal-interest pool = INT x 2. Occupation and archetype pools depend on
  -- per-occupation rules this driver does not implement, so they are not
  -- validated.
  local spent = 0
  for _, val in pairs(skills.personal or {}) do spent = spent + (tonumber(val) or 0) end
  local pool = ctx.int * 2
  if spent > pool then
    warn(("personal skill points over budget: %d allocated, %d available"):format(spent, pool))
  end
end

function M.map(json)
  local out = {}
  local g = function(k) if json[k] ~= nil then return tostring(json[k]) end end

  out["investigator_name"] = g("name")
  out["investigator_occupation"] = g("occupation")
  out["investigator_archetype"] = g("archetype")
  -- The published sheet's field names are transposed relative to the printed
  -- labels: investigator_birthplace sits under "Residence" and vice versa.
  out["investigator_birthplace"] = g("residence")
  out["investigator_residence"] = g("birthplace")
  out["investigator_age"] = g("age")
  -- The sheet's Gender field sits flush against its printed label.
  if json.gender ~= nil then out["investigator_gender"] = " " .. tostring(json.gender) end
  set_talents(out, json.talents)

  -- Attributes are authored as raw rolled values and multiplied by 5 here.
  local attrs = json.attributes or {}
  local ctx = { str = 0, con = 0, dex = 0, int = 0, siz = 0, pow = 0, app = 0, edu = 0 }
  for _, a in ipairs(ATTRIBUTES) do
    local v = tonumber(attrs[a:upper()] or attrs[a])
    if v ~= nil then
      local full = v * (M.attr_multiplier or 5)
      out["characteristic_" .. a] = tostring(full)
      ctx[a] = full
    end
  end

  if json.luck ~= nil then
    local v = type(json.luck) == "table" and json.luck.starting or json.luck
    if v ~= nil then out["attribute_luck_starting"] = tostring(v) end
  end
  if json.sanity ~= nil then
    local v = type(json.sanity) == "table" and json.sanity.starting or json.sanity
    if v ~= nil then out["attribute_sanity_starting"] = tostring(v) end
  end

  set_skills(out, json.skills or {}, ctx)

  for i, w in ipairs(json.weapons or {}) do
    if i <= 3 then
      out["weapon_" .. i .. "_name"] = w.name
      out["weapon_" .. i] = w.skill ~= nil and tostring(w.skill) or nil
      out["weapon_" .. i .. "_damage"] = w.damage
      out["weapon_" .. i .. "_range"] = w.range
      out["weapon_" .. i .. "_number_of_attacks"] = w.attacks or w.number_of_attacks
      out["weapon_" .. i .. "_ammo"] = w.ammo ~= nil and tostring(w.ammo) or "-"
      out["weapon_" .. i .. "_malfunction"] = w.malfunction ~= nil and tostring(w.malfunction) or "-"
    end
  end

  local bg = json.background or {}
  for k, v in pairs(bg) do out["background_" .. k] = tostring(v) end

  local res = json.resources or {}
  if res.cash ~= nil then out["resources_cash"] = tostring(res.cash) end
  if res.assets ~= nil then out["resources_assets"] = tostring(res.assets) end
  if res.spending_level ~= nil then out["resources_spending_level"] = tostring(res.spending_level) end
  if type(res.gear) == "table" then
    if res.gear[1] ~= nil then out["resources_gear_posessions_1"] = tostring(res.gear[1]) end
    if #res.gear > 1 then
      local rest = {}
      for i = 2, #res.gear do rest[#rest + 1] = tostring(res.gear[i]) end
      out["resources_gear_posessions_2"] = table.concat(rest, ", ")
    end
  end

  -- Drop empty values so the calculator treats them as blank.
  for k, v in pairs(out) do if v == nil or v == "" then out[k] = nil end end
  return out
end

-- Image fields: portrait path from JSON, else the configured placeholder.
function M.images(json)
  local path = (json and json.portrait) or M.placeholder_image
  local out = {}
  if path and path ~= "" then out["investigator_portrait_af_image"] = path end
  return out
end

function M.configure(opts)
  if opts.datadir then M.datadir = opts.datadir end
  if opts.outdir then M.outdir = opts.outdir end
  if opts.placeholder_image then M.placeholder_image = opts.placeholder_image end
  if opts.template then M._template = opts.template end
  if opts.template then
    M.template = function() return M._template end
  end
end

-- Returns the sorted stems of every <stem>.json in the data directory.
function M.list_pregens()
  local lfs = require("lfs")
  local names = {}
  local dir = M.datadir
  if lfs.attributes(dir, "mode") ~= "directory" then return names end
  for entry in lfs.dir(dir) do
    local stem = entry:match("^(.+)%.json$")
    if stem then names[#names + 1] = stem end
  end
  table.sort(names)
  return names
end

return M

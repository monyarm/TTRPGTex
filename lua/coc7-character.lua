-- coc7-character.lua
-- Turns Call of Cthulhu / Pulp Cthulhu character-creation data into finished
-- statistics for both rulesets at once.
--
-- A character entry (see CHARACTER_DATA.md) states *how the character was
-- built*: occupation, characteristics as rolled, age adjustments, and skill
-- point allocations.  Everything else — hit points, magic points, sanity,
-- movement, damage bonus, skill totals, and the effects of the transferable
-- specialization rule — is derived here, per variant.
--
-- Rulebook references (7e):
--   Core rulebook Ch. 3  age brackets and EDU improvement checks
--   Core rulebook Ch. 4  damage bonus/build table, movement rates,
--                         "Specializations: Transferable Skill Benefit" (p. 78)
--   Pulp Cthulhu pp. 23–25  core characteristic 1d6+13 ×5, HP (CON+SIZ)/5,
--                         archetype points, movement rates, talent tables
--
-- Reference content (skill defaults, occupations, archetypes, talents) is *not*
-- stored here.  It is read from the project's data directory so the project
-- owns its own rulebook data; see M.set_reference_dir.

local utils = require("utils")

local M = {}

-- ── Rule tables ───────────────────────────────────────────────────────────────

M.ATTRIBUTES = { "STR", "CON", "DEX", "INT", "SIZ", "POW", "APP", "EDU" }

local ATTRIBUTE_LIMITS = {
  STR = { 15, 90 }, CON = { 15, 90 }, DEX = { 15, 90 }, INT = { 30, 90 },
  SIZ = { 30, 90 }, POW = { 15, 90 }, APP = { 15, 90 }, EDU = { 30, 99 },
}

-- Core rulebook Ch. 3.  scd is the total deducted among STR/CON/DEX, app the
-- APP reduction, edu_min/edu_max the permitted net EDU change (one 1D10
-- improvement check per permitted check), mov the movement deduction.
M.AGE_BRACKETS = {
  { min = 15, max = 19, scd = 0, app = 0, edu_min = -5, edu_max = -5, mov = 0,
    note = "15–19 also deducts 5 from STR or SIZ and rolls Luck twice" },
  { min = 20, max = 39, scd = 0, app = 0, edu_min = 0, edu_max = 10, mov = 0 },
  { min = 40, max = 49, scd = 5, app = 5, edu_min = 0, edu_max = 20, mov = 1 },
  { min = 50, max = 59, scd = 10, app = 10, edu_min = 0, edu_max = 30, mov = 2 },
  { min = 60, max = 69, scd = 20, app = 15, edu_min = 0, edu_max = 40, mov = 3 },
  { min = 70, max = 79, scd = 40, app = 20, edu_min = 0, edu_max = 40, mov = 4 },
  { min = 80, max = 89, scd = 80, app = 25, edu_min = 0, edu_max = 40, mov = 5 },
}

-- Pulp Table 1: STR+SIZ → damage bonus and build.  Beyond 524 the row extends
-- by 1D6 and +1 for each further 80 points or fraction thereof.
local DB_BUILD = {
  { limit = 64, db = "-2", build = "-2" },
  { limit = 84, db = "-1", build = "-1" },
  { limit = 124, db = "None", build = "0" },
  { limit = 164, db = "+1D4", build = "+1" },
  { limit = 204, db = "+1D6", build = "+2" },
  { limit = 284, db = "+2D6", build = "+3" },
  { limit = 364, db = "+3D6", build = "+4" },
  { limit = 444, db = "+4D6", build = "+5" },
  { limit = 524, db = "+5D6", build = "+6" },
}

-- Core rulebook p. 78 / Pulp Table 2: only these parent skills share skill
-- knowledge between specializations.
M.TRANSFER_GROUPS = {
  ["Fighting"] = true,
  ["Firearms"] = true,
  ["Language (Other)"] = true,
  ["Survival"] = true,
}

-- Dodge and Language (Own) are read off the characteristics rather than the
-- skill list; everything else takes its default from data/skills.json.
M.DERIVED_SKILLS = {
  ["Dodge"] = { stat = "DEX", divisor = 2 },
  ["Language (Own)"] = { stat = "EDU", divisor = 1 },
}

M.VARIANTS = {
  base = {
    label = "Call of Cthulhu 7e", hp_divisor = 10, use_age = true,
    luck_min = 15, luck_max = 90, archetype = false, skill_set = "base",
  },
  gaslight = {
    label = "Cthulhu by Gaslight", hp_divisor = 10, use_age = true,
    luck_min = 15, luck_max = 90, archetype = false, skill_set = "gaslight",
  },
  pulp = {
    label = "Pulp Cthulhu", hp_divisor = 5, use_age = false,
    luck_min = 40, luck_max = 90, archetype = true, skill_set = "pulp",
  },
}

-- ── Small helpers ─────────────────────────────────────────────────────────────

local function trim(value)
  return (tostring(value or ""):match("^%s*(.-)%s*$"))
end

-- Skill names, talent names, and labels reach the page as plain text, so the
-- characters that would break a TeX run are escaped on the way out.
local TEX_SPECIALS = {
  ["\\"] = "\\textbackslash{}", ["&"] = "\\&", ["%"] = "\\%",
  ["#"] = "\\#", ["$"] = "\\$", ["_"] = "\\_",
  ["{"] = "\\{", ["}"] = "\\}", ["~"] = "\\textasciitilde{}",
  ["^"] = "\\textasciicircum{}",
}

local function has_field(record, key)
  return record[key] ~= nil and tostring(record[key]) ~= ""
end

local function tex_text(value)
  if value == nil then return "" end
  if type(value) == "number" then return tostring(value) end
  return (tostring(value):gsub("[\\&%%#$_{}{}~^]", TEX_SPECIALS))
end
M.tex_text = tex_text

local function json_decoder()
  local ok, json = pcall(require, "dkjson")
  if ok and type(json) == "table" and type(json.decode) == "function" then
    return json.decode
  end
  -- Fallback for TeX Live installs without dkjson.lua on the Lua path.
  local ok_lualibs = pcall(require, "lualibs")
  if ok_lualibs and type(_G.utilities) == "table" and
      type(_G.utilities.json) == "table" and
      type(_G.utilities.json.tolua) == "function" then
    return _G.utilities.json.tolua
  end
  local path = kpse and kpse.find_file and kpse.find_file("dkjson.lua", "lua") or nil
  if not path then return nil end
  local ok_kpse, mod = pcall(dofile, path)
  if ok_kpse and type(mod) == "table" and type(mod.decode) == "function" then
    return mod.decode
  end
  return nil
end

-- decode_file(path, record) → parsed JSON, or nil.
--
-- `record` forces the file through TeX's input streams so latexmk sees it as a
-- dependency.  That writes \openin tokens into the *current* token stream, so
-- it must only happen where the output is not being captured -- inside an
-- \edef or \ifstrequal argument it would corrupt what TeX is comparing.  Callers
-- therefore record once, eagerly, and stay quiet afterwards.
local function decode_file(path, record)
  local handle = io.open(path, "rb")
  if not handle then return nil end
  local text = handle:read("*a")
  handle:close()
  if record then utils.force_tex_input_record(path) end
  local decoder = json_decoder()
  if not decoder then return nil end
  local ok, value = pcall(decoder, text)
  if ok and type(value) == "table" then return value end
  return nil
end

local function normalize_name(name)
  local text = trim(name):lower()
  text = text:gsub("%s*%((%s*)", " (%1"):gsub("(%s*)%)", "%1)")
  text = text:gsub("%s+", " ")
  return text
end

-- Skill names arrive from several books and several transcriptions; these are
-- the spellings seen in the wild that mean an existing skill.
local SKILL_ALIASES = {
  ["firearms (handguns)"] = "Firearms (Handgun)",
  ["firearms (submachine gun)"] = "Firearms (Submachine Gun)",
  ["firearms (submachinegun)"] = "Firearms (Submachine Gun)",
  ["firearms (submachine guns)"] = "Firearms (Submachine Gun)",
  ["firearms (rifle)"] = "Firearms (Rifle/Shotgun)",
  ["firearms (shotgun)"] = "Firearms (Rifle/Shotgun)",
  ["firearms (smg)"] = "Firearms (Submachine Gun)",
  ["fighting (brawling)"] = "Fighting (Brawl)",
  ["fighting (flail)"] = "Fighting (Flail)",
  ["language (own)"] = "Language (Own)",
  ["other language"] = "Language (Other)",
  ["own language"] = "Language (Own)",
  ["art and craft"] = "Art/Craft",
  ["art/craft"] = "Art/Craft",
  ["art & craft"] = "Art/Craft",
  ["cthulhu mythos"] = "Cthulhu Mythos",
  ["spot hidden"] = "Spot Hidden",
  ["sneak"] = "Stealth",
  ["hide"] = "Stealth",
  ["psychotherapy"] = "Psychoanalysis",
}

-- levenshtein(left, right) → edit distance, used to suggest a skill name after
-- a typo.  A windowed comparison would be cheaper, but entries are short.
local function levenshtein(left, right)
  local a, b = normalize_name(left), normalize_name(right)
  if a == b then return 0 end
  if a == "" then return #b end
  if b == "" then return #a end
  local previous = { [0] = 0 }
  for index = 1, #a do previous[index] = index end
  for j = 1, #b do
    local current = { [0] = j }
    local b_char = b:sub(j, j)
    for i = 1, #a do
      local cost = (a:sub(i, i) == b_char) and 0 or 1
      local deletion = previous[i] + 1
      local insertion = current[i - 1] + 1
      local substitution = previous[i - 1] + cost
      local best = deletion
      if insertion < best then best = insertion end
      if substitution < best then best = substitution end
      current[i] = best
    end
    previous = current
  end
  return previous[#a]
end

-- ── Reference data ────────────────────────────────────────────────────────────

local reference_dir = "data"
local reference = nil

-- Forward declaration: set_reference_dir loads eagerly, and load_reference is
-- defined below it.
local load_reference

function M.set_reference_dir(dir)
  dir = trim(dir)
  if dir == "" then return end
  if dir ~= reference_dir then
    reference_dir = dir
    reference = nil
  end
  -- Load now, while the caller is typesetting normally, so every later lookup is
  -- a cache hit that emits no tokens.
  load_reference()
end

function M.reference_dir()
  return reference_dir
end

load_reference = function()
  if reference then return reference end
  reference = { skills = {}, occupations = {}, archetypes = {}, talents = {} }
  local function load(file, key)
    local data = decode_file(utils.path_join(reference_dir, file), true)
    if type(data) == "table" then reference[key] = data end
  end
  load("skills.json", "skills")
  load("occupations.json", "occupations")
  load("pulp_archetypes.json", "archetypes")
  load("pulp_talents.json", "talents")

  -- Canonical lookup indexes, so "Firearms (Handguns)" finds "Firearms (Handgun)".
  reference.skill_index = {}
  reference.group_members = {}
  for name, spec in pairs(reference.skills) do
    if type(spec) == "number" then spec = { value = spec } end
    if type(spec) == "table" then
      reference.skills[name] = spec
      reference.skill_index[normalize_name(name)] = name
      if type(spec.group) == "string" then
        local members = reference.group_members[spec.group] or {}
        members[#members + 1] = name
        reference.group_members[spec.group] = members
      end
    end
  end
  for group, members in pairs(reference.group_members) do
    table.sort(members)
    reference.group_members[group] = members
  end

  -- Occupations are cross-referenced heavily ("Chauffeur – see Driver"), so an
  -- entry may list alternative names.
  reference.occupation_index = {}
  for name, spec in pairs(reference.occupations) do
    reference.occupation_index[normalize_name(name)] = name
    if type(spec) == "table" and type(spec.aliases) == "table" then
      for _, alias in ipairs(spec.aliases) do
        reference.occupation_index[normalize_name(alias)] = name
      end
    end
  end
  return reference
end

-- canonical_occupation(ref, name) → registered occupation name, or nil.
local function canonical_occupation(ref, name)
  local hit = ref.occupation_index[normalize_name(name)]
  if hit then return hit end
  return nil
end

function M.reference()
  return load_reference()
end

-- derived_spec(spec) → { stat = "DEX", divisor = 2 } for derived skills, or nil.
--
-- data/skills.json writes these as "DEX", "EDU", or "APP/5".
local function derived_spec(spec)
  if type(spec) ~= "table" then return nil end
  local text = spec.derived
  if type(text) ~= "string" then return nil end
  local stat, divisor = text:match("^(%u+)%s*/%s*(%d+)$")
  if not stat then
    stat = text:match("^(%u+)$")
    divisor = 1
  end
  if not stat then return nil end
  return { stat = stat, divisor = tonumber(divisor) or 1 }
end

-- canonical_skill(ref, name) → registered skill name, or nil.
--
-- Specializations of a parent marked "inherit" in data/skills.json (Art/Craft,
-- Science, Survival, Language (Other), Lore, Pilot) are registered on first use,
-- so a character may name any specialty without the data file listing them all.
-- Fighting and Firearms are not inheriting parents: their specializations have
-- individual base values, so an unlisted one is a typo worth reporting.
local function canonical_skill(ref, name)
  if name == nil then return nil end
  local direct = ref.skills[name]
  if direct then return name end
  local key = normalize_name(name)
  local hit = ref.skill_index[key]
  if hit then return hit end
  local alias = SKILL_ALIASES[key]
  if alias and ref.skills[alias] then return alias end

  local parent, specialization = trim(name):match("^(.-)%s*%((.+)%)%s*$")
  if parent then
    local parent_spec = ref.skills[parent]
    if type(parent_spec) == "table" and parent_spec.inherit then
      local canonical_name = parent .. " (" .. trim(specialization) .. ")"
      if ref.skills[canonical_name] == nil then
        ref.skills[canonical_name] = {
          value = parent_spec.value,
          group = parent_spec.group,
          uncommon = parent_spec.uncommon,
          inherited = true,
        }
        ref.skill_index[normalize_name(canonical_name)] = canonical_name
        if parent_spec.group then
          local members = ref.group_members[parent_spec.group] or {}
          members[#members + 1] = canonical_name
          table.sort(members)
          ref.group_members[parent_spec.group] = members
        end
      end
      return canonical_name
    end
  end
  return nil
end

local function suggest_skill(ref, name)
  local best, best_distance = nil, math.huge
  for candidate in pairs(ref.skills) do
    local distance = levenshtein(name, candidate)
    if distance < best_distance then
      best, best_distance = candidate, distance
    end
  end
  if best and best_distance <= math.max(2, #normalize_name(name) // 3) then
    return best
  end
  return nil
end

-- ── Rulebook formulas ─────────────────────────────────────────────────────────

local function bracket_for(years)
  for _, bracket in ipairs(M.AGE_BRACKETS) do
    if years >= bracket.min and years <= bracket.max then return bracket end
  end
  return nil
end
M.age_bracket = bracket_for

local function damage_bonus(str, siz)
  local total = str + siz
  for _, row in ipairs(DB_BUILD) do
    if total <= row.limit then return row.db, row.build end
  end
  -- 445–524 and beyond: +1D6 and +1 per further 80 points or fraction.
  local steps = math.ceil((total - 444) / 80)
  local build = 5 + steps
  local dice = 4 + steps
  return "+" .. dice .. "D6", (build >= 0 and "+" .. build or tostring(build))
end

local function movement_rate(str, dex, siz)
  if dex < siz and str < siz then return 7 end
  if dex > siz and str > siz then return 9 end
  return 8
end

-- default_skill_value(ref, name, cfg, attributes) → untrained value.
--
-- The variant only changes the value where the books differ: Gaslight raises a
-- few base values (Accounting, Ride, Swim, Mechanical Repair) and Pulp drops
-- Computer Use to zero.
local function default_skill_value(ref, name, cfg, attributes)
  local spec = ref.skills[name]
  if type(spec) ~= "table" then return 0 end
  if cfg.skill_set == "gaslight" and spec.gaslight_value then
    return spec.gaslight_value
  end
  if cfg.skill_set == "pulp" and spec.pulp_value then
    return spec.pulp_value
  end
  local derived = derived_spec(spec) or M.DERIVED_SKILLS[name]
  if derived then
    return math.floor((attributes[derived.stat] or 0) / (derived.divisor or 1))
  end
  if type(spec.value) == "number" then return spec.value end
  return 0
end

-- pool_total(points, attributes) → best total across disjunctive formulas.
--
-- An occupation's formula may be a single {"EDU": 4} or a list of alternatives
-- such as [{"EDU":2,"DEX":2},{"EDU":2,"APP":2}].  The rulebook lets the player
-- take whichever is higher, so verification uses the best one.
local function pool_total(points, attributes)
  if type(points) ~= "table" then return 0 end
  local alternatives = points
  if points[1] == nil then alternatives = { points } end
  local best = 0
  for _, formula in ipairs(alternatives) do
    if type(formula) == "table" then
      local total = 0
      for stat, multiplier in pairs(formula) do
        total = total + (tonumber(attributes[stat]) or 0) * (tonumber(multiplier) or 0)
      end
      if total > best then best = total end
    end
  end
  return best
end

-- ── Entry parsing ─────────────────────────────────────────────────────────────

local entry_cache = {}

function M.entry(path)
  if entry_cache[path] ~= nil then return entry_cache[path] end
  -- No force_tex_input_record here: parser.parse already recorded this file when
  -- it generated the entry's cache.
  local data = decode_file(path, false)
  if not data then
    io.stderr:write("coc7-character: cannot read character data '" ..
      tostring(path) .. "'\n")
    data = {}
  end
  entry_cache[path] = data
  return data
end

local function skill_allocations(table_value)
  local result = {}
  if type(table_value) ~= "table" then return result end
  for name, points in pairs(table_value) do
    if type(points) == "table" then
      -- tolerate { name = { points = 30 } } as well as { name = 30 }
      points = points.points or points.value or 0
    end
    result[tostring(name)] = tonumber(points) or 0
  end
  return result
end

local function allocation_total(allocations)
  local total = 0
  for _, points in pairs(allocations) do total = total + points end
  return total
end

local function list_of(value)
  if type(value) ~= "table" then return {} end
  if value[1] ~= nil then return value end
  local result = {}
  for key in pairs(value) do result[#result + 1] = tostring(key) end
  table.sort(result)
  return result
end

local function contains(list, value)
  for _, item in ipairs(list) do
    if normalize_name(item) == normalize_name(value) then return true end
  end
  return false
end

-- skill_matches(list, name) → is `name` covered by the rulebook's `list`?
--
-- The books write a bare parent to mean any of its specialties — an archetype
-- offering "Lore" covers Lore (Vampire), just as an occupation listing
-- "Fighting (Brawl)" does not cover Fighting (Sword).
local function skill_matches(list, name)
  -- The books write "Fighting (any)" or a bare "Lore" to mean every
  -- specialization of that skill, so "(any)" is not significant.
  local function bare(text)
    return (normalize_name(text):gsub("%s*%(%s*any%s*%)$", ""))
  end
  local target = normalize_name(name)
  for _, item in ipairs(list) do
    local key = normalize_name(item)
    if key == target or bare(item) == bare(name) then return true end
    if target:sub(1, #key + 1) == key .. " " and target:sub(#key + 2, #key + 2) == "(" then
      return true
    end
  end
  return false
end

-- ── Resolution ────────────────────────────────────────────────────────────────

local resolve_cache = {}

-- resolve(path, variant) → finished statistics for one ruleset.
function M.resolve(path, variant)
  local cfg = M.VARIANTS[variant]
  if not cfg then
    io.stderr:write("coc7-character: unknown variant '" .. tostring(variant) .. "'\n")
    return nil
  end
  local key = path .. "\0" .. variant
  if resolve_cache[key] then return resolve_cache[key] end

  local entry = M.entry(path)
  local ref = load_reference()
  local prefix = (variant == "pulp") and "Pulp" or
    ((variant == "gaslight") and "Gaslight" or "CoC7")
  local warnings = {}
  local function warn(message)
    warnings[#warnings + 1] = message
  end
  local function warn_prefixed(message)
    warn(prefix .. " — " .. message)
  end

  -- ── Attributes as rolled, then age ──────────────────────────────────────────
  local attributes, rolled = {}, {}
  local authored = type(entry.attributes) == "table" and entry.attributes or {}
  for _, key in ipairs(M.ATTRIBUTES) do
    local value = tonumber(authored[key])
    if value == nil then
      warn_prefixed("attribute " .. key .. " is missing or not a number")
      value = 0
    end
    attributes[key] = value
  end
  for key in pairs(authored) do
    local upper = tostring(key):upper()
    if not attributes[upper] then
      warn_prefixed("unknown attribute '" .. tostring(key) .. "' (expected STR, CON, DEX, INT, SIZ, POW, APP, or EDU)")
    end
  end
  for _, key in ipairs(M.ATTRIBUTES) do rolled[key] = attributes[key] end

  for _, key in ipairs(M.ATTRIBUTES) do
    local value = attributes[key]
    local limits = ATTRIBUTE_LIMITS[key]
    if value % 5 ~= 0 then
      warn_prefixed(key .. " is " .. value .. "; characteristics are multiples of 5")
    end
    if value < limits[1] or value > limits[2] then
      warn_prefixed(key .. " is " .. value .. ", outside the legal range " ..
        limits[1] .. "–" .. limits[2])
    end
  end

  local age, bracket = entry.age, nil
  if type(age) == "number" then
    bracket = bracket_for(age)
    if bracket then
      if cfg.use_age then
        warn_prefixed("age " .. age .. " needs an age object (str_con_dex, app, edu); " ..
          "characteristic reductions were not applied")
      end
    else
      warn_prefixed("age " .. age .. " is outside the 15–89 range the age table covers")
    end
  elseif type(age) == "table" and tonumber(age.years) then
    local years = tonumber(age.years)
    bracket = bracket_for(years)
    if not bracket then
      warn_prefixed("age " .. years .. " is outside the 15–89 range the age table covers")
    elseif cfg.use_age then
      local declared = type(age.str_con_dex) == "table" and age.str_con_dex or {}
      local total = 0
      for stat, points in pairs(declared) do
        local upper = tostring(stat):upper()
        points = tonumber(points) or 0
        total = total + points
        if attributes[upper] == nil then
          warn_prefixed("age reduces unknown attribute '" .. tostring(stat) .. "'")
        else
          attributes[upper] = attributes[upper] - points
        end
      end
      local app = tonumber(age.app) or 0
      attributes.APP = attributes.APP - app
      local edu = tonumber(age.edu) or 0
      attributes.EDU = math.min(99, attributes.EDU + edu)

      if bracket.scd ~= total then
        warn_prefixed("age " .. years .. " must deduct " .. bracket.scd ..
          " points among STR, CON, or DEX; " .. total .. " declared")
      end
      if bracket.app ~= app then
        warn_prefixed("age " .. years .. " must reduce APP by " .. bracket.app ..
          "; " .. app .. " declared")
      end
      if edu < bracket.edu_min or edu > bracket.edu_max then
        warn_prefixed("age " .. years .. " allows an EDU change of " ..
          bracket.edu_min .. " to " .. bracket.edu_max .. "; " .. edu .. " declared")
      end
      for _, stat in ipairs({ "STR", "CON", "DEX", "APP", "EDU" }) do
        if attributes[stat] < 5 then
          warn_prefixed(stat .. " falls to " .. attributes[stat] ..
            " after age adjustment, which is not a legal value")
        end
      end
    end
  elseif type(age) == "table" then
    warn_prefixed("age object has no numeric 'years'")
  end

  -- ── Skill point pools ───────────────────────────────────────────────────────
  local shared = type(entry.skills) == "table" and entry.skills or {}
  local pulp = type(entry.pulp) == "table" and entry.pulp or {}
  local pulp_skills = type(pulp.skills) == "table" and pulp.skills or {}

  local occupation_name = cfg.archetype and trim(pulp.occupation) or ""
  if occupation_name == "" then occupation_name = trim(entry.occupation) end
  local occupation_name_key = canonical_occupation(ref, occupation_name)
  local occupation = occupation_name_key and ref.occupations[occupation_name_key] or nil
  if occupation_name_key then occupation_name = occupation_name_key end

  local occupation_alloc = skill_allocations(
    cfg.archetype and (pulp_skills.occupation or shared.occupation) or shared.occupation
  )
  local personal_alloc = skill_allocations(
    cfg.archetype and (pulp_skills.personal or shared.personal) or shared.personal
  )
  local archetype_alloc = cfg.archetype and skill_allocations(pulp.archetype_skills) or {}

  if occupation_name == "" then
    warn_prefixed("no occupation declared, so occupation skill points cannot be verified")
  elseif not occupation then
    warn_prefixed("unknown occupation '" .. occupation_name ..
      "'; add it to " .. reference_dir .. "/occupations.json")
  end

  -- ── Skills ──────────────────────────────────────────────────────────────────
  local values, explicit = {}, {}
  local function skill_value(name)
    if values[name] == nil then
      values[name] = default_skill_value(ref, name, cfg, attributes)
    end
    return values[name]
  end
  local function allocate(allocations, label)
    local seen = {}
    local names = {}
    for name in pairs(allocations) do names[#names + 1] = name end
    table.sort(names) -- deterministic warning order across builds
    for _, name in ipairs(names) do
      local points = allocations[name]
      local canonical = canonical_skill(ref, name)
      if not canonical then
        local hint = suggest_skill(ref, name)
        warn_prefixed("unknown skill '" .. name .. "' in " .. label ..
          (hint and (" — did you mean '" .. hint .. "'?") or ""))
      end
      if points < 0 then
        warn_prefixed(label .. " skill '" .. name .. "' has negative points (" ..
          points .. ")")
      end
      local target = canonical or name
      seen[normalize_name(target)] = target
      skill_value(target)
      values[target] = values[target] + points
      explicit[target] = true
    end
    return seen
  end

  local occupation_seen = allocate(occupation_alloc, "occupation")
  local personal_seen = allocate(personal_alloc, "personal")
  local archetype_seen = allocate(archetype_alloc, "archetype skill")

  -- Occupation skills must come from the occupation's own list, except for the
  -- "any N other skills" most occupations allow; `free_skills` records that N.
  local unlisted = 0
  if occupation then
    local allowed = list_of(occupation.skills)
    for _, name in pairs(occupation_seen) do
      -- Credit Rating is spendable on every occupation, so it never has to
      -- appear in the occupation's own skill list.
      if name ~= "Credit Rating" and not skill_matches(allowed, name) then
        unlisted = unlisted + 1
        warn_prefixed("skill '" .. name ..
          "' is not listed for the occupation " .. occupation_name)
      end
    end
    local allowance = tonumber(occupation.free_skills) or 0
    if allowance > 0 and unlisted <= allowance then
      -- The rulebook permits this many extra skills, so drop those warnings.
      local kept = {}
      for _, message in ipairs(warnings) do
        if not message:find("is not listed for the occupation", 1, true) then
          kept[#kept + 1] = message
        end
      end
      for index = #kept + 1, #warnings do warnings[index] = nil end
      warnings = kept
    end
  end

  -- ── Archetype ───────────────────────────────────────────────────────────────
  local archetype, core, core_value
  if cfg.archetype then
    local archetype_name = trim(pulp.archetype)
    if archetype_name == "" then
      warn_prefixed("pulp variant declares no archetype")
    else
      archetype = ref.archetypes[archetype_name]
      if not archetype then
        warn_prefixed("unknown pulp archetype '" .. archetype_name ..
          "'; add it to " .. reference_dir .. "/pulp_archetypes.json")
      else
        local cores = list_of(archetype.core)
        core = trim(pulp.core):upper()
        if core == "" then
          core = cores[1]
        elseif not contains(cores, core) then
          warn_prefixed("archetype " .. archetype_name .. " takes its core characteristic from " ..
            table.concat(cores, " or ") .. ", not " .. core)
        end
        local allowed = list_of(archetype.skills)
        for _, name in pairs(archetype_seen) do
          if not skill_matches(allowed, name) then
            warn_prefixed("skill '" .. name ..
              "' is not listed for archetype " .. archetype_name)
          end
        end
      end
    end
    core_value = tonumber(pulp.core_value)
    if core_value then
      if core_value % 5 ~= 0 or core_value < 70 or core_value > 95 then
        warn_prefixed("core characteristic is " .. core_value ..
          "; 1d6+13 ×5 gives a multiple of 5 from 70 to 95")
      end
      if core and core ~= "" then
        rolled[core] = core_value
        attributes[core] = core_value
      end
    elseif core and core ~= "" then
      warn_prefixed("pulp.core_value missing; " .. core ..
        " keeps its CoC7 value instead of a 1d6+13 roll")
    end
  end

  -- ── Pulp talents ────────────────────────────────────────────────────────────
  if cfg.archetype and type(pulp.talents) == "table" then
    for _, talent in ipairs(pulp.talents) do
      local name = trim(talent)
      local spec = ref.talents[name]
      if not spec then
        warn_prefixed("unknown pulp talent '" .. name .. "'; add it to " ..
          reference_dir .. "/pulp_talents.json")
      else
        for skill, points in pairs(spec.grants or {}) do
          local canonical = canonical_skill(ref, skill) or skill
          skill_value(canonical)
          values[canonical] = values[canonical] + (tonumber(points) or 0)
          explicit[canonical] = true
        end
      end
    end
  end

  -- Derived skills always appear: Dodge and the character's own language.
  skill_value("Dodge")
  explicit.Dodge = true
  skill_value("Language (Own)")
  explicit["Language (Own)"] = true

  -- ── Transferable specializations (core rulebook p. 78) ──────────────────────
  -- One pass over the pre-bonus values only, so a specialization that reaches
  -- 50 because of the bonus can never grant a further bonus.
  local bonus_names = {}
  for group in pairs(M.TRANSFER_GROUPS) do
    local members = ref.group_members[group]
    if members then
      local highest = 0
      local present = false
      for _, name in ipairs(members) do
        if values[name] ~= nil then
          present = true
          if values[name] > highest then highest = values[name] end
        end
      end
      if present then
        local bonus, cap = 0, nil
        if highest >= 90 then
          bonus, cap = 20, 90
        elseif highest >= 50 then
          bonus, cap = 10, 50
        end
        if bonus > 0 then
          for _, name in ipairs(members) do
            local value = skill_value(name)
            if value < cap then
              values[name] = math.min(value + bonus, cap)
            end
            bonus_names[name] = true
          end
        end
      end
    end
  end

  -- ── Skill rows ──────────────────────────────────────────────────────────────
  local rows = {}
  local row_for = {}
  for name, value in pairs(values) do
    local row = {
      name = name, value = value,
      allocated = explicit[name] == true,
      derived = derived_spec(ref.skills[name]) ~= nil,
    }
    rows[#rows + 1] = row
    row_for[name] = row
  end

  -- Specializations the character never bought are usually all sitting at
  -- base + bonus, so collapse them into one summary row per group.
  local bonus_by_group = {}
  for name in pairs(bonus_names) do
    local row = row_for[name]
    if row and not row.allocated then
      local group = (type(ref.skills[name]) == "table" and ref.skills[name].group) or nil
      if group then
        local bucket = bonus_by_group[group] or {}
        bucket[#bucket + 1] = row
        bonus_by_group[group] = bucket
      end
    end
  end
  for group, bucket in pairs(bonus_by_group) do
    if #bucket > 1 then
      local distinct, shared_value = {}, nil
      for _, row in ipairs(bucket) do
        distinct[row.value] = true
        shared_value = row.value
      end
      local kinds = 0
      for _ in pairs(distinct) do kinds = kinds + 1 end
      if kinds == 1 then
        for _, row in ipairs(bucket) do
          row.collapsed = true
        end
        rows[#rows + 1] = {
          name = group .. " (other specializations)",
          value = shared_value,
          summary = true,
        }
      end
    end
  end

  local function sort_rows()
    table.sort(rows, function(left, right)
      if left.summary ~= right.summary then return right.summary end
      return left.name < right.name
    end)
  end
  sort_rows()

  -- ── Derived characteristics ─────────────────────────────────────────────────
  local luck = tonumber(cfg.archetype and pulp.luck or entry.luck)
  if luck == nil then
    warn_prefixed("no luck value declared")
    luck = 0
  elseif luck % 5 ~= 0 then
    warn_prefixed("luck is " .. luck .. "; luck is a multiple of 5")
  elseif luck < cfg.luck_min or luck > cfg.luck_max then
    warn_prefixed("luck is " .. luck .. "; " .. cfg.label .. " rolls " ..
      cfg.luck_min .. "–" .. cfg.luck_max)
  end

  local db, build = damage_bonus(attributes.STR, attributes.SIZ)
  local movement = movement_rate(attributes.STR, attributes.DEX, attributes.SIZ)
  local age_deduction = (cfg.use_age and bracket) and bracket.mov or 0
  if age_deduction > 0 then
    movement = math.max(0, movement - age_deduction)
  end

  local mythos = values["Cthulhu Mythos"] or 0
  local derived = {
    hp = math.floor((attributes.CON + attributes.SIZ) / cfg.hp_divisor),
    mp = math.floor(attributes.POW / 5),
    san = attributes.POW,
    max_san = math.max(0, 99 - mythos),
    luck = luck,
    mov = movement,
    db = db,
    build = build,
  }

  -- ── Pool verification ───────────────────────────────────────────────────────
  if occupation then
    local pool = pool_total(occupation.points, attributes)
    local spent = allocation_total(occupation_alloc)
    local key = normalize_name("Credit Rating")
    if occupation.credit_rating and not occupation_seen[key] then
      warn_prefixed("no Credit Rating allocated; " .. occupation_name ..
        " starts between " .. occupation.credit_rating[1] .. " and " ..
        occupation.credit_rating[2])
    end
    if spent > pool then
      warn_prefixed("occupation points overspent: " .. spent .. " of " .. pool)
    elseif spent < pool then
      warn_prefixed("occupation points unspent: " .. (pool - spent) .. " of " .. pool)
    end
    if occupation.credit_rating and occupation_seen[key] then
      local rating = (values["Credit Rating"] or 0) - (ref.skills["Credit Rating"] and
        ref.skills["Credit Rating"].value or 0)
      local low, high = occupation.credit_rating[1], occupation.credit_rating[2]
      if rating < low or rating > high then
        warn_prefixed("Credit Rating " .. rating .. " is outside " ..
          occupation_name .. "'s range " .. low .. "–" .. high)
      end
    end
  end

  if archetype then
    local pool = tonumber(archetype.points) or 100
    local spent = allocation_total(archetype_alloc)
    if spent > pool then
      warn_prefixed("archetype points overspent: " .. spent .. " of " .. pool)
    elseif spent < pool then
      warn_prefixed("archetype points unspent: " .. (pool - spent) .. " of " .. pool)
    end
  end

  do
    local pool = (attributes.INT or 0) * 2
    local spent = allocation_total(personal_alloc)
    if spent > pool then
      warn_prefixed("personal interest points overspent: " .. spent .. " of " .. pool)
    elseif spent < pool then
      warn_prefixed("personal interest points unspent: " .. (pool - spent) .. " of " .. pool)
    end
  end

  -- ── Weapons ─────────────────────────────────────────────────────────────────
  -- Values are resolved per variant; validation happens once at entry level in
  -- M.warnings so a bad skill name is not reported once per variant.
  local weapons = {}
  if type(entry.weapons) == "table" then
    for _, weapon in ipairs(entry.weapons) do
      if type(weapon) == "table" then
        local skill = canonical_skill(ref, weapon.skill)
        if skill == nil then skill = trim(weapon.skill) end
        weapons[#weapons + 1] = {
          name = weapon.name, skill = skill, damage = weapon.damage,
          range = weapon.range, attacks = weapon.attacks, ammo = weapon.ammo,
          malfunction = weapon.malfunction, note = weapon.note,
          value = skill ~= "" and skill_value(skill) or nil,
        }
      elseif type(weapon) == "string" then
        -- Legacy free-text weapon line, kept working during migration.
        weapons[#weapons + 1] = { name = weapon, legacy = true }
      end
    end
  end

  -- ── Creation-step labels ────────────────────────────────────────────────────
  local labels = {}
  labels.occupation = occupation_name
  if cfg.use_age and age then
    labels.age = type(age) == "number" and tostring(age) or tostring(age.years or "")
  end
  if archetype then
    labels.archetype = trim(pulp.archetype)
    if core and core ~= "" then
      labels.core = core
      labels.core_value = (core_value or rolled[core])
    end
  end
  if cfg.archetype and type(pulp.talents) == "table" and #pulp.talents > 0 then
    labels.talents = table.concat(pulp.talents, ", ")
  end

  local result = {
    variant = variant,
    label = cfg.label,
    entry = entry,
    attributes = attributes,
    rolled = rolled,
    derived = derived,
    skills = rows,
    labels = labels,
    weapons = weapons,
    warnings = warnings,
    occupation = occupation,
    archetype = archetype,
  }
  resolve_cache[key] = result
  return result
end

-- ── Entry-level warnings (both variants plus shared checks) ───────────────────

local warning_cache = {}

function M.warnings(path)
  if warning_cache[path] then return warning_cache[path] end
  local entry = M.entry(path)
  local collected, seen = {}, {}

  local function add(message)
    if not seen[message] then
      seen[message] = true
      collected[#collected + 1] = message
    end
  end

  for _, variant in ipairs({ "base", "pulp" }) do
    if variant == "pulp" and type(entry.pulp) ~= "table" then
      -- no pulp block: the entry is CoC7 only, nothing to check
    else
      local resolved = M.resolve(path, variant)
      if resolved then
        for _, message in ipairs(resolved.warnings) do add(message) end
      end
    end
  end

  local armor = trim(entry.armor)
  if armor ~= "" and armor:lower() == "none." then
    add("armor is \"None.\" — omit the field instead; nothing is printed for no armor")
  end

  -- Weapons are shared by both variants, so they are checked once here.
  local ref = load_reference()
  if type(entry.weapons) == "table" then
    for _, weapon in ipairs(entry.weapons) do
      if type(weapon) == "table" and trim(weapon.skill) ~= "" then
        if not canonical_skill(ref, weapon.skill) then
          local hint = suggest_skill(ref, weapon.skill)
          add("weapon '" .. tostring(weapon.name) .. "' references unknown skill '" ..
            tostring(weapon.skill) .. "'" ..
            (hint and (" — did you mean '" .. hint .. "'?") or ""))
        end
      end
    end
  end

  for _, legacy in ipairs({ "derived", "skill_values" }) do
    if entry[legacy] ~= nil then
      add("'" .. legacy .. "' is ignored now that statistics are computed; remove it")
    end
  end

  warning_cache[path] = collected
  return collected
end

-- ── Scalar accessors used by the TeX layer ───────────────────────────────────

local function resolved(path, variant)
  return M.resolve(path, variant)
end

function M.value(path, variant, key)
  local result = resolved(path, variant)
  if not result then return "" end
  local value = result.derived[key]
  if value == nil then return "" end
  return tostring(value)
end

function M.attribute(path, variant, name)
  local result = resolved(path, variant)
  if not result then return "" end
  local value = result.attributes[tostring(name):upper()]
  if value == nil then return "" end
  return tostring(value)
end

function M.label(path, variant, key)
  local result = resolved(path, variant)
  if not result then return "" end
  return tex_text(result.labels[key])
end

-- variant_label(variant) → "Call of Cthulhu 7e", "Pulp Cthulhu", …
function M.variant_label(variant)
  local cfg = M.VARIANTS[variant]
  return cfg and tex_text(cfg.label) or ""
end

-- has_label(path, variant, key) → true when that creation-step label is set.
function M.has_label(path, variant, key)
  local result = resolved(path, variant)
  if not result then return false end
  local value = result.labels[key]
  return value ~= nil and tostring(value) ~= ""
end

function M.skill_count(path, variant)
  local result = resolved(path, variant)
  if not result then return 0 end
  return #result.skills
end

function M.skill_field(path, variant, index, key)
  local result = resolved(path, variant)
  if not result then return "" end
  local row = result.skills[index]
  if not row then return "" end
  local value = row[key]
  if value == nil then return "" end
  return tex_text(value)
end

function M.weapon_count(path)
  local entry = M.entry(path)
  if type(entry.weapons) ~= "table" then return 0 end
  return #entry.weapons
end

-- weapon_skill_value(path, variant, index) → that variant's skill percentage.
function M.weapon_skill_value(path, variant, index)
  local entry = M.entry(path)
  if type(entry.weapons) ~= "table" then return "" end
  local weapon = entry.weapons[index]
  if type(weapon) ~= "table" or trim(weapon.skill) == "" then return "" end
  local name = canonical_skill(load_reference(), weapon.skill) or trim(weapon.skill)
  local result = resolved(path, variant)
  if not result then return "" end
  for _, row in ipairs(result.skills) do
    if row.name == name then return tostring(row.value) end
  end
  -- No allocation for this skill: report the untrained value.
  return tostring(default_skill_value(load_reference(), name,
    M.VARIANTS[variant] or M.VARIANTS.base, result.attributes))
end

function M.weapon_field(path, index, key)
  local entry = M.entry(path)
  if type(entry.weapons) ~= "table" then return "" end
  local weapon = entry.weapons[index]
  if type(weapon) ~= "table" then
    if key == "legacy" then return tex_text(weapon or "") end
    return ""
  end
  local base = resolved(path, "base")
  local pulp = resolved(path, "pulp")
  local value = weapon[key]
  if (key == "value") and weapon.skill then
    local name = canonical_skill(load_reference(), weapon.skill) or weapon.skill
    local function pick(result)
      if not result then return "" end
      for _, row in ipairs(result.skills) do
        if row.name == name then return row.value end
      end
      return 0
    end
    value = { base = pick(base), pulp = pick(pulp) }
  end
  if value == nil then return "" end
  if type(value) == "table" then
    return tex_text(value.base or "") .. "|" .. tex_text(value.pulp or "")
  end
  return tex_text(value)
end

function M.warning_count(path)
  return #M.warnings(path)
end

function M.warning_text(path, index)
  local list = M.warnings(path)
  return tex_text(list[index] or "")
end

function M.has_pulp(path)
  return type(M.entry(path).pulp) == "table"
end

-- ── Pre-rendered blocks ──────────────────────────────────────────────────────
-- Emitting whole rows from Lua keeps plain-TeX \loop (and the \par inside it)
-- out of the templates.

-- skill_rows(path, variant) → "Name \\dotfill value\\par" per skill.
function M.skill_rows(path, variant)
  local result = resolved(path, variant)
  if not result then return "" end
  local lines = {}
  for _, row in ipairs(result.skills) do
    lines[#lines + 1] = "\\noindent " .. tex_text(row.name) ..
      " \\dotfill " .. tostring(row.value) .. "\\par"
  end
  return table.concat(lines, "")
end

-- weapon_rows(path) → one tabular row per weapon, both percentages included.
function M.weapon_rows(path)
  local entry = M.entry(path)
  if type(entry.weapons) ~= "table" then return "" end
  local base = resolved(path, "base")
  local pulp = resolved(path, "pulp")
  local function value_for(result, name)
    if not result or name == nil or name == "" then return "" end
    for _, row in ipairs(result.skills) do
      if row.name == name then return tostring(row.value) end
    end
    return "0"
  end
  local ref = load_reference()
  local rows = {}
  for index, weapon in ipairs(entry.weapons) do
    if type(weapon) == "table" then
      local skill = canonical_skill(ref, weapon.skill)
      if skill == nil then skill = trim(weapon.skill) end
      local cells = { tex_text(weapon.name) }
      local percentages = value_for(base, skill)
      if type(entry.pulp) == "table" then
        percentages = percentages .. " / " .. value_for(pulp, skill)
      end
      local detail = { percentages }
      if skill ~= "" then detail[#detail + 1] = tex_text(skill) end
      if has_field(weapon, "damage") then detail[#detail + 1] = tex_text(weapon.damage) end
      if has_field(weapon, "range") then detail[#detail + 1] = "range " .. tex_text(weapon.range) end
      if has_field(weapon, "attacks") then
        detail[#detail + 1] = tostring(weapon.attacks) .. " attacks"
      end
      if has_field(weapon, "ammo") then detail[#detail + 1] = tostring(weapon.ammo) .. " rounds" end
      if has_field(weapon, "note") then detail[#detail + 1] = tex_text(weapon.note) end
      cells[#cells + 1] = table.concat(detail, ", ")
      rows[#rows + 1] = table.concat(cells, "&")
    elseif type(weapon) == "string" then
      rows[#rows + 1] = tex_text(weapon)
    end
  end
  -- Every row ends with \\: a trailing \\ before the closing \hline keeps
  -- tabularx happy.
  for index, row in ipairs(rows) do
    rows[index] = row .. " \\\\"
  end
  return table.concat(rows, "")
end

-- warning_rows(path) → one bullet line per creation warning.
function M.warning_rows(path)
  local lines = {}
  for _, message in ipairs(M.warnings(path)) do
    lines[#lines + 1] = "\\noindent\\textbullet{} " .. tex_text(message) .. "\\par"
  end
  return table.concat(lines, "")
end

return M

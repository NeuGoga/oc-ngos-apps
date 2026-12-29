-- GeneLab robot. It never walks: chest, Genetic Imprinter, Industrial Apiary, trash can and
-- Acclimatiser all touch it, and it turns to the one it needs. It works on its own; the GeneLab app on
-- the main computer only shows what happens and sends orders over the wireless card.
--
-- How a bee gets the template genes: the imprinter writes them into DRONES (drones never die there).
-- The princess is crossed with such drones again and again. Each time every gene that is still
-- wrong has a 50 % chance to be replaced, so after about 6 generations she has them all.
--
-- Genes are read from the item data (NBT) of the bee, so nothing has to be analyzed.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local serial    = require("serialization")

local VERSION, PORT = 4, 4478
local CFG, STATE = "/etc/genelab.cfg", "/etc/genelab.state"

local function part(name)
  if not component.isAvailable(name) then error("this robot has no " .. name, 0) end
  return component.getPrimary(name)
end
local bot, keeper, inv, modem =
  part("robot"), part("beekeeper"), part("inventory_controller"), part("modem")

---------------------------------------------------------------- files
local function readTable(path)
  local f = io.open(path, "r")
  if not f then return {} end
  local text = f:read("*a")
  f:close()
  local ok, t = pcall(serial.unserialize, text)
  return ok and type(t) == "table" and t or {}
end
-- Written to a second file first: a power cut must not leave half a file.
local function writeTable(path, t)
  local f = io.open(path .. ".new", "w")
  if not f then return end
  f:write(serial.serialize(t))
  f:close()
  os.remove(path)
  os.rename(path .. ".new", path)
end

local cfg = { drones = 16, auto = false, donors = "common", risk = false, oldDrones = "keep", products = "keep", paused = false }
for k, v in pairs(readTable(CFG)) do if type(cfg[k]) == type(v) then cfg[k] = v end end
local st = readTable(next(readTable(STATE)) and STATE or STATE .. ".new")
st.queue, st.done, st.pending = st.queue or {}, st.done or {}, st.pending or 0
local function save() writeTable(STATE, st) end

local log, logged = {}, 0
local function say(text)
  logged = logged + 1
  log[#log + 1] = { n = logged, time = os.date("%H:%M"), text = text }
  if #log > 100 then table.remove(log, 1) end
  print(text)
end

-- Every move of the robot, for the page "Robot" in the app.
local steps, stepped = {}, 0
local function step(text)
  local s = steps[#steps]
  if s and s.text == text then s.times, s.time = s.times + 1, os.date("%H:%M") return end
  stepped = stepped + 1
  steps[#steps + 1] = { n = stepped, time = os.date("%H:%M"), text = text, times = 1 }
  if #steps > 40 then table.remove(steps, 1) end
end

---------------------------------------------------------------- item data: gzip, then NBT
local floor, byte, char = math.floor, string.byte, string.char
local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEXT  = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DBASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DEXT  = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local function gunzip(s)
  if byte(s, 1) ~= 31 or byte(s, 2) ~= 139 then error("item data is not gzip", 0) end
  local flags, pos = byte(s, 4), 11
  if floor(flags / 4) % 2 == 1 then pos = pos + 2 + byte(s, pos) + 256 * byte(s, pos + 1) end
  if floor(flags / 8) % 2 == 1 then pos = s:find("\0", pos, true) + 1 end
  if floor(flags / 16) % 2 == 1 then pos = s:find("\0", pos, true) + 1 end
  if floor(flags / 2) % 2 == 1 then pos = pos + 2 end

  local hold, have, out, n = 0, 0, {}, 0
  local function bits(count)
    while have < count do
      hold = hold + (byte(s, pos) or error("item data is cut off", 0)) * 2 ^ have
      pos, have = pos + 1, have + 8
    end
    local p = 2 ^ count
    local v = hold % p
    hold, have = floor(hold / p), have - count
    return floor(v)
  end
  local function tree(lens, first, last)
    local count, offs, syms = {}, { [1] = 0 }, {}
    for i = 0, 15 do count[i] = 0 end
    for i = first, last do count[lens[i]] = count[lens[i]] + 1 end
    count[0] = 0
    for i = 1, 14 do offs[i + 1] = offs[i] + count[i] end
    for i = first, last do
      local l = lens[i]
      if l > 0 then syms[offs[l]] = i - first offs[l] = offs[l] + 1 end
    end
    return function()
      local code, start, index = 0, 0, 0
      for l = 1, 15 do
        code = code + bits(1)
        if code - count[l] < start then return syms[index + code - start] end
        index, start = index + count[l], (start + count[l]) * 2
        code = code * 2
      end
      error("item data is broken", 0)
    end
  end
  local function blocks(lit, dist)
    while true do
      local sym = lit()
      if sym < 256 then n = n + 1 out[n] = char(sym)
      elseif sym == 256 then return
      else
        local len = LBASE[sym - 256] + bits(LEXT[sym - 256])
        local d = dist() + 1
        local back = DBASE[d] + bits(DEXT[d])
        for _ = 1, len do n = n + 1 out[n] = out[n - back] end
      end
    end
  end
  repeat
    local last, kind = bits(1), bits(2)
    if kind == 0 then
      hold, have = 0, 0
      local len = byte(s, pos) + 256 * byte(s, pos + 1)
      for i = pos + 4, pos + 3 + len do n = n + 1 out[n] = s:sub(i, i) end
      pos = pos + 4 + len
    elseif kind == 1 then
      local l, d = {}, {}
      for i = 0, 287 do l[i] = i < 144 and 8 or i < 256 and 9 or i < 280 and 7 or 8 end
      for i = 0, 29 do d[i] = 5 end
      blocks(tree(l, 0, 287), tree(d, 0, 29))
    elseif kind == 2 then
      local nl, nd, nc = bits(5) + 257, bits(5) + 1, bits(4) + 4
      local c = {}
      for i = 0, 18 do c[i] = 0 end
      for i = 1, nc do c[ORDER[i]] = bits(3) end
      local code, l, i = tree(c, 0, 18), {}, 0
      while i < nl + nd do
        local sym = code()
        local value, times = sym, 1
        if sym == 16 then value, times = l[i - 1], 3 + bits(2)
        elseif sym == 17 then value, times = 0, 3 + bits(3)
        elseif sym == 18 then value, times = 0, 11 + bits(7) end
        for _ = 1, times do l[i] = value i = i + 1 end
      end
      blocks(tree(l, 0, nl - 1), tree(l, nl, nl + nd - 1))
    else error("item data is broken", 0) end
  until last == 1
  return table.concat(out)
end

local function nbt(s)
  local pos = 1
  local function int(size)
    local v = 0
    for i = pos, pos + size - 1 do v = v * 256 + byte(s, i) end
    pos = pos + size
    return v >= 256 ^ size / 2 and size < 8 and v - 256 ^ size or v
  end
  local function str()
    local len = byte(s, pos) * 256 + byte(s, pos + 1)
    pos = pos + 2 + len
    return s:sub(pos - len, pos - 1)
  end
  local value
  local function compound()
    local t = {}
    while true do
      local kind = byte(s, pos) or error("item data is cut off", 0)
      pos = pos + 1
      if kind == 0 then return t end
      local key = str()
      t[key] = value(kind)
    end
  end
  function value(kind)
    if kind == 1 then return int(1) elseif kind == 2 then return int(2) elseif kind == 3 then return int(4)
    elseif kind == 4 then return int(8)
    elseif kind == 5 then pos = pos + 4 return 0 elseif kind == 6 then pos = pos + 8 return 0
    elseif kind == 7 then local n = int(4) pos = pos + n return {}
    elseif kind == 8 then return str()
    elseif kind == 9 then
      local of, t = byte(s, pos), {}
      pos = pos + 1
      for i = 1, int(4) do t[i] = value(of) end
      return t
    elseif kind == 10 then return compound()
    elseif kind == 11 then local n = int(4) pos = pos + 4 * n return {} end
    error("item data has an unknown part", 0)
  end
  pos = 2
  str()
  return compound()
end

---------------------------------------------------------------- bees and genes
local SPECIES, LIFESPAN, FERTILITY, TEMP, NOCTURNAL, HUMID, RAIN, CAVE, FLOWERS = 0, 2, 3, 4, 5, 7, 8, 9, 10

local known, knownCount = {}, 0                  -- item data -> genes, unpacking costs time
local pairsSeen = {}                             -- equal gene pairs share one table, that saves much memory
local function genePair(a, b)
  local key = tostring(a) .. "|" .. tostring(b)
  local p = pairsSeen[key] or { a, b }
  pairsSeen[key] = p
  return p
end
local function genesOf(tag)
  local g = known[tag]
  if g then return g end
  local data = nbt(gunzip(tag))
  g = { gen = data.GEN or 0, natural = data.NA ~= 0 }
  local list = type(data.Genome) == "table" and data.Genome.Chromosomes
  if list then
    g.bee = {}
    for _, c in ipairs(list) do g.bee[c.Slot or 0] = genePair(c.UID0, c.UID1) end
    if not g.bee[SPECIES] then g.bee = nil end
  end
  if type(data.samples) == "table" then
    g.template, g.root = {}, data.species
    for _, x in ipairs(data.samples) do g.template[x.chromosome or 0] = x.allele end
  end
  if knownCount > 200 then known, knownCount, pairsSeen = {}, 0, {} end
  known[tag], knownCount = g, knownCount + 1
  return g
end

local hidden                                     -- the server does not show item data
local function read(stack)
  if type(stack) ~= "table" or not stack.name or (stack.size or 0) < 1 then return nil end
  local b = { label = stack.label, name = tostring(stack.name):lower(), size = stack.size, damage = stack.damage, tag = stack.tag, most = stack.maxSize or 64 }
  for _, kind in ipairs({ "princess", "queen", "drone" }) do
    if b.name:find("bee" .. kind, 1, true) then b.kind = kind end
  end
  if b.kind or b.name:find("genetemplate", 1, true) then
    if stack.hasTag and not stack.tag then hidden = true
    elseif stack.tag then
      local ok, g = pcall(genesOf, stack.tag)
      if ok then b.g, b.gen, b.natural, b.template, b.root = g.bee, g.gen, g.natural, g.template, g.root
      else b.broken = g end
    end
  end
  if b.kind and not b.g then b.bad, b.kind = b.kind, nil end   -- a bee without genes is left alone
  return b
end

local function speciesName(b) return (tostring(b.label):match("^(.*)%s+%S+$") or tostring(b.label)) end
local function pure(b) return b.g[SPECIES][1] == b.g[SPECIES][2] and b.g[SPECIES][1] or nil end
-- how many of the two species genes are the wanted one
local function has(b, uid) return (b.g[SPECIES][1] == uid and 1 or 0) + (b.g[SPECIES][2] == uid and 1 or 0) end

local template                                   -- chromosome -> gene, read from the item in the imprinter
local function matches(b)
  local n, of = 0, 0
  for c, gene in pairs(template or {}) do
    of = of + 2
    local mine = b.g[c]
    if mine then n = n + (mine[1] == gene and 1 or 0) + (mine[2] == gene and 1 or 0) end
  end
  return n, of
end
local function templated(b) local n, of = matches(b) return of > 0 and n == of end
local function perfect(b, uid) return has(b, uid) == 2 and templated(b) end

local DOMINANT = { Up1 = true, Down1 = true, Both1 = true }
local function tolerance(b, chromosome)          -- the gene that counts, e.g. "Both", 2
  local g = b.g[chromosome]
  if not g then return "None", 0 end
  local a, z = tostring(g[1]):match("tolerance(%w+)$") or "None", tostring(g[2]):match("tolerance(%w+)$") or "None"
  local active = DOMINANT[a] and a or DOMINANT[z] and z or a
  local way, n = active:match("^(%a+)(%d)$")
  return way or "None", tonumber(n) or 0
end

---------------------------------------------------------------- the machines around the robot
local BOTTOM, TOP, FRONT = 0, 1, 3
local place, heading, apiarySide, problems = {}, 0, nil, {}      -- place: name -> { side, turn }
local lookedAt = -100

local function turnTo(turn)
  while heading ~= turn do
    local left = (turn - heading) % 4 == 3
    local ok, why = bot.turn(not left)           -- a turn that did not happen must not be counted
    if not ok then error("the robot cannot turn: " .. tostring(why or "no energy, check the charger"), 0) end
    heading = (heading + (left and 3 or 1)) % 4
  end
end
local function face(what)
  local p = place[what] or error("no " .. what .. " next to the robot", 0)
  if p.side == FRONT and heading ~= p.turn then
    step("turns to the " .. what)
    turnTo(p.turn)
  end
  return p.side
end

local function whatIs(side)
  local size = inv.getInventorySize(side)
  if type(size) ~= "number" then return nil end
  local name = tostring((inv.getInventoryName(side))):lower()
  local function kind()
  if name:find("trash") then return "trash can" end
  if name:find("imprint") then return "imprinter" end
  if name:find("blockmachines") then return size >= 20 and "apiary" or nil end
  if name:find("interface") then return nil end
  if name:find("acclimat") or size == 12 and not name:find("chest") then return "acclimatiser" end
  if size == 4 and name:find("gendustry") then return "imprinter" end
  if size >= 9 then return "chest" end
  end
  return kind(), name, size
end

local AUTOMATION = 32215
local WHERE = { [0] = "front", "right", "back", "left" }         -- as the robot looked when the program started
local sides, houses, looks = {}, 0, 0                            -- what the last look found, looks without success
local function look()
  lookedAt, looks = computer.uptime(), looks + 1
  step("looks at all six sides")
  local found = {}
  sides = {}
  local function add(side, turn)
    local what, name, size = whatIs(side)
    local where = side == BOTTOM and "below" or side == TOP and "above" or WHERE[turn]
    sides[#sides + 1] = { where = where, name = name and name:sub(1, 60), size = size, what = what, extra = what and found[what] and true or nil }
    if what and not found[what] then found[what] = { side = side, turn = turn } end
  end
  add(BOTTOM) add(TOP)
  for turn = 0, 3 do turnTo(turn) add(FRONT, turn) end
  place, problems, apiarySide = found, {}, nil
  local count = 0
  for side = 0, 5 do                             -- the beekeeper upgrade counts sides by compass
    local _, none = keeper.canWork(side)
    if not none then count, apiarySide = count + 1, side end
  end
  houses = count
  local function check(ok, text) if not ok then problems[#problems + 1] = text end end
  check(found.chest, "no chest next to the robot")
  check(found.imprinter, "no Genetic Imprinter next to the robot")
  check(found.apiary and count > 0, "no Industrial Apiary next to the robot")
  check(count < 2, count .. " bee houses touch the robot, only one may")
  if found.apiary and count == 1 then
    for i = 1, 4 do
      local card = keeper.getIndustrialUpgrade(apiarySide, i)
      check(type(card) ~= "table" or card.damage ~= AUTOMATION, "take the Automation Upgrade out of the apiary, the bees must come out")
    end
  end
  if #problems == 0 then looks = 0 end
  return #problems == 0
end

---------------------------------------------------------------- moving things
local QUEENSLOT, DRONESLOT, OUT1, OUT9 = 6, 7, 12, 20             -- Industrial Apiary
local TEMPLATE, LABWARE, INPUT, OUTPUT = 1, 2, 3, 4               -- Genetic Imprinter
local A_IN, A_BEE, A_ITEM1, A_ITEM3, A_OUT1, A_OUT4 = 1, 5, 6, 8, 9, 12   -- Acclimatiser

local function hand(slot) return bot.count(slot) > 0 and read(inv.getStackInInternalSlot(slot)) or nil end
local function freeSlot()
  for i = 1, bot.inventorySize() do if bot.count(i) == 0 then return i end end
  error("the robot is full, the chest takes nothing", 0)
end
local function peek(what, slot) return read(inv.getStackInSlot(face(what), slot)) end
-- take from a slot into an empty robot slot; returns that slot
local chest, chestSize, chestOld = {}, 0, true
local function grab(what, slot, count)
  local side, into = face(what), freeSlot()
  bot.select(into)
  local _, why = inv.suckFromSlot(side, slot, count or 64)
  local n = bot.count(into)
  step(n > 0 and ("takes %d%s from the %s, slot %d"):format(n, what == "chest" and chest[slot] and " " .. tostring(chest[slot].label) or "", what, slot) or
    ("could NOT take from the %s, slot %d%s"):format(what, slot, why and ": " .. tostring(why) or ""))
  return n > 0 and into or nil
end
local function give(what, slot, from, count)
  local side, before = face(what), bot.count(from)
  bot.select(from)
  local _, why = inv.dropIntoSlot(side, slot, count or 64)
  local n = before - bot.count(from)
  step(n > 0 and ("puts %d into the %s, slot %d"):format(n, what, slot) or
    ("the %s did NOT take it, slot %d%s"):format(what, slot, why and ": " .. tostring(why) or ""))
  return n
end

local function eachStack(side)
  local ok, all = pcall(inv.getAllStacks, side)
  if ok and all then return all end
  local i, size = 0, inv.getInventorySize(side) or 0
  return function() i = i + 1 if i <= size then return inv.getStackInSlot(side, i) or {} end end
end
local function scan()
  if not chestOld then return end
  local side, i = face("chest"), 0
  chest = {}
  for stack in eachStack(side) do
    i = i + 1
    chest[i] = read(stack)
  end
  chestSize, chestOld = i, false
end
local function room()
  local n = 0
  for i = 1, chestSize do if not chest[i] then n = n + 1 end end
  return n
end

-- Finished bees go to the end of the chest, everything else to the start.
local function store(slot)
  scan()
  local b = hand(slot)
  if not b then return true end
  local side = face("chest")
  bot.select(slot)
  chestOld = true
  if b.kind and pure(b) and templated(b) then
    for i = chestSize, 1, -1 do
      local c = chest[i]
      if bot.count(slot) == 0 then return true end
      if c and c.tag == b.tag and c.name == b.name and c.size < 64 then inv.dropIntoSlot(side, i, 64) end
    end
    for i = chestSize, 1, -1 do
      if bot.count(slot) == 0 then return true end
      if not chest[i] then inv.dropIntoSlot(side, i, 64) end
    end
  end
  if bot.count(slot) > 0 then bot.drop(side, 64) end
  step(bot.count(slot) == 0 and ("%d %s into the chest"):format(b.size, b.label) or "the chest did NOT take " .. b.label)
  return bot.count(slot) == 0
end
local function throwAway(slot, why)
  local b = hand(slot)
  if not place["trash can"] or not b then return store(slot) end
  bot.select(slot)
  bot.drop(face("trash can"), 64)
  if bot.count(slot) > 0 then return store(slot) end
  step(("%d %s into the trash can"):format(b.size, b.label))
  if why then say(("trash: %d %s (%s)"):format(b.size, b.label, why)) end
  return true
end

---------------------------------------------------------------- what the chest holds
local COMMON = {}
for name in ("Forest Meadows Modest Tropical Wintry Marshy Common Cultivated"):gmatch("%S+") do COMMON["forestry.species" .. name] = true end

local library = {}                               -- uid -> { name, ready, drones, queens, princesses }
local function count()
  library = {}
  for _, b in pairs(chest) do
    local uid = b.kind and b.kind ~= "queen" and pure(b)
    if uid then
      local l = library[uid] or { name = speciesName(b), ready = 0, drones = 0, princess = 0, readyPrincess = 0 }
      library[uid] = l
      local field = b.kind == "drone" and (templated(b) and "ready" or "drones") or templated(b) and "readyPrincess" or "princess"
      l[field] = l[field] + b.size
    end
  end
end

local function find(test)                        -- the best stack in the chest: test returns a score or nil
  local best, top
  for i = 1, chestSize do
    local s = chest[i] and test(chest[i])
    if s and (not top or s > top) then best, top = i, s end
  end
  return best, top
end

-- The last princess of a bee that waits for its turn is not given to another bee.
local function needed(uid)
  local l = library[uid]
  if not l or l.princess + l.readyPrincess > 1 then return false end
  if cfg.auto and l.drones + l.ready > 0 then return true end
  for _, q in ipairs(st.queue) do if q.uid == uid then return true end end
  return false
end

local function princessFor(uid)
  return find(function(b)
    if b.kind ~= "princess" or not b.natural and b.gen >= 96 then return end   -- very old ignoble lines can die out
    local n = has(b, uid)
    local good, of = matches(b)
    local natural = b.natural and 0.5 or 0
    if n > 0 then return n * 1000 + good + natural end
    if st.job and st.job.uid == uid and b.tag == st.line then return 500 + good end     -- a mutation took the species away
    if cfg.donors == "own" or not pure(b) or of > 0 and good == of then return end
    if cfg.donors == "common" and not COMMON[pure(b)] or needed(pure(b)) then return end
    return good + natural
  end)
end

---------------------------------------------------------------- status for the app
local status, problem, progress = "starting", nil, nil
local function show(text, bad) status, problem = text, bad or nil end

---------------------------------------------------------------- imprinter
local pendingSince, pendingLast, warning = 0, nil, nil

local function wantedDrones(uid)
  local low = template and tostring(template[FERTILITY]):find("fertilityLow", 1, true)
  return low and math.min(cfg.drones, 2) or cfg.drones            -- 1 drone per queen: breeding cannot make more
end

-- Reads the template and puts one in when the slot is empty. nil + reason when it cannot be used.
local function readTemplate()
  local t = peek("imprinter", TEMPLATE)
  if not t then
    scan()
    local at = find(function(b) return b.template and next(b.template) and 1 end)
    if at then
      local slot = grab("chest", at, 1)
      chestOld = true
      if slot then
        give("imprinter", TEMPLATE, slot, 1)
        if bot.count(slot) > 0 then store(slot) end
        t = peek("imprinter", TEMPLATE)
      end
    end
  end
  if hidden then return nil, "the server hides item data: allowItemStackNBTTags must be true in OpenComputers.cfg" end
  if not t then return nil, "put a gene template into the imprinter" end
  if not t.template or not next(t.template) then return nil, "the template in the imprinter is empty" end
  if t.root and t.root ~= "rootBees" then return nil, "the template is not for bees" end
  if t.template[SPECIES] then return nil, "the template has a SPECIES gene, every bee would become that one. Use a template without it" end
  template = t.template
  return true
end

local function labware(need)                     -- how much lies in the imprinter after filling up
  local in_ = peek("imprinter", LABWARE)
  local n = in_ and in_.size or 0
  while n < need do
    scan()
    local at = find(function(b) return b.name:find("labware", 1, true) and 1 end)
    if not at then break end
    local slot = grab("chest", at, need - n)
    chestOld = true
    if not slot then break end
    local put = give("imprinter", LABWARE, slot)
    if bot.count(slot) > 0 then store(slot) end
    if put == 0 then break end
    n = n + put
  end
  return n
end

local remember
local function imprint(at, wanted)
  local b = chest[at]
  local ok, why = readTemplate()
  if not ok then show(why, why) return false end
  if peek("imprinter", INPUT) then show("the imprinter is busy") return false end
  local n = math.min(wanted, b.size)
  local have = labware(n)
  if have == 0 then show("no Labware", "no Labware in the chest or the imprinter") return false end
  scan()
  if not chest[at] or chest[at].tag ~= b.tag then return true end           -- the chest changed, look again
  local slot = grab("chest", at, math.min(n, have))
  chestOld = true
  if not slot then return false end
  local put = give("imprinter", INPUT, slot)
  if bot.count(slot) > 0 then store(slot) end
  if put == 0 then show("the imprinter does not take " .. b.label, "the imprinter does not take " .. b.label) return false end
  st.pending, pendingSince, pendingLast = st.pending + put, computer.uptime(), nil
  save()
  say(("imprinting %d %s"):format(put, b.label))
  return true
end

local function emptyImprinter()
  warning = nil
  local out = peek("imprinter", OUTPUT)
  if out then
    local slot = grab("imprinter", OUTPUT)
    if slot then
      st.pending = math.max(0, st.pending - bot.count(slot))
      pendingSince = computer.uptime()
      save()
      if out.kind then
        if out.kind == "drone" and st.job and has(out, st.job.uid) == 1 then
          scan()
          remember(out)
        end
        store(slot)
      else say("a princess died in the imprinter") throwAway(slot) end
    end
  elseif st.pending > 0 then
    local waiting = peek("imprinter", INPUT)
    local n = waiting and waiting.size or 0
    if n ~= pendingLast then pendingLast, pendingSince = n, computer.uptime() end
    if computer.uptime() - pendingSince > 600 then
      if n == 0 then say("the imprinter is empty, bees are missing") st.pending = 0 save()
      else warning = "the imprinter does nothing: power, Labware, template?" end
    end
  end
end

---------------------------------------------------------------- acclimatiser
-- It changes the tolerance of a bee that cannot live here. A bee only comes out when none of the items
-- inside can change her any more, so the robot decides by the items it leaves in.
local ITEMS = {
  hot  = { "minecraft:blaze_rod" },
  cold = { "minecraft:ice", "minecraft:snowball" },
  wet  = { "canwater", "refractorywater", "waxcapsulewater" },
  dry  = { "minecraft:sand" },
}
local function isItem(b, what)
  for _, name in ipairs(ITEMS[what]) do
    if b.name == name and b.damage == 0 or not name:find(":") and b.name:find(name, 1, true) then return true end
  end
end
local function chestItems(what)                  -- also without an acclimatiser
  local n = 0
  for _, b in pairs(chest) do if isItem(b, what) then n = n + b.size end end
  return n
end
local function needs(b)                          -- which tolerance is still too small
  local way, n = tolerance(b, TEMP)
  local way2, n2 = tolerance(b, HUMID)
  return not (way == "Both" and n >= 5), not (way2 == "Both" and n2 >= 2)
end

local function setItems(plan)                    -- exactly these item kinds, one per slot
  local want = {}
  for _, what in ipairs(plan) do want[what] = true end
  local free = {}
  for i = A_ITEM1, A_ITEM3 do
    local b, keep = peek("acclimatiser", i), nil
    if b then
      for what in pairs(want) do if isItem(b, what) then keep = what end end
      if not keep then
        local slot = grab("acclimatiser", i)
        if slot then store(slot) end
        if not peek("acclimatiser", i) then free[#free + 1] = i end
      else
        want[keep] = nil
        if b.size < math.min(16, b.most / 2) then
          scan()
          local at = find(function(c) return c.tag == b.tag and c.name == b.name and c.damage == b.damage and 1 end)
          local slot = at and grab("chest", at, 64 - b.size)
          if slot then
            chestOld = true
            give("acclimatiser", i, slot)
            if bot.count(slot) > 0 then store(slot) end
          end
        end
      end
    else free[#free + 1] = i end
  end
  local missing
  for what in pairs(want) do
    scan()
    local at, into = find(function(c) return isItem(c, what) and c.size end), table.remove(free)
    local slot = at and into and grab("chest", at, 64)
    if slot then
      chestOld = true
      give("acclimatiser", into, slot)
      if bot.count(slot) > 0 then store(slot) end
    else missing = what end
  end
  return missing
end

local NAMES = { hot = "Blaze Rods", cold = "Ice or Snowballs", wet = "Water Cans", dry = "Sand" }
-- The queen is out of the apiary and has to get tolerance. Returns true when she is back in the robot's hands.
local function acclimatise()
  local a = st.acclimatise
  for i = A_OUT1, A_OUT4 do
    local b = peek("acclimatiser", i)
    if b then
      local slot = grab("acclimatiser", i)
      if slot then
        if b.kind ~= "queen" then store(slot) return end
        local temp, humid = needs(b)
        if a.step == "temperature" and humid and a.humid then
          a.step = "humidity"
          setItems({ "wet", "dry" })             -- first: with the old items she would come right out again
          give("acclimatiser", A_IN, slot)
          if bot.count(slot) == 0 then save() return end
        end
        say(b.label .. " can stand more climates now")
        st.acclimatise = nil
        save()
        return true
      end
    end
  end
  local b = peek("acclimatiser", A_BEE)
  if not b then
    local waiting
    for i = A_IN, A_IN + 3 do waiting = waiting or peek("acclimatiser", i) end
    if not waiting then
      a.lost = (a.lost or 0) + 1
      if a.lost > 20 then say("no queen in the acclimatiser any more") st.acclimatise = nil st.busy = nil save() end
    end
    return
  end
  a.lost = nil
  local temp, humid = needs(b)
  local missing
  if a.step == "temperature" and temp then missing = setItems({ "hot", "cold" })
  elseif a.step == "temperature" then missing = setItems({ "hot" })                  -- done: hot changes nothing now
  elseif humid then missing = setItems({ "wet", "dry" })
  elseif not temp then missing = setItems({ "hot" })
  else missing = setItems({}) end                                                    -- see the note in startAcclimatise
  local way, n = tolerance(b, a.step == "temperature" and TEMP or HUMID)
  show(("acclimatising the queen: %s tolerance %s %d"):format(a.step, way, n),
    missing and "the acclimatiser needs " .. NAMES[missing] .. " in the chest")
end

local function startAcclimatise(q)
  if not place.acclimatiser or not q.g then return end
  scan()
  local function have(what)
    local n = chestItems(what)
    for i = A_ITEM1, A_ITEM3 do
      local b = peek("acclimatiser", i)
      if b and isItem(b, what) then n = n + b.size end
    end
    return n
  end
  local temp, humid = needs(q)
  -- Humidity alone can only be stopped by Blaze Rods on a bee with full temperature tolerance, so temperature
  -- always comes first.
  local step = temp and "temperature" or humid and "humidity"
  if not step then return end
  if have("hot") < 32 or temp and have("cold") < 32 then               -- snow works five times less often than ice
    return nil, "she may need another climate: put 128 Blaze Rods and 64 Ice (or 256 Snowballs) into the chest"
  end
  humid = humid and have("wet") >= 16 and have("dry") >= 16
  if step == "humidity" and not humid then
    return nil, "she may need another humidity: put 64 Water Cans and 128 Sand into the chest"
  end
  local slot = freeSlot()
  st.acclimatise = { step = step, humid = humid }
  save()
  bot.select(slot)
  keeper.swapQueen(apiarySide)
  local b = hand(slot)
  if not b then st.acclimatise = nil save() return end
  -- the items first: with nothing inside, a bee would never be let out again
  setItems(step == "temperature" and { "hot", "cold" } or { "wet", "dry" })
  if give("acclimatiser", A_IN, slot) == 0 then st.acclimatise = nil save() return end
  say(b.label .. " does not start: she gets more tolerance in the acclimatiser")
  return true
end

---------------------------------------------------------------- apiary
local function keepDrone(b, uid)                 -- is a young drone worth its place?
  if not place["trash can"] then return true end
  local mine = uid and library[uid] or { ready = 0, drones = 0 }
  local spare = mine.ready + mine.drones
  if uid and has(b, uid) == 2 then
    if templated(b) then return mine.ready < cfg.drones + 8 end
    return mine.ready < 4 and spare < 8          -- only as a reserve for the imprinter
  end
  if uid and has(b, uid) == 1 then
    local n = 0
    for _, c in pairs(chest) do if c.kind == "drone" and has(c, uid) == 1 then n = n + c.size end end
    return spare < 3 and n < 6
  end
  return pure(b) and not library[pure(b)]        -- a mutation you do not have yet
end

-- Drones made on the way are remembered by their item data. When the bee is finished they are thrown away,
-- so nothing you put into the chest yourself is ever touched.
function remember(b)
  for _, c in pairs(chest) do if c.tag == b.tag then return end end
  st.made = st.made or {}
  for _, tag in ipairs(st.made) do if tag == b.tag then return end end
  st.made[#st.made + 1] = b.tag
  save()
end

local function emptyApiary()
  local any = false
  for i = OUT1, OUT9 do
    local b = peek("apiary", i)
    if b then
      any = true
      local slot = grab("apiary", i)
      if not slot then error("cannot take bees out of the apiary: turn its front away from the robot", 0) end
      scan()
      count()
      if b.kind == "drone" and st.busy and not st.foreign and not peek("apiary", QUEENSLOT) then
        -- princess and drones come out together, but maybe just after the robot looked into the first slots
        local princess
        for k = OUT1, OUT9 do
          local c = peek("apiary", k)
          princess = princess or c and c.kind == "princess"
        end
        if not princess then
          say("the queen left no princess, she was too old")
          st.busy = nil
          save()
        end
      end
      if b.kind == "princess" then
        -- every young princess is one generation older than her mother
        if peek("apiary", QUEENSLOT) or st.motherGen and b.gen ~= st.motherGen + 1 then
          st.foreign = true                      -- from a queen that was here before; ours starts now
        else
          st.busy, st.foreign, st.motherGen = nil, nil, nil
          st.gens, st.line = (st.gens or 0) + 1, b.tag
        end
        save()
        store(slot)
      elseif b.kind == "drone" and st.job and not keepDrone(b, st.job.uid) then throwAway(slot)
      elseif b.kind == "queen" then return true          -- she goes back in with the next look at the hands
      elseif b.kind == "drone" and st.job and has(b, st.job.uid) > 0 and not perfect(b, st.job.uid) then
        remember(b)
        store(slot)
      elseif not b.kind and not b.bad and (cfg.products == "trash" or room() < 15) then throwAway(slot)
      else store(slot) end
    end
  end
  return any
end

-- Upgrade cards from the chest for a queen that does not start. The apiary tells nobody why, so the genes say
-- what can be wrong. st.cards = the cards the robot put in itself; the player's own are never touched.
local LIGHT, SEAL, SKY, UNLIGHT, POLLEN = 32211, 32222, 32227, 32231, 32218
local CARDNAME = { [LIGHT] = "Light", [SEAL] = "Seal", [SKY] = "Open Sky", [UNLIGHT] = "Night" }
local function always(q, chromosome)             -- both genes say True
  local g = q.g and q.g[chromosome]
  return g ~= nil and tostring(g[1]):find("True") ~= nil and tostring(g[2]):find("True") ~= nil
end
local function cardOf(b) return b and b.name:find("metaitem.03", 1, true) and b.damage or nil end
local function installed()
  local list, free = {}, 0
  for i = 1, 4 do
    local card = keeper.getIndustrialUpgrade(apiarySide, i)
    if type(card) == "table" and card.damage then list[card.damage] = i else free = free + 1 end
  end
  for i = #(st.cards or {}), 1, -1 do if not list[st.cards[i]] then table.remove(st.cards, i) end end
  return list, free
end
local function takeCard(id, list)
  local slot = freeSlot()
  bot.select(slot)
  keeper.removeIndustrialUpgrade(apiarySide, list[id], 1)
  for i, mine in ipairs(st.cards) do if mine == id then table.remove(st.cards, i) break end end
  save()
  if bot.count(slot) == 0 then return false end
  step("takes the " .. CARDNAME[id] .. " Upgrade out of the apiary")
  store(slot)
  return true
end
-- Puts one card into the apiary. Returns true, or false and why not.
local function putCard(id, wanted)
  local list, free = installed()
  if list[id] then return false end
  scan()
  local at = find(function(b) return cardOf(b) == id and 1 end)
  if not at then return false, "chest" end
  local rival = id == LIGHT and UNLIGHT or id == UNLIGHT and LIGHT
  for _, mine in ipairs({ table.unpack(st.cards or {}) }) do    -- the opposite, or one this queen does not need
    if mine == rival or free == 0 and not wanted[mine] and not (rival and list[rival]) then
      if takeCard(mine, list) then list[mine], free = nil, free + 1 end
    end
  end
  if rival and list[rival] then return false, "rival" end
  if free == 0 then return false, "slot" end
  scan()
  at = find(function(b) return cardOf(b) == id and 1 end)
  local slot = at and grab("chest", at, 1)
  chestOld = true
  if not slot then return false, "chest" end
  st.cards = st.cards or {}
  st.cards[#st.cards + 1] = id
  save()
  bot.select(slot)
  keeper.addIndustrialUpgrade(apiarySide, 1)
  if bot.count(slot) == 0 then                   -- OpenComputers may leave an empty stack behind; moving it removes it
    for i = 1, bot.inventorySize() do
      if i ~= slot and bot.count(i) == 0 then pcall(bot.transferTo, i, 1) break end
    end
    say(CARDNAME[id] .. " Upgrade put into the apiary")
    return true
  end
  table.remove(st.cards)
  save()
  store(slot)
  return false, "slot"
end

local FLOWER = { flowersvanilla = "flowers", flowersnether = "nether wart", flowerscacti = "a cactus", flowersmushrooms = "mushrooms",
  flowersend = "a dragon egg", flowersjungle = "vines or fern", flowerssnow = "flowers", flowerswheat = "wheat",
  flowersgourd = "a pumpkin or melon stem", water = "a lily pad", sugar = "sugar cane", rock = "stone", book = "a bookshelf",
  dead = "a dead bush", redstone = "a redstone torch", wood = "a log", leaves = "leaves", sapling = "a sapling", fruit = "fruit leaves",
  flowerbookshelf = "a bookshelf" }
local function flowerOf(q)
  local gene = q.g and q.g[FLOWERS] and tostring(q.g[FLOWERS][1]):match("([^%.]+)$") or "?"
  local name = FLOWER[gene:lower()]
  return name and ("%s (%s)"):format(name, gene) or gene
end

local seenTag, seenAt, triedCards, lacking = nil, 0, {}, {}
local function watchQueen(q)                     -- a bee sits in the queen slot: is that normal?
  local key = q.kind .. tostring(q.tag)
  if key ~= seenTag then seenTag, seenAt, triedCards, lacking = key, computer.uptime(), {}, {} end
  local waits = computer.uptime() - seenAt
  st.busy = st.busy or computer.uptime()
  if waits < 75 then show("the apiary starts") return end
  if q.kind == "princess" then
    if peek("apiary", DRONESLOT) then
      show("the apiary does not start", "the apiary does not start: power? switched off? another queen still inside?")
    else                                         -- a princess alone: not our pair
      local slot = freeSlot()
      bot.select(slot)
      keeper.swapQueen(apiarySide)
      store(slot)
    end
    return
  end
  local hour = os.date("*t")
  hour = hour.hour + hour.min / 60
  local night = hour < 5.5 or hour > 18.4
  local owl = always(q, NOCTURNAL)
  -- what her genes do not cover, the likely one first
  local order = {}
  if not owl and night then order[1] = LIGHT end
  if not always(q, CAVE) then order[#order + 1] = SKY end
  if not always(q, RAIN) then order[#order + 1] = SEAL end
  if not owl and not night then order[#order + 1] = LIGHT order[#order + 1] = UNLIGHT end     -- a dark place; a bee of the night
  local wanted = {}
  for _, id in ipairs(order) do wanted[id] = true end
  if computer.uptime() - (triedCards.at or -100) < 10 then show("trying an upgrade card for the queen") return end
  for _, id in ipairs(order) do
    if not triedCards[id] then
      triedCards[id] = true
      local done, why = putCard(id, wanted)
      lacking[id] = why
      if done then
        triedCards.at = computer.uptime()
        show("trying an upgrade card for the queen")
        return
      end
    end
  end
  local cards = installed()
  if night and not owl and not cards[LIGHT] and waits < 900 then
    show("the queen sleeps until morning, a Light Upgrade in the chest would wake her")
    return
  end
  local started, missing = startAcclimatise(q)
  if started then return end
  local maybe = { "she needs " .. flowerOf(q) .. " near the apiary" }
  if not owl and not cards[LIGHT] and not cards[UNLIGHT] then maybe[#maybe + 1] = night and "it is night (Light Upgrade)" or "it is dark, or she works at night only (Light or Night Upgrade)" end
  if not always(q, CAVE) and not cards[SKY] then maybe[#maybe + 1] = "no open sky (Open Sky Upgrade)" end
  if not always(q, RAIN) and not cards[SEAL] then maybe[#maybe + 1] = "rain (Seal Upgrade)" end
  local temp, humid = needs(q)
  if missing then maybe[#maybe + 1] = missing
  elseif temp or humid then maybe[#maybe + 1] = "wrong climate" end
  local full
  for _, why in pairs(lacking) do full = full or why == "slot" end
  show("the queen does not work", ("the queen does not work: %s%s"):format(table.concat(maybe, ", or "), full and ". No upgrade slot is free" or ""))
end

---------------------------------------------------------------- jobs
local skip = {}                                  -- uid -> { why, until }
local function finish(note)
  local job, l = st.job, library[st.job.uid] or { ready = 0, readyPrincess = 0 }
  say(("DONE: %s, %d princess, %d drones, %d generations%s"):format(job.name, l.readyPrincess, l.ready, st.gens or 0, note or ""))
  st.done[job.uid] = true
  if place["trash can"] then
    local made = {}
    for _, tag in ipairs(st.made or {}) do made[tag] = true end
    for i = 1, chestSize do
      local b = chest[i]
      if b and b.kind == "drone" and not templated(b) and (made[b.tag] or cfg.oldDrones == "trash" and has(b, job.uid) == 2) then
        local slot = grab("chest", i)
        chestOld = true
        if slot then throwAway(slot, not made[b.tag] and "old genes") end
      end
    end
  end
  st.job, st.gens, st.line, st.made, progress = nil, nil, nil, nil, nil
  save()
end
local function giveUp(why)
  say(st.job.name .. ": " .. why)
  if st.job.auto then skip[st.job.uid] = { why = why, till = computer.uptime() + 600 }
  else table.insert(st.queue, 1, { uid = st.job.uid, name = st.job.name, why = why }) end      -- goes on when the bee is back
  st.job, st.gens, st.line, progress = nil, nil, nil, nil
  save()
end

local function cannot(uid)                       -- why this bee cannot be done now, nil = it can
  local l = library[uid]
  local p = princessFor(uid)
  if not l or l.ready + l.drones == 0 then return "needs a pure drone in the chest" end
  if not p then return "no princess" .. (cfg.donors == "own" and " of its own" or " (its own or a spare common one)") end
  if has(chest[p], uid) == 0 and l.ready + l.drones < 4 then return "no princess of its own, then it needs 4 drones" end
end

local function nextJob()
  for i, q in ipairs(st.queue) do
    local why = cannot(q.uid)
    q.why = why
    if not why then
      table.remove(st.queue, i)
      st.job, st.gens = { uid = q.uid, name = q.name }, 0
      st.line = nil
      save()
      return true
    end
  end
  if cfg.auto then
    local names = {}
    for uid, l in pairs(library) do
      local done = l.readyPrincess > 0 and (l.ready >= wantedDrones(uid) or st.done[uid])
      if not done and l.drones + l.ready > 0 and not (skip[uid] and skip[uid].till > computer.uptime()) and not cannot(uid) then
        -- a common princess is only taken from species that are not bees we still have to do
        names[#names + 1] = { uid = uid, name = l.name, own = l.princess + l.readyPrincess > 0 }
      end
    end
    table.sort(names, function(a, b)
      if a.own ~= b.own then return a.own end
      return a.name < b.name
    end)
    if names[1] then
      st.job, st.gens = { uid = names[1].uid, name = names[1].name, auto = true }, 0
      st.line = nil
      save()
      return true
    end
  end
end

local function mate(p, d)
  local princess, drone = chest[p], chest[d]
  local ps = grab("chest", p, 1)
  local ds = ps and grab("chest", d, 1)
  chestOld = true
  local a, b = ps and hand(ps), ds and hand(ds)
  if not (a and b and a.tag == princess.tag and b.tag == drone.tag and a.kind == "princess" and b.kind == "drone") then
    if ps then store(ps) end
    if ds then store(ds) end
    return true                                  -- somebody changed the chest, look again
  end
  if peek("apiary", QUEENSLOT) or peek("apiary", DRONESLOT) then store(ps) store(ds) return true end
  -- Through the normal slots the apiary notices them at once; the upgrade is the second way.
  give("apiary", DRONESLOT, ds, 1)
  if bot.count(ds) > 0 then bot.select(ds) keeper.swapDrone(apiarySide) end
  st.busy, st.motherGen = computer.uptime(), princess.gen
  save()
  give("apiary", QUEENSLOT, ps, 1)
  if bot.count(ps) > 0 then bot.select(ps) keeper.swapQueen(apiarySide) end
  if bot.count(ps) > 0 or bot.count(ds) > 0 then st.busy, st.motherGen = nil, nil save() error("the apiary does not take the bees", 0) end
  return true
end

local function work()                            -- the next step for the bee in st.job; false = nothing to do now
  local uid = st.job.uid
  local l = library[uid] or { ready = 0, drones = 0, princess = 0, readyPrincess = 0 }
  local want = wantedDrones(uid)
  local p = princessFor(uid)
  if not p then giveUp("no princess left") return true end
  local princess = chest[p]
  local good, of = matches(princess)
  good, of = good + has(princess, uid), of + 2
  progress = { good = good, of = of, drones = l.ready, want = want }
  local ready = perfect(princess, uid)
  if ready then
    if l.ready >= want then finish() return true end
    -- breeding brings nothing more: keep what there is
    if l.ready > (st.most or 0) then st.most, st.since = l.ready, st.gens end
    if l.ready > 0 and l.drones == 0 and st.pending == 0 and (st.gens or 0) - (st.since or 0) > 6 then
      st.most, st.since = nil, nil
      finish(", the drones do not get more")
      return true
    end
  else st.most, st.since = nil, nil end

  local plain = find(function(b) return b.kind == "drone" and has(b, uid) == 2 and not templated(b) and b.size end)
  if ready and plain and st.pending == 0 and imprint(plain, want - l.ready) then return true end
  local spare = princess.g and has(princess, uid) == 2 and l.princess >= 2
  if cfg.risk and not ready and spare and st.pending == 0 then return imprint(p, 1) end

  local d = find(function(b) return b.kind == "drone" and perfect(b, uid) and b.size end)
  if not d then
    if st.pending > 0 then show("waiting for the imprinter") return false end
    if plain then return imprint(plain, want) end
    -- only hybrids left: the one with the genes in, else imprint it first
    d = find(function(b) return b.kind == "drone" and has(b, uid) == 1 and templated(b) and 1 end)
    if not d then
      local half = find(function(b) return b.kind == "drone" and has(b, uid) == 1 and b.size end)
      if half then return imprint(half, 2) end
      giveUp("no drone left")
      return true
    end
  end
  return mate(p, d)
end

-- A crowded chest: the robot's own unfinished drones go, the worst first, the two best stacks stay.
local function makeRoom()
  if room() >= 5 or not place["trash can"] or not st.made then return end
  local made, list, uid = {}, {}, st.job and st.job.uid
  for _, tag in ipairs(st.made) do made[tag] = true end
  for i = 1, chestSize do
    local b = chest[i]
    if b and b.kind == "drone" and made[b.tag] and not templated(b) then
      list[#list + 1] = { at = i, value = (uid and has(b, uid) or 0) * 1000 + matches(b) * 10 + b.size / 64 }
    end
  end
  table.sort(list, function(a, b) return a.value < b.value end)
  local free, gone = room(), false
  for i = 1, #list - 2 do
    if free >= 8 then break end
    local slot = grab("chest", list[i].at)
    chestOld = true
    if slot then throwAway(slot) free, gone = free + 1, true end
  end
  return gone
end

-- Why there is nothing to do, in words.
local function idleReason()
  if #st.queue > 0 then return "waiting for bees" end
  local bee, hybrid
  for _, b in pairs(chest) do
    if b.bad then return "nothing to do: the genes of " .. b.label .. " cannot be read" end
    if b.kind then
      bee = true
      if b.kind ~= "queen" and not pure(b) then hybrid = b end
    end
  end
  if not bee then return "nothing to do: no bees in the chest" end
  if not next(library) then return "nothing to do: only hybrids in the chest, pure bees are needed" end
  if not cfg.auto then return "nothing to do: choose a bee in the app, or switch Auto on" end
  local left
  for uid, l in pairs(library) do
    if not (l.readyPrincess > 0 and (l.ready >= wantedDrones(uid) or st.done[uid])) then
      local why = cannot(uid) or skip[uid] and skip[uid].why
      if why and (not left or l.name < left.name) then left = { name = l.name, why = why } end
    end
  end
  return left and ("nothing to do: %s: %s"):format(left.name, left.why) or "nothing to do: every bee is finished"
end
local function showIdle()
  show(idleReason(), #st.queue > 0 and st.queue[1].name .. ": " .. tostring(st.queue[1].why) or nil)
end

---------------------------------------------------------------- one round
local idleSince, apiaryAt, single                -- single: one round although it is paused
local function round()                           -- returns how long to wait
  problem = nil
  if #problems > 0 or not place.chest then
    if computer.uptime() - lookedAt > math.min(60, 10 * looks) then look() end      -- not all the time: it turns once around
    if #problems > 0 then show("setup is not complete", problems[1]) return 3 end
  end
  if cfg.paused and not single then show("paused") return 2 end
  -- Nothing to do: only watch the chest, without turning from machine to machine.
  if idleSince and computer.uptime() - idleSince < 300 and not single then
    scan()
    count()
    if not st.job and not nextJob() then showIdle() return 8 end
  end
  idleSince, single = nil, nil

  -- what is still in the hands: a queen belongs into the apiary, the rest into the chest
  for i = 1, bot.inventorySize() do
    local b = hand(i)
    if b and b.kind == "queen" and not st.acclimatise then
      if peek("apiary", QUEENSLOT) then store(i)
      else
        give("apiary", QUEENSLOT, i, 1)
        if bot.count(i) > 0 then bot.select(i) keeper.swapQueen(apiarySide) end
        st.busy = st.busy or computer.uptime()
        save()
      end
    elseif b and b.kind == "queen" then
      if give("acclimatiser", A_IN, i) == 0 then st.acclimatise = nil save() end
    elseif b and b.kind == "princess" and st.busy and not st.foreign then
      -- power went off while she was in the hands: then no queen of ours is in the apiary
      st.busy, st.motherGen = nil, nil
      save()
      store(i)
    elseif b and not store(i) then show("the chest is full", "the chest is full") return 5 end
  end

  -- without the template finished bees could not be told from the others
  if not template then
    local ok, why = readTemplate()
    if not ok then show(why, why) return 5 end
  end
  if st.pending > 0 or not st.busy then emptyImprinter() end
  if not st.acclimatise or computer.uptime() - (apiaryAt or -100) > 60 then
    apiaryAt = computer.uptime()
    if emptyApiary() then apiaryAt = nil return 0.5 end
  end
  if st.acclimatise then
    if acclimatise() then return 0 end
    return 3
  end
  local q = peek("apiary", QUEENSLOT)
  if q and (q.kind or q.bad) then watchQueen(q) return 2 end
  seenTag = nil
  if st.busy then
    if st.busy > computer.uptime() then st.busy = computer.uptime() end        -- the robot was restarted
    local minutes = floor((computer.uptime() - st.busy) / 60)
    show("the queen works" .. (minutes > 0 and ", " .. minutes .. " min" or ""))
    if minutes >= 45 then
      problem = "the apiary is silent for a long time. Is she stuck (night, rain, power)? If it is empty: Setup > Forget the queen"
    end
    -- the chest does not change much meanwhile, but new bees should show up
    return 2
  end
  if peek("apiary", DRONESLOT) then
    local slot = freeSlot()
    bot.select(slot)
    keeper.swapDrone(apiarySide)
    store(slot)
    return 0
  end

  local ok, why = readTemplate()
  if not ok then show(why, why) return 5 end
  scan()
  count()
  if makeRoom() then scan() count() end
  if room() < 3 then show("the chest is full", "the chest is almost full, 3 free slots are needed") return 5 end
  if not st.job and not nextJob() then
    showIdle()
    if st.pending == 0 then idleSince = computer.uptime() end
    return 8
  end
  show("next generation")
  if work() then return 0 end
  return 3
end

---------------------------------------------------------------- radio
local commands, wake, lastError = {}, false, nil
-- Everything the robot sees, for the page "Robot".
function commands.debug()
  local bees = { princess = 0, drone = 0, queen = 0, hybrid = 0, bad = 0 }
  local names, free, labwares = {}, 0, 0
  for i = 1, chestSize do
    local b = chest[i]
    if not b then free = free + 1
    elseif b.bad then bees.bad = bees.bad + b.size
    elseif b.kind then
      bees[b.kind] = bees[b.kind] + b.size
      if not pure(b) then bees.hybrid = bees.hybrid + b.size end
    elseif b.name:find("labware", 1, true) then labwares = labwares + b.size end
  end
  local hands = {}
  for i = 1, bot.inventorySize() do
    local n = bot.count(i)
    if n > 0 then hands[#hands + 1] = n end
  end
  local list = {}
  for i = math.max(1, #steps - 29), #steps do list[#list + 1] = { steps[i].time, steps[i].text:sub(1, 90), steps[i].times } end
  return { sides = sides, houses = houses, looked = floor(computer.uptime() - lookedAt), problems = problems, bees = bees,
    size = chestSize, free = free, labware = labwares, hot = chestItems("hot"), cold = chestItems("cold"), wet = chestItems("wet"), dry = chestItems("dry"),
    hands = #hands, slots = bot.inventorySize(), steps = list, error = lastError,
    memory = floor(computer.freeMemory() / 1024), total = floor(computer.totalMemory() / 1024), up = floor(computer.uptime() / 60) }
end
function commands.status(a)
  local new = {}
  for _, e in ipairs(log) do if e.n > (a.seen or 0) and e.n > logged - 40 then new[#new + 1] = e end end
  local names = {}
  for k in pairs(place) do names[#names + 1] = k end
  local queue = {}
  for i, q in ipairs(st.queue) do if i <= 40 then queue[i] = { uid = q.uid, name = q.name, why = q.why } end end
  return { version = VERSION, status = status, problem = problem, job = st.job, gens = st.gens, progress = progress, queue = queue,
    waiting = #st.queue, pending = st.pending, template = template, cfg = cfg, log = new, logged = logged, places = names,
    energy = floor(computer.energy() / computer.maxEnergy() * 100), step = steps[#steps] and steps[#steps].text }
end
-- The bees in the chest, some at a time: a radio message holds 8 KB.
function commands.bees(a)
  local all, out = {}, {}
  for uid in pairs(library) do all[#all + 1] = uid end
  table.sort(all)
  local from = a.from or 1
  for i = from, math.min(#all, from + 49) do
    local l = library[all[i]]
    out[#out + 1] = { all[i], l.name, l.readyPrincess, l.ready, l.princess, l.drones }
  end
  return { bees = out, next = from + 50 <= #all and from + 50 or nil, count = #all }
end
-- Every bee in the chest with its place, some at a time, and all genes of one.
function commands.stacks(a)
  local out, at = {}, a.from or 1
  while at <= chestSize and #out < 60 do
    local b = chest[at]
    if b and b.kind then
      local good, of = matches(b)
      out[#out + 1] = { at, tostring(b.label):sub(1, 40), b.size, good, of, pure(b) and 1 or 0 }
    end
    at = at + 1
  end
  return { stacks = out, next = at <= chestSize and at or nil }
end
function commands.genes(a)
  local b = chest[a.at]
  if not b or not b.kind or a.label and tostring(b.label):sub(1, 40) ~= a.label then return { bad = "this bee is not there any more" } end
  local genes = {}
  for c, pair in pairs(b.g) do genes[#genes + 1] = { c, pair[1], pair[2] } end
  return { ok = true, label = b.label, size = b.size, kind = b.kind, gen = b.gen, natural = b.natural, genes = genes }
end
function commands.add(a)
  if type(a.uid) ~= "string" then return { bad = "which bee?" } end
  skip[a.uid] = nil
  if st.job and st.job.uid == a.uid then return { ok = true } end
  for _, q in ipairs(st.queue) do if q.uid == a.uid then return { ok = true } end end
  st.queue[#st.queue + 1] = { uid = a.uid, name = tostring(a.name) }
  save()
  return { ok = true }
end
function commands.remove(a)
  if a.uid == "all" then st.queue = {} end
  for i = #st.queue, 1, -1 do if st.queue[i].uid == a.uid then table.remove(st.queue, i) end end
  if st.job and (a.uid == st.job.uid or a.uid == "all") then                -- bees in the machines are still taken out
    skip[st.job.uid] = { why = "stopped by you", till = math.huge }
    say(st.job.name .. " stopped")
    st.job, st.gens, st.line, progress = nil, nil, nil, nil
  end
  save()
  return { ok = true }
end
function commands.set(a)
  if type(cfg[a.key]) ~= type(a.value) then return { bad = "unknown setting" } end
  cfg[a.key] = a.value
  if a.key == "auto" then skip = {} end
  writeTable(CFG, cfg)
  return { ok = true }
end
function commands.forget() st.busy, st.pending, st.foreign, st.acclimatise, st.motherGen = nil, 0, nil, nil, nil save() return { ok = true } end
function commands.look() problems, lookedAt, looks = { "looking around" }, -100, 0 return { ok = true } end
function commands.step() single = true return { ok = true } end

---------------------------------------------------------------- a new program over the radio
-- The app sends it in pieces. It takes the place of this one only when it has arrived complete and
-- undamaged; the old one stays next to it as .old. Only the main computer that spoke to this robot
-- first may do that (its address is in OWNER; delete the file after changing its network card).
local HEAD, ME, OWNER = "-- GeneLab robot", "/home/genelab.lua", "/etc/genelab.owner"
local incoming, restart, owner

local function readAll(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end
do                                               -- where this program really is
  local path = os.getenv("_")
  local f = path and io.open(path, "r")
  if f then
    if f:read(#HEAD) == HEAD then ME = path end
    f:close()
  end
  owner = readAll(OWNER)
end
local function meet(from)
  if owner then return end
  local f = io.open(OWNER, "w")
  if f then f:write(from) f:close() end
  owner = from
end
local function checksum(sum, text)
  for i = 1, #text do sum = (sum * 31 + text:byte(i)) % 2147483647 end
  return sum
end

function commands.update(a, from)
  if owner ~= from then return { bad = "this robot belongs to another computer. If not: delete " .. OWNER .. " on the robot and restart it" } end
  local new, old = ME .. ".new", ME .. ".old"
  if a.part == 0 then incoming = { part = 0, of = a.of, size = a.size, sum = a.sum } end
  if not incoming or a.part ~= 0 and a.part ~= incoming.part + 1 then return { bad = "a piece is missing, start the update again" } end
  incoming.part = a.part
  local f, why = io.open(new, a.part == 0 and "w" or "a")
  local ok = f
  if f and a.data then ok, why = f:write(a.data) end
  if f then f:close() end
  if not ok then incoming = nil return { bad = "cannot write " .. new .. ": " .. tostring(why) } end
  if a.part < incoming.of then return { ok = true } end

  local size, sum, want = 0, 0, incoming         -- read back from the disk: is it really all there?
  incoming = nil
  f = io.open(new, "r")
  while f do
    local text = f:read(2048)
    if not text then f:close() break end
    size, sum = size + #text, checksum(sum, text)
  end
  if size ~= want.size or sum ~= want.sum then
    os.remove(new)
    return { bad = "the new program arrived damaged (disk full?), the old one stays" }
  end
  os.remove(old)
  os.rename(ME, old)
  if not os.rename(new, ME) then
    os.rename(old, ME)
    return { bad = "cannot replace " .. ME .. ", the old program stays" }
  end
  restart = true
  return { ok = true }
end

local function startAgain()
  print("New program is here, starting it.")
  for line in (readAll("/home/.shrc") or ""):gmatch("[^\r\n]+") do
    if not line:find("^%s*#") and line:find(ME:gsub("%.lua$", ""), 1, true) then computer.shutdown(true) end
  end
  return loadfile(ME)                            -- nothing would start it after a reboot
end

local last = {}                                  -- a repeated request gets the old answer
local function onRadio(_, _, from, port, _, tag, id, cmd, args)
  if port ~= PORT or tag ~= "gene?" or not commands[cmd] then return end
  meet(from)
  if not last[from] or last[from].id ~= id then
    local ok, reply = pcall(commands[cmd], serial.unserialize(args or "{}") or {}, from)
    if not ok then reply = { bad = tostring(reply) } end
    last[from] = { id = id, text = serial.serialize(reply) }
    if cmd ~= "status" and cmd ~= "bees" and cmd ~= "debug" and cmd ~= "stacks" and cmd ~= "genes" and cmd ~= "update" then wake = true end      -- an order: do not sleep on
  end
  modem.send(from, PORT, "gene!", id, last[from].text)
end

modem.open(PORT)
if modem.isWireless() then pcall(modem.setStrength, 400) end
if _G.genelabRadio then event.ignore("modem_message", _G.genelabRadio) end
_G.genelabRadio = onRadio
event.listen("modem_message", onRadio)
local quit = false                               -- stops between two steps, never with a bee half way
local function onKey(name, _, _, code)
  if name == "interrupted" or code == 0x10 then
    if not quit then print("Stopping after this step ...") end
    quit = true
  end
end
event.listen("key_down", onKey)
event.listen("interrupted", onKey)
print("GeneLab robot, version " .. VERSION .. ". Press Q to stop it.")
print("It waits for orders: open GeneLab on the main computer.")

local lastProblem
local function trace(e)                          -- where a real program error happened
  if type(e) == "table" then e = e.reason or "stopped" end
  e = tostring(e)
  if e:find("^%S+:%d+:") and debug and debug.traceback then lastError = { time = os.date("%H:%M"), text = debug.traceback(e, 2):sub(1, 700) }
  else lastError = { time = os.date("%H:%M"), text = e:sub(1, 700) } end
  return e
end
while true do
  local ok, wait = xpcall(round, trace)
  if not ok then
    if tostring(wait):find("interrupted") then break end
    show("error", wait)
    step("ERROR: " .. wait)
    idleSince = nil
    chestOld, wait = true, 5
    if tostring(problem):find("next to the robot") then problems = { problem } end
  end
  problem = problem or st.pending > 0 and warning or nil
  if problem ~= lastProblem then
    lastProblem = problem
    if problem then say("! " .. problem) end
  end
  -- somebody may put something into the chest at any time
  if not st.busy or computer.uptime() % 30 < 3 then chestOld = true end
  local till, stop = computer.uptime() + math.max(0.05, wait or 1), false
  repeat
    if not pcall(os.sleep, math.max(0.05, math.min(1, till - computer.uptime()))) then stop = true break end       -- Ctrl+Alt+C
  until wake or quit or restart or computer.uptime() >= till
  if stop or quit or restart then break end
  wake = false
end
event.ignore("modem_message", onRadio)
event.ignore("key_down", onKey)
event.ignore("interrupted", onKey)
_G.genelabRadio = nil
if restart then
  local new, why = startAgain()
  if new then return new() end
  print(why)
end
print("Stopped. Type /home/genelab.lua to start again.")

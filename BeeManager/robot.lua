-- Bee robot. Its home is next to a chest (or an ME Interface); from there it walks straight
-- ahead along the apiaries, never turning, and comes back after every job. It is the
-- only part of the system that can touch bees: GregTech lets nothing else take them
-- out of an Industrial Apiary. It obeys the BeeManager app over the wireless card.
--
-- It refuses any pair that is not one princess and one drone with the name the computer
-- asked for. Young bees are unscanned, so the name decides; a scanned hybrid is refused.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local serial    = require("serialization")

local VERSION, PORT = 7, 4477
local QUEEN, DRONE, OLD_QUEEN, OLD_DRONE, EXTRA, CARDS = 1, 2, 3, 4, 5, 6   -- robot slots, cards from 6 on

local function part(name)
  if not component.isAvailable(name) then error("this robot has no " .. name, 0) end
  return component.getPrimary(name)
end
local bot, keeper, inv, modem =
  part("robot"), part("beekeeper"), part("inventory_controller"), part("modem")

---------------------------------------------------------------- item data
-- OpenComputers hands over the whole data of an item, gzipped. The mate of a queen is only there.
local byte, char, floor = string.byte, string.char, math.floor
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

-- uid = species, only when both halves of the bee agree; mate = the same for the mate of a queen.
-- nil when the server hides item data (allowItemStackNBTTags in OpenComputers.cfg).
local function genes(st)
  if type(st) ~= "table" or type(st.tag) ~= "string" then return nil end
  local ok, data = pcall(function() return nbt(gunzip(st.tag)) end)
  if not ok or type(data) ~= "table" then return nil end
  local function species(genome)
    for _, c in ipairs(type(genome) == "table" and genome.Chromosomes or {}) do
      if (c.Slot or 0) == 0 then return c.UID0 == c.UID1 and c.UID0 or "hybrid", c.UID0 end
    end
  end
  local uid, first = species(data.Genome)
  return uid and { uid = uid, first = first, mate = species(data.Mate) }
end

-- What is wrong with a mated queen, nil = she and her mate are of one species. "unknown" = cannot tell.
local function badQueen(st)
  local g = genes(st)
  if not g then return "unknown" end
  if g.uid == "hybrid" then return "is a hybrid" end
  if not g.mate then return "unknown" end
  if g.mate == "hybrid" then return "has a hybrid mate" end
  if g.mate ~= g.uid then return "has a mate of another species (" .. g.mate .. ")" end
end

---------------------------------------------------------------- looking
local function read(st)
  if type(st) ~= "table" then return nil end
  local d = { label = st.label, size = st.size, kind = "other" }
  local id = tostring(st.name):lower()
  for _, kind in ipairs({ "princess", "queen", "drone" }) do
    if id:find("bee" .. kind, 1, true) then d.kind = kind end
  end
  if id:find("metaitem.03", 1, true) then d.card = st.damage end      -- GregTech item number of an upgrade card
  local bee = st.individual
  if type(bee) == "table" then
    d.name, d.scanned, d.natural = bee.displayName, bee.isAnalyzed, bee.isNatural
    local a, b = bee.active and bee.active.species, bee.inactive and bee.inactive.species
    d.species, d.hidden, d.bee = a and a.uid, b and b.uid, bee
  end
  return d
end

local function describe(slot)
  local d = read(inv.getStackInInternalSlot(slot))
  if d then d.bee = nil end                      -- too long for a radio message
  return d
end

-- The ME Interface may be below, above or in front of the robot.
local function findInterface()
  for _, side in ipairs({ 0, 1, 3 }) do
    local name = inv.getInventoryName(side)
    if type(name) == "string" and name:lower():find("interface") then return side end
  end
end

-- Extra drones go into a trash can (Extra Utilities) below, above or in front.
local function findTrash()
  for _, side in ipairs({ 0, 1, 3 }) do
    if tostring((inv.getInventoryName(side))):lower():find("trash") then return side end
  end
end

-- The bee chest may be in the same places. Machines are no chests, a charger has one slot.
local function findChest()
  for _, side in ipairs({ 0, 1, 3 }) do
    local size = inv.getInventorySize(side)
    if type(size) == "number" and size >= 9 then
      local name = tostring((inv.getInventoryName(side))):lower()
      if not name:find("interface") and not name:find("blockmachines") and not name:find("trash") then return side, size end
    end
  end
end

local function isNamed(b, bee)
  return tostring(b.label):lower():match("^(.*)%s+%S+$") == bee:lower() or tostring(b.name):lower() == bee:lower()
end

-- How many traits two bees share. Breeding equal bees keeps the line stable.
local function likeness(a, b)
  local n = 0
  for _, half in ipairs({ "active", "inactive" }) do
    for trait, value in pairs(a[half] or {}) do
      if type(value) ~= "table" and value == (b[half] or {})[trait] then n = n + 1 end
    end
  end
  return n
end

-- nil when the bees in slots 1 and 2 may go into an apiary together
local function whyNot(bee, queenOk)
  local q, d = describe(QUEEN), describe(DRONE)
  if not q then return "no princess in the robot" end
  local all = { q, d }
  for i = 1, 2 do
    local b = all[i]
    if b then
      if b.size ~= 1 then return "more than one " .. b.label end
      if b.species ~= b.hidden then return b.label .. " is a hybrid" end
      if not isNamed(b, bee) then return b.label .. " is not " .. bee end
    end
  end
  if q.kind == "queen" then
    if not queenOk then return q.label .. " is already mated, its mate is unknown" end
    if d then return "a queen needs no drone" end
  elseif q.kind == "princess" then
    if not d then return "no drone in the robot" end
    if d.kind ~= "drone" then return d.label .. " is not a drone" end
    if d.species and q.species and d.species ~= q.species then return "princess and drone are different species" end
  else
    return q.label .. " is not a princess"
  end
end

---------------------------------------------------------------- moving
local function swap(method, side, slot)
  bot.select(slot)
  if not keeper[method](side) then error("no apiary on side " .. side, 0) end
end

---------------------------------------------------------------- walking
local FRONT, BACK = 3, 2
local place                                      -- steps from home, nil = not known yet

-- One step. A player or animal in the way gets some seconds to leave.
local function step(direction)
  local why
  for _ = 1, 12 do
    local ok
    ok, why = bot.move(direction)
    if ok then return true end
    if why ~= "entity" then break end
    os.sleep(0.5)
  end
  return false, why
end

-- Bees and cards can be reached on every side, output slots only in front, above and below. For those it
-- turns once around. The quarter turns are counted on the disk: after a power loss it must not walk askew.
local TURNS = "/etc/bees.turns"
local function turned(n)
  local f = io.open(TURNS, n and "w" or "r")
  if not f then return 0 end
  if n then f:write(tostring(n)) else n = tonumber(f:read("*a")) or 0 end
  f:close()
  return n
end
local askew = turned() % 4
local function turn()
  for _ = 1, 20 do
    turned((askew + 1) % 4)                      -- before the turn: the robot rests after it, power may fail then
    if bot.turn(true) then
      askew = (askew + 1) % 4
      return
    end
    turned(askew)
    os.sleep(1)
  end
  error("cannot turn, is the battery empty?", 0)
end
local function straighten() while askew ~= 0 do turn() end end

local function home()
  if place == nil and (findChest() or findInterface()) then place = 0 end
  local steps = 0
  while place ~= 0 do
    local ok, why = step(BACK)
    if not ok then error("way home is blocked: " .. tostring(why), 0) end
    steps = steps + 1
    if place then place = place - 1
    elseif findChest() or findInterface() then place = 0
    elseif steps > 64 then error("cannot find my chest", 0) end
  end
end

local function go(to)
  to = to or 0
  if place == nil then home() end
  while place ~= to do
    local ahead = place < to
    local ok, why = step(ahead and FRONT or BACK)
    if not ok then error("way is blocked at step " .. place .. ": " .. tostring(why), 0) end
    place = place + (ahead and 1 or -1)
  end
end

local commands = {}

function commands.info() return { version = VERSION } end

-- Walks ahead and lists all apiaries it touches. Up to GAP steps in a row may have none: there stand
-- the adapters, each between two apiaries.
local GAP = 2
local AUTOMATION = 32215                         -- damage value of the Automation Upgrade
function commands.survey()
  local sides, empty = {}, 0
  local function look()
    local any = false
    for side = 0, 5 do
      local _, problem = keeper.canWork(side)
      if not problem then
        any = true
        local auto = false
        for i = 1, 4 do
          local ok, u = pcall(keeper.getIndustrialUpgrade, side, i)
          if ok and type(u) == "table" and u.damage == AUTOMATION then auto = true break end
        end
        sides[#sides + 1] = { side = side, pos = place, auto = auto }
      end
    end
    return any
  end
  home()
  look()
  while place < 60 and #sides < 120 do
    local ok, why = step(FRONT)
    if not ok then
      -- only a block is the end of the tunnel; an animal or an empty battery would hide apiaries
      if why == "entity" then error("something stands in my way", 0) end
      if why == "not enough energy" then error("battery is empty, check the charger", 0) end
      break
    end
    place = place + 1
    empty = look() and 0 or empty + 1
    if empty > GAP then break end
  end
  home()
  return { ok = true, sides = sides, interface = findInterface(), chest = findChest(), trash = findTrash() }
end

-- Throws away what the chest holds above `keep` drones of one species.
-- drones: label -> { count, {slot, size}, ... }. At most 16 stacks a visit, the rest next time.
local function balance(side, keep, drones, notes)
  local trash, moves = findTrash(), 0
  if not trash or describe(EXTRA) then return end
  for label, d in pairs(drones) do
    local extra, gone = d.count - keep, 0
    for i = #d, 1, -1 do
      if extra <= 0 or moves >= 16 then break end
      moves = moves + 1
      bot.select(EXTRA)
      inv.suckFromSlot(side, d[i][1], math.min(extra, d[i][2]))
      local held = bot.count(EXTRA)
      if held > 0 then bot.drop(trash, held) end
      local left = bot.count(EXTRA)
      extra, gone = extra - held + left, gone + held - left
      if left > 0 then                           -- back into the chest
        bot.drop(side, 64)
        notes[#notes + 1] = "the trash can does not take " .. label
        return
      end
    end
    if gone > 0 then notes[#notes + 1] = ("chest: %d extra %s to the trash"):format(gone, label) end
  end
end

-- Which bees are in the chest, as short lines "Species|kinds": Forest|pd
function commands.stock(a)
  home()
  local side, size = findChest()
  if not side then return { bad = "no chest next to the robot" } end
  local kinds, lines, length, drones, notes, cards = {}, {}, 0, {}, {}, {}
  for slot = 1, size do
    local b = read(inv.getStackInSlot(side, slot))
    local species = b and b.kind ~= "other" and tostring(b.label):match("^(.*)%s+%S+$")
    if b and b.card and b.card >= 32200 and b.card <= 32231 then cards[b.card] = (cards[b.card] or 0) + b.size end
    if species then
      local letter = b.kind:sub(1, 1)
      if not (kinds[species] or ""):find(letter) then kinds[species] = (kinds[species] or "") .. letter end
      if b.kind == "drone" and b.species == b.hidden then
        local d = drones[b.label] or { count = 0 }
        drones[b.label], d.count, d[#d + 1] = d, d.count + b.size, { slot, b.size }
      end
    end
  end
  for species, k in pairs(kinds) do
    length = length + #species + 16
    if length > 7000 then break end              -- a radio message holds 8 KB
    lines[#lines + 1] = species .. "|" .. k
  end
  if a.keep then balance(side, a.keep, drones, notes) end
  return { ok = true, stock = lines, notes = notes, trash = findTrash(), cards = cards }
end

---------------------------------------------------------------- upgrade cards
local function put(side, slot, count)
  bot.select(slot)
  local n = keeper.addIndustrialUpgrade(side, count) or 0
  -- OpenComputers leaves an empty stack behind that would block the slot; moving it removes it
  if bot.count(slot) == 0 then
    for i = CARDS, bot.inventorySize() do
      if i ~= slot and not describe(i) then bot.transferTo(i, 1) break end
    end
  end
  return n
end

-- take, put: lists of { card, count }. hold: { card, count } to carry for later steps.
-- look: tell what sits in the queen slot. Cards that are left over go back to the chest.
function commands.cards(a)
  local function tidy()
    home()
    local side = findChest()
    for slot = CARDS, bot.inventorySize() do
      if side and bot.count(slot) > 0 then bot.select(slot) bot.drop(side, 64) end
    end
  end
  local slots, placed, reply = {}, {}, { ok = true }
  local wanted = {}
  for _, c in ipairs(a.put or {}) do wanted[#wanted + 1] = c end
  if a.hold then wanted[#wanted + 1] = a.hold end
  -- old cards first: the same ones may be needed again
  if a.take and #a.take > 0 then
    go(a.pos)
    for _, c in ipairs(a.take) do
      for i = 1, 4 do
        local st = keeper.getIndustrialUpgrade(a.side, i)
        if type(st) == "table" and st.damage == c[1] then
          for slot = CARDS, bot.inventorySize() do
            if not describe(slot) then
              bot.select(slot)
              keeper.removeIndustrialUpgrade(a.side, i, c[2])
              break
            end
          end
          break
        end
      end
    end
  end
  if #wanted > 0 then
    tidy()
    local side, size = findChest()
    if not side then return { bad = "no chest next to the robot" } end
    for i, c in ipairs(wanted) do
      local into = CARDS + i - 1
      slots[i] = into
      bot.select(into)
      for slot = 1, size do
        if bot.count(into) >= c[2] then break end
        local b = read(inv.getStackInSlot(side, slot))
        if b and b.card == c[1] then inv.suckFromSlot(side, slot, c[2] - bot.count(into)) end
      end
    end
  end
  go(a.pos)
  for i, c in ipairs(a.put or {}) do
    if bot.count(slots[i]) > 0 then placed[#placed + 1] = { c[1], put(a.side, slots[i], c[2]) } end
  end
  if a.look and not describe(OLD_QUEEN) then
    swap("swapQueen", a.side, OLD_QUEEN)
    local q = describe(OLD_QUEEN)
    reply.queen = q and q.kind
    swap("swapQueen", a.side, OLD_QUEEN)
  end
  reply.placed, reply.free, reply.installed = placed, 0, {}
  for i = 1, 4 do
    local st = keeper.getIndustrialUpgrade(a.side, i)
    if type(st) ~= "table" then reply.free = reply.free + 1
    else reply.installed[#reply.installed + 1] = { st.damage, st.size or 1 } end
  end
  if not a.hold then pcall(tidy) end
  return reply
end

-- One more of the card the robot carries.
function commands.more(a)
  go(a.pos)
  for slot = CARDS, bot.inventorySize() do
    local b = bot.count(slot) > 0 and describe(slot)
    if b and b.card == a.card then return { ok = put(a.side, slot, 1) == 1 } end
  end
  return { ok = false }
end

-- Which mod the bees with this name in the chest are from: "gregtech.bee.speciesNickel"
function commands.who(a)
  home()
  local side, size = findChest()
  for slot = 1, side and size or 0 do
    local st = inv.getStackInSlot(side, slot)
    local b = read(st)
    if b and b.kind ~= "other" and isNamed(b, a.bee) then
      local g = genes(st)
      if g or b.species then return { ok = true, uid = g and g.first or b.species } end
    end
  end
  return { ok = true }
end

-- Take the best pure pair out of the chest: princess to slot 1, drone to slot 2.
local function take(a, side, size)
  local best, queen, drones, why = nil, nil, {}, {}
  for slot = 1, size do
    local st = inv.getStackInSlot(side, slot)
    local b = read(st)
    if b and b.kind ~= "other" and isNamed(b, a.bee) then
      if b.species ~= b.hidden then why[b.kind] = b.label .. ": hybrid"
      elseif b.kind == "drone" then drones[#drones + 1] = slot
      elseif b.kind == "queen" then
        if not (queen and queen.sure) then       -- one whose mate is known to be right comes first
          local bad = badQueen(st)
          if not bad then queen = { slot = slot, sure = true }
          else
            why.queen = why.queen or bad
            if a.queenOk and not queen then queen = { slot = slot } end
          end
        end
      elseif not best or b.natural and not best.natural then
        best = { slot = slot, species = b.species, natural = b.natural, bee = b.bee }
      end
    end
  end
  local drone, score
  if best then
    for _, slot in ipairs(drones) do
      local b = read(inv.getStackInSlot(side, slot))
      if b and b.species and best.species and b.species ~= best.species then
        why.drone = b.label .. ": species differs from the princess"
      elseif b then
        local s = likeness(b.bee or {}, best.bee or {})
        if not drone or s > score then drone, score = slot, s end
      end
    end
  end
  if best and drone then
    bot.select(QUEEN)
    inv.suckFromSlot(side, best.slot, 1)
    bot.select(DRONE)
    inv.suckFromSlot(side, drone, 1)
  elseif queen then
    bot.select(QUEEN)
    inv.suckFromSlot(side, queen.slot, 1)
  elseif why.queen and not best then
    return { bad = why.queen == "unknown" and "only a mated queen in the chest, her mate is unknown (Setup: use queens)"
      or "only a mated queen in the chest, but she " .. why.queen }
  else
    local kind = best and "drone" or "princess"
    return { bad = why[kind] or ("no %s %s in the chest"):format(a.bee, kind) }
  end
  local mated = not (best and drone)
  local problem = whyNot(a.bee, mated)
  return { ok = not problem, bad = problem, queen = mated, sure = mated and queen.sure, ignoble = best and best.natural == false }
end

function commands.take(a)
  home()
  local side, size = findChest()
  if not side then return { bad = "no chest next to the robot" } end
  if describe(QUEEN) or describe(DRONE) then return { bad = "robot hands are full" } end
  return take(a, side, size)
end

-- Take the bees the ME Interface has ready: princess in its slot 1, drone in slot 2.
function commands.fetch(a)
  home()
  local side = findInterface() or error("no ME Interface next to the robot", 0)
  for i = 1, a.queenOk and 1 or 2 do
    if not describe(i) then
      bot.select(i)
      inv.suckFromSlot(side, i, 1)
    end
  end
  if not describe(QUEEN) or not (a.queenOk or describe(DRONE)) then return { waiting = true } end
  local why, sure = whyNot(a.bee, a.queenOk), nil
  if not why and a.queenOk == "check" then
    local bad = badQueen(inv.getStackInInternalSlot(QUEEN))
    sure = not bad
    if bad then why = "only a mated queen in ME, " .. (bad == "unknown" and "her mate is unknown (Setup: use queens)" or "but she " .. bad) end
  end
  return { ok = not why, bad = why, sure = sure }
end

function commands.load(a)
  local why = whyNot(a.bee, a.queenOk)
  if why then return { bad = why } end
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "robot hands are full" } end
  go(a.pos)
  -- Take out whatever is inside first: an old drone must never meet the new princess.
  swap("swapQueen", a.side, OLD_QUEEN)
  swap("swapDrone", a.side, OLD_DRONE)
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "apiary was not empty" } end
  swap("swapDrone", a.side, DRONE)
  swap("swapQueen", a.side, QUEEN)
  if describe(QUEEN) or describe(DRONE) then return { bad = "apiary did not take the bees" } end
  pcall(home)                                    -- the bees are in, a blocked way home is no failure
  return { ok = true }
end

-- Bees in the output slots: when the pipe behind the apiary takes no bees they pile up there until
-- nothing fits any more and the apiary stops. Combs are left alone. Returns how many came out.
local OUTPUT, OUTPUTS = 12, 9
local function isApiary(side)                    -- one with the Automation Upgrade in its slots 8 to 11
  if not tostring((inv.getInventoryName(side))):lower():find("blockmachines") then return false end
  if (tonumber((inv.getInventorySize(side))) or 0) < OUTPUT + OUTPUTS - 1 then return false end
  for slot = 8, 11 do
    local st = inv.getStackInSlot(side, slot)
    if type(st) == "table" and st.damage == AUTOMATION then return true end
  end
  return false
end
local function clearOutput(side, dronesOnly)     -- 0, 1 or 3: below, above, in front
  if not isApiary(side) then return 0 end
  local taken = 0
  for round = 1, 3 do
    local before = taken
    for slot = OUTPUT, OUTPUT + OUTPUTS - 1 do
      local b = read(inv.getStackInSlot(side, slot))
      if b and (b.kind == "drone" or not dronesOnly and (b.kind == "princess" or b.kind == "queen")) then
        local into
        for i = CARDS, bot.inventorySize() do if not into and bot.count(i) == 0 then into = i end end
        if not into then return taken end
        bot.select(into)
        -- GregTech gives nothing out through the main face, so the other sides are tried too
        for from = -1, 5 do
          local got = inv.suckFromSlot(side, slot, 64, from >= 0 and from or nil)
          if tonumber(got) then taken = taken + got break end
        end
      end
    end
    if taken == before or round == 3 then break end
    os.sleep(1)                                  -- what was still waiting inside comes out now
  end
  return taken
end
-- side is a direction of the world and the robot does not know where it looks, so it does all around.
-- Bees in the output of a neighbour are in the way there as well. Trouble here must not stop the job.
local function sweep(side, dronesOnly)
  local taken = 0
  local function try(s)
    local ok, n = pcall(clearOutput, s, dronesOnly)
    if ok then taken = taken + n else print("output: " .. tostring(n)) end
  end
  if side < 2 then try(side) return taken end
  repeat
    try(3)
    turn()
  until askew == 0
  return taken
end

function commands.pull(a)
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "robot hands are full" } end
  go(a.pos)
  swap("swapQueen", a.side, OLD_QUEEN)
  swap("swapDrone", a.side, OLD_DRONE)
  local q = describe(OLD_QUEEN)
  -- a.output: bees have been lying in the output of this apiary before
  if not (q and q.kind == "queen") and (a.output or not q) and sweep(a.side) > 0 and not q then
    for i = CARDS, bot.inventorySize() do        -- the princess was among them
      local b = describe(i)
      if b and b.kind ~= "drone" and bot.count(OLD_QUEEN) == 0 then bot.select(i) bot.transferTo(OLD_QUEEN) end
    end
  end
  return { ok = true, queen = describe(OLD_QUEEN), drone = describe(OLD_DRONE) }
end

-- Put back exactly what pull took.
function commands.back(a)
  go(a.pos)
  swap("swapDrone", a.side, OLD_DRONE)
  swap("swapQueen", a.side, OLD_QUEEN)
  pcall(home)
  return { ok = true }
end

-- Everything in the robot goes to the chest, or without one to the ME network.
-- Of each species the chest keeps a.keep drones, the rest is trash.
function commands.stash(a)
  home()
  local chest, size = findChest()
  local side, left = chest or findInterface(), 0
  local notes = {}
  for slot = 1, bot.inventorySize() do
    if bot.count(slot) > 0 then
      if not side then return { bad = "no chest or ME Interface next to the robot" } end
      local b = describe(slot)
      if b and b.species ~= b.hidden then notes[#notes + 1] = "WARNING hybrid bee: " .. b.label end
      if b and b.kind == "drone" and b.species == b.hidden and chest and a.keep then
        local trash = findTrash()
        if trash then
          local room = a.keep
          for i = 1, size do
            local c = read(inv.getStackInSlot(chest, i))
            if c and c.kind == "drone" and c.label == b.label and c.species == c.hidden then room = room - c.size end
          end
          local extra = math.min(b.size, b.size - room)
          if extra > 0 then
            bot.select(slot)
            bot.drop(trash, extra)
            notes[#notes + 1] = ("%d extra %s to the trash"):format(b.size - bot.count(slot), b.label)
          end
        end
      end
      bot.select(slot)
      if bot.count(slot) > 0 then bot.drop(side, 64) end
      left = left + bot.count(slot)
    end
  end
  if left > 0 then return { bad = (chest and "the chest" or "ME network") .. " does not take the bees back (full?)", notes = notes } end
  return { ok = true, notes = notes }
end

-- While an apiary works its drone slot only collects. Leave one drone, the rest is trash.
function commands.trim(a)
  home()
  if not findTrash() then return { bad = "no trash can next to the robot" } end
  if describe(OLD_DRONE) or describe(EXTRA) then return { bad = "robot hands are full" } end
  go(a.pos)
  swap("swapDrone", a.side, OLD_DRONE)
  local count = bot.count(OLD_DRONE)
  local swept = count <= 1 and sweep(a.side, true) or 0    -- none collected: do they lie in the output?
  if count == 0 and swept == 0 then return { ok = true, count = 0 } end
  if count > 1 then
    bot.select(OLD_DRONE)
    bot.transferTo(EXTRA, count - 1)
  end
  if count > 0 then swap("swapDrone", a.side, OLD_DRONE) end
  if pcall(home) then
    local trash = findTrash()
    for i = EXTRA, swept > 0 and bot.inventorySize() or EXTRA do
      local b = describe(i)
      if b and b.kind == "drone" then bot.select(i) bot.drop(trash, 64) end
    end
  end
  return { ok = true, count = count, swept = swept }
end

-- The apiary stands still: take out bees that block its output.
function commands.sweep(a)
  go(a.pos)
  local count = sweep(a.side)
  local r = commands.stash(a)
  r.count = count
  return r
end

---------------------------------------------------------------- a new program over the radio
-- The app sends it in pieces. It takes the place of this one only when it has arrived complete and
-- undamaged; the old one stays next to it as .old. Only the main computer that spoke to this robot
-- first may do that (its address is in OWNER; delete the file after changing its network card).
local HEAD, ME, OWNER = "-- Bee robot", "/home/bees.lua", "/etc/bees.owner"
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

---------------------------------------------------------------- listening
modem.open(PORT)
if modem.isWireless() then pcall(modem.setStrength, 400) end
print("Bee robot ready, version " .. VERSION .. ". Press Q to stop it.")

local last = {}          -- a repeated request gets the old answer, never a second swap
while true do
  local ev, _, from, port, _, tag, id, cmd, args = event.pull()
  if ev == "interrupted" or ev == "key_down" and port == 0x10 then break end      -- Ctrl+C or the key Q
  if ev == "modem_message" and port == PORT and tag == "bees?" and commands[cmd] then
    meet(from)
    if not last[from] or last[from].id ~= id then
      pcall(straighten)
      local ok, reply = pcall(commands[cmd], serial.unserialize(args or "{}") or {}, from)
      if not ok then reply = { bad = tostring(reply) } end
      reply.energy = math.floor(computer.energy() / computer.maxEnergy() * 100)
      last[from] = { id = id, text = serial.serialize(reply) }
      if cmd ~= "update" or reply.bad then print(cmd .. ": " .. (reply.bad or "ok")) end
    end
    modem.send(from, PORT, "bees!", id, last[from].text)
    if restart then break end
  end
end
modem.close(PORT)
if restart then
  local new, why = startAgain()
  if new then return new() end
  print(why)
end
print("Stopped. Type /home/bees.lua to start again.")

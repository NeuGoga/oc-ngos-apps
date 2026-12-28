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

local PORT = 4477
local QUEEN, DRONE, OLD_QUEEN, OLD_DRONE, EXTRA, CARDS = 1, 2, 3, 4, 5, 6   -- robot slots, cards from 6 on

local function part(name)
  if not component.isAvailable(name) then error("this robot has no " .. name, 0) end
  return component.getPrimary(name)
end
local bot, keeper, inv, modem =
  part("robot"), part("beekeeper"), part("inventory_controller"), part("modem")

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

function commands.info() return { version = 3 } end

-- Walks ahead as long as every step touches an apiary and lists them all.
local AUTOMATION = 32215                         -- damage value of the Automation Upgrade
function commands.survey()
  local sides = {}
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
    if not look() then break end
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
  reply.placed, reply.free = placed, 0
  for i = 1, 4 do
    if type(keeper.getIndustrialUpgrade(a.side, i)) ~= "table" then reply.free = reply.free + 1 end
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

-- Take the best pure pair out of the chest: princess to slot 1, drone to slot 2.
local function take(a, side, size)
  local best, queen, drones, why = nil, nil, {}, {}
  for slot = 1, size do
    local b = read(inv.getStackInSlot(side, slot))
    if b and b.kind ~= "other" and isNamed(b, a.bee) then
      if b.species ~= b.hidden then why[b.kind] = b.label .. ": hybrid"
      elseif b.kind == "drone" then drones[#drones + 1] = slot
      elseif b.kind == "queen" then queen = queen or { slot = slot }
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
  elseif queen and a.queenOk then
    bot.select(QUEEN)
    inv.suckFromSlot(side, queen.slot, 1)
  elseif queen and not best then
    return { bad = "only a mated queen in the chest, her mate is unknown (Setup: use queens)" }
  else
    local kind = best and "drone" or "princess"
    return { bad = why[kind] or ("no %s %s in the chest"):format(a.bee, kind) }
  end
  local mated = not (best and drone)
  local problem = whyNot(a.bee, mated)
  return { ok = not problem, bad = problem, queen = mated, ignoble = best and best.natural == false }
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
  local why = whyNot(a.bee, a.queenOk)
  return { ok = not why, bad = why }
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

function commands.pull(a)
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "robot hands are full" } end
  go(a.pos)
  swap("swapQueen", a.side, OLD_QUEEN)
  swap("swapDrone", a.side, OLD_DRONE)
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
  if count == 0 then return { ok = true, count = 0 } end
  if count > 1 then
    bot.select(OLD_DRONE)
    bot.transferTo(EXTRA, count - 1)
  end
  swap("swapDrone", a.side, OLD_DRONE)
  if pcall(home) and count > 1 then
    bot.select(EXTRA)
    bot.drop(findTrash(), 64)
  end
  return { ok = true, count = count }
end

---------------------------------------------------------------- listening
modem.open(PORT)
if modem.isWireless() then pcall(modem.setStrength, 400) end
print("Bee robot ready. Ctrl+C stops it.")

local last = {}          -- a repeated request gets the old answer, never a second swap
while true do
  local ev, _, from, port, _, tag, id, cmd, args = event.pull("modem_message")
  if ev and port == PORT and tag == "bees?" and commands[cmd] then
    if not last[from] or last[from].id ~= id then
      local ok, reply = pcall(commands[cmd], serial.unserialize(args or "{}") or {})
      if not ok then reply = { bad = tostring(reply) } end
      reply.energy = math.floor(computer.energy() / computer.maxEnergy() * 100)
      last[from] = { id = id, text = serial.serialize(reply) }
      print(cmd .. ": " .. (reply.bad or "ok"))
    end
    modem.send(from, PORT, "bees!", id, last[from].text)
  end
end

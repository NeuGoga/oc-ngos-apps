-- Bee robot. It stands still between the apiaries and a chest (or an ME Interface) and is the
-- only part of the system that can touch bees: GregTech lets nothing else take them
-- out of an Industrial Apiary. It obeys the BeeManager app over the wireless card.
--
-- It refuses any pair that is not one princess and one drone of the same pure,
-- scanned species, no matter what the computer asks for.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local serial    = require("serialization")

local PORT = 4477
local QUEEN, DRONE, OLD_QUEEN, OLD_DRONE = 1, 2, 3, 4      -- robot slots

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

-- The bee chest may be in the same places. Machines are no chests, a charger has one slot.
local function findChest()
  for _, side in ipairs({ 0, 1, 3 }) do
    local size = inv.getInventorySize(side)
    if type(size) == "number" and size >= 9 then
      local name = tostring((inv.getInventoryName(side))):lower()
      if not name:find("interface") and not name:find("blockmachines") then return side, size end
    end
  end
end

local function isPure(b, bee)
  if not b.scanned then return false, "not scanned" end
  if not b.species or b.species ~= b.hidden then return false, "hybrid" end
  if tostring(b.name):lower() ~= bee:lower() then return false, "other species" end
  return true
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
      if not b.scanned then return b.label .. " is not scanned" end
      if not b.species or b.species ~= b.hidden then return b.label .. " is a hybrid" end
      if tostring(b.name):lower() ~= bee:lower() then
        return b.label .. " is " .. tostring(b.name) .. ", not " .. bee
      end
    end
  end
  if q.kind == "queen" then
    if not queenOk then return q.label .. " is already mated, its mate is unknown" end
    if d then return "a queen needs no drone" end
  elseif q.kind == "princess" then
    if not d then return "no drone in the robot" end
    if d.kind ~= "drone" then return d.label .. " is not a drone" end
    if d.species ~= q.species then return "princess and drone are different species" end
  else
    return q.label .. " is not a princess"
  end
end

---------------------------------------------------------------- moving
local function swap(method, side, slot)
  bot.select(slot)
  if not keeper[method](side) then error("no apiary on side " .. side, 0) end
end

local commands = {}

function commands.info()
  local sides = {}
  for side = 0, 5 do
    local _, problem = keeper.canWork(side)
    if not problem then
      local upgrades = {}
      for i = 1, 4 do
        local ok, u = pcall(keeper.getIndustrialUpgrade, side, i)
        if ok and type(u) == "table" then upgrades[#upgrades + 1] = u.damage end
      end
      sides[#sides + 1] = { side = side, upgrades = upgrades }
    end
  end
  return { sides = sides, interface = findInterface(), chest = findChest() }
end

-- Which bees are in the chest, as short lines "Species|kinds": Forest|pd
function commands.stock()
  local side, size = findChest()
  if not side then return { bad = "no chest next to the robot" } end
  local kinds, lines, length = {}, {}, 0
  for slot = 1, size do
    local b = read(inv.getStackInSlot(side, slot))
    local species = b and b.kind ~= "other" and tostring(b.label):match("^(.*)%s+%S+$")
    if species then
      local letter = b.kind:sub(1, 1)
      if not (kinds[species] or ""):find(letter) then kinds[species] = (kinds[species] or "") .. letter end
    end
  end
  for species, k in pairs(kinds) do
    length = length + #species + 16
    if length > 7000 then break end              -- a radio message holds 8 KB
    lines[#lines + 1] = species .. "|" .. k
  end
  return { ok = true, stock = lines }
end

-- Take the best pure pair out of the chest: princess to slot 1, drone to slot 2.
function commands.take(a)
  local side, size = findChest()
  if not side then return { bad = "no chest next to the robot" } end
  if describe(QUEEN) or describe(DRONE) then return { bad = "robot hands are full" } end
  local best, queen, drones, why, unknown = nil, nil, {}, {}, false
  for slot = 1, size do
    local b = read(inv.getStackInSlot(side, slot))
    -- an unscanned bee has no name, but its label tells the species
    if b and b.kind ~= "other" and (tostring(b.name):lower() == a.bee:lower()
       or tostring(b.label):lower():match("^(.*)%s+%S+$") == a.bee:lower()) then
      local ok, problem = isPure(b, a.bee)
      if not ok then why[b.kind] = b.label .. ": " .. problem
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
      if b and b.species ~= best.species then
        why.drone = b.label .. ": species differs from the princess"
      elseif b then
        local s = likeness(b.bee, best.bee)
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

-- Take the bees the ME Interface has ready: princess in its slot 1, drone in slot 2.
function commands.fetch(a)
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
  -- Take out whatever is inside first: an old drone must never meet the new princess.
  swap("swapQueen", a.side, OLD_QUEEN)
  swap("swapDrone", a.side, OLD_DRONE)
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "apiary was not empty" } end
  swap("swapDrone", a.side, DRONE)
  swap("swapQueen", a.side, QUEEN)
  if describe(QUEEN) or describe(DRONE) then return { bad = "apiary did not take the bees" } end
  return { ok = true }
end

function commands.pull(a)
  if describe(OLD_QUEEN) or describe(OLD_DRONE) then return { bad = "robot hands are full" } end
  swap("swapQueen", a.side, OLD_QUEEN)
  swap("swapDrone", a.side, OLD_DRONE)
  return { ok = true, queen = describe(OLD_QUEEN), drone = describe(OLD_DRONE) }
end

-- Put back exactly what pull took.
function commands.back(a)
  swap("swapDrone", a.side, OLD_DRONE)
  swap("swapQueen", a.side, OLD_QUEEN)
  return { ok = true }
end

-- Everything in the robot goes to the chest, or without one to the ME network.
function commands.stash()
  local chest = findChest()
  local side, left = chest or findInterface(), 0
  for slot = 1, bot.inventorySize() do
    if bot.count(slot) > 0 then
      if not side then return { bad = "no chest or ME Interface next to the robot" } end
      bot.select(slot)
      bot.drop(side, 64)
      left = left + bot.count(slot)
    end
  end
  if left > 0 then return { bad = (chest and "the chest" or "ME network") .. " does not take the bees back (full?)" } end
  return { ok = true }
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

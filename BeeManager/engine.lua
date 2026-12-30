-- BeeManager engine: decides which bee works in which Industrial Apiary.
-- It runs from an OpenOS timer, so it keeps working while the app is minimized.
--
-- While an apiary runs, its bees are in NO slot: the game keeps the next princess
-- and drones in a hidden list until the cycle ends, and with the Automation Upgrade
-- the next cycle starts in the same tick. So bees are taken out like this:
-- switch the apiary off, let the running cycle finish, and then princess and drones
-- lie still in their slots, where the robot can take them.

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local fs        = require("filesystem")
local serial    = require("serialization")

local DIR, PORT = "/etc/bees/", 4477
local SIDE_NAMES = { [0] = "down", "up", "north", "south", "west", "east" }
local OFFSET = { [0] = { 0, -1, 0 }, { 0, 1, 0 }, { 0, 0, -1 }, { 0, 0, 1 }, { -1, 0, 0 }, { 1, 0, 0 } }
local BEE_ITEMS = { "Forestry:beePrincessGE", "Forestry:beeQueenGE", "Forestry:beeDroneGE" }
local DEFAULTS = { resume = 90, rotate_minutes = 0, warn_minutes = 30, use_queens = false, use_cards = true, special_combs = true, only_special = true, keep_drones = 64, facing = "",
                   me = "", database = "", robots = {}, forced = {} }

local E = { apiaries = {}, items = {}, log = {}, errors = {}, robots = {}, bees = {}, targets = {},
            cfg = {}, blocked = {}, trusted = {}, fits = {}, sleeping = {}, unfit = {}, clock = 0, paused = false, status = "Starting" }
E.DEFAULTS = DEFAULTS
E.VERSION = 17                                     -- change it here and in app.lua together

---------------------------------------------------------------- helpers
local function say(text)
  if E.log[#E.log] and E.log[#E.log].text == text then return end
  E.log[#E.log + 1] = { time = os.date("%H:%M"), text = text }
  E.logged = (E.logged or 0) + 1
  if #E.log > 200 then table.remove(E.log, 1) end
end
E.say = say

local function call(addr, method, ...)
  local r = table.pack(pcall(component.invoke, addr, method, ...))
  if not r[1] then return nil, tostring(r[2]) end
  return table.unpack(r, 2, r.n)
end

local function wait(seconds)
  local untilClock = E.clock + seconds
  repeat coroutine.yield() until E.clock >= untilClock
end

local function waitFor(test, seconds)
  local untilClock = E.clock + seconds
  while true do
    if test() then return true end
    if E.clock >= untilClock then return false end
    wait(0.3)
  end
end

-- Every question to an apiary costs a tick, so many apiaries are asked less often.
local function pace(seconds) return math.max(seconds, #E.apiaries * 0.4 * seconds) end

---------------------------------------------------------------- config files
local function readTable(name)
  local path = DIR .. name
  local h = io.open(path, "r")
  if not h then return {} end                   -- a missing file is an empty one
  local text = h:read("*a")
  h:close()
  local fn, err = load(text, name, "t", {})
  local ok, t
  if fn then ok, t = pcall(fn) end
  if type(t) == "table" and ok then return t end
  E.errors[#E.errors + 1] = tostring(err or t or (name .. " is not a table"))
end

local function writeTable(name, comment, t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local h, err = io.open(DIR .. name, "w")
  if not h then say("Cannot write " .. name .. ": " .. tostring(err)) return end
  h:write("-- " .. comment .. "\nreturn {\n")
  for _, k in ipairs(keys) do
    local v = t[k]
    v = type(v) == "string" and ("%q"):format(v) or type(v) == "table" and serial.serialize(v) or tostring(v)
    h:write(("  [%q] = %s,\n"):format(k, v))
  end
  h:write("}\n")
  h:close()
end

local function saveState()
  local t = { trusted = E.trusted, inside = {}, fits = E.fits, cards = {}, clean = {}, robots = E.known }
  for _, name in ipairs({ "inside", "cards", "clean" }) do      -- apiaries of a robot that did not answer this time
    for machine, x in pairs((E.others or {})[name] or {}) do t[name][machine] = x end
  end
  for _, a in ipairs(E.apiaries) do
    t.cards[a.machine], t.clean[a.machine] = a.cards, a.clean
    t.inside[a.machine] = a.loaded and { bee = a.bee, item = a.item, paired = a.paired, pos = a.pos, side = a.side, plan = a.plan } or a.before
  end
  local text = serial.serialize(t)
  for _, name in ipairs({ "state", "state.old" }) do            -- twice: the power can fail while it writes
    local h = io.open(DIR .. name, "w")
    if h then h:write(text); h:close() end
  end
end
local function loadState()
  for _, name in ipairs({ "state", "state.old" }) do
    local h = io.open(DIR .. name, "r")
    local ok, t = pcall(serial.unserialize, h and h:read("*a") or "")
    if h then h:close() end
    if ok and type(t) == "table" then return t end
  end
  return {}
end

local function buildItems()
  local old, problems = E.byName or {}, {}
  E.items, E.byName = {}, {}
  for name, target in pairs(E.targets) do
    local fluid = nil              -- true, false, or nil: not known
    if type(target) == "table" then fluid = target.fluid end
    local amount = type(target) == "table" and target.amount or target
    if type(name) == "string" and type(amount) == "number" and amount > 0 then
      local it = old[name] or { name = name }
      it.target, it.fluid, it.bees = amount, fluid, {}
      it.wanted = nil
      E.items[#E.items + 1], E.byName[name] = it, it
    else
      problems[#problems + 1] = "targets.cfg: bad amount for " .. tostring(name)
    end
  end
  for bee, made in pairs(E.bees) do
    for _, name in ipairs(type(made) == "table" and made or { made }) do
      local it = E.byName[name]
      if it then it.bees[#it.bees + 1] = bee end
    end
  end
  for _, it in ipairs(E.items) do
    table.sort(it.bees)
    if #it.bees == 0 then problems[#problems + 1] = "no bee makes " .. it.name end
  end
  table.sort(problems)
  E.problems = problems
  E.scanAt = 0
end

function E.save()
  writeTable("bees.cfg", "bee = resource you get after processing its combs", E.bees)
  writeTable("targets.cfg", "resource = amount to keep in the ME network", E.targets)
  writeTable("settings.cfg", "see README; everything here can be changed in the app", E.cfg)
  buildItems()
end

function E.addBee(bee, resource)
  local made = E.bees[bee]
  if type(made) ~= "table" then made = made and { made } or {} end
  for _, name in ipairs(made) do if name == resource then return end end
  made[#made + 1] = resource
  E.bees[bee] = #made == 1 and made[1] or made
  E.blocked[bee] = nil
end

function E.removeBee(bee, resource)
  local made, keep = E.bees[bee], {}
  for _, name in ipairs(type(made) == "table" and made or { made }) do
    if name ~= resource then keep[#keep + 1] = name end
  end
  E.bees[bee] = #keep > 1 and keep or keep[1]
end

function E.setTarget(resource, amount, fluid)
  if fluid == nil then E.targets[resource] = amount
  else E.targets[resource] = { amount = amount, fluid = fluid } end
end

function E.removeItem(resource)
  E.targets[resource] = nil
  for _, bee in ipairs(E.byName[resource] and E.byName[resource].bees or {}) do
    E.removeBee(bee, resource)
  end
end

---------------------------------------------------------------- ME network
-- A fluid of which nothing is stored is not in the answer of the ME network.
local function countFluid(it)
  local list = call(E.me, "getFluidsInNetwork")
  if type(list) ~= "table" then return nil end
  local name, total, found = it.name:lower(), 0, false
  for _, f in ipairs(list) do
    if tostring(f.label):lower() == name or tostring(f.name):lower() == name then
      total, found = total + (f.amount or f.size or 0), true
    end
  end
  return math.floor(total), found
end

local function count(it)
  if it.fluid then
    it.litres = true
    return (countFluid(it))
  end
  it.litres = nil
  if it.id then                                 -- quick question about one exact item
    local st = call(E.me, "getItemInNetwork", it.id)
    if type(st) == "table" and st.label == it.name then return math.floor(st.size or 0) end
  end
  local list = call(E.me, "getItemsInNetwork", { label = it.name })
  if type(list) ~= "table" then return nil end
  local total, last, kinds = 0, nil, 0
  for _, st in ipairs(list) do
    if st.label == it.name then total, last, kinds = total + (st.size or 0), st, kinds + 1 end
  end
  if kinds == 0 and it.fluid == nil then        -- the name was typed: it may be a fluid
    local litres, found = countFluid(it)
    if found then it.litres = true return litres end
  end
  it.id = kinds == 1 and not last.hasTag and { name = last.name, damage = last.damage } or nil
  return math.floor(total)
end

-- Bees in the ME network: species in lower case -> { name, princess, queen, drone, count }
-- Bees kept in chests are read by the robots, see watchChests.
function E.scanBees()
  if E.chests then
    local all = {}
    for _, r in ipairs(E.robots) do
      for key, b in pairs(r.stock or {}) do
        all[key] = all[key] or { name = b.name }
        for _, kind in ipairs({ "princess", "queen", "drone" }) do all[key][kind] = all[key][kind] or b[kind] end
      end
    end
    return all
  end
  local list = call(E.me, "getItemsInNetworkById", BEE_ITEMS)
  if type(list) ~= "table" then return nil end
  local found = {}
  for _, st in ipairs(list) do
    local kind = tostring(st.name):lower():match("bee(%a+)ge$")
    local species = tostring(st.label):match("^(.*)%s+%S+$")
    if species and (kind == "princess" or kind == "queen" or kind == "drone") then
      local key = species:lower()
      found[key] = found[key] or { name = species }
      found[key][kind] = { label = st.label, name = st.name }
    end
  end
  return found
end

-- Names of everything in the ME network: items, fluids, note. The whole list at once would need about 1 KB
-- of memory for each item, more than many computers have, and then NgOS dies with it. So it is read one by
-- one and only the names stay. Some memory is kept back, so that there is enough to go on afterwards.
function E.listItems()
  local items, fluids, note, reserve = {}, {}, nil, nil
  local ok = pcall(function()
    reserve = ("x"):rep(150000)
    local seen, count, started = {}, 0, os.clock()
    for _, f in ipairs(call(E.me, "getFluidsInNetwork") or {}) do
      if type(f.label) == "string" and not seen[f.label] then seen[f.label] = true fluids[#fluids + 1] = f.label end
    end
    seen = {}
    local each = call(E.me, "allItems")
    if not each then note = "Cannot list the ME network, type the exact name" return end
    for st in each do
      local label = st.label
      if type(label) == "string" and not st.hasTag and not seen[label] then seen[label] = true items[#items + 1] = label end
      count = count + 1
      if count >= 50000 or os.clock() - started > 2 then note = "Not all items are listed, you can type the exact name" break end
    end
  end)
  reserve = nil
  if not ok then note = "Not enough memory to list all items, you can type the exact name" end
  table.sort(items)
  table.sort(fluids)
  return items, fluids, note
end

---------------------------------------------------------------- talking to the robots
local replies, counter = {}, 0

local function onMessage(_, _, from, port, _, tag, id, text)
  if port ~= PORT or tag ~= "bees!" then return end
  local ok, reply = pcall(serial.unserialize, text or "")
  if ok and type(reply) == "table" then
    replies[id] = replies[id] or {}
    replies[id][from] = reply
  end
end

local function newId()
  counter = counter + 1
  return ("%d-%d-%d"):format(math.floor(computer.uptime() * 20), counter, math.random(1, 1e6))
end

-- Repeats with the same id until answered; the robot never does the same id twice.
local function ask(robot, cmd, args, tries)
  if cmd == "stash" then args = { keep = math.max(1, E.cfg.keep_drones) } end
  local id, text = newId(), serial.serialize(args or {})
  for _ = 1, tries or E.chests and 10 or 5 do    -- a big chest or a long way takes a while
    call(E.modem, "send", robot.address, PORT, "bees?", id, cmd, text)
    if waitFor(function() return replies[id] and replies[id][robot.address] end, 6) then
      local reply = replies[id][robot.address]
      replies = {}
      robot.energy = reply.energy
      for _, note in ipairs(reply.notes or {}) do say(note) end
      return reply
    end
  end
  return { bad = "robot does not answer (power? bees script running?)", silent = true }
end

---------------------------------------------------------------- bees kept in chests
local KIND = { p = "princess", q = "queen", d = "drone" }
local function readChest(robot)
  local r = ask(robot, "stock", { keep = math.max(1, E.cfg.keep_drones) })
  if not r.ok then return end
  robot.cards = r.cards or {}
  robot.trash = r.trash                         -- it may have been placed or removed
  robot.stock = {}
  for _, l in ipairs(r.stock) do
    local species, kinds = l:match("^(.*)|(%a+)$")
    if species then
      local b = { name = species }
      for letter in kinds:gmatch("%a") do b[KIND[letter]] = true end
      robot.stock[species:lower()] = b
    end
  end
end

local function watchChests()
  while true do
    for _, robot in ipairs(E.robots) do
      if robot.chest then
        while E.lock do wait(0.3) end
        E.lock = robot
        readChest(robot)
        E.lock = nil
      end
    end
    wait(60)
  end
end

-- True when only another robot's chest has this bee.
local function elsewhere(a, bee)
  if not a.robot.chest or #E.robots < 2 then return false end
  local mine, all = (a.robot.stock or {})[bee:lower()], E.scanBees()[bee:lower()]
  return all ~= nil and mine == nil
end

---------------------------------------------------------------- stopping an apiary
-- Off, then wait until the hidden list has been emptied into the slots.
local function finishCycle(a)
  call(a.machine, "setWorkAllowed", false)
  local last, since, unreadable = nil, E.clock, 0
  while true do
    local busy = call(a.machine, "hasWork")
    if busy == false then
      a.left = nil
      wait(0.3)
      if call(a.machine, "hasWork") == false then return true end
    elseif busy == nil then
      unreadable = unreadable + 1
      if unreadable > 30 then return false, "cannot read the apiary (adapter?)" end
    else
      local p, max = call(a.machine, "getWorkProgress") or 0, call(a.machine, "getWorkMaxProgress") or 0
      a.left = math.max(0, math.ceil((max - p) / 20))
      if p ~= last then last, since, a.note = p, E.clock, nil end
      if E.clock - since > math.max(15, pace(3)) then
        -- Stalled by power, night, rain or missing flowers. It only recovers while switched on.
        a.note = "cycle is stalled: check power, flowers, climate, day/rain"
        call(a.machine, "setWorkAllowed", true)
        wait(6)
        call(a.machine, "setWorkAllowed", false)
        since = E.clock
      end
    end
    wait(pace(0.5))
  end
end

---------------------------------------------------------------- one robot job at a time
local function clearInterface(a)
  if a.robot.chest then return end
  call(a.robot.me, "setInterfaceConfiguration", 1)
  call(a.robot.me, "setInterfaceConfiguration", 2)
end

local function withRobot(a, job)
  while E.lock do wait(0.3) end
  E.lock = a
  -- hands must be empty first: bees may be left from an interrupted job
  local r = ask(a.robot, "stash")
  local ok, err, extra
  if r.ok then ok, err, extra = job() else ok, err, extra = false, r.bad, "keep" end
  clearInterface(a)
  E.lock = nil
  return ok, err, extra
end

---------------------------------------------------------------- new program for the robots
-- The store puts it next to this file. From version 5 on a robot takes it over the radio.
local PROGRAM, TAKES_UPDATES, PIECE = "/apps/BeeManager/robot.lua", 5, 3000

function E.checkProgram(whole)                   -- its version is in the first lines
  local f = io.open(PROGRAM, "r")
  local text = f and f:read(whole and "*a" or 4096) or ""
  if f then f:close() end
  E.robotVersion = tonumber(text:match("local VERSION, PORT = (%d+)")) or 0
  return text
end
-- Robots with an older program: those that can take the new one now, and how many need a hand.
function E.outdated()
  local ready, byHand = {}, 0
  for _, r in ipairs(E.found or {}) do
    if r.version < (E.robotVersion or 0) then
      if r.version >= TAKES_UPDATES then ready[#ready + 1] = r else byHand = byHand + 1 end
    end
  end
  return ready, byHand
end

local function updateRobot(r)
  local short, text = "Robot " .. r.address:sub(1, 4), E.checkProgram(true)
  local version, good, why = E.robotVersion, load(text, "=robot.lua")
  if not good then return short .. ": robot.lua on this computer is damaged, update BeeManager again: " .. tostring(why) end
  local parts, sum = math.ceil(#text / PIECE), 0
  for i = 1, #text do sum = (sum * 31 + text:byte(i)) % 2147483647 end
  E.updating = short .. " finishes its job first"
  while E.lock do wait(0.3) end
  E.lock = "update"
  local answer
  for i = 0, parts do
    E.updating = ("%s gets its new program: %d %%"):format(short, math.floor(i / parts * 100))
    answer = ask(r, "update", i == 0 and { part = 0, of = parts, size = #text, sum = sum } or { part = i, data = text:sub((i - 1) * PIECE + 1, i * PIECE) })
    if not answer.ok and i < parts then return short .. ": " .. tostring(answer.bad) end
  end
  E.updating = short .. " restarts"
  local till = E.clock + 120
  while E.clock < till do
    wait(2)
    local now = ask(r, "info", nil, 1)
    if now.version == version then
      r.version = version
      say(("%s runs program version %d now"):format(short, version))
      return nil
    end
    -- the last answer can get lost in the restart, so the version decides
    if now.version and not answer.ok and not answer.silent then return short .. ": " .. tostring(answer.bad) end
  end
  return short .. " does not answer after the update, look at its window"
end

function E.update()
  local list = E.outdated()
  if E.updater or not list[1] then return end
  E.updateError = nil
  E.updater = coroutine.create(function()
    for _, r in ipairs(list) do
      E.updateError = updateRobot(r)
      if E.lock == "update" then E.lock = nil end
      if E.updateError then say(E.updateError) return end
    end
  end)
end
function E.stepUpdate()
  local ok, err = coroutine.resume(E.updater)
  if not ok then E.updateError = "Update error: " .. tostring(err) say(E.updateError) end
  if coroutine.status(E.updater) == "dead" then
    if E.lock == "update" then E.lock = nil end
    E.updater, E.updating = nil, nil
  end
end

local ownCards                                   -- the kinds the robot uses, see below
local function bees(n, d)
  local t = {}
  if n then t[1] = n.label end
  if d then t[#t + 1] = d.size .. " " .. d.label end
  return table.concat(t, " + ")
end

-- Brings the bees back to the chest or ME. Returns true, or false and the reason.
local function unload(a)
  a.state = "UNLOADING"
  a.found = nil
  local acceptQueen = false
  for _ = 1, 5 do
    local ok, err = finishCycle(a)
    if not ok then return false, err end
    local again = false
    ok, err = withRobot(a, function()
      a.note = nil                                -- the error of the last try, this one starts now
      local r = ask(a.robot, "pull", { side = a.side, pos = a.pos, output = a.blocks })
      if not r.ok then return false, r.bad end
      if r.queen and r.queen.kind == "queen" and not acceptQueen then
        -- Stopped right after mating. One more cycle turns her into princess and drones.
        r = ask(a.robot, "back", { side = a.side, pos = a.pos })
        again = r.ok
        return r.ok, r.bad
      end
      a.found = bees(r.queen, r.drone)
      if a.loaded and not r.queen then
        say(("%s: no %s princess inside%s"):format(a.name, a.bee,
          a.automated and " (died? ignoble princesses do)" or ", no Automation Upgrade?"))
        if E.cfg.facing ~= "" then say("If this repeats: is Setup > Robot looks the right direction?") end
      end
      if r.queen and r.queen.kind == "queen" and a.paired then E.trusted[a.bee] = true end
      if a.clean and a.robot.chest then           -- hard restart: not what was noted counts, but what is in there
        r = ask(a.robot, "cards", { side = a.side, pos = a.pos })
        if not r.ok then return false, r.bad end
        a.cards = ownCards(r.installed)
        if a.cards then say(("%s: cards out: %s"):format(a.name, E.cardText(a.cards))) end
      end
      if a.cards then                             -- the cards go home together with the bees
        r = ask(a.robot, "cards", { side = a.side, pos = a.pos, take = a.cards })
        if not r.ok then return false, r.bad end
        a.cards = nil
        saveState()
      end
      r = ask(a.robot, "stash")
      return r.ok, r.bad
    end)
    if not ok then return false, err end
    if not again then
      if a.found ~= "" then say(("%s: back to %s: %s"):format(a.name, a.robot.chest and "the chest" or "ME", a.found)) end
      a.bee, a.item, a.loaded, a.empty, a.note, a.plan = nil, nil, false, true, nil, nil
      a.clean = nil
      saveState()
      return true
    end
    call(a.machine, "setWorkAllowed", true)
    acceptQueen = not waitFor(function() return call(a.machine, "hasWork") end, 5)
  end
  return false, "the queen never finishes her cycle"
end

---------------------------------------------------------------- loading
-- Young bees are unscanned: then only the name is known and it is trusted ("?" = unknown).
local function pure(st, bee)
  local b = type(st) == "table" and st.individual
  if type(b) ~= "table" then return nil, "cannot read bee data" end
  if not b.isAnalyzed then return "?" end
  local x, y = b.active and b.active.species, b.inactive and b.inactive.species
  if not x or not y or x.uid ~= y.uid then return nil, "hybrid" end
  if tostring(b.displayName):lower() ~= bee:lower() then return nil, "other species" end
  return x.uid
end

-- How many traits two bees share. Breeding equal bees keeps the line stable.
local function likeness(a, b)
  local n = 0
  for _, half in ipairs({ "active", "inactive" }) do
    for trait, value in pairs(a[half] or {}) do
      local other = (b[half] or {})[trait]
      if type(value) ~= "table" and value == other then n = n + 1 end
    end
  end
  return n
end

-- Looks at every matching stack in ME through the database and orders the best one.
local function order(a, slot, stack, bee, mate)
  for i = 1, 9 do call(E.database, "clear", i) end
  local _, err = call(E.me, "store", { label = stack.label, name = stack.name }, E.database, 1, 9)
  if err then return nil, "database: " .. err end
  local best, bestScore, why
  for i = 1, 9 do
    local st = call(E.database, "get", i)
    if type(st) == "table" then
      local uid, problem = pure(st, bee)
      if uid and mate and uid ~= "?" and mate.uid ~= "?" and uid ~= mate.uid then uid, problem = nil, "species differs from the princess" end
      if uid then
        local score = mate and likeness(st.individual, mate.bee) or st.individual.isNatural and 1 or 0
        if not best or score > bestScore then
          best, bestScore = { entry = i, uid = uid, bee = st.individual }, score
        end
      else
        why = problem
      end
    end
  end
  if not best then return nil, stack.label .. ": " .. (why or "not found") end
  local ok, e = call(a.robot.me, "setInterfaceConfiguration", slot, E.database, best.entry, 1)
  if not ok then return nil, "ME Interface: " .. tostring(e) end
  return best
end

-- sure: the robot has seen her mate, he is of the same species
local function putIn(a, queenOk, sure)
  a.empty = false
  local r = ask(a.robot, "load", { side = a.side, pos = a.pos, bee = a.bee, queenOk = queenOk })
  if r.ok then
    a.loaded, a.paired = true, not queenOk or sure or E.trusted[a.bee]
    E.trusted[a.bee] = nil
    saveState()
  end
  return r
end

---------------------------------------------------------------- upgrade cards from the chest
-- An apiary reads its cards only when a queen starts, and nothing tells a computer why she does
-- not. So: put a card in, switch on, see if she starts. What helped is remembered in E.fits:
-- bee -> { needs = { { card, count }, ... }, time = card for the hours the bee sleeps }.
local CARD = { plains = 32210, light = 32211, winter = 32213, dryer = 32214, humidifier = 32216, hell = 32217, pollen = 32218,
  desert = 32219, cooler = 32220, seal = 32222, jungle = 32224, ocean = 32226, sky = 32227, heater = 32228, unlight = 32231 }
local CARD_NAME = {}
for name, id in pairs(CARD) do CARD_NAME[id] = name end
function ownCards(installed)
  local list = {}
  for _, c in ipairs(installed or {}) do
    if CARD_NAME[c[1]] and c[1] ~= CARD.pollen then list[#list + 1] = { c[1], c[2] } end
  end
  return list[1] and list or nil
end

function E.cardText(list)
  local t = {}
  for _, c in ipairs(list or {}) do t[#t + 1] = (c[2] > 1 and c[2] .. "x " or "") .. (CARD_NAME[c[1]] or c[1]) end
  return table.concat(t, " + ")
end

local function isNight()
  local hour, minute = os.date("%H:%M"):match("(%d+):(%d+)")
  local time = (tonumber(hour) or 12) + (tonumber(minute) or 0) / 60
  return time < 5.5 or time > 18.5
end

-- What a bee needs by default, from beedb.txt. Two mods can use one name: then a list of two.
-- { t = {lowest, highest}, h = {lowest, highest}, time = "D"/"N"/"B", rain, cave, flower }
local TEMPERATURE = { "icy", "cold", "normal", "warm", "hot", "hellish" }
local HUMIDITY = { [0] = "arid", "normal", "damp" }
local function parse(l)                          -- one line of beedb.txt
  local name, text, products = l:match("^(.-)|.-|.-|([^|]*)|?(.*)$")
  if not name then return end
  local list, i = {}, 0
  for t1, t2, h1, h2, time, rest, flower in text:gmatch("t(%d)(%d) h(%d)(%d) ([DNB])(%a*) f:([^;]+)") do
    list[#list + 1] = { t = { tonumber(t1), tonumber(t2) }, h = { tonumber(h1), tonumber(h2) }, time = time,
      rain = rest:find("r") ~= nil, cave = rest:find("c") ~= nil, flower = flower }
  end
  for part in products:gmatch("[^;]+") do        -- in the same order: mod, exact climate, special products
    i = i + 1
    local mod, t, h, more = part:match("(%w+):(%d)(%d)(.*)")
    if list[i] and mod then
      list[i].mod, list[i].exact = mod, { tonumber(t), tonumber(h) }
      list[i].only = more:match("^:(%a+)")       -- mega, hermit
      list[i].special = more:match("^%S* (.+)$")
    end
  end
  return name, list
end

local wants = {}
function E.wants(bee)
  local key = bee:lower()
  if wants[key] then return wants[key] end
  local list = {}
  local file = io.open("/apps/BeeManager/beedb.txt", "r")
  if file then
    for l in file:lines() do
      if l:sub(1, #key + 1):lower() == key .. "|" then
        list = select(2, parse(l))
        break
      end
    end
    file:close()
  end
  wants[key] = list
  return list
end

function E.wantsText(bee)
  local t = {}
  for _, w in ipairs(E.wants(bee)) do
    local function range(r, names, low, high, what)
      if r[1] <= low and r[2] >= high then return "any " .. what end
      return names[r[1]] .. (r[1] < r[2] and "-" .. names[r[2]] or "") .. " " .. what
    end
    t[#t + 1] = ("%s, %s, %s, near %s%s%s"):format(range(w.t, TEMPERATURE, 1, 6, "climate"), range(w.h, HUMIDITY, 0, 2, "humidity"),
      w.time == "B" and "day and night" or w.time == "N" and "NIGHT ONLY" or "day", w.flower,
      w.rain and ", flies in rain" or "", w.cave and ", needs no sky" or "")
  end
  return table.concat(t, "  or  ")
end

-- The climate a biome card makes, wherever the apiary stands: temperature, humidity
local BIOME = { [CARD.plains] = { 3, 1 }, [CARD.ocean] = { 3, 1 }, [CARD.winter] = { 2, 1 }, [CARD.jungle] = { 4, 2 },
  [CARD.desert] = { 5, 0 }, [CARD.hell] = { 6, 0 } }
local function mayHelp(bee, id)
  local list = E.wants(bee)
  if #list == 0 then return true end
  for _, w in ipairs(list) do
    local b = BIOME[id]
    if b and b[1] >= w.t[1] and b[1] <= w.t[2] and b[2] >= w.h[1] and b[2] <= w.h[2]
      or id == CARD.light and w.time == "D" or id == CARD.unlight and w.time == "N"
      or id == CARD.seal and not w.rain or id == CARD.sky and not w.cave
      or id == CARD.heater and w.t[1] > 1 and w.t[1] < 6 or id == CARD.cooler and w.t[2] < 5
      or id == CARD.humidifier and w.h[1] > 0 or id == CARD.dryer and w.h[2] < 2 then return true end
  end
  return false
end

-- True when every bee of this name sleeps at this hour.
local function asleep(bee)
  local list, awake = E.wants(bee), isNight() and "N" or "D"
  for _, w in ipairs(list) do if w.time == "B" or w.time == awake then return false end end
  return #list > 0
end

local function useCards(a) return a.robot.chest and E.cfg.use_cards and (a.cards or next(a.robot.cards or {})) end

---------------------------------------------------------------- special combs
-- A bee makes its special products only while it is jubilant: the apiary has EXACTLY the climate
-- of its species, whatever its tolerance. A biome card sets a climate wherever the apiary stands,
-- heaters and the like move it by 0.125 each. All numbers are from MTEIndustrialApiary and vanilla.
local CLIMATE = { [CARD.plains] = { 0.8, 0.4 }, [CARD.ocean] = { 0.5, 0.5 }, [CARD.winter] = { 0.25, 0.8 }, [CARD.jungle] = { 0.95, 0.9 },
  [CARD.desert] = { 2, 0 }, [CARD.hell] = { 2, 0 } }
local BIOMES = { CARD.plains, CARD.ocean, CARD.winter, CARD.jungle, CARD.desert, CARD.hell }
local LADDER = { [CARD.heater] = true, [CARD.cooler] = true, [CARD.humidifier] = true, [CARD.dryer] = true }
local function warmth(x) return x <= 0 and 1 or x <= 0.35 and 2 or x <= 0.85 and 3 or x <= 1 and 4 or 5 end
local function wetness(x) return x < 0.3 and 0 or x <= 0.85 and 1 or 2 end

-- The cheapest cards that make climate { t, h }: few slots first, then few cards. nil = impossible.
-- have: card -> count, nil = any. fixed: cards that stay in the apiary anyway, card -> count.
local function climateCards(exact, y, free, have, fixed)
  local biomes, best, cost = BIOMES, nil, nil
  for _, id in ipairs(BIOMES) do if fixed[id] then biomes = { id } end end
  local function step(from, up, down, fits)      -- how many cards of which kind, nil = impossible
    from = from + ((fixed[up] or 0) - (fixed[down] or 0)) / 8
    for n = 0, 16 do
      for _, id in ipairs({ up, down }) do
        if (n == 0 or not have or (have[id] or 0) >= n) and n + (fixed[id] or 0) <= 16 and fits(from + (id == up and n or -n) / 8) then return n, id end
      end
    end
  end
  -- it gets colder above height 64, a little different at every place
  local high = math.max(0, (y or 64) - 60) / 600
  local low = math.max(0, (y or 64) - 68) / 600
  for _, id in ipairs(biomes) do
    local b = CLIMATE[id]
    if (fixed[id] or not have or (have[id] or 0) > 0) and (id == CARD.hell) == (exact[1] == 6) then
      local n, warm = 0, nil
      if id ~= CARD.hell then
        n, warm = step(b[1], CARD.heater, CARD.cooler, function(x)
          return warmth(x - high - 0.002) == exact[1] and warmth(x - low + 0.002) == exact[1]
        end)
      end
      local m, wet = step(b[2], CARD.humidifier, CARD.dryer, function(x) return wetness(x) == exact[2] end)
      if n and m then
        local list = {}
        if not fixed[id] then list[1] = { id, 1 } end
        if n > 0 then list[#list + 1] = { warm, n } end
        if m > 0 then list[#list + 1] = { wet, m } end
        local slots = 0                          -- more of a card that is there already needs no slot
        for _, c in ipairs(list) do if not fixed[c[1]] then slots = slots + 1 end end
        local price = slots * 100 + n + m
        if slots <= free and (not best or price < cost) then best, cost = list, price end
      end
    end
  end
  return best, best and cost // 100
end

-- What a bee needs for its special products: the entry of E.wants, nil when it has none.
-- Two mods can use one name; then the robot looks which one is in its chest.
E.mods = {}
function E.special(bee, robot)
  local list = E.wants(bee)
  local w = list[1]
  if #list > 1 then
    local mod = E.mods[bee]
    if robot and not mod then
      mod = (ask(robot, "who", { bee = bee }).uid or ""):match("^(%w+)")
      E.mods[bee] = mod
    end
    for _, x in ipairs(list) do if x.mod == mod then w = x end end
  end
  if w and w.special and w.exact then return w end
end

local CLIMATE_T, CLIMATE_H = { "Icy", "Cold", "Normal", "Warm", "Hot", "Hellish" }, { [0] = "Arid", "Normal", "Damp" }
function E.specialText(w)                        -- climate, cards
  if w.only == "mega" then return "Mega Apiary", "no card helps" end
  if w.only == "hermit" then return "no creature", "nobody near" end
  return CLIMATE_T[w.exact[1]] .. ", " .. CLIMATE_H[w.exact[2]], E.cardText(climateCards(w.exact, 64, 4, nil, {}))
end

-- Every special product for the list in the app: { bee, w }, ...
function E.specials()
  local all, file = {}, io.open("/apps/BeeManager/beedb.txt", "r")
  if not file then return all end
  for l in file:lines() do
    local name, list = parse(l)
    for _, w in ipairs(list or {}) do if w.special then all[#all + 1] = { name, w } end end
  end
  file:close()
  return all
end

-- The climate a plan was made for. After an update of the list it can be another one: then the bee
-- that works with the old cards comes out once.
local function climateKey(w) return w.only or w.exact[1] .. "/" .. w.exact[2] end
local function planHolds(bee, plan)
  if not plan or not plan.cards then return plan ~= nil and not E.cfg.only_special end
  for _, w in ipairs(E.wants(bee)) do
    if w.special and w.exact and climateKey(w) == plan.climate then return true end
  end
  return false
end

-- Cards for the special products of a.bee. slots = { free = n, fixed = {} } as the robot saw them.
-- Returns a plan: { cards = list } or { why = text }, or nil when there is nothing to plan.
local function planFor(a, needed)
  local w = a.robot.chest and E.cfg.special_combs and E.cfg.use_cards and E.special(a.bee)
  if not w then return nil end
  if w.only == "mega" then return { why = "only the Mega Apiary makes " .. w.special, never = true } end
  if w.only == "hermit" then return { cards = {}, climate = climateKey(w) } end
  if (E.unfit[a.bee] or 0) > E.clock then return { why = "she needs another card as well, no slot is left" } end
  local free = a.slots.free - (needed or 0)
  local list = climateCards(w.exact, a.y, free, a.robot.cards or {}, a.slots.fixed)
  if list then return { cards = list, climate = climateKey(w) } end
  local others = {}                              -- the player's, or forgotten in there
  for id, n in pairs(a.slots.fixed) do if CLIMATE[id] or LADDER[id] then others[#others + 1] = { id, n } end end
  if others[1] then return { why = "needs " .. select(2, E.specialText(w)) .. ", but " .. E.cardText(others) .. " is in there (Hard restart takes it out)" } end
  local ideal, slots = climateCards(w.exact, a.y, 4, nil, a.slots.fixed)
  if slots > free then
    return { why = ("needs %s: %d free slots, there %s %d"):format(E.cardText(ideal), slots, free == 1 and "is" or "are", math.max(0, free)) }
  end
  return { why = "needs " .. E.cardText(ideal) .. ", not in the chest" }
end

-- A bee whose special comb cannot be made stays in the chest (setting only_special). It is noted for
-- each apiary, another one can have more free slots: a.denied[bee] = { why, till, never, slots }
local function strict(a) return a.robot.chest and E.cfg.only_special and E.cfg.special_combs and E.cfg.use_cards end
local function deny(a, bee, plan)
  a.denied = a.denied or {}
  local old = a.denied[bee]
  if not old or old.why ~= plan.why then say(("%s: %s stays in the chest, no special comb: %s"):format(a.name, bee, plan.why)) end
  a.denied[bee] = { why = plan.why, never = plan.never, odd = plan.odd, slots = a.slots, till = E.clock + 180, look = E.clock + 10 }
end
local function denied(a, bee)
  local d = a.denied and a.denied[bee]
  if not d or not strict(a) then return false end
  if d.never then return true end
  if E.clock >= d.till then return false end     -- the robot looks again: a slot may be free now
  if E.clock >= d.look and (E.unfit[bee] or 0) <= E.clock then
    d.look = E.clock + 10
    local w = E.special(bee)                     -- or the missing cards have come into the chest
    if w and w.exact and climateCards(w.exact, a.y, d.slots and d.slots.free or 4, a.robot.cards or {}, d.slots and d.slots.fixed or {}) then return false end
  end
  return true
end
-- Why no apiary takes a bee for this resource; nil when one does or may.
function E.deniedText(it)
  local why
  for _, bee in ipairs(it.bees or {}) do
    for _, a in ipairs(E.apiaries) do
      local d = strict(a) and a.denied and a.denied[bee]
      if not d then return nil end
      why = why or d.why
    end
  end
  return why
end

-- What worked is remembered apart for a bee with a planned climate and without.
local function fitKey(a) return a.plan and a.plan.cards and a.bee .. "|special" or a.bee end
local function otherNeeds(a)                     -- cards against anything but the climate
  local list = {}
  for _, c in ipairs((E.fits[a.bee .. "|special"] or E.fits[a.bee] or {}).needs or {}) do
    if not CLIMATE[c[1]] and not LADDER[c[1]] then list[#list + 1] = c end
  end
  return list
end

-- Changes the cards of an apiary from a.cards to `list`. True when all of them went in.
local function setCards(a, list, hold)
  local old = a.cards or {}
  a.cards = {}
  for _, c in ipairs(old) do a.cards[#a.cards + 1] = c end
  for _, c in ipairs(list) do a.cards[#a.cards + 1] = c end
  saveState()                                    -- before the robot moves: a crash must not lose a card
  local r = ask(a.robot, "cards", { side = a.side, pos = a.pos, take = old, put = list, hold = hold })
  if not r.ok then return false, r end
  -- A robot that lost power before it could answer does the job twice and then reports 0 cards. So what
  -- really is in there counts, less the player's own cards.
  local got, all = {}, true
  for _, c in ipairs(r.placed) do got[c[1]] = c[2] end
  if a.slots then
    for _, c in ipairs(r.installed or {}) do got[c[1]] = math.max(got[c[1]] or 0, c[2] - (a.slots.fixed[c[1]] or 0)) end
  end
  a.cards = nil
  for _, c in ipairs(list) do
    local n = got[c[1]] or 0
    all = all and n == c[2]
    if n > 0 then a.cards = a.cards or {} a.cards[#a.cards + 1] = { c[1], n } end
  end
  saveState()
  return all, r
end

-- Before the bees go in: the climate for special products, what the bee cannot live without, then
-- night and rain if slots are left.
local function prepareCards(a)
  a.plan, a.retry = nil, E.clock + 120
  local special = a.robot.chest and E.cfg.special_combs and E.cfg.use_cards and E.special(a.bee, a.robot)
  if special then readChest(a.robot) end         -- the cards of the last bee may just have come back
  if not useCards(a) then
    if special and special.only == "hermit" then a.plan = { cards = {}, climate = climateKey(special) }
    elseif special then
      a.plan = { why = special.only and "only the Mega Apiary makes " .. special.special or "needs " .. select(2, E.specialText(special)) .. ", not in the chest", never = special.only and true }
      a.slots, a.retry = nil, nil
      if not strict(a) then say(("%s: %s: no special comb: %s"):format(a.name, a.bee, a.plan.why)) end
    end
    return
  end
  local r = ask(a.robot, "cards", { side = a.side, pos = a.pos })
  if not r.ok then
    if special and strict(a) then a.plan = { why = r.bad or "the robot cannot read the cards", odd = true } end
    return
  end
  local fixed, mine = {}, {}
  for _, c in ipairs(a.cards or {}) do mine[c[1]] = math.max(mine[c[1]] or 0, c[2]) end
  a.slots, a.guess = { free = r.free, fixed = fixed }, nil
  for _, c in ipairs(r.installed or {}) do
    local left = c[2] - (mine[c[1]] or 0)
    if left > 0 then fixed[c[1]] = left else a.slots.free = a.slots.free + 1 end
  end

  local function fill(plan)
    a.plan = plan
    if plan then plan.slots = a.slots end        -- kept in the state file
    local list, planned = {}, 0
    if plan and plan.cards then
      for _, c in ipairs(plan.cards) do list[#list + 1] = c end
      planned = #list
      for _, c in ipairs(otherNeeds(a)) do list[#list + 1] = c end
    else
      for _, c in ipairs((E.fits[a.bee] or {}).needs or {}) do list[#list + 1] = c end
    end
    local known, have = E.fits[fitKey(a)] or {}, a.robot.cards
    local asked = #list
    local free = a.slots.free
    for _, c in ipairs(list) do if fixed[c[1]] then free = free + 1 end end
    local time = known.time or (mayHelp(a.bee, CARD.light) and CARD.light or CARD.unlight)
    for _, id in ipairs({ time, CARD.seal }) do
      if #list < free and not fixed[id] and (id == known.time or mayHelp(a.bee, id)) and (have[id] or 0) > 0 then list[#list + 1] = { id, 1 } end
    end
    if #list == 0 and not a.cards then return true end
    local _, reply = setCards(a, list)
    if a.cards then say(("%s: cards in: %s"):format(a.name, E.cardText(a.cards))) end
    local placed = {}
    for _, c in ipairs(a.cards or {}) do placed[c[1]] = c[2] end
    for i = 1, asked do
      local c = list[i]
      if placed[c[1]] ~= c[2] then
        if i <= planned then return false end
        say(("%s: %s needs %s: %s"):format(a.name, a.bee, E.cardText(list), reply.bad or "not enough cards or no free slot"))
        break
      end
    end
    return true
  end

  local needs = 0
  for _, c in ipairs(otherNeeds(a)) do if not fixed[c[1]] then needs = needs + 1 end end
  local plan = planFor(a, needs)
  if strict(a) and plan and plan.why then a.plan = plan return end
  if not fill(plan) then                         -- a wrong climate is worse than none
    if strict(a) then a.plan = { why = "a card did not go in", odd = true } return end
    a.retry = E.clock + 1800
    fill({ why = "a card did not go in" })
  end
  if a.plan and a.plan.why then say(("%s: %s: no special comb: %s"):format(a.name, a.bee, a.plan.why)) end
end

-- A mated queen does not start. Returns "works", "wait" (known bee, only night or rain) or "stopped".
local function fit(a)
  local known, result = E.fits[fitKey(a)], "stopped"
  a.state, a.note = "LOADING", "queen does not start, trying upgrade cards"
  withRobot(a, function()
    call(a.machine, "setWorkAllowed", false)
    local r = ask(a.robot, "cards", { side = a.side, pos = a.pos, look = true })
    if not r.ok or r.queen ~= "queen" then return true end
    if known and not a.waited then
      a.waited, result = true, "wait"
      return true
    end
    E.fits[fitKey(a)] = nil
    -- the planned climate is her own: it stays, only the rest is searched
    local base = a.plan and a.plan.cards or {}
    _, r = setCards(a, base)
    readChest(a.robot)
    if #base > 0 and (r.free or 0) == 0 then
      -- no slot to try anything else. Mostly it is night or rain: wait once, then give up the special comb
      if not a.waited then
        a.waited, result = true, "wait"
        ask(a.robot, "stash")
        return true
      end
      if strict(a) then
        E.unfit[a.bee], result = E.clock + 900, "special"
        deny(a, a.bee, { why = "she does not start in her own climate with these slots (flowers, night, rain?)" })
        ask(a.robot, "stash")
        return true
      end
      say(("%s: %s does not start in her own climate, trying other cards"):format(a.name, a.bee))
      E.unfit[a.bee] = E.clock + 3600            -- the special comb is tried again after an hour
      base, a.plan = {}, planFor(a)
      a.plan.slots, a.plan.never = a.slots, true
      say(("%s: %s: no special comb: %s"):format(a.name, a.bee, a.plan.why))
      _, r = setCards(a, base)
      readChest(a.robot)
    end
    local free = r.free or 0
    local have, tried = a.robot.cards or {}, 0
    if free == 0 then say(a.name .. ": no free slot for an upgrade card") return true end

    local function starts()
      tried = tried + 1
      call(a.machine, "setWorkAllowed", true)
      if waitFor(function() return call(a.machine, "hasWork") end, 1.5) then return true end
      call(a.machine, "setWorkAllowed", false)
      return false
    end
    -- list: cards that stay the same. ladder: a card of which one more is added until it works.
    local function try(list, ladder)
      local put = {}
      for _, c in ipairs(base) do put[#put + 1] = c end
      for _, id in ipairs(list) do put[#put + 1] = { id, 1 } end
      if ladder then put[#put + 1] = { ladder, 1 } end
      local most = ladder and math.min(16, have[ladder]) or 1
      if not setCards(a, put, most > 1 and { ladder, most - 1 } or nil) then return false end
      if starts() then return true end
      for n = 2, most do
        a.cards[#a.cards][2] = n
        saveState()
        if not ask(a.robot, "more", { side = a.side, pos = a.pos, card = ladder }).ok then
          a.cards[#a.cards][2] = n - 1
          break
        end
        if starts() then return true end
      end
      return false
    end
    -- first only what fits the bee's default genes, then everything: her line may have been bred
    local expected = true
    local function owned(names)
      local t = {}
      for _, name in ipairs(names) do
        if (have[CARD[name]] or 0) > 0 and (not expected or mayHelp(a.bee, CARD[name])) then t[#t + 1] = CARD[name] end
      end
      return t
    end
    local function search()
      local single = owned(isNight() and { "light", "sky", "seal", "unlight" } or { "unlight", "sky", "seal", "light" })
      if a.plan and a.plan.cards then             -- her climate is right already
        for _, id in ipairs(single) do if try({ id }) then return true end end
        for i, id in ipairs(single) do
          for j = i + 1, free > 1 and #single or 0 do if try({ id, single[j] }) then return true end end
        end
        return false
      end
      local biomes, ladders = owned({ "plains", "jungle", "desert", "ocean", "winter", "hell" }), owned({ "heater", "cooler", "humidifier", "dryer" })
      local function climate(with)
        for _, id in ipairs(biomes) do if try({ id, with }) then return true end end
        for _, id in ipairs(ladders) do if try({ with }, id) then return true end end
      end
      for _, id in ipairs(single) do if try({ id }) then return true end end
      if climate() then return true end
      if free < 2 then return false end
      for i, id in ipairs(single) do
        for j = i + 1, #single do if try({ id, single[j] }) then return true end end
      end
      for _, id in ipairs(single) do if climate(id) then return true end end
    end
    local good = starts()
    if not good and asleep(a.bee) then
      local card = isNight() and CARD.light or CARD.unlight
      good = (have[card] or 0) > 0 and try({ card })
      local first = E.sleeping[a.bee] or E.clock
      E.sleeping[a.bee] = first
      -- One slot cannot wake her and fix the rest. After a whole day without luck try it anyway.
      if not good and free < 2 and E.clock - first < 1300 then
        result = "asleep"
        say(("%s: %s sleeps by %s, trying later"):format(a.name, a.bee, isNight() and "night" or "day"))
        ask(a.robot, "stash")
        return true
      end
    end
    E.sleeping[a.bee] = nil
    if not good then good = search() end
    if not good and #E.wants(a.bee) > 0 then
      expected = false
      good = search()
    end
    if good then
      local needs, time = {}, nil
      for _, c in ipairs(a.cards or {}) do
        if c[1] == CARD.light or c[1] == CARD.unlight then time = c[1]
        elseif c[1] ~= CARD.seal and not (a.plan and a.plan.cards and (CLIMATE[c[1]] or LADDER[c[1]])) then needs[#needs + 1] = { c[1], c[2] } end
      end
      E.fits[fitKey(a)] = { needs = needs, time = time }
      say(("%s: %s works with: %s"):format(a.name, a.bee, a.cards and E.cardText(a.cards) or "no card"))
      result = "works"
    else
      say(("%s: %s: none of the cards in the chest helps (%d tries)"):format(a.name, a.bee, tried))
    end
    ask(a.robot, "stash")                         -- the rest of the cards goes home
    saveState()
    return true
  end)
  a.note = nil
  if result == "wait" then
    call(a.machine, "setWorkAllowed", true)
    a.note = "waiting for day or dry weather"
  end
  return result
end

-- Returns true, or false, reason, and "keep" when it is not the bee's fault.
local function loadBee(a)
  a.state = "LOADING"
  call(a.machine, "setWorkAllowed", false)
  if a.robot.chest then
    return withRobot(a, function()
      prepareCards(a)
      if strict(a) and a.plan and a.plan.why then
        local plan = a.plan
        if a.cards then setCards(a, {}) ask(a.robot, "stash") end
        a.plan = nil
        deny(a, a.bee, plan)
        return false, plan.why, "special"
      end
      if a.denied then a.denied[a.bee] = nil end
      local r = ask(a.robot, "take", { bee = a.bee, queenOk = E.cfg.use_queens or E.trusted[a.bee] or false })
      if r.ok then
        if r.ignoble then say(a.bee .. ": ignoble princess, she can die out") end
        if r.queen then say(("%s: a mated %s queen from the chest%s"):format(a.name, a.bee, r.sure and ", her mate is of the same species" or "")) end
        r = putIn(a, r.queen, r.sure)
        if r.ok then return true end
      end
      ask(a.robot, "stash")
      return false, r.bad, r.silent and "keep" or nil
    end)
  end
  return withRobot(a, function()
    local stock = E.scanBees()
    if not stock then return false, "ME network offline", "keep" end
    local have = stock[a.bee:lower()] or {}
    local queenOk, first, err = false, nil, nil
    if have.princess and have.drone then
      first, err = order(a, 1, have.princess, a.bee)
      if first then
        if first.bee.isNatural == false then say(a.bee .. ": ignoble princess, she can die out") end
        first, err = order(a, 2, have.drone, a.bee, first)
      end
    elseif have.queen then                       -- "check": the robot reads her mate from the item
      queenOk = E.cfg.use_queens or E.trusted[a.bee] or "check"
      first, err = order(a, 1, have.queen, a.bee)
    else
      err = "no " .. a.bee .. (have.princess and " drone" or " princess") .. " in ME"
    end
    if not first then return false, err end

    local r
    waitFor(function()
      r = ask(a.robot, "fetch", { bee = a.bee, queenOk = queenOk })
      return not r.waiting
    end, 20)
    clearInterface(a)
    if r.ok then
      r = putIn(a, queenOk and true, r.sure)
      if r.ok then return true end
    end
    local reason = r.waiting and "ME Interface gave no bees" or r.bad
    ask(a.robot, "stash")
    return false, reason, r.silent and "keep" or nil
  end)
end

---------------------------------------------------------------- queue
local function used(field, value, except)
  for _, a in ipairs(E.apiaries) do
    if a ~= except and a[field] == value then return a end
  end
end
E.used = used

-- "Make now": E.cfg.forced[resource] = { n, hold }. The highest n was pressed last and goes first. It ends
-- when the wanted amount is there; hold = it was there already, then it runs until switched off.
local function forced(name) return (E.cfg.forced or {})[name] end
E.isForced = forced
local function updateWanted(it)
  local f = forced(it.name)
  if f and it.have >= it.target and not f.hold then
    E.cfg.forced[it.name], f = nil, nil
    writeTable("settings.cfg", "see README; everything here can be changed in the app", E.cfg)
    say(it.name .. " is done, back to the normal order")
  end
  if f then it.wanted = true return end
  if it.have >= it.target then it.wanted = false
  elseif it.wanted == nil or it.have < it.target * E.cfg.resume / 100 then it.wanted = true end
end

local function forcedItems()                     -- the newest first
  local list = {}
  for name in pairs(E.cfg.forced or {}) do
    if E.byName[name] and E.byName[name].wanted then list[#list + 1] = E.byName[name] end
  end
  table.sort(list, function(x, y) return forced(x.name).n > forced(y.name).n end)
  return list
end

local function pick(a)
  local list = forcedItems()
  for _, it in ipairs(E.items) do list[#list + 1] = it end    -- sorted, emptiest first
  for _, it in ipairs(list) do
    if it.wanted and it.name ~= a.skip and not used("item", it.name, a) then
      for _, bee in ipairs(it.bees) do
        if not used("bee", bee, a) and (E.blocked[bee] or 0) <= E.clock and not denied(a, bee) and not elsewhere(a, bee) then return it, bee end
      end
    end
  end
end

-- Before a working bee is taken out for a forced one: would that one really run here?
local function canMake(a, it)
  for _, bee in ipairs(it.bees) do
    if not used("bee", bee, a) and (E.blocked[bee] or 0) <= E.clock and not elsewhere(a, bee) then
      local d = a.denied and a.denied[bee]
      if not strict(a) or not E.special(bee) then return true end
      if not (d and d.odd and E.clock < d.till + 1500) then
        local cards = {}                         -- those in the apiary go home before
        for id, n in pairs(a.robot.cards or {}) do cards[id] = n end
        for _, c in ipairs(a.cards or {}) do cards[c[1]] = (cards[c[1]] or 0) + c[2] end
        local slots = not a.guess and (d and d.slots or a.slots) or { free = 4, fixed = {} }
        local plan = planFor({ bee = bee, y = a.y, slots = slots, robot = { chest = true, cards = cards } })
        if not (plan and plan.why) then return true end
        if not d then deny(a, bee, plan) end
      end
    end
  end
  return false
end

-- True when this apiary has to give its place to a forced resource.
local function mustYield(a)
  for _, it in ipairs(forcedItems()) do
    local f, taken = forced(it.name), used("item", it.name) ~= nil
    if not taken then
      for _, bee in ipairs(it.bees) do
        if bee == a.bee and (forced(a.item) or { n = 0 }).n < f.n then      -- the same bee makes both
          a.item = it.name
          return false
        end
      end
      local best, rank
      for _, o in ipairs(E.apiaries) do
        if o.yieldTo == it.name or not o.loaded and o.state == "IDLE" and canMake(o, it) then taken = true break end
        if o.loaded and o.state == "WORKING" and o.item and E.byName[o.item] then
          local mine, x = forced(o.item), E.byName[o.item]
          local r = mine and -mine.n or 1 + (x.have or 0) / x.target    -- the fullest first, then the oldest forced one
          if (not mine or mine.n < f.n) and (not best or r > rank) and canMake(o, it) then best, rank = o, r end
        end
      end
      if not taken and best == a then
        a.yieldTo = it.name
        say(("%s: %s makes room for %s"):format(a.name, a.bee, it.name))
        return true
      end
    end
  end
  return false
end

local function sortQueue()
  table.sort(E.items, function(x, y)
    if (x.wanted or false) ~= (y.wanted or false) then return x.wanted or false end
    local rx, ry = (x.have or 0) / x.target, (y.have or 0) / y.target
    if rx ~= ry then return rx < ry end
    return x.name < y.name
  end)
end

function E.force(name, on)
  local it, last = E.byName[name], 0
  if not it then return end
  for _, f in pairs(E.cfg.forced) do last = math.max(last, f.n) end
  E.cfg.forced[name] = on and { n = last + 1, hold = (it.have or 0) >= it.target } or nil
  for other in pairs(E.cfg.forced) do if not E.byName[other] then E.cfg.forced[other] = nil end end
  writeTable("settings.cfg", "see README; everything here can be changed in the app", E.cfg)
  it.wanted = on and true or nil
  if not on and it.have then updateWanted(it) end
  if on then
    for _, bee in ipairs(it.bees) do             -- forget old refusals: something may have been repaired
      E.blocked[bee], E.unfit[bee] = nil, nil
      for _, a in ipairs(E.apiaries) do
        a.guess = true
        if a.denied then a.denied[bee] = nil end
      end
    end
  end
  say(on and "Make now: " .. name or name .. ": back to the normal order")
end

---------------------------------------------------------------- one apiary
-- The apiary piles up young drones; at 64 they would leave together with the combs.
-- Comes back when about 24 new ones should be there, at the latest after 10 minutes.
local function trim(a, seconds)
  local r
  withRobot(a, function()
    r = ask(a.robot, "trim", { side = a.side, pos = a.pos })
    return r.ok, r.bad
  end)
  if not (r and r.ok) then return 120 end
  if (r.swept or 0) > 0 then
    a.blocks = true
    a.trashed = (a.trashed or 0) + r.swept
    say(("%s: %d drones lay in the output, the pipe does not take bees"):format(a.name, r.swept))
  end
  if r.count > 1 then a.trashed = (a.trashed or 0) + r.count - 1 end
  return math.max(30, math.min(600, seconds * 24 / math.max(1, r.count)))
end

-- An apiary with a full output starts nothing. Bees in it are taken out, once per standstill.
local function sweep(a)
  if a.swept or (tonumber(a.robot.version) or 0) < 7 then return false end
  a.swept = true
  local r
  withRobot(a, function()
    r = ask(a.robot, "sweep", { side = a.side, pos = a.pos, keep = math.max(1, E.cfg.keep_drones) })
    return r.ok, r.bad
  end)
  if not r or (r.count or 0) == 0 then return false end
  a.blocks = true
  say(("%s: %d bees blocked the output, taken out. The pipe behind it does not take bees"):format(a.name, r.count))
  return true
end

-- Watches a working apiary. Returns "done", "rotate" or "stopped".
local function work(a)
  a.state, a.waited = "WORKING", nil
  local started, changed, lastHave, idle, lastP, moved = E.clock, E.clock, nil, nil, nil, E.clock
  local trimAt, trimmed, forceAt = E.clock + 60, E.clock, 0
  while true do
    wait(pace(1))
    local it = E.byName[a.item]
    if not it then
      say(a.name .. ": " .. a.item .. " was removed from the list")
      return "done"
    end
    if strict(a) and a.plan and a.plan.why then   -- loaded before the setting was switched on
      say(("%s: %s goes back, no special comb: %s"):format(a.name, a.bee, a.plan.why))
      return "cards"
    end
    local mine = false
    for _, bee in ipairs(it.bees) do mine = mine or bee == a.bee end
    if not mine or it.wanted == false then
      if mine then say(("%s: %s reached (%d)"):format(a.name, a.item, it.have or 0)) end
      return "done"
    end
    if not E.meOk then
      call(a.machine, "setWorkAllowed", false)
      a.note = "ME network offline, apiary switched off"
      while not E.meOk do wait(1) end
      call(a.machine, "setWorkAllowed", true)
      a.note, idle, moved = nil, nil, E.clock
    end

    if a.robot.trash and E.clock >= trimAt then
      local seconds = E.clock - trimmed
      trimmed = E.clock
      trimAt = E.clock + trim(a, seconds)
    end

    if E.clock >= forceAt then
      forceAt = E.clock + 3
      if mustYield(a) then return "rotate" end
    end

    local p = call(a.machine, "getWorkProgress")
    if call(a.machine, "hasWork") then
      idle = nil
      if p ~= lastP then
        lastP, moved, a.note, a.waited, a.swept = p, E.clock, nil, nil, nil
        -- mating takes 100 ticks at most, so this is a queen at work: the bee can live here
        if a.robot.chest and not E.fits[fitKey(a)] and (call(a.machine, "getWorkMaxProgress") or 0) > 100 then
          local needs = {}
          for _, c in ipairs(a.cards or {}) do
            if c[1] ~= CARD.light and c[1] ~= CARD.unlight and c[1] ~= CARD.seal
              and not (a.plan and a.plan.cards and (CLIMATE[c[1]] or LADDER[c[1]])) then needs[#needs + 1] = { c[1], c[2] } end
          end
          E.fits[fitKey(a)] = { needs = needs }
          saveState()
        end
      end
      if E.clock - moved > math.max(20, pace(3)) then a.note = "stalled: check power, flowers, climate, day/rain" end
    else
      idle = idle or E.clock
      if E.clock - idle > (a.waited and 700 or math.max(12, pace(2.5))) then
        if sweep(a) then
          a.state, idle = "WORKING", nil
        else
          if not useCards(a) then return "stopped" end
          local result = fit(a)
          if result == "stopped" or result == "asleep" or result == "special" then return result end
          a.state, idle = "WORKING", nil
          if result == "wait" then idle = E.clock end
        end
      end
    end

    -- the cards for her special comb are in the chest now, or the setting was changed
    if E.clock >= (a.retry or 0) and a.plan and a.plan.why and not a.plan.never then
      a.retry = E.clock + 30
      local needs = 0
      for _, c in ipairs(otherNeeds(a)) do if not (a.slots and a.slots.fixed[c[1]]) then needs = needs + 1 end end
      -- the slots were never counted when no card was in the chest: then the next loading does it
      local plan = a.slots and planFor(a, needs)
      if plan and plan.cards or not a.slots and next(a.robot.cards or {}) then
        say(("%s: the cards for the special comb of %s are here"):format(a.name, a.bee))
        return "cards"
      end
      if plan and plan.why then a.plan.why = plan.why end
    end

    if it.have ~= lastHave then lastHave, changed = it.have, E.clock end
    if E.cfg.warn_minutes > 0 and E.clock - changed > E.cfg.warn_minutes * 60 then
      say(("%s: no new %s for %d min, check combs and name"):format(a.name, a.item, E.cfg.warn_minutes))
      changed = E.clock
      a.skip = not forced(a.item) and a.item or nil
      if a.skip and pick(a) then return "rotate" end
      a.skip = nil
    end
    if E.cfg.rotate_minutes > 0 and not forced(a.item) and E.clock - started > E.cfg.rotate_minutes * 60 then
      a.skip = a.item
      if pick(a) then return "rotate" end
      a.skip = nil
    end
  end
end

local function apiaryLoop(a)
  while not E.ready do wait(0.5) end
  -- After a restart keep the bee that is already working, if it is still needed.
  local before = a.before
  a.before = nil
  local it = before and E.byName[before.item]
  if it and it.wanted and not used("item", before.item, a) and not used("bee", before.bee, a)
     and call(a.machine, "hasWork") and call(a.machine, "isWorkAllowed")
     -- loaded by an older version or for a climate that was wrong in the list: once out and in again, with the cards for her special comb
     and (planHolds(before.bee, before.plan) or not (a.robot.chest and E.cfg.special_combs and E.cfg.use_cards and E.special(before.bee))) then
    a.bee, a.item, a.loaded, a.paired, a.plan = before.bee, before.item, true, before.paired, before.plan
    a.slots, a.retry = a.plan and a.plan.slots, 60
    if a.plan and a.plan.why then                -- the note is from before the restart, the list may be newer
      local special = false
      for _, w in ipairs(E.wants(a.bee)) do special = special or w.special and w.exact end
      if not special then a.plan = nil end
    end
    say(a.name .. ": still working, " .. a.bee)
  end

  while true do
    local result = a.loaded and work(a)
    local bee = a.bee
    if not a.empty then
      local ok, err = unload(a)
      while not ok do
        a.state, a.note = "PROBLEM", err
        say(a.name .. ": " .. tostring(err))
        wait(20)
        if E.lock then a.note = "waiting for the robot, last try: " .. tostring(err) end
        ok, err = unload(a)
      end
    end
    if result == "stopped" and a.found ~= "" then
      say(("%s: %s does not work here: flowers, climate, power, full output?"):format(a.name, bee))
      E.blocked[bee] = E.clock + 600
    elseif result == "asleep" then
      E.blocked[bee] = E.clock + 300
    end

    local nextItem, nextBee = pick(a)
    if not nextItem then
      a.skip = nil
      nextItem, nextBee = pick(a)
    end
    a.skip = nil
    if not nextItem then
      a.state = "IDLE"
      repeat
        wait(1)
        nextItem, nextBee = pick(a)
      until nextItem
    end
    a.yieldTo = nil
    a.item, a.bee = nextItem.name, nextBee          -- reserved before anything can yield
    if not (a.denied and a.denied[a.bee]) then say(("%s: loading %s for %s"):format(a.name, a.bee, a.item)) end
    local ok, err, keep = loadBee(a)
    if ok then
      call(a.machine, "setWorkAllowed", true)
      say(a.name .. ": " .. a.bee .. " is in")
    elseif keep == "special" then                -- she waits in the chest, the next bee may come
      a.bee, a.item, a.loaded, a.state = nil, nil, false, "IDLE"
      wait(0.5)
    else
      say(a.name .. ": " .. tostring(err))
      -- The bee may still sit in an apiary that has not been emptied since the start.
      local unsearched = false
      for _, other in ipairs(E.apiaries) do unsearched = unsearched or not (other.empty or other.loaded) end
      if not keep then E.blocked[a.bee] = E.clock + (unsearched and 20 or 300) end
      a.state, a.note = "PROBLEM", err
      a.bee, a.item, a.loaded = nil, nil, false
      wait(keep and 20 or 2)
      a.note = nil
    end
  end
end

---------------------------------------------------------------- finding the hardware
function E.list(ctype)
  local found = {}
  for addr in component.list(ctype, true) do found[#found + 1] = addr end
  table.sort(found)
  return found
end

local function findOne(ctype, prefix, what, problems)
  local fits = {}
  for _, addr in ipairs(type(ctype) == "table" and ctype or E.list(ctype)) do
    if addr:sub(1, #prefix) == prefix then fits[#fits + 1] = addr end
  end
  if #fits == 1 then return fits[1] end
  problems[#problems + 1] = #fits == 0 and ("No " .. what .. " found")
    or (#fits .. " of " .. what .. ": choose one in Setup")
end

-- What can read the ME network. A Dual Interface or the controller is enough when the bees
-- are in a chest; handing bees to a robot needs a real ME Interface.
function E.readers()
  for _, ctype in ipairs({ "me_interface", "fluid_interface", "me_controller" }) do
    local found = E.list(ctype)
    if #found > 0 then return found, ctype end
  end
  return {}
end

local function coordinates(addr)
  local x, y, z = call(addr, "getCoordinates")
  if type(x) == "table" then
    return x[1] or x.x, x[2] or x.y, x[3] or x.z
  end
  return x, y, z
end

local function key(x, y, z) return ("%d,%d,%d"):format(x, y, z) end

-- The robot knows after how many steps and on which sides it touches apiaries, the machines know
-- their coordinates. Its home and the direction it looks are where both agree.
local function locate(robot, machines, fixed)
  local facing = fixed and fixed.facing or E.cfg.facing
  local walks = false
  for _, s in ipairs(robot.sides) do walks = walks or s.pos > 0 end
  local spots, seen = {}, {}
  local first = robot.sides[1]
  for look = 2, walks and 5 or 2 do
    if not walks or facing == "" or facing == SIDE_NAMES[look] then
      local f = walks and OFFSET[look] or { 0, 0, 0 }
      local function at(s, x, y, z)
        local d = OFFSET[s.side]
        return key(x + f[1] * s.pos + d[1], y + d[2], z + f[3] * s.pos + d[3])
      end
      for _, m in ipairs(machines) do
        local o = OFFSET[first.side]
        local x, y, z = m.x - o[1] - f[1] * first.pos, m.y - o[2], m.z - o[3] - f[3] * first.pos
        if fixed and fixed.x then x, y, z = fixed.x, fixed.y, fixed.z end
        local found, all = {}, true
        for i, s in ipairs(robot.sides) do
          found[i] = machines[at(s, x, y, z)]
          all = all and found[i] ~= nil
        end
        -- two places that lead to the same apiaries are no question for the user
        local id = ""
        for i = 1, all and #found or 0 do id = id .. found[i].address .. " " end
        if all and not seen[id] then
          seen[id] = true
          spots[#spots + 1] = found
        end
      end
    end
  end
  return spots, walks
end

local function connect()
  local problems = {}
  E.modem = nil
  for _, addr in ipairs(E.list("modem")) do
    if not E.modem or call(addr, "isWireless") then E.modem = addr end
  end
  if not E.modem then problems[1] = "No wireless network card in this computer" end
  local readers, readerType = E.readers()
  E.me = findOne(readers, E.cfg.me, "ME Interface", problems)

  local machines = {}
  local all, named = E.list("gt_machine"), {}
  for _, addr in ipairs(all) do
    if tostring((call(addr, "getName"))):lower():gsub("%s", ""):find("industrialapiary") then
      named[#named + 1] = addr
    end
  end
  for _, addr in ipairs(#named > 0 and named or all) do
    local x, y, z = coordinates(addr)
    if x then
      local m = { address = addr, x = x, y = y, z = z }
      machines[#machines + 1], machines[key(x, y, z)] = m, m
    end
  end
  if #machines == 0 then problems[#problems + 1] = "No Industrial Apiary found (adapter touching it?)" end
  if #problems > 0 then return problems end

  -- everyone who answers within 3 seconds
  call(E.modem, "open", PORT)
  call(E.modem, "setStrength", 400)
  local id = newId()
  call(E.modem, "broadcast", PORT, "bees?", id, "info", "{}")
  wait(3)
  local robots = {}
  for from, r in pairs(replies[id] or {}) do
    r.address = from
    robots[#robots + 1] = r
  end
  replies = {}
  local saved = loadState()
  -- one that is in the middle of a job answers when it is done
  E.known = E.known or saved.robots or {}
  for i = #E.known, 1, -1 do
    local r, here = { address = E.known[i] }, false
    for _, x in ipairs(robots) do here = here or x.address == r.address end
    if not here then
      E.status = "Waiting for robot " .. r.address:sub(1, 4) .. "..."
      r.version = ask(r, "info", nil, 6).version
      if r.version then robots[#robots + 1] = r else table.remove(E.known, i) end
    end
  end
  E.found = robots                               -- also those that cannot work yet
  table.sort(robots, function(a, b) return a.address < b.address end)
  for _, r in ipairs(robots) do
    local short = r.address:sub(1, 4)
    if r.version < 4 then return { "Robot " .. short .. " has an old program" } end
    E.status = "Robot " .. short .. " walks along the apiaries..."
    local s = ask(r, "survey", nil, 30)
    if not s.ok then return { "Robot " .. short .. ": " .. tostring(s.bad) } end
    r.sides, r.interface, r.chest, r.trash = s.sides, s.interface, s.chest, s.trash
  end
  E.robots = robots
  if #robots == 0 then return { "No robot answers (bees script running, card, charged?)" } end

  E.chests = false
  local viaME = false
  for _, r in ipairs(robots) do
    if r.chest then E.chests = true elseif r.interface then viaME = true end
  end
  if E.chests and viaME then return { "Give every robot a chest, or none of them" } end
  if viaME then
    if readerType ~= "me_interface" then problems[1] = "No ME Interface found (adapter touching it?)" end
    E.database = findOne("database", E.cfg.database, "Database Upgrade", problems)
  end

  local apiaries, taken = {}, {}
  for _, r in ipairs(robots) do
    local short = r.address:sub(1, 4)
    if not r.sides or #r.sides == 0 then
      problems[#problems + 1] = "Robot " .. short .. " touches no apiary"
    elseif not r.chest and not r.interface then
      problems[#problems + 1] = "Robot " .. short .. " needs a chest or ME Interface below, above or in front"
    else
      local fixed
      for prefix, p in pairs(E.cfg.robots) do
        if r.address:sub(1, #prefix) == prefix then fixed = p end
      end
      r.me = not r.chest and fixed and fixed.me and findOne("me_interface", fixed.me, "ME Interface", problems) or E.me
      local spots, walks = locate(r, machines, fixed)
      if #spots ~= 1 then
        problems[#problems + 1] = "Robot " .. short .. (#spots == 0
          and ((": put an adapter on every apiary it touches (it found %d, adapters see %d)"):format(#r.sides, #machines)
            .. (E.cfg.facing ~= "" and " or change 'Robot looks' in Setup" or ""))
          or walks and E.cfg.facing == "" and ": press Setup > Robot looks, choose where it walks to"
          or ": position unclear, add its coordinates to settings.cfg (README)")
      else
        for i, s in ipairs(r.sides) do
          local m = spots[1][i]
          if taken[m] then
            problems[#problems + 1] = "Two robots claim the same apiary, check settings.cfg"
          else
            taken[m] = true
            local a = { machine = m.address, y = m.y, side = s.side, pos = s.pos, robot = r, state = "WAITING", automated = s.auto }
            a.name = (#robots > 1 and short .. " " or "") .. (walks and s.pos .. " " or "") .. SIDE_NAMES[s.side]
            apiaries[#apiaries + 1] = a
          end
        end
      end
    end
  end
  if #problems > 0 then return problems end

  E.trusted, E.fits = saved.trusted or {}, saved.fits or {}
  for _, fit in pairs(E.fits) do                 -- up to 0.9.6 a Pollen Scrubber was taken for a help against missing flowers
    for i = #(fit.needs or {}), 1, -1 do if fit.needs[i][1] == CARD.pollen then table.remove(fit.needs, i) end end
  end
  E.known, E.others = {}, { inside = saved.inside or {}, cards = saved.cards or {}, clean = saved.clean or {} }
  for i, r in ipairs(robots) do E.known[i] = r.address end
  if E.fresh then E.fits = {} end
  for _, a in ipairs(apiaries) do
    a.before = (saved.inside or {})[a.machine]
    a.cards = (saved.cards or {})[a.machine]
    -- the direction was changed: what was noted for this machine happened in another one
    if a.before and (a.before.pos ~= a.pos or a.before.side ~= a.side) then a.before = nil end
    a.clean = E.fresh or (saved.clean or {})[a.machine]
    if a.clean then a.before = nil end
    for _, t in pairs(E.others) do t[a.machine] = nil end
    if not a.automated then say(a.name .. ": WARNING needs an Automation Upgrade, bees leave with the combs") end
    a.co = coroutine.create(function() apiaryLoop(a) end)
  end
  E.apiaries = apiaries
  if E.fresh then saveState() E.fresh = nil end
  E.watch = E.chests and coroutine.create(watchChests) or nil
  say(("Ready: %d apiaries, %d robots, bees in %s"):format(#apiaries, #robots, E.chests and "a chest" or "ME"))
end

---------------------------------------------------------------- start, stop, timer
function E.load()
  fs.makeDirectory(DIR)
  E.errors, E.apiaries, E.ready, E.lock, E.blocked = {}, {}, false, nil, {}
  E.watch, E.chests, E.robots = nil, false, {}
  E.status, E.byName = "Looking for robot and apiaries...", {}
  local bee, target, cfg = readTable("bees.cfg"), readTable("targets.cfg"), readTable("settings.cfg")
  E.broken = not (bee and target and cfg)
  if E.broken then return end
  E.bees, E.targets, E.cfg = bee, target, cfg
  for k, v in pairs(DEFAULTS) do
    if type(cfg[k]) ~= type(v) then cfg[k] = type(v) == "table" and {} or v end
  end
  buildItems()
  E.setup = coroutine.create(function()
    while true do
      local problems = connect()
      E.errors = problems or {}
      if not problems then return end
      wait(8)
    end
  end)
end

-- Forgets what was noted about the apiaries. Everything is looked at again, bees and cards go back to the
-- chest and are loaded from there. It is kept in the state file, so it also survives a reboot.
function E.hardRestart()
  if E.updater then return say("Hard restart: not while a robot gets its new program") end
  E.fresh, E.paused = true, false
  E.unfit, E.sleeping, E.mods = {}, {}, {}
  say("Hard restart: every apiary is emptied and checked")
  E.load()
end

local lastTime, nextScan, scanned, goodAt = computer.uptime(), 0, 0, -100

local function scan()
  if not E.me or E.clock < nextScan or #E.items == 0 then return end
  nextScan = E.clock + math.max(0.5, 5 / #E.items)
  if E.scanAt == 0 then scanned = 0 end           -- the list was changed
  E.scanAt = E.scanAt + 1
  if E.scanAt > #E.items then
    if scanned >= #E.items then E.ready = true end
    E.scanAt, scanned = 1, 0
    sortQueue()
  end
  local it = E.items[E.scanAt]
  local have = count(it)
  -- Items seen prove that the network works. The power reading alone can be 0 for a moment.
  local good = have ~= nil and (have > 0 or (call(E.me, "getStoredPower") or 0) > 0)
  if good then goodAt = E.clock end
  E.meOk = E.clock - goodAt < 20
  if good then
    scanned = scanned + 1
    it.have = have
    updateWanted(it)
  end
end

function E.step()
  local now = computer.uptime()
  E.clock = E.clock + math.min(now - lastTime, 1)
  lastTime = now
  if E.updater then E.stepUpdate() end
  if E.paused or E.broken then return end
  if E.setup then
    local ok, err = coroutine.resume(E.setup)
    if not ok then
      E.errors = { "Setup error: " .. tostring(err) }
      E.setup = nil
    elseif coroutine.status(E.setup) == "dead" then
      E.setup = nil
    end
    return
  end
  scan()
  if E.watch then
    local ok, err = coroutine.resume(E.watch)
    if not ok then
      say("Chest error: " .. tostring(err))
      for _, r in ipairs(E.robots) do if E.lock == r then E.lock = nil end end
      E.watch = coroutine.create(function() wait(20) watchChests() end)
    end
  end
  for _, a in ipairs(E.apiaries) do
    local ok, err = coroutine.resume(a.co)
    if not ok then
      say(a.name .. " error: " .. tostring(err))
      a.state, a.note = "PROBLEM", tostring(err)
      if E.lock == a then E.lock = nil end
      a.empty = false                               -- unknown, so look again
      a.co = coroutine.create(function()
        a.loaded = false
        wait(20)
        apiaryLoop(a)
      end)
    end
  end
end

function E.pause(on)
  E.paused = on
  for _, a in ipairs(E.apiaries) do
    if a.state == "WORKING" then call(a.machine, "setWorkAllowed", not on) end
  end
  say(on and "Paused, apiaries stop after this cycle" or "Running")
end

-- computer.freeMemory counts garbage as used, and NgOS closes an app when it falls below 16 KB. Asking for
-- more memory than there is makes Lua clean up completely.
local tidyAt = 0
local function tidy()
  if computer.uptime() < tidyAt or computer.freeMemory() > 48 * 1024 then return end
  tidyAt = computer.uptime() + 0.5
  pcall(table.unpack, {}, 1, 900000)             -- 14 MB; string.rep would not do, Lua 5.3 fails there without cleaning
end
-- An error that leaves a timer makes NgOS close the app that is on the screen, so it ends here.
local function tick()
  local ok, err = pcall(E.step)
  if not ok then pcall(say, "Error: " .. tostring(err)) end
  tidy()
end

function E.start()
  if E.timer then return end
  event.listen("modem_message", onMessage)
  E.timer = event.timer(0.1, tick, math.huge)
end

function E.stop()
  if E.timer then event.cancel(E.timer) end
  event.ignore("modem_message", onMessage)
  E.timer = nil
end

return E

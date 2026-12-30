-- WaterLine engine: everything the purification units of all grades have in common.
-- What a single grade does during a cycle is in grades/<grade>.lua (see grades/README.md).
-- Runs from an OpenOS timer, so it keeps working while the app is minimized.

local component = require("component")
local computer  = require("computer")
local event     = require("event")
local fs        = require("filesystem")
local serial    = require("serialization")

local HOME, FILE = "/apps/WaterLine/", "/etc/waterline/settings.cfg"

-- Settings every grade has. The grade files add their own.
local COMMON = {
  { key = "target", name = "Water to keep", unit = "L", default = 0, zero = "never stop",
    explain = "in your ME network, the machine stops there" },
  { key = "resume", name = "Start again below", unit = "%", default = 90, choices = { 90, 75, 50, 25, 100 },
    explain = "of that amount" },
  { key = "leave", name = "Leave input water", unit = "L", default = 0, zero = "use all",
    explain = "of the grade before, for other machines" },
}

local E = {
  VERSION = 4,                         -- change it here and in app.lua together
  CYCLE = 120, SIDES = { [0] = "down", "up", "north", "south", "west", "east" },
  NAMES = { "Clarifier", "Ozonation", "Flocculation", "pH Adjustment", "Plasma Heating",
            "UV Treatment", "Degassing", "Baryonic Perfection" },
  units = {}, list = {}, log = {}, water = {}, cfg = { me = "" }, clock = 0, paused = true,
}
local K = { E = E }                    -- the tool box handed to the grade files
E.kit = K

---------------------------------------------------------------- helpers
function K.say(u, text)
  if u then text = "G" .. u.grade .. ": " .. text end
  if E.log[#E.log] and E.log[#E.log].text == text then return end
  E.log[#E.log + 1] = { time = os.date("%H:%M"), text = text }
  if #E.log > 50 then table.remove(E.log, 1) end
end
local say = K.say

function K.call(addr, method, ...)
  if not addr then return nil, "not connected" end
  local r = table.pack(pcall(component.invoke, addr, method, ...))
  if not r[1] then return nil, tostring(r[2]) end
  return table.unpack(r, 2, r.n)
end
local call = K.call

function K.wait(seconds)
  local untilClock = E.clock + seconds
  repeat coroutine.yield() until E.clock >= untilClock
end

function K.number(n)
  if not n then return "?" end
  local s = ("%.0f"):format(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (s:gsub("^,", ""))
end

function K.show(u, state, note) u.state, u.note = state, note or "" end
function K.missing(u, text) u.errors[#u.errors + 1] = text end

local function plain(text) return (tostring(text or ""):lower():gsub("[^%w]", "")) end
function K.isFluid(f, word)            -- word: small letters without spaces
  return (plain(f.name):find(word, 1, true) or plain(f.label):find(word, 1, true)) ~= nil
end

---------------------------------------------------------------- settings
local function fields(mod)             -- every setting of a grade with its default
  local t = { on = true, machine = "" }
  for _, s in ipairs(COMMON) do t[s.key] = s.default end
  for _, s in ipairs(mod.settings or {}) do t[s.key] = s.default end
  for _, d in ipairs(mod.devices or {}) do t[d.key], t[d.key .. "_auto"] = "", "" end
  for _, s in ipairs(mod.sides or {}) do t[s.key] = -1 end
  return t
end

function E.save()
  fs.makeDirectory("/etc/waterline")
  local h, err = io.open(FILE, "w")
  if not h then say(nil, "Cannot save settings: " .. tostring(err)) return end
  local t = { paused = E.paused, me = E.cfg.me, grades = {} }
  for g, kept in pairs(E.saved) do t.grades[g] = kept end      -- grades whose file is not installed
  for _, u in ipairs(E.list) do t.grades[u.grade] = u.cfg end
  h:write(serial.serialize(t))
  h:close()
end

local function readSettings()
  local h = io.open(FILE, "r")
  local t = h and serial.unserialize(h:read("*a"))
  if h then h:close() end
  if type(t) ~= "table" then t = {} end
  if type(t.grades) ~= "table" then    -- file of the first version, it knew grade 3 only
    t.grades = t.source and { [3] = { target = t.target, resume = t.resume, chance = t.chance,
      transposer = t.transposer, source = t.source, hatch = t.hatch } } or {}
  end
  E.cfg.me = type(t.me) == "string" and t.me or ""
  if t.paused ~= nil then E.paused = t.paused end
  E.saved = t.grades
end

---------------------------------------------------------------- hardware
function E.find(ctype)
  local out = {}
  for addr in component.list(ctype, true) do out[#out + 1] = addr end
  table.sort(out)
  return out
end

local names = {}                       -- GregTech names, asked once per address
function E.machines(word)
  local out = {}
  for _, addr in ipairs(E.find("gt_machine")) do
    names[addr] = names[addr] or call(addr, "getName")
    if plain(names[addr]):find(word, 1, true) then out[#out + 1] = addr end
  end
  return out
end

-- Everything that can read an ME network: controller, ME Interface, Dual Interface
-- ("fluid_interface"). Flat interfaces on a cable are "me_interface" too, but cannot.
function E.networks()
  local out = {}
  E.flatOnly = false
  for addr, ctype in component.list() do
    local ok, methods = pcall(component.methods, addr)
    if ok and methods and methods.getFluidsInNetwork ~= nil then out[#out + 1] = addr
    elseif ctype == "me_interface" or ctype == "aemultipart" then E.flatOnly = true end
  end
  table.sort(out)
  if #out > 0 then E.flatOnly = false end
  return out
end

-- The chosen address, or the only one there is.
local function pick(u, want, list, what)
  for _, addr in ipairs(list) do if addr == want then return addr end end
  if want ~= "" then K.missing(u, what .. " chosen in Setup is not connected any more")
  elseif #list == 1 then return list[1]
  elseif #list == 0 then K.missing(u, what .. " not found")
  else K.missing(u, #list .. " of " .. what .. " found, choose one in Setup") end
end

-- Looking around a transposer takes about a second. While blocks are being searched
-- everybody shares one look.
local look
local function searching(f, ...)
  if look then return f(...) end
  look = {}
  local ok, err = pcall(f, ...)
  look = nil
  if not ok then error(err, 0) end
end
local function shared(kind, f)
  return function(addr)
    if not look then return f(addr) end
    look[kind .. addr] = look[kind .. addr] or f(addr)
    return look[kind .. addr]
  end
end

function K.fluids(addr, side)          -- list of { name, label, amount }
  local tanks, out = call(addr, "getFluidInTank", side), {}
  for _, f in pairs(type(tanks) == "table" and tanks or {}) do
    if type(f) == "table" and (f.amount or 0) > 0 then out[#out + 1] = f end
  end
  return out
end

-- One inventory: { name, stacks = { { slot, name, label, damage, size } } }
function K.inventory(addr, side)
  local list = call(addr, "getAllStacks", side)
  if not list then return nil end
  local ok, all = pcall(function() return list.getAll() end)
  local out = {}
  for i, st in pairs(ok and type(all) == "table" and all or {}) do   -- this list starts at 0, slots start at 1
    if type(i) == "number" and type(st) == "table" and (st.size or 0) > 0 then
      out[#out + 1] = { slot = math.floor(i) + 1, name = st.name, label = st.label, damage = st.damage, size = st.size }
    end
  end
  table.sort(out, function(a, b) return a.slot < b.slot end)
  return { stacks = out }
end

-- Inventories around a transposer: { [side] = { name, stacks } }
K.items = shared("items", function(addr)
  local out = {}
  for side = 0, 5 do
    local slots = call(addr, "getInventorySize", side)
    if type(slots) == "number" and slots > 0 then
      local s = K.inventory(addr, side)
      if s then
        s.name = tostring(call(addr, "getInventoryName", side) or "inventory")
        out[side] = s
      end
    end
  end
  return out
end)

-- Tanks around a transposer: { [side] = { name, level, capacity, fluid, fluids } }
K.tanks = shared("tanks", function(addr)
  local out = {}
  for side = 0, 5 do
    local capacity = call(addr, "getTankCapacity", side)
    if type(capacity) == "number" and capacity > 0 then
      local s = { capacity = capacity, level = call(addr, "getTankLevel", side) or 0,
                  name = tostring(call(addr, "getInventoryName", side) or "tank") }
      s.fluids = K.fluids(addr, side)
      s.fluid = s.fluids[1] and (s.fluids[1].label or s.fluids[1].name)
      out[side] = s
    end
  end
  return out
end)

-- Finds the block for one job. Several grades have transposers, so a job can bring
-- match(K, addr): is that the right one? The last one found that way is remembered
-- for the time when its chest or tank is empty.
local function pickDevice(u, d)
  local list, cfg = E.find(d.ctype), u.cfg
  if cfg[d.key] ~= "" or not d.match then return pick(u, cfg[d.key], list, d.name) end
  local fit, free = {}, {}
  local auto = d.key .. "_auto"
  for _, addr in ipairs(list) do
    local taken, chosen = false, false
    for _, o in ipairs(E.list) do
      for _, od in ipairs(o.mod.devices or {}) do
        if od.ctype == d.ctype and od ~= d then
          if o.cfg[od.key] == addr then chosen = true end
          if o.dev[od.key] == addr or o.cfg[od.key .. "_auto"] == addr or od.match and od.match(K, addr) then taken = true end
        end
      end
    end
    if not chosen then
      if d.match(K, addr) then fit[#fit + 1] = addr
      elseif not taken then free[#free + 1] = addr end
    end
  end
  local found
  if #fit == 1 then found = fit[1]
  elseif #fit == 0 then
    for _, addr in ipairs(free) do if addr == cfg[auto] then return addr end end
    return pick(u, "", free, d.name)
  else return pick(u, "", fit, d.name) end
  if cfg[auto] ~= found then
    if cfg[auto] ~= "" then            -- another block: forget its sides
      for _, s in ipairs(u.mod.sides or {}) do if s.device == d.key then cfg[s.key] = -1 end end
    end
    cfg[auto] = found
  end
  return found
end

---------------------------------------------------------------- reading
-- The scanner text of a machine: chance and link for all grades, the rest by grade.
-- Depending on the GTNH version a line is a sentence, "Success chance: 10%", or a raw
-- key with its values, "GT5U.infodata.purification_unit_base.success_chance\\\\10%".
-- `low` is then the key with spaces instead of _ and ., `value` the last value.
function K.sensor(u)
  local lines = call(u.machine, "getSensorInformation")
  if type(lines) ~= "table" then return nil end
  local s = {}
  for _, raw in ipairs(lines) do
    local l = tostring(raw):gsub("\194\167.", "")
    local low, value = l:lower(), l:match(".*:%s*(.-)%s*$") or ""
    if low:find("^gt5u%.") then
      local key, rest = l:match("^([^\\]+)\\*(.*)$")
      low, value = key:lower():gsub("[_%.]", " "), rest:match("([^\\]*)$")
    end
    if low:find("success chance", 1, true) then
      s.chance = tonumber(((value:match("^[%d%.,]+") or ""):gsub(",", ".")))
    elseif low:find("not linked", 1, true) then
      s.unlinked = true
    elseif u.mod.sensor then
      u.mod.sensor(s, low, value)
    end
  end
  s.lines = lines
  return s
end

local function readNetwork()
  if not E.me then E.meOk = false return end
  E.readAt = E.clock
  local list, err = call(E.me, "getFluidsInNetwork")
  -- Stored power may be 0 for a moment in a healthy network, so it only decides
  -- when no fluid is seen at all (a network without power shows nothing).
  local good = type(list) == "table" and (next(list) ~= nil and list[1] ~= nil
    or (call(E.me, "getStoredPower") or 0) > 0)
  if not good then                       -- one bad reading is no outage: keep the last numbers a while
    if E.meOk and E.clock - E.goodAt > 20 then
      E.meOk = false
      say(nil, "ME network offline: " .. (type(list) ~= "table" and tostring(err or "no answer") or "no power"))
    end
    return
  end
  if E.meOk == false and E.goodAt then say(nil, "ME network is back") end
  E.meOk, E.goodAt, E.fluids = true, E.clock, list
  for g = 1, 8 do E.water[g] = K.inME("grade" .. g) end
end

function K.inME(word)                  -- litres of one fluid in the network
  if not E.meOk then return nil end
  local n = 0
  for _, f in pairs(E.fluids) do
    if type(f) == "table" and K.isFluid(f, word) then n = n + (f.size or f.amount or 0) end
  end
  return n
end

function K.itemInME(name, damage)      -- how many of one item are in the network
  if not E.meOk then return nil end
  local st = call(E.me, "getItemInNetwork", { name = name, damage = damage })
  return type(st) == "table" and math.floor(st.size or 0) or 0
end

function K.refresh() if E.clock - (E.readAt or -9) > 2 then readNetwork() end end

---------------------------------------------------------------- one cycle
-- Every question to a machine costs a tick (20 per second for ALL grades together),
-- so the time between two looks is calculated and quiet units are asked rarely.
-- c.at / c.total: seconds at the last look, c.now(): seconds right now; c.chance: last chance the machine showed;
-- c.short: why less than wanted was done; c.stuck: a problem to show.
local function runCycle(u)
  local c = {}
  function c.over()
    local at = (call(u.machine, "getWorkProgress") or 0) / 20
    if c.at and at < c.at then return true end
    if at == 0 or not c.total then
      local total = (call(u.machine, "getWorkMaxProgress") or 0) / 20
      if total == 0 then return true end
      c.total = total
    end
    c.at, c.seen = at, E.clock
    return false
  end
  function c.now() return math.min(c.total, c.at + E.clock - c.seen) end
  if c.over() then return end
  u.cycle = c
  K.show(u, "WORKING", "Reading the machine")
  u.mod.run(K, u, c)
  while not c.over() do                -- the grade is done with its work, wait for the end
    local s = K.sensor(u)
    if c.over() then break end         -- that text may already belong to the next cycle
    if s then c.chance = s.chance or c.chance end
    if c.short then K.show(u, "WAITING", "This cycle gets less: " .. c.short)
    elseif not c.stuck then K.show(u, "READY", "All done, the machine finishes the cycle") end
    K.wait(math.max(1, math.min(10, c.total - c.now() - 5)))
  end
  if c.at < c.total - 3 then
    say(u, ("Cycle stopped after %.0f s: power, structure or plant?"):format(c.at))
    u.hold = E.clock + 60
  else
    u.done = u.done + 1
    local what = u.mod.result and u.mod.result(K, u, c) or ""
    say(u, ("Cycle done: %s, chance %s %%%s"):format(what, c.chance and ("%.0f"):format(c.chance) or "?",
      c.short and " (" .. c.short .. ")" or ""))
    table.insert(u.history, 1, { time = os.date("%H:%M"), what = what, chance = c.chance, short = c.short })
    u.history[11] = nil
  end
  u.last, u.cycle = c, nil
end

---------------------------------------------------------------- on / off
-- The plant may start the next cycle in the same tick the old one ends, so the
-- decision for the next cycle is always made ahead.
local function decide(u)
  if not u.machine then K.show(u, "NO MACHINE", u.errors[1]) return end
  local c, have, want, why, state = u.cfg, E.water[u.grade], true, "", "WAITING"
  local before = E.water[u.grade - 1]
  local ok, reason, bad
  if #u.errors == 0 then ok, reason, bad = u.mod.supplied(K, u) end   -- also keeps the stock on screen fresh
  if #u.errors > 0 then want, why, state = false, "Something is missing: " .. u.errors[1], "SETUP"
  elseif not c.on then want, why, state = false, "This grade is switched off", "OFF"
  elseif E.paused then want, why, state = false, "Press Start", "PAUSED"
  elseif u.hold and E.clock < u.hold then
    want, why, state = false, "The last cycle broke off. Trying again soon", "PROBLEM"
  elseif E.me and not E.meOk then want, why, state = false, "The ME network is offline", "PROBLEM"
  else
    if c.target > 0 and have then
      if have >= c.target then u.full = true
      elseif have < c.target * c.resume / 100 then u.full = false end
      if u.full then want, why, state = false, "Enough grade " .. u.grade .. " water in ME", "FULL" end
    end
    if want and c.leave > 0 and before and before <= c.leave then
      want, why = false, "Keeping the last grade " .. (u.grade - 1) .. " water for other machines"
    end
    if want and not ok then want, why, state = false, reason, bad and "PROBLEM" or "WAITING" end
  end
  if u.want ~= want or E.clock >= (u.askAgain or 0) then       -- somebody may have used the soft mallet
    u.askAgain = E.clock + 10
    if call(u.machine, "isWorkAllowed") ~= want then
      call(u.machine, "setWorkAllowed", want)
      u.wantSince = E.clock
    end
    u.want = want
  end
  if u.cycle then return end
  if want then
    why = "Waiting for the plant to start its next cycle"
    if E.clock - (u.wantSince or E.clock) > E.CYCLE + 15 then
      state = "PROBLEM"
      if (K.sensor(u) or {}).unlinked then why = "The unit is not linked to the plant (use a Data Stick)"
      elseif E.plant and call(E.plant, "isWorkAllowed") == false then why = "The Water Purification Plant is switched off"
      else why = "No cycle starts: grade " .. (u.grade - 1) .. " water in the hatch? Plant on and formed?" end
    end
  end
  K.show(u, state, why)
end

---------------------------------------------------------------- loading
local function loadCommon()
  local before = E.me
  E.me = nil
  local nets = E.networks()
  for _, addr in ipairs(nets) do if addr == E.cfg.me then E.me = addr end end
  E.meLost = E.cfg.me ~= "" and not E.me
  if E.cfg.me == "" then E.me = nets[1] end
  E.plant = E.machines("purificationplant")[1]
  if E.me ~= before then E.meOk, E.goodAt = nil, nil end
  readNetwork()
end

local function loadNow(u)
  u.errors, u.dev, u.cycle, u.last, u.hold, u.full, u.wantSince, u.want = {}, {}, nil, nil, nil, false, nil, nil
  u.machine = pick(u, u.cfg.machine, E.machines(u.mod.unit), "Adapter on the controller of the " .. u.name .. " unit")
  if u.machine then
    local before = serial.serialize(u.cfg)
    for _, d in ipairs(u.mod.devices or {}) do u.dev[d.key] = pickDevice(u, d) end
    if u.mod.setup then u.mod.setup(K, u) end
    if serial.serialize(u.cfg) ~= before then E.save() end
    if E.meLost then K.missing(u, "ME network chosen in General setup is not connected any more")
    elseif (u.cfg.target > 0 or u.cfg.leave > 0) and not E.me then
      K.missing(u, "To watch amounts of water the app needs an Adapter on your ME network")
    end
  end
  u.co = coroutine.create(function()
    while true do
      if u.machine and #u.errors == 0 then runCycle(u) end
      K.wait(0.5)
    end
  end)
end

local function loadUnit(u) searching(loadNow, u) end

function E.load()
  loadCommon()
  searching(function() for _, u in ipairs(E.list) do if not u.cycle then loadNow(u) end end end)
end

local function readGrades()
  for g = 1, 8 do
    local path = HOME .. "grades/" .. g .. ".lua"
    if fs.exists(path) then
      local ok, mod = pcall(dofile, path)
      if ok and type(mod) == "table" and mod.unit and mod.run and mod.supplied then
        local u = { grade = g, name = E.NAMES[g], mod = mod, cfg = {}, errors = {}, dev = {}, history = {},
                    done = 0, state = "STARTING", note = "", settings = {} }
        for _, s in ipairs(COMMON) do u.settings[#u.settings + 1] = s end
        for _, s in ipairs(mod.settings or {}) do u.settings[#u.settings + 1] = s end
        local old = type(E.saved[g]) == "table" and E.saved[g] or {}
        for key, default in pairs(fields(mod)) do
          if type(old[key]) == type(default) then u.cfg[key] = old[key] else u.cfg[key] = default end
        end
        E.units[g], E.list[#E.list + 1] = u, u
      else
        say(nil, "grades/" .. g .. ".lua is broken: " .. tostring(ok and "parts are missing" or mod))
      end
    end
  end
end

---------------------------------------------------------------- called by the screen
-- Amounts and percentages work at once. Blocks and sides wait for the end of a cycle.
function E.set(u, key, value)
  for _, s in ipairs(u.settings) do
    if s.key == key then
      u.cfg[key], u.full = value, false
      E.save()
      if E.me or value == 0 then return end
    end
  end
  if u.cycle then
    u.later = u.later or {}
    u.later[#u.later + 1] = { key, value }
    return
  end
  u.cfg[key] = value
  for _, s in ipairs(u.mod.sides or {}) do
    if s.device == key then u.cfg[s.key] = -1 end                -- another block: forget its sides
    if s.key == key then                                         -- one side has one job
      for _, o in ipairs(u.mod.sides) do
        if o ~= s and o.device == s.device and u.cfg[o.key] == value then u.cfg[o.key] = -1 end
      end
    end
  end
  E.save()
  loadUnit(u)
end

function E.setNetwork(addr)
  E.cfg.me = addr
  E.save()
  E.load()
end

function E.test(u)
  if #u.errors > 0 then return false, u.errors[1] end
  if (call(u.machine, "getWorkMaxProgress") or 0) > 0 then return false, "A cycle is running, try again when it is over" end
  return u.mod.test(K, u)
end

function E.switch(u)
  u.cfg.on, u.hold, u.wantSince = not u.cfg.on, nil, nil
  E.save()
  say(u, u.cfg.on and "Switched on" or "Switched off. A running cycle is still finished")
  decide(u)
end

function E.pause(on)
  E.paused = on
  E.save()
  say(nil, on and "Paused. Running cycles are still finished" or "Started")
  for _, u in ipairs(E.list) do u.hold, u.wantSince = nil, nil decide(u) end
end

---------------------------------------------------------------- timer
local lastTime, nextLook, nextCheck = computer.uptime(), 0, 0

function E.step()
  local now = computer.uptime()
  E.clock = E.clock + (now - lastTime)
  lastTime = now
  for _, u in ipairs(E.list) do
    if u.later and not u.cycle then
      local todo = u.later
      u.later = nil
      for _, change in ipairs(todo) do E.set(u, change[1], change[2]) end
    end
    local ok, err = coroutine.resume(u.co)
    if not ok then
      say(u, "Error: " .. tostring(err))
      loadUnit(u)
      u.hold = E.clock + 30
    end
  end
  if E.clock >= nextCheck then           -- finds blocks that were just connected
    nextCheck = E.clock + 10
    if not E.me then loadCommon() end
    searching(function() for _, u in ipairs(E.list) do if #u.errors > 0 and not u.cycle then loadNow(u) end end end)
  end
  if E.clock >= nextLook then
    nextLook = E.clock + 3
    K.refresh()
    for _, u in ipairs(E.list) do decide(u) end
  end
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
  if not ok then pcall(say, nil, "Error: " .. tostring(err)) end
  tidy()
end

function E.start()
  if E.timer then return end
  lastTime = computer.uptime()
  E.timer = event.timer(0.05, tick, math.huge)
end

function E.stop()
  if E.timer then event.cancel(E.timer) end
  E.timer = nil
  for _, u in ipairs(E.list) do call(u.machine, "setWorkAllowed", false) end
end

readSettings()
readGrades()
return E

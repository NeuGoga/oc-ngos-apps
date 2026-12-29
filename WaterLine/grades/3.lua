-- Grade 3, Flocculation: doses Polyaluminium Chloride (PAC) with a transposer.
-- A cycle starts at 10 % (25 % with water boost). Every full 100,000 L of PAC adds
-- 10 %. Anything on top of a full 100,000 L cuts the chance hard, so a dose is only
-- started when it can also be finished.
local PAC, DOSE = "polyaluminiumchloride", 100000
local SPARE = 5                        -- seconds left free at the end of a cycle

local G = {
  unit = "flocculat",                  -- part of the machine's GregTech name
  settings = {
    { key = "chance", name = "Success chance", unit = "%", default = 100, choices = { 100, 90, 80, 70, 60, 50 },
      explain = "100 is best; less saves PAC but loses water" },
  },
  devices = {
    { key = "transposer", name = "Transposer", ctype = "transposer", match = function(K, addr)
      for _, s in pairs(K.tanks(addr)) do
        for _, f in ipairs(s.fluids) do if K.isFluid(f, PAC) then return true end end
      end
    end },
  },
  sides = {
    { key = "source", device = "transposer", name = "PAC tank" },
    { key = "hatch", device = "transposer", name = "input hatch" },
  },
  testName = "Test: pump 1,000 L",
  help = {
    "BUILD",
    " 1. Adapter touching the CONTROLLER of the Flocculation unit",
    " 2. Touching each other:  [PAC Super Tank] [Transposer] [Input Hatch]",
    "    The hatch FRONT must touch the transposer. Only PAC goes in it.",
    " 3. Grade 2 water goes into a SECOND input hatch",
    " 4. Output hatch with room for 900,000 L of waste (ZPM or better),",
    "    and one more for the grade 3 water",
    "RULES OF THE MACHINE",
    " - One cycle takes 120 s and starts at a 10 % chance",
    " - Every full 100,000 L PAC adds 10 %, so 900,000 L gives 100 %",
    " - Part doses ruin the chance. Nothing else may pump PAC in",
    " - The waste liquid can be made into PAC again",
  },
}

function G.sensor(s, low, value)
  if low:find("consumed this cycle", 1, true) or low:find("flocculation consumed", 1, true) then s.consumed = tonumber((value:gsub("%D", "")), 10) end
end

function G.setup(K, u)
  if not u.dev.transposer then return end
  local c, sides, tanks, best = u.cfg, K.tanks(u.dev.transposer), {}, nil
  for side, s in pairs(sides) do
    tanks[#tanks + 1] = side
    for _, f in ipairs(s.fluids) do
      if K.isFluid(f, PAC) and side ~= c.hatch and (not best or s.capacity > sides[best].capacity) then best = side end
    end
  end
  if c.source < 0 then c.source = best or -1 end
  if c.hatch < 0 and c.source >= 0 and #tanks == 2 then
    c.hatch = tanks[1] == c.source and tanks[2] or tanks[1]
  end
  if c.source < 0 then
    K.missing(u, "No PAC next to the transposer: fill the PAC tank, or choose its side in Setup")
  elseif not sides[c.source] then
    K.missing(u, "No PAC tank on the " .. K.E.SIDES[c.source] .. " side of the transposer")
  end
  if c.hatch < 0 then
    if c.source >= 0 then K.missing(u, "Choose the side of the input hatch in Setup") end
  elseif not sides[c.hatch] then
    K.missing(u, "No hatch on the " .. K.E.SIDES[c.hatch] .. " side of the transposer")
  end
  -- An ME interface holds only a little; the rest of the PAC is in the network.
  local s = sides[c.source]
  u.viaME = s and (s.name:lower():find("interface", 1, true) ~= nil or s.capacity < DOSE) or false
  if u.viaME and not K.E.me then
    K.missing(u, "PAC comes from ME: put an Adapter next to an ME or Dual Interface (full block)")
  end
  u.rate = tonumber((K.call(u.dev.transposer, "getFluidTransferRate"))) or 16000
  u.speed = u.rate * 0.7               -- replaced by the measured speed after the first dose
end

local function stock(K, u)
  u.pac = K.call(u.dev.transposer, "getTankLevel", u.cfg.source) or 0
  if u.viaME then
    K.refresh()
    u.pac = u.pac + (K.inME(PAC) or 0)
  end
  return u.pac
end

local function wantedDoses(u, base) return math.max(0, math.ceil((u.cfg.chance - base) / 10 - 0.001)) end
local function perCycle(u) return wantedDoses(u, u.last and u.last.base or 10) * DOSE end

function G.supplied(K, u)              -- may the next cycle start?
  if u.speed * (K.E.CYCLE - SPARE - 3) < DOSE then return false, "This transposer is too slow, use a better one", true end
  local need, c = perCycle(u), u.cycle
  if c and c.target then need = need + math.max(0, c.target - c.sent) end
  if stock(K, u) < need then return false, "Not enough PAC for a whole cycle yet" end
  return true
end

-- The hatch must be empty before "consumed" is the whole truth.
local function settle(K, u, c)
  local since = K.E.clock
  while not c.over() do
    if K.call(u.dev.transposer, "getTankLevel", u.cfg.hatch) == 0 then
      local s = K.sensor(u)
      if c.over() then return end      -- that text may already belong to the next cycle
      if s and s.consumed then
        c.consumed, c.chance, c.stuck = s.consumed, s.chance or c.chance, nil
        return true
      end
      c.stuck = "Cannot read the machine's sensor text"
      if not u.told then               -- put it in the log, so it can be reported
        u.told = true
        for _, l in ipairs(s and s.lines or { "(no text)" }) do K.say(u, "sensor: " .. tostring(l)) end
      end
    elseif K.E.clock - since > 8 then
      c.stuck = "The input hatch does not empty: is there another fluid in it?"
    end
    if c.stuck then K.show(u, "PROBLEM", c.stuck) end
    K.wait(0.2)
  end
end

local function enoughTime(u, c) return DOSE / u.speed + SPARE <= c.total - c.now() end

-- Moves exactly `amount` litres. false = cycle over first.
local function pump(K, u, c, amount)
  local began, first, idle, asked = K.E.clock, amount, K.E.clock, -9
  while amount > 0 do
    -- Every question costs a tick, so ask rarely. If a cycle breaks off in between,
    -- the PAC waits in the hatch and settle() counts it in the next cycle.
    if K.E.clock - asked >= 2 then
      if c.over() then return false end
      asked = K.E.clock
    end
    local _, moved = K.call(u.dev.transposer, "transferFluid", u.cfg.source, u.cfg.hatch,
      math.min(amount, math.max(1000, math.floor(u.rate / 2))))
    moved = tonumber(moved) or 0
    if moved > 0 then
      amount, c.sent, idle = amount - moved, c.sent + moved, K.E.clock
      K.show(u, "WORKING", "Pumping PAC into the machine")
    elseif K.E.clock - idle > 5 then
      K.show(u, "PROBLEM", "The transposer moves no PAC: tank empty, or the hatch front does not touch it?")
    end
    coroutine.yield()
  end
  local seconds = K.E.clock - began
  if first >= DOSE and seconds > 0 then u.speed = math.min(u.rate, first / seconds) * 0.95 end
  return true
end

function G.run(K, u, c)
  c.sent = 0
  while settle(K, u, c) do
    c.sent = c.consumed
    local full, rest = math.floor(c.consumed / DOSE), c.consumed % DOSE
    if not c.base then                 -- the chance is only plain when no part dose is inside
      c.base = rest == 0 and c.chance and c.chance < 100 and c.chance - full * 10 or 10
    end
    c.target = math.max(wantedDoses(u, c.base), full + (rest > 0 and 1 or 0)) * DOSE
    if c.consumed == c.target then return end
    if rest > 0 then                   -- always finish a started dose
      if not pump(K, u, c, DOSE - rest) then return end
    elseif stock(K, u) < DOSE then c.short = "not enough PAC" return
    elseif not enoughTime(u, c) then c.short = "not enough time" return end
    while c.sent + DOSE <= c.target do
      if stock(K, u) < DOSE or c.over() or not enoughTime(u, c) then break end
      if not pump(K, u, c, DOSE) then return end
    end
  end
end

function G.result(K, u, c) return K.number(c.consumed or 0) .. " L PAC" end

function G.bars(K, u, c)
  local chance = c.chance or 0         -- count only finished doses, a part dose is on its way
  if c.base then chance = math.min(100, c.base + math.floor(c.sent / DOSE) * 10) end
  return {
    { "PAC in machine", c.target and c.sent / math.max(1, c.target) or 0,
      K.number(c.sent) .. " / " .. K.number(c.target), 0x3399FF },
    { "Success chance", chance / 100, ("%.0f %%"):format(chance), chance >= u.cfg.chance and 0x00FF00 or 0xFFCC00 },
  }
end

function G.stocks(K, u)
  local need = perCycle(u)
  return { { "Polyaluminium Chloride", u.pac, "one cycle uses " .. K.number(need), (u.pac or 0) < need } }
end

-- The next cycle counts the test in, so nothing is lost.
function G.test(K, u)
  local _, moved = K.call(u.dev.transposer, "transferFluid", u.cfg.source, u.cfg.hatch, 1000)
  if (tonumber(moved) or 0) > 0 then return true, "Works: " .. K.number(moved) .. " L went into the hatch" end
  return false, "Nothing moved: is PAC in the tank, and does the FRONT of the hatch touch the transposer?"
end

return G

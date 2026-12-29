-- Grade 4, pH Adjustment: brings the water to pH 7.00 with two transposers.
-- A cycle starts at a random pH from 4.50 to 9.50. Every Sodium Hydroxide Dust adds
-- 0.01, every 10 L of Hydrochloric Acid take 0.01 away; the machine eats both once a
-- second. Only the pH at the end counts: 6.95 to 7.05 is 100 %, anything else 0 %.
local DUST = { name = "gregtech:gt.metaitem.01", damage = 2685 }   -- the full dust; small and tiny ones do not count
local MOST_DUST, MOST_ACID = 250, 2500 -- worst case of one cycle
local CLOSE = 2                        -- hundredths of pH that need no more correction
local SPARE = 5                        -- seconds left free at the end of a cycle

local function isDust(st) return tostring(st.name):lower() == DUST.name and st.damage == DUST.damage end
local function isAcid(K, f) return K.isFluid(f, "hydrochloricacid") and not K.isFluid(f, "diluted") end
local function isInterface(s) return s.name:lower():find("interface", 1, true) ~= nil end
local function dustIn(s)
  local n = 0
  for _, st in ipairs(s and s.stacks or {}) do if isDust(st) then n = n + st.size end end
  return n
end
local function acidIn(K, s)            -- litres of acid, litres of anything else
  local acid, other = 0, 0
  for _, f in ipairs(s and s.fluids or {}) do
    if isAcid(K, f) then acid = acid + f.amount else other = other + f.amount end
  end
  return acid, other
end

local G = {
  unit = "phadjust",                   -- part of the machine's GregTech name
  devices = {
    { key = "base", name = "Dust transposer", ctype = "transposer", items = true, match = function(K, addr)
      for _, s in pairs(K.items(addr)) do if dustIn(s) > 0 then return true end end
    end },
    { key = "acid", name = "Acid transposer", ctype = "transposer", match = function(K, addr)
      for _, s in pairs(K.tanks(addr)) do if acidIn(K, s) > 0 then return true end end
    end },
  },
  sides = {
    { key = "chest", device = "base", name = "dust chest" },
    { key = "bus", device = "base", name = "input bus" },
    { key = "tank", device = "acid", name = "acid tank" },
    { key = "hatch", device = "acid", name = "input hatch" },
  },
  testName = "Test: 1 dust, 10 L acid",
  help = {
    "BUILD",
    " 1. Adapter touching the CONTROLLER of the pH unit",
    " 2. LEFT tower: transposer on top of the input bus, a chest with",
    "    Sodium Hydroxide Dust touching the transposer",
    " 3. RIGHT tower: transposer on top of the input hatch, a tank with",
    "    Hydrochloric Acid touching the transposer",
    " 4. Behind the controller: input hatch for grade 3 water, output hatch",
    "    An ME or Dual Interface may take the place of chest and tank",
    "RULES OF THE MACHINE",
    " - Each cycle starts at a random pH, 4.50 to 9.50. 6.95 to 7.05 is 100 %",
    " - 1 dust = +0.01, 10 L acid = -0.01. Nothing else may put them in",
    " - A cycle needs up to 250 dust or 2,500 L acid, on average half of it",
  },
}

function G.sensor(s, low, value)
  if low:find("ph value", 1, true) or low:find("ph adjustment ph", 1, true) then
    s.ph = tonumber(((value:match("^[%d%.,]+") or ""):gsub(",", ".")))
  end
end

---------------------------------------------------------------- finding the sides
-- The bus and the hatch look up, so both are always below their transposer.
local function sides(K, u, found, to, from, amount, names)
  local c, best, others = u.cfg, nil, {}
  if c[to] < 0 and found[0] and c[from] ~= 0 then c[to] = 0 end
  for side = 0, 5 do
    if found[side] and side ~= c[to] then
      others[#others + 1] = side
      if amount(found[side]) > (best and amount(found[best]) or 0) then best = side end
    end
  end
  if c[from] < 0 then c[from] = best or #others == 1 and others[1] or -1 end
  if c[to] < 0 then K.missing(u, "Nothing below the " .. names[1] .. ": it stands on top of the " .. names[2])
  elseif not found[c[to]] then K.missing(u, "No " .. names[2] .. " on the " .. K.E.SIDES[c[to]] .. " side of the " .. names[1]) end
  if c[from] < 0 then K.missing(u, "No " .. names[3] .. " next to the " .. names[1] .. ": fill it, or choose its side in Setup")
  elseif not found[c[from]] then K.missing(u, "No " .. names[3] .. " on the " .. K.E.SIDES[c[from]] .. " side of the " .. names[1]) end
  return found[c[from]]
end

function G.setup(K, u)
  local d = u.dev
  if d.base then
    local s = sides(K, u, K.items(d.base), "bus", "chest", dustIn,
      { "dust transposer", "input bus", "chest with Sodium Hydroxide Dust" })
    u.dustME = s and isInterface(s) or false
  end
  if d.acid then
    local s = sides(K, u, K.tanks(d.acid), "hatch", "tank", function(t) return (acidIn(K, t)) end,
      { "acid transposer", "input hatch", "tank with Hydrochloric Acid" })
    u.acidME = s and isInterface(s) or false
    local _, other = acidIn(K, s)
    if other > 0 then K.missing(u, "Only Hydrochloric Acid may be in the acid tank or interface") end
  end
  if (u.dustME or u.acidME) and not K.E.me then
    K.missing(u, "Dust or acid comes from ME: put an Adapter next to an ME or Dual Interface (full block)")
  end
end

---------------------------------------------------------------- stock
local function stock(K, u)
  if u.dustME or u.acidME then K.refresh() end
  u.dust = dustIn(K.inventory(u.dev.base, u.cfg.chest))
  if u.dustME then u.dust = u.dust + (K.itemInME(DUST.name, DUST.damage) or 0) end
  u.litres = acidIn(K, { fluids = K.fluids(u.dev.acid, u.cfg.tank) })
  if u.acidME then u.litres = u.litres + (K.inME("hydrochloricacid") or 0) - (K.inME("dilutedhydrochloricacid") or 0) end
end

function G.supplied(K, u)              -- may the next cycle start?
  stock(K, u)
  if u.dust < MOST_DUST then return false, "Not enough Sodium Hydroxide Dust yet, a cycle can need " .. MOST_DUST end
  if u.litres < MOST_ACID then return false, "Not enough Hydrochloric Acid yet, a cycle can need 2,500 L" end
  return true
end

---------------------------------------------------------------- one cycle
-- The pH is only the whole truth when bus and hatch are empty.
local function settle(K, u, c)
  local since = K.E.clock
  while not c.over() do
    local bus = dustIn(K.inventory(u.dev.base, u.cfg.bus)) > 0
    local hatch = (tonumber((K.call(u.dev.acid, "getTankLevel", u.cfg.hatch))) or 0) > 0
    if not bus and not hatch then
      local s = K.sensor(u)
      if c.over() then return end      -- that text may already belong to the next cycle
      if s and s.ph then
        c.ph, c.chance, c.stuck = s.ph, s.chance or c.chance, nil
        c.first = c.first or s.ph
        return true
      end
      c.stuck = "Cannot read the machine's sensor text"
      if not u.told then               -- put it in the log, so it can be reported
        u.told = true
        for _, l in ipairs(s and s.lines or { "(no text)" }) do K.say(u, "sensor: " .. tostring(l)) end
      end
    elseif K.E.clock - since > 8 then
      c.stuck = "The input " .. (bus and "bus" or "hatch") .. " does not empty: does something else fill it?"
    end
    if c.stuck then K.show(u, "PROBLEM", c.stuck) end
    K.wait(0.2)
  end
end

local function addDust(K, u, amount)
  local moved = 0
  for _, st in ipairs((K.inventory(u.dev.base, u.cfg.chest) or {}).stacks or {}) do
    if moved >= amount then break end
    if isDust(st) then
      moved = moved + (tonumber((K.call(u.dev.base, "transferItem", u.cfg.chest, u.cfg.bus,
        math.min(amount - moved, st.size, 64), st.slot))) or 0)
      if u.cycle then coroutine.yield() end                -- the test button is no coroutine
    end
  end
  return moved
end

local function addAcid(K, u, amount)
  local _, moved = K.call(u.dev.acid, "transferFluid", u.cfg.tank, u.cfg.hatch, amount)
  return tonumber(moved) or 0
end

local function adjust(K, u, c)         -- true when the pH is right
  while settle(K, u, c) do
    local steps = math.floor((7 - c.ph) * 100 + 0.5)       -- hundredths of pH still missing
    if math.abs(steps) <= CLOSE then c.short = nil return true end
    if c.total - c.now() < SPARE then c.short = c.short or "not enough time" return end
    local moved
    if steps > 0 then moved = addDust(K, u, math.min(steps, MOST_DUST)) c.dust = c.dust + moved
    else moved = addAcid(K, u, math.min(-steps * 10, MOST_ACID)) c.acid = c.acid + moved end
    if moved > 0 then
      c.short = nil
      K.show(u, "WORKING", ("Correcting pH %.2f"):format(c.ph))
    else
      c.short = steps > 0 and "no dust moved" or "no acid moved"
      K.show(u, "PROBLEM", steps > 0 and "The transposer moves no dust: chest empty, or is it not on top of the bus?"
        or "The transposer moves no acid: tank empty, or is it not on top of the hatch?")
      K.wait(1)
    end
    K.wait(0.2)
  end
end

function G.run(K, u, c)
  c.dust, c.acid = 0, 0
  if not adjust(K, u, c) then return end
  -- Once more shortly before the end, in case something else changed the pH.
  while c.total - c.now() > 16 do
    K.show(u, "READY", ("pH %.2f is right, the machine finishes the cycle"):format(c.ph))
    K.wait(math.min(10, c.total - c.now() - 15))
    if c.over() then return end
  end
  adjust(K, u, c)
end

function G.result(K, u, c)
  if not c.ph then return "pH not read" end
  local used = {}
  if c.dust > 0 then used[#used + 1] = K.number(c.dust) .. " dust" end
  if c.acid > 0 then used[#used + 1] = K.number(c.acid) .. " L acid" end
  return ("pH %.2f to %.2f"):format(c.first, c.ph) .. (#used > 0 and ", " .. table.concat(used, ", ") or "")
end

---------------------------------------------------------------- screen
function G.bars(K, u, c)
  local good = c.ph and math.abs(c.ph - 7) < 0.045
  return {
    { "pH", (c.ph or 0) / 14, c.ph and ("%.2f, goal 7.00"):format(c.ph) or "reading", good and 0x00FF00 or 0xFFCC00 },
    { "Success chance", (c.chance or 0) / 100, ("%.0f %%"):format(c.chance or 0), 0x00FF00 },
  }
end

function G.stocks(K, u)
  return {
    { "Sodium Hydroxide Dust", u.dust, "a cycle uses up to 250", (u.dust or 0) < MOST_DUST },
    { "Hydrochloric Acid, L", u.litres, "a cycle uses up to 2,500", (u.litres or 0) < MOST_ACID },
  }
end

-- Both cancel out: 1 dust is +0.01, 10 L acid are -0.01.
function G.test(K, u)
  local dust, acid = addDust(K, u, 1), addAcid(K, u, 10)
  if dust > 0 and acid > 0 then return true, "Works: 1 dust went into the bus and 10 L acid into the hatch" end
  if dust == 0 and acid == 0 then return false, "Nothing moved: chest and tank empty, or transposers not on top of bus and hatch" end
  if dust == 0 then return false, "Acid works. No dust moved: is it in the chest, and the transposer on top of the bus?" end
  return false, "Dust works. No acid moved: is it in the tank, and the transposer on top of the hatch?"
end

return G

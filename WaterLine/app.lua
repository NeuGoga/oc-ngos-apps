-- WaterLine screen. Works as an NgOS app (/apps/WaterLine/app.lua) and in plain OpenOS.
-- Every page is built from what the grade files declare, so new grades need no change here.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local unicode   = require("unicode")

local gpu = component.gpu
local w, h = gpu.getResolution()
local ngos = _G.ngos
local T = ngos and ngos.theme or { bg = 0x000000, header = 0x333333, headerText = 0x00FFFF,
  accent = 0x0000FF, text = 0xFFFFFF, warn = 0xFFFF00, err = 0xFF0000, white = 0xFFFFFF }
local GREEN, GRAY, DARK, BLACK, YELLOW, RED = 0x00FF00, 0x999999, 0x444444, 0x000000, 0xFFCC00, 0xFF5555
local COLORS = { WORKING = 0x3399FF, READY = GREEN, FULL = GREEN, WAITING = YELLOW, SETUP = RED, PROBLEM = RED,
  PAUSED = GRAY, OFF = GRAY, STARTING = GRAY, ["NO MACHINE"] = GRAY }

-- The engine stays in memory, so opening the app again shows the same one.
-- After an update the old one is replaced: it asks the machines to stop, the new one goes on.
local VERSION = 4
local E = _G.waterline
if E and E.VERSION ~= VERSION then
  E.stop()
  E, _G.waterline = nil, nil
end
if not E then
  E = dofile("/apps/WaterLine/engine.lua")
  if E.VERSION ~= VERSION then error("app.lua and engine.lua are from different versions, update WaterLine again", 0) end
  _G.waterline = E
  E.load()
end
E.start()

---------------------------------------------------------------- drawing
local buttons, page, message = {}, nil, nil

local bgNow, fgNow                               -- colours set last, only valid while one page is drawn: NgOS draws too
local function put(x, y, text, fg, bg, width)
  if y > h or y < 1 or width < 1 then return end
  bg, fg = bg or T.bg, fg or T.text
  if bg ~= bgNow then gpu.setBackground(bg) bgNow = bg end
  if fg ~= fgNow then gpu.setForeground(fg) fgNow = fg end
  text = unicode.sub(tostring(text), 1, width)
  gpu.set(x, y, text .. string.rep(" ", width - unicode.len(text)))
end
local function line(y, text, fg, bg) put(1, y, text, fg, bg, w) end
local function clear(y1, y2)
  if y2 < y1 then return end
  if bgNow ~= T.bg then gpu.setBackground(T.bg) bgNow = T.bg end
  gpu.fill(1, y1, w, y2 - y1 + 1, " ")
end
local function title(text) put(1, 1, " " .. text, T.headerText, T.header, w - 2) end  -- NgOS owns the last 2 cells
local function area(x1, x2, y, action) buttons[#buttons + 1] = { x1 = x1, x2 = x2, y = y, action = action } end

local function button(x, y, text, action)
  text = " " .. text .. " "
  put(x, y, text, T.white, T.accent, #text)
  area(x, x + #text - 1, y, action)
  return x + #text + 1
end

local function number(n)
  if not n then return "?" end
  local s = ("%.0f"):format(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (s:gsub("^,", ""))
end

local function bar(y, name, part, text, color)
  put(2, y, name, nil, nil, 16)
  local size = math.max(10, w - 18 - 28)
  local full = math.floor(size * math.max(0, math.min(1, part)) + 0.5)
  put(18, y, "", nil, color, full)
  put(18 + full, y, "", nil, DARK, size - full)
  put(18 + size, y, "  " .. text, nil, nil, w - 17 - size)
end

local function drawLog()
  line(h - 4, " LOG", T.headerText, T.header)
  for i = 1, 4 do
    local e = E.log[#E.log - 4 + i]
    line(h - 4 + i, e and (" " .. e.time .. "  " .. e.text) or "")
  end
end

local overview, gradePage, setupPage, generalPage, helpPage
local function open(p) page, message = p, nil end

local function askNumber(heading, explain, old, done, back)
  local p = { text = ("%.0f"):format(old) }
  local function ok() done(tonumber(p.text) or 0) back() end
  function p.draw()
    title(heading)
    clear(2, h)
    put(2, 3, explain, GRAY, nil, w - 2)
    put(2, 5, "Number: " .. p.text .. "_", T.white, T.header, 40)
    put(2, 6, number(tonumber(p.text) or 0), GRAY, nil, 40)
    local x = 2
    for _, add in ipairs({ 10000, 100000, 1000000, 10000000 }) do
      x = button(x, 8, "+" .. number(add), function() p.text = ("%.0f"):format((tonumber(p.text) or 0) + add) end)
    end
    button(x, 8, "Clear", function() p.text = "" end)
    button(button(2, 10, "OK", ok), 10, "Cancel", back)
  end
  function p.key(char, code)
    if code == 28 then ok()
    elseif code == 14 then p.text = p.text:sub(1, -2)
    elseif char >= 48 and char <= 57 and #p.text < 12 then p.text = p.text .. string.char(char) end
  end
  open(p)
end

---------------------------------------------------------------- overview: the whole line
overview = {}
function overview.draw()
  title("Water line" .. (E.paused and "  [PAUSED]" or ""))
  local x = button(2, 2, E.paused and "Start" or "Pause", function() E.pause(not E.paused) end)
  x = button(x, 2, "General setup", function() open(generalPage) end)
  put(x, 2, "click a grade to open it", GRAY, nil, w - x + 1)
  line(3, "")
  local format = " %-2s %-20s %14s %14s  %-10s %6s"
  line(4, format:format("G", "MACHINE", "WATER IN ME", "KEEP", "STATE", "CHANCE"), T.headerText, T.header)
  local cycle
  for g = 1, 8 do
    local u, y = E.units[g], 4 + g
    local water = E.meOk and number(E.water[g]) or "no ME"
    if u then
      local c = u.cycle or {}
      cycle = u.cycle and c.total and c or cycle
      local chance = c.chance or (u.history[1] and u.history[1].chance)
      line(y, format:format(g, u.name, water, u.cfg.target > 0 and number(u.cfg.target) or "no limit", u.state,
        chance and ("%.0f %%"):format(chance) or "-"), COLORS[u.state] or T.text)
      area(1, w, y, function() open(gradePage(u)) end)
    else
      line(y, format:format(g, E.NAMES[g], water, "", "not in app", ""), DARK)
    end
  end
  line(13, "")
  if cycle then bar(14, "Cycle", cycle.now() / cycle.total, ("%.0f of %.0f s"):format(cycle.now(), cycle.total), GREEN)
  else bar(14, "Cycle", 0, "no cycle running", GREEN) end
  line(15, "")
  local y, last = 16, h - 5
  for _, u in ipairs(E.list) do
    if y <= last then
      line(y, (" Grade %d: %s"):format(u.grade, u.note), COLORS[u.state] or T.text)
      y = y + 1
    end
  end
  clear(y, last)
  drawLog()
end

---------------------------------------------------------------- one grade
local function tabs(u, make)           -- jump to the same page of the next grade
  if #E.list < 2 then return end
  local at = 1
  for i, o in ipairs(E.list) do if o == u then at = i end end
  local after = E.list[at % #E.list + 1]
  button(w - 11, 2, "Grade " .. after.grade .. " >", function() open(make(after)) end)
end

function gradePage(u)
  local p = {}
  function p.draw()
    title(("Grade %d - %s"):format(u.grade, u.name))
    line(2, "")
    local x = button(2, 2, "Back", function() open(overview) end)
    if u.cfg.on then x = button(x, 2, E.paused and "Start" or "Pause", function() E.pause(not E.paused) end) end
    x = button(x, 2, u.cfg.on and "Switch off" or "Switch on", function() E.switch(u) end)
    x = button(x, 2, "Setup", function() open(setupPage(u)) end)
    button(x, 2, "Help", function() open(helpPage(u)) end)
    tabs(u, gradePage)
    line(3, "")
    put(2, 4, " " .. u.state, BLACK, COLORS[u.state] or T.warn, 12)
    put(14, 4, "  " .. u.note, T.white, nil, w - 13)
    line(5, "")
    local y, last = 6, h - 5
    local function row(text, fg, bg) if y <= last then line(y, text, fg, bg) y = y + 1 end end
    if #u.errors > 0 then
      row(" Still to do:", T.warn)
      for _, e in ipairs(u.errors) do row("  - " .. e) end
      row("")
      row(" Press Help for the building plan. The app checks again by itself.", GRAY)
    else
      local c = u.cycle
      if c and c.total then
        bar(y, "Cycle", c.now() / c.total, ("%.0f of %.0f s"):format(c.now(), c.total), GREEN)
        y = y + 1
        for _, b in ipairs(u.mod.bars and u.mod.bars(E.kit, u, c) or {}) do
          bar(y, b[1], b[2], b[3], b[4] or GREEN)
          y = y + 1
        end
      else
        bar(y, "Cycle", 0, "no cycle running", GREEN)
        y = y + 1
      end
      row("")
      local format = " %-28s %15s   %s"
      row(format:format("STOCK", "AMOUNT", "GOAL"), T.headerText, T.header)
      local g, keep, leave = u.grade, u.cfg.target, u.cfg.leave
      local out, input = E.meOk and E.water[g], E.meOk and E.water[g - 1]
      row(format:format("Grade " .. g .. " water (product)", out and number(out) or "no ME",
        keep > 0 and "keep " .. number(keep) or "never stop"), out and keep > 0 and out < keep and T.warn or GREEN)
      if g > 1 then
        row(format:format("Grade " .. g - 1 .. " water (needed)", input and number(input) or "no ME",
          leave > 0 and "leave " .. number(leave) or ""), input and input < math.max(1000, leave) and T.err or T.text)
      end
      for _, s in ipairs(u.mod.stocks and u.mod.stocks(E.kit, u) or {}) do
        row(format:format(s[1], number(s[2]), s[3] or ""), s[4] and T.err or T.text)
      end
      row("")
      row((" LAST CYCLES   (%d done)"):format(u.done), T.headerText, T.header)
      for _, r in ipairs(u.history) do
        row((" %s   chance %5s   %s%s"):format(r.time, r.chance and ("%.0f %%"):format(r.chance) or "?", r.what,
          r.short and "   " .. r.short or ""), r.short and T.warn or GREEN)
      end
      if #u.history == 0 then row(" none yet", GRAY) end
    end
    clear(y, last)
    drawLog()
  end
  return p
end

---------------------------------------------------------------- setup
local function nextOf(list, now)       -- "" (automatic), then every address in turn
  local at = 0
  for i, v in ipairs(list) do if v == now then at = i end end
  return list[at + 1] or ""
end

local function setting(y, name, value, explain, action)
  put(2, y, name, nil, nil, 22)
  local after = button(24, y, value, action)
  put(after, y, explain, GRAY, nil, w - after + 1)
end

local function device(y, name, chosen, list, addr, set)
  setting(y, name, addr and addr:sub(1, 8) or "MISSING", chosen == "" and "found automatically" or "chosen by you",
    function() set(nextOf(list, chosen)) end)
end

-- Looking around a transposer takes about a second, so not at every redraw.
local around = {}
local function lookAround(d, addr)
  local old = around[addr .. d.key]
  if not old or computer.uptime() - old.time > 10 then
    old = { time = computer.uptime(), sides = d.items and E.kit.items(addr) or E.kit.tanks(addr) }
    old.time = computer.uptime()
    around[addr .. d.key] = old
  end
  return old.sides
end

local function content(t)
  if t.capacity then return t.fluid and number(t.level) .. " L " .. t.fluid or "empty, holds " .. number(t.capacity) .. " L" end
  if #t.stacks == 0 then return "empty" end
  return number(t.stacks[1].size) .. " " .. tostring(t.stacks[1].label) .. (#t.stacks > 1 and ", " .. #t.stacks .. " stacks" or "")
end

function setupPage(u)
  local p = {}
  function p.draw()
    title(("Grade %d - Setup"):format(u.grade))
    clear(2, h)
    local c, mod = u.cfg, u.mod
    local x = button(2, 2, "Back", function() open(gradePage(u)) end)
    x = button(x, 2, "Search again", function() around = {} E.load() end)
    if mod.test then
      button(x, 2, mod.testName or "Test", function()
        local ok, text = E.test(u)
        around = {}
        message = { text = text, color = ok and GREEN or T.err }
      end)
    end
    tabs(u, setupPage)
    if message then put(2, 3, message.text, message.color, nil, w - 2) end

    local y = 4
    for _, s in ipairs(u.settings) do
      local v = c[s.key]
      setting(y, s.name, v == 0 and s.zero or number(v) .. " " .. (s.unit or ""), s.explain, function()
        if s.choices then              -- click = next choice
          local at = 0
          for i, o in ipairs(s.choices) do if o == v then at = i end end
          E.set(u, s.key, s.choices[at % #s.choices + 1])
        else
          askNumber(s.name, s.explain .. (s.zero and ("  (0 = " .. s.zero .. ")") or ""), v,
            function(n) E.set(u, s.key, n) end, function() open(p) end)
        end
      end)
      y = y + 1
    end

    line(y + 1, " CONNECTED BLOCKS   (click to choose another one)", T.headerText, T.header)
    y = y + 2
    device(y, u.name .. " unit", c.machine, E.machines(mod.unit), u.machine, function(a) E.set(u, "machine", a) end)
    for _, d in ipairs(mod.devices or {}) do
      y = y + 1
      device(y, d.name, c[d.key], E.find(d.ctype), u.dev[d.key], function(a) E.set(u, d.key, a) end)
    end
    y = y + 2

    for _, d in ipairs(mod.devices or {}) do
      local jobs = {}
      for _, s in ipairs(mod.sides or {}) do if s.device == d.key then jobs[#jobs + 1] = s end end
      if #jobs > 0 then
        line(y, " AROUND: " .. d.name .. "   (click what each side is)", T.headerText, T.header)
        y = y + 1
        local addr, found = u.dev[d.key], false
        local tanks = addr and d.ctype == "transposer" and lookAround(d, addr)
        for side = 0, 5 do
          local t = tanks and tanks[side]
          if addr and (t or not tanks) then
            found = true
            put(2, y, E.SIDES[side], nil, nil, 7)
            local a = 9
            for _, s in ipairs(jobs) do
              a = button(a, y, c[s.key] == side and "* " .. s.name:upper() or "  " .. s.name,
                function() E.set(u, s.key, side) end)
            end
            if t then
              put(a, y, content(t), GRAY, nil, w - a + 1)
            end
            y = y + 1
          end
        end
        if not found then put(2, y, "Nothing found here", T.warn, nil, w - 2) y = y + 1 end
      end
    end
    for _, e in ipairs(u.errors) do put(2, y, "! " .. e, T.err, nil, w - 2) y = y + 1 end
    if u.later then put(2, y, "Changes are used when the running cycle is over", T.warn, nil, w - 2) end
  end
  return p
end

generalPage = {}
function generalPage.draw()
  title("General setup")
  clear(2, h)
  button(button(2, 2, "Back", function() open(overview) end), 2, "Search again", function() E.load() end)
  line(4, " USED BY ALL GRADES   (click to choose another one)", T.headerText, T.header)
  device(5, "ME network", E.cfg.me, E.networks(), E.me, E.setNetwork)
  if not E.me then
    put(2, 7, E.flatOnly and "That is a flat interface on a cable. It cannot be read: use the full block."
      or "Put an Adapter next to an ME Controller, ME Interface or Dual Interface (full block)", T.warn, nil, w - 2)
  end
  put(2, 6, "Purification Plant", nil, nil, 22)
  put(24, 6, E.plant and E.plant:sub(1, 8) .. "  connected" or "not connected (only needed for better hints)",
    E.plant and GREEN or GRAY, nil, w - 23)
  line(8, " MACHINES FOUND", T.headerText, T.header)
  for i, u in ipairs(E.list) do
    put(2, 8 + i, ("Grade %d  %s"):format(u.grade, u.name), nil, nil, 30)
    put(32, 8 + i, u.machine and u.machine:sub(1, 8) or "not connected", u.machine and GREEN or GRAY, nil, 20)
  end
end

function helpPage(u)
  local p = {}
  function p.draw()
    title(("Grade %d - Help"):format(u.grade))
    clear(2, h)
    button(2, 2, "Back", function() open(gradePage(u)) end)
    tabs(u, helpPage)
    local y = 4
    local function rows(list)
      for _, text in ipairs(list) do
        put(2, y, text, text:match("^%u%u") and T.headerText or T.text, nil, w - 2)
        y = y + 1
      end
    end
    rows(u.mod.help or {})
    rows({ "ALL GRADES", " - OC cable from adapters and transposers to the computer",
      " - Adapter on an ME Controller, ME or Dual Interface (full block)",
      " - Link each unit to the plant with a Data Stick, plant switched on",
      " - Pause and Switch off always let the running cycle finish" })
  end
  return p
end

---------------------------------------------------------------- main loop
page = overview
local nextDraw = 0
gpu.setBackground(T.bg)
gpu.fill(1, 1, w, h, " ")
while true do
  if computer.uptime() >= nextDraw then
    nextDraw = computer.uptime() + 1
    buttons, bgNow, fgNow = {}, nil, nil
    page.draw()
  end
  local ev
  if ngos then ev = { coroutine.yield() } else ev = { event.pull(0.5) } end
  if ev[1] == "touch" then
    for _, b in ipairs(buttons) do
      if ev[4] == b.y and ev[3] >= b.x1 and ev[3] <= b.x2 then
        b.action()
        break
      end
    end
    nextDraw = 0
  elseif ev[1] == "key_down" and page.key then
    page.key(ev[3] or 0, ev[4] or 0)
    nextDraw = 0
  elseif ev[1] == "refresh" or ev[1] == "screen_resized" then
    w, h = gpu.getResolution()
    T = ngos and ngos.theme or T
    nextDraw = 0
  elseif ev[1] == "interrupted" and not ngos then
    E.stop()
    _G.waterline = nil
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    require("term").clear()
    print("WaterLine stopped and its machines are switched off.")
    return
  end
end

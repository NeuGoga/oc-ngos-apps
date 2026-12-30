-- BeeManager screen. Works as an NgOS app (/apps/BeeManager/app.lua) and in plain OpenOS.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local unicode   = require("unicode")

local HOME = "/apps/BeeManager/"
local gpu = component.gpu
local w, h = gpu.getResolution()
local ngos = _G.ngos
local T = ngos and ngos.theme or { bg = 0x000000, header = 0x333333, headerText = 0x00FFFF,
  accent = 0x0000FF, text = 0xFFFFFF, warn = 0xFFFF00, err = 0xFF0000, white = 0xFFFFFF }
local GREEN, GRAY = 0x00FF00, 0x999999

-- The engine stays in memory, so opening the app again shows the same one.
-- After an update the old one must go: the bees keep working, the new one looks where they are.
local VERSION = 17
local E, paused = _G.beemanager, nil
if E and E.VERSION ~= VERSION then
  E.stop()
  E, paused, _G.beemanager = nil, E.paused, nil
end
if not E then
  E = dofile(HOME .. "engine.lua")
  if E.VERSION ~= VERSION then error("app.lua and engine.lua are from different versions, update BeeManager again", 0) end
  _G.beemanager = E
  E.load()
  E.paused = paused or E.paused
end
E.checkProgram()                                 -- did the store bring a new program for the robots?
E.start()

---------------------------------------------------------------- drawing
local buttons, scroll, page, fresh = {}, 0, nil, true

local bgNow, fgNow                               -- colours set last, only valid while one page is drawn: NgOS draws too
local function put(x, y, text, fg, bg, width)
  bg, fg = bg or T.bg, fg or T.text
  if bg ~= bgNow then gpu.setBackground(bg) bgNow = bg end
  if fg ~= fgNow then gpu.setForeground(fg) fgNow = fg end
  text = unicode.sub(tostring(text), 1, width)
  gpu.set(x, y, text .. string.rep(" ", width - unicode.len(text)))
end
local function line(y, text, fg, bg) put(1, y, text, fg, bg, w) end
local function cut(text, n)
  text = unicode.sub(tostring(text), 1, n)
  return text .. string.rep(" ", n - unicode.len(text))
end

local function area(x1, x2, y, action) buttons[#buttons + 1] = { x1 = x1, x2 = x2, y = y, action = action } end
local function button(x, y, text, action)
  text = " " .. text .. " "
  put(x, y, text, T.white, T.accent, #text)
  if x + #text <= w then put(x + #text, y, "", nil, nil, 1) end      -- the gap to the next button
  area(x, x + #text - 1, y, action)
  return x + #text + 1
end

local function number(n)
  if not n then return "?" end
  local s = ("%.0f"):format(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (s:gsub("^,", ""))
end

local function title(text)                      -- NgOS owns the last two cells of row 1
  put(1, 1, " " .. text, T.headerText, T.header, w - 2)
end

local function clear(y1, y2)
  if y2 < y1 then return end
  if bgNow ~= T.bg then gpu.setBackground(T.bg) bgNow = T.bg end
  gpu.fill(1, y1, w, y2 - y1 + 1, " ")
end

---------------------------------------------------------------- pages
local mainPage, setupPage, editPage, restartPage

local function open(p) page, scroll, fresh = p, 0, true end

-- Search list: type a part of the name, then click or press Enter.
-- rows: { text, right, color, value } or just a text, that needs less memory.  free = the typed text itself may be used.
local function picker(heading, rows, free, note, done, back)
  local p = { text = "", at = 1, top = 0 }
  local shown
  local function filter()
    shown = {}
    local words = {}
    for word in unicode.lower(p.text):gmatch("%S+") do words[#words + 1] = word end
    -- names that start with the typed text first, then names that contain it, then the rest
    local typed, second, third = unicode.lower(p.text), {}, {}
    for _, r in ipairs(rows) do
      local plain = type(r) == "string"
      local name = plain and r:lower() or unicode.lower(r.text)
      if not plain then r.search = r.search or unicode.lower(r.text .. " " .. (r.right or "")) end
      local fits = true
      for _, word in ipairs(words) do fits = fits and (plain and name or r.search):find(word, 1, true) end
      if fits then
        local at = typed == "" and 1 or name:find(typed, 1, true)
        local list = at == 1 and shown or at and second or third
        list[#list + 1] = r
      end
    end
    for _, r in ipairs(second) do shown[#shown + 1] = r end
    for _, r in ipairs(third) do shown[#shown + 1] = r end
    if free and p.text ~= "" then
      shown[#shown + 1] = { text = p.text, right = "use exactly what I typed", value = p.text, typed = true }
    end
    p.at, p.top = 1, 0
  end
  filter()
  local function choose(r) done(type(r) == "string" and { text = r, value = r, fluid = false } or r) end
  local size = h - 6
  local function move(by)
    p.at = math.max(1, math.min(#shown, p.at + by))
    if p.at <= p.top then p.top = p.at - 1 end
    if p.at > p.top + size then p.top = p.at - size end
  end
  function p.draw()
    size = h - 6                                 -- the screen can change
    title(heading)
    local x = button(2, 2, "Back", back)
    put(x, 2, note or "", T.warn, nil, w - x + 1)
    line(3, " Search: " .. p.text .. "_", T.white, T.header)
    line(4, (" %d found. Type, use arrows or mouse wheel, Enter or click to choose"):format(#shown), GRAY)
    for i = 1, size do
      local r, y = shown[p.top + i], 4 + i
      if r then
        local selected = p.top + i == p.at
        if type(r) == "string" then line(y, " " .. r, nil, selected and T.accent or nil)
        else line(y, (" %s %s"):format(cut(r.text, r.narrow or 30), r.right or ""), r.color, selected and T.accent or nil) end
        area(1, w, y, function() choose(r) end)
      else
        line(y, "")
      end
    end
    clear(5 + size, h)
  end
  function p.key(char, code)
    if code == 28 then if shown[p.at] then choose(shown[p.at]) end
    elseif code == 14 then p.text = unicode.sub(p.text, 1, -2) filter()
    elseif code == 200 then move(-1)
    elseif code == 208 then move(1)
    elseif code == 201 then move(-size)
    elseif code == 209 then move(size)
    elseif char >= 32 and char ~= 127 then p.text = p.text .. unicode.char(char) filter() end
  end
  function p.wheel(by) move(-by * 3) end
  function p.paste(text) p.text = p.text .. text:gsub("%c", "") filter() end
  open(p)
end

local function askNumber(heading, old, done, back)
  local p = { text = old and ("%.0f"):format(old) or "" }
  local function ok()
    local n = tonumber(p.text)
    if n then done(math.floor(n)) end
  end
  function p.draw()
    title(heading)
    clear(2, h)
    put(2, 4, "Number: " .. p.text .. "_", T.white, T.header, 40)
    put(2, 5, number(tonumber(p.text)), GRAY, nil, 40)
    button(button(2, 7, "OK", ok), 7, "Cancel", back)
    local x = 2
    for _, add in ipairs({ 1000, 10000, 100000, 1000000 }) do
      x = button(x, 9, "+" .. number(add), function()
        p.text = ("%.0f"):format((tonumber(p.text) or 0) + add)
      end)
    end
    button(x, 9, "Clear", function() p.text = "" end)
  end
  function p.key(char, code)
    if code == 28 then ok()
    elseif code == 14 then p.text = p.text:sub(1, -2)
    elseif char >= 48 and char <= 57 and #p.text < 12 then p.text = p.text .. string.char(char) end
  end
  open(p)
end

-- Bees you own (in the chest or ME) first, then every other bee of the modpack.
local function pickBee(heading, done, back)
  local rows, mine, combs = {}, E.me and E.scanBees() or {}, {}
  local file = io.open(HOME .. "beedb.txt", "r")
  if file then
    for l in file:lines() do
      local name, mod, made = l:match("^(.-)|(.-)|(.-)|")
      if name then combs[name:lower()] = { name = name, mod = mod, made = made } end
    end
    file:close()
  end
  for key, b in pairs(mine) do
    local info = combs[key]
    local at = E.chests and "CHEST" or "ME"
    local what = b.princess and b.drone and "IN " .. at or at .. (b.princess and ": no drone"
      or b.queen and ": queen" or ": drone only")
    rows[#rows + 1] = { text = b.name, right = cut(what, 16) .. (info and info.made or ""),
      color = b.princess and b.drone and GREEN or T.warn, value = b.name, rank = 1 }
  end
  for key, info in pairs(combs) do
    if not mine[key] then
      rows[#rows + 1] = { text = info.name, right = cut(info.mod, 16) .. info.made, value = info.name, rank = 2 }
    end
  end
  table.sort(rows, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.text < b.text
  end)
  picker(heading, rows, true, E.chests and "new bees in the chest show up within a minute", function(r) done(r.value) end, back)
end

-- Reading ME takes a moment and memory: the last page must be gone by then, so it is done after drawing.
local function pickResource(heading, done, back)
  local p = {}
  function p.draw()
    title(heading)
    clear(2, h)
    put(2, 4, "Reading what is in the ME network...", T.warn, nil, w - 2)
  end
  function p.after()
    local rows, fluids, note = {}, {}, "ME network not connected yet, type the exact name"
    if E.me then rows, fluids, note = E.listItems() end
    for _, name in ipairs(fluids) do rows[#rows + 1] = { text = name, right = "fluid, in litres", fluid = true, value = name } end
    for _, it in ipairs(E.items) do
      rows[#rows + 1] = { text = it.name, right = "already in your list", color = GREEN, value = it.name, fluid = it.fluid }
    end
    picker(heading, rows, true, note, function(r) done(r.value, r.fluid) end, back)
  end
  open(p)
end

local function saveAndShow(name)
  E.save()
  if name and E.byName[name] then open(editPage(name)) else open(mainPage) end
end

local function addNew()
  local back = function() open(mainPage) end
  pickBee("1/3 Which bee?", function(bee)
    pickResource("2/3 What do you get from " .. bee .. " combs?", function(name, fluid)
      local function finish(n)
        E.addBee(bee, name)
        if n then E.setTarget(name, n, fluid) end
        saveAndShow()
      end
      if E.targets[name] then finish()
      else askNumber("3/3 How much " .. name .. " to keep?", nil, finish, back) end
    end, back)
  end, back)
end

function editPage(name)
  local p = {}
  local back = function() open(p) end
  function p.draw()
    local it = E.byName[name]
    if not it then open(mainPage) return end
    title(name)
    clear(2, h)
    button(2, 2, "Back", function() open(mainPage) end)
    put(2, 4, ("In ME: %s   Wanted: %s%s"):format(number(it.have), number(it.target), it.litres and "   litres of fluid" or ""), nil, nil, w - 2)
    local x = button(2, 6, "Change amount", function()
      askNumber("How much " .. name .. " to keep?", it.target, function(n)
        if n > 0 then E.setTarget(name, n, it.fluid) end
        saveAndShow(name)
      end, back)
    end)
    x = button(x, 6, "Add bee", function()
      pickBee("Which other bee makes " .. name .. "?", function(bee)
        E.addBee(bee, name)
        saveAndShow(name)
      end, back)
    end)
    x = button(x, 6, p.sure and "Really delete?" or "Delete", function()
      if not p.sure then p.sure = true return end
      E.removeItem(name)
      saveAndShow()
    end)
    local now = E.isForced(name)
    button(x, 6, now and "Stop making it now" or "Make now", function() E.force(name, not now) end)
    if now then put(2, 7, now.hold and "First in line until you stop it" or "First in line until the wanted amount is there", GREEN, nil, w - 2) end
    put(2, 8, "Bees that make it:", T.headerText, nil, w - 2)
    for i, bee in ipairs(it.bees) do
      local y = 6 + 3 * i
      if y < h - 1 then
        put(2, y, bee, nil, nil, 40)
        put(4, y + 1, E.wantsText(bee), GRAY, nil, w - 4)
        for _, one in ipairs(E.wants(bee)) do
          if one.special then
            local climate, cards = E.specialText(one)
            put(4, y + 2, ("special: %s  needs %s [%s]"):format(one.special, climate, cards), one.only == "mega" and T.warn or GRAY, nil, w - 4)
            break
          end
        end
        button(44, y, "Remove", function() E.removeBee(bee, name) saveAndShow(name) end)
      end
    end
  end
  return p
end

-- Every bee with special products and the climate it must have for them, your own bees first.
local function specialList()
  local rows, mine = {}, E.me and E.scanBees() or {}
  for _, s in ipairs(E.specials()) do
    local name, bee = s[1], s[2]
    local climate, cards = E.specialText(bee)
    local own = mine[name:lower()] ~= nil or E.bees[name] ~= nil
    rows[#rows + 1] = { text = name, narrow = 20, right = cut(climate, 16) .. cards .. ": " .. bee.special, own = own,
      color = bee.only == "mega" and T.warn or own and GREEN or nil }
  end
  table.sort(rows, function(a, b)
    if a.own ~= b.own then return a.own end
    return a.text < b.text
  end)
  local back = function() open(mainPage) end
  picker("Special combs: climate and cards", rows, false, "the robot puts these cards in by itself", function() end, back)
end

-- The log: back = how many lines above the newest one. It stays put when new lines come.
local back, seen = 0, 0
local function drawLog(y, lines)
  local new = (E.logged or 0) - seen
  seen = seen + new
  if back > 0 then back = back + new end
  back = math.max(0, math.min(back, #E.log - lines))
  for i = 1, lines do
    local e = E.log[#E.log - lines + i - back]
    line(y + i - 1, e and (" " .. e.time .. "  " .. e.text) or "")
  end
end

local logPage = {}
function logPage.draw()
  title(("Log  (%d lines)"):format(#E.log))
  local rows = h - 3
  local x = button(2, 2, "Back", function() back = 0 open(mainPage) end)
  x = button(x, 2, "Older", function() back = back + rows - 1 end)
  x = button(x, 2, "Newer", function() back = back - rows + 1 end)
  x = button(x, 2, "Newest", function() back = 0 end)
  put(x, 2, back > 0 and back .. " lines back" or "mouse wheel scrolls", GRAY, nil, w - x + 1)
  line(3, "")
  drawLog(4, rows)
end
function logPage.wheel(by) back = back + by * 3 end

mainPage = {}
function mainPage.wheel(by, y)
  if y and y >= h - 4 then back = back + by else scroll = math.max(0, scroll - by) end
end
function mainPage.draw()
  title("Bee manager" .. (E.paused and "  [PAUSED]" or ""))
  local x = button(2, 2, E.paused and "Start" or "Pause", function() E.pause(not E.paused) end)
  x = button(x, 2, "+ Add", addNew)
  x = button(x, 2, "Special combs", specialList)
  x = button(x, 2, "Setup", function() open(setupPage) end)
  x = button(x, 2, "Hard restart", function() open(restartPage) end)
  x = button(x, 2, "Up", function() scroll = math.max(0, scroll - 5) end)
  x = button(x, 2, "Down", function() scroll = scroll + 5 end)
  put(x, 2, "click a row", GRAY, nil, w - x + 1)
  line(3, "")

  local y, last = 4, h - 5
  local function row(text, color, bg)
    if y <= last then line(y, text, color, bg) y = y + 1 return true end
  end
  if #E.apiaries == 0 then row(" " .. E.status, T.warn) end
  for _, e in ipairs(E.errors) do row("  ! " .. e, T.err) end
  local ready, byHand = E.outdated()
  if E.updater then row("  " .. (E.updating or "Update starts") .. (E.paused and E.lock and E.lock ~= "update" and ": press Start" or ""), T.warn)
  else
    if E.updateError then row("  ! " .. E.updateError, T.err) end
    if ready[1] and y <= last then
      line(y, "")
      put(3, y, "New program for " .. (#ready == 1 and "the robot" or #ready .. " robots"), T.warn, nil, 30)
      button(34, y, "Update robot", E.update)
      y = y + 1
    end
    if byHand > 0 then
      row("  New robot program. Once by hand: stop the robot (Ctrl+Alt+C) and type there", T.warn)
      local command = "wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/BeeManager/robot.lua /home/bees.lua"
      for i = 1, #command, w - 6 do row("    " .. command:sub(i, i + w - 7), T.white) end
      row("  then: reboot", T.warn)
    end
  end
  if E.chests and #E.apiaries > 0 then
    for _, r in ipairs(E.robots) do
      if not r.trash then row("  ! No trash can above or in front of the robot: extra drones pile up", T.err) end
    end
  end
  -- Many apiaries: one line for all, and only those that need attention.
  local many, listed, count = #E.apiaries > 8, 0, {}
  if many then
    for _, a in ipairs(E.apiaries) do count[a.state] = (count[a.state] or 0) + 1 end
    local parts = {}
    for _, state in ipairs({ "WORKING", "LOADING", "UNLOADING", "IDLE", "WAITING", "PROBLEM" }) do
      if count[state] then parts[#parts + 1] = count[state] .. " " .. state:lower() end
    end
    row((" %d apiaries: %s"):format(#E.apiaries, table.concat(parts, ", ")), count.PROBLEM and T.warn or GREEN)
    local battery = E.apiaries[1].robot.energy
    if battery and battery < 20 then row("    ! robot battery " .. battery .. "%", T.err) end
  end
  for _, a in ipairs(E.apiaries) do
    if many and (listed >= 5 or not a.note and not (a.plan and a.plan.why) and a.state ~= "LOADING" and a.state ~= "PROBLEM") then goto next end
    listed = listed + 1
    if a.item and y <= last then area(1, w, y, function() if E.byName[a.item] then open(editPage(a.item)) end end) end
    row((" %s %s %s%s"):format(cut(a.name, 11), cut(a.state, 10),
      a.bee and (a.bee .. " -> " .. a.item .. (a.cards and "  [" .. E.cardText(a.cards) .. "]" or "")) or "-",
      a.state == "UNLOADING" and a.left and ("  (cycle ends in " .. a.left .. " s)") or ""),
      a.state == "WORKING" and GREEN or a.state == "PROBLEM" and T.err or T.warn)
    if a.note then row("    ! " .. a.note, T.err) end
    if a.plan and a.plan.why and a.bee then row("    no special comb: " .. a.plan.why, T.warn) end
    if not many and not a.bee and E.cfg.only_special then
      for bee, d in pairs(a.denied or {}) do
        if E.bees[bee] then row(("    %s stays in the chest: %s"):format(bee, d.why), T.warn) end
      end
    end
    if not many and a.robot.energy and a.robot.energy < 20 then row("    ! robot battery " .. a.robot.energy .. "%", T.err) end
    ::next::
  end
  for _, e in ipairs(E.problems or {}) do row("  ! " .. e, T.warn) end
  row("")
  local nameWidth = math.max(20, w - 56)
  row((" %s %13s %13s %5s  %s"):format(cut("RESOURCE", nameWidth), "IN ME", "WANTED", "FILL", "STATUS"),
    T.headerText, T.header)
  scroll = math.min(scroll, math.max(0, #E.items - (last - y + 1)))
  local place = 0
  for i, it in ipairs(E.items) do
    local worker = E.used("item", it.name)
    local status, color = "enough", T.text
    if worker then status, color = (E.isForced(it.name) and "NOW " or "") .. worker.name .. ": " .. tostring(worker.bee), GREEN
    elseif not it.have then status = "reading"
    elseif it.wanted and E.deniedText(it) then status, color = "stays in chest", T.warn
    elseif E.isForced(it.name) then status, color = "NOW, comes next", T.warn
    elseif it.wanted then place = place + 1 status, color = "queue #" .. place, T.warn end
    if i > scroll and y <= last then
      area(1, w, y, function() open(editPage(it.name)) end)
      row((" %s %13s %13s %4d%%  %s"):format(cut(it.name, nameWidth), number(it.have), number(it.target),
        math.min(999, math.floor((it.have or 0) / it.target * 100)), status), color)
    end
  end
  if #E.items == 0 then row(" Nothing yet. Press + Add.", T.warn) end
  while y <= last do row("") end

  drawLog(h - 3, 4)
  line(h - 4, " LOG" .. (back > 0 and ("  %d lines back"):format(back) or ""), T.headerText, T.header)
  x = button(math.max(24, w - 27), h - 4, "Older", function() back = back + 4 end)
  x = button(x, h - 4, "Newer", function() back = back - 4 end)
  button(x, h - 4, "Open", function() open(logPage) end)
end

restartPage = {}
function restartPage.draw()
  title("Hard restart")
  clear(2, h)
  for i, text in ipairs({ "For when the robot or its upgrade cards are in a muddle.", "",
    "- the robot looks for the chest and every apiary again",
    "- each apiary finishes its cycle, then its bees go back to the chest",
    "- all climate, light, night, seal and open sky cards go to the chest too,",
    "  also those you put in yourself. Speed, production and automation stay",
    "- what was noted about bees and cards is forgotten, then loading starts anew", "",
    "Your lists and settings stay as they are." }) do put(2, 3 + i, text, nil, nil, w - 2) end
  local x = button(2, 14, "Restart now", function() E.hardRestart() open(mainPage) end)
  button(x, 14, "Back", function() open(mainPage) end)
end

setupPage = {}
local function choose(setting, list)            -- next address in the list
  local at = 0
  for i, addr in ipairs(list) do if addr == E.cfg[setting] then at = i end end
  E.cfg[setting] = list[at + 1] or ""
end
function setupPage.draw()
  title("Setup")
  clear(2, h)
  local x = button(2, 2, "Back", function() open(mainPage) end)
  button(x, 2, "Reload files and hardware", function() E.load() end)
  local y = 4
  local function setting(name, value, explain, action)
    put(2, y, name, nil, nil, 26)
    button(28, y, value, action)
    put(4, y + 1, explain, GRAY, nil, w - 4)
    y = y + 2
  end
  local function numeric(field, heading, max)
    return function()
      askNumber(heading, E.cfg[field], function(n)
        E.cfg[field] = math.min(n, max)
        E.save()
        open(setupPage)
      end, function() open(setupPage) end)
    end
  end
  if E.broken then
    for i, e in ipairs(E.errors) do put(2, 3 + i, e, T.err, nil, w - 2) end
    return
  end
  local c = E.cfg
  setting("Work again below", c.resume .. " %", "of the wanted amount",
    numeric("resume", "Work again below how many percent?", 100))
  setting("Take turns after", c.rotate_minutes == 0 and "never" or c.rotate_minutes .. " min",
    "let the next resource in the queue have the apiary (0 = never)",
    numeric("rotate_minutes", "Take turns after how many minutes? (0 = never)", 100000))
  setting("Warn after", c.warn_minutes == 0 and "never" or c.warn_minutes .. " min",
    "when a bee works but its resource does not grow (0 = never)",
    numeric("warn_minutes", "Warn after how many minutes? (0 = never)", 100000))
  setting("Use mated queens", c.use_queens and "yes" or "no",
    "also queens with a wrong or unknown mate; good ones are always used",
    function() c.use_queens = not c.use_queens E.save() end)
  setting("Robot looks", c.facing == "" and "automatic" or c.facing, "the direction it walks to (F3); only matters when it walks",
    function()
      local after = { [""] = "north", north = "east", east = "south", south = "west", west = "" }
      c.facing = after[c.facing] or ""
      E.save()
      E.load()
    end)
  setting("ME Interface", c.me == "" and "automatic" or c.me:sub(1, 8), E.chests and "reads how much you have; click for the next" or "the one that touches the robot; click for the next",
    function() choose("me", (E.readers())) E.save() E.load() end)
  if E.chests then
    setting("Drones to keep", tostring(c.keep_drones), "of each species in the chest; more go to the trash can next to the robot",
      numeric("keep_drones", "How many drones of each species to keep?", 1000))
    setting("Upgrade cards", c.use_cards and "yes" or "no", "put cards from the chest in when a bee cannot work, take them out with her",
      function() c.use_cards = not c.use_cards E.save() end)
    setting("Special combs", c.special_combs and "yes" or "no", "cards make exactly the climate of the bee, only then it makes special combs",
      function() c.special_combs = not c.special_combs E.save() end)
    setting("No special comb", c.only_special and "stay in chest" or "work anyway", "bees that have a special comb, but cards or slots for it are missing",
      function() c.only_special = not c.only_special E.save() end)
    local trash = false
    for _, r in ipairs(E.robots) do trash = trash or r.trash end
    put(2, y, trash and "Bees in the chest, trash can found" or "NO TRASH CAN above or in front of the robot: extra drones pile up",
      trash and GREEN or T.warn, nil, w - 2)
    y = y + 1
  else
    setting("Database Upgrade", c.database == "" and "automatic" or c.database:sub(1, 8), "click for the next one",
      function() choose("database", E.list("database")) E.save() E.load() end)
  end
  for _, e in ipairs(E.errors) do if y < h then put(2, y, "! " .. e, T.err, nil, w - 2) y = y + 1 end end
  if #E.apiaries > 0 then
    put(2, y, ("%d apiaries, %d robots connected"):format(#E.apiaries, #E.robots), GREEN, nil, w - 2)
  end
end

---------------------------------------------------------------- main loop
page = mainPage
local nextDraw = 0
gpu.setBackground(T.bg)
gpu.fill(1, 1, w, h, " ")
while true do
  if computer.uptime() >= nextDraw then
    nextDraw = computer.uptime() + 1
    buttons, bgNow, fgNow = {}, nil, nil
    if fresh then clear(2, h) fresh = false end    -- nothing of the last page may stay
    page.draw()
    if page.after then page.after() nextDraw = 0 end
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
  elseif ev[1] == "clipboard" and page.paste then
    page.paste(ev[3] or "")
    nextDraw = 0
  elseif ev[1] == "scroll" then
    if page.wheel then page.wheel(ev[5] or 0, ev[4]) else scroll = math.max(0, scroll - (ev[5] or 0)) end
    nextDraw = 0
  elseif ev[1] == "refresh" or ev[1] == "screen_resized" then
    w, h = gpu.getResolution()
    T = ngos and ngos.theme or T
    fresh, nextDraw = true, 0
  elseif ev[1] == "interrupted" and not ngos then
    E.stop()
    _G.beemanager = nil
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    require("term").clear()
    print("BeeManager stopped. The bees stay where they are and KEEP WORKING.")
    return
  end
end

-- GeneLab screen: shows what the gene robot does and sends it orders. The robot works alone, this app may
-- be closed at any time. Works as an NgOS app (/apps/GeneLab/app.lua) and in plain OpenOS.
local component = require("component")
local computer  = require("computer")
local event     = require("event")
local unicode   = require("unicode")
local serial    = require("serialization")

local PORT = 4478
local gpu = component.gpu
local w, h = gpu.getResolution()
local ngos = ngos                                -- NgOS gives every app its own, with onClose
local T = ngos and ngos.theme or { bg = 0x000000, header = 0x333333, headerText = 0x00FFFF,
  accent = 0x0000FF, text = 0xFFFFFF, warn = 0xFFFF00, err = 0xFF0000, white = 0xFFFFFF }
local GREEN, GRAY = 0x00FF00, 0x999999

---------------------------------------------------------------- radio
local modem
for address in component.list("modem") do
  if not modem or component.invoke(address, "isWireless") then modem = component.proxy(address) end
end
local robot, heard                               -- address, time of the last answer
local S, log = nil, {}                           -- the last status, the log lines
local jobs, nextId = {}, math.random(1, 1000000) -- waiting requests, the first one is on the air
local bees, beesAt, loading = {}, nil, {}

local function ask(cmd, args, done, lost)
  nextId = nextId + 1
  jobs[#jobs + 1] = { id = nextId, cmd = cmd, text = serial.serialize(args or {}), done = done, lost = lost, tries = 0, at = 0 }
end
local function send()
  local j = jobs[1]
  if not j or not modem or computer.uptime() < j.at then return end
  if j.tries >= 15 then                          -- no answer; a robot in the middle of its work can need a while
    table.remove(jobs, 1)
    robot = nil
    if j.lost then j.lost() end
    return
  end
  j.tries, j.at = j.tries + 1, computer.uptime() + 3
  if robot then modem.send(robot, PORT, "gene?", j.id, j.cmd, j.text)
  else modem.broadcast(PORT, "gene?", j.id, j.cmd, j.text) end
end
local function onRadio(_, _, from, port, _, tag, id, text)
  if port ~= PORT or tag ~= "gene!" or not jobs[1] or jobs[1].id ~= id then return end
  if robot and from ~= robot then return end
  robot, heard = from, computer.uptime()
  local j = table.remove(jobs, 1)
  local good, reply = pcall(serial.unserialize, text or "")
  if good and j.done and type(reply) == "table" then j.done(reply) end
end
if _G.genelabApp then event.ignore("modem_message", _G.genelabApp) end
_G.genelabApp = onRadio
event.listen("modem_message", onRadio)
if ngos and ngos.onClose then ngos.onClose(function() _G.genelabApp = nil end) end      -- else it would hold the memory of this app
if modem then
  modem.open(PORT)
  if modem.isWireless() then pcall(modem.setStrength, 400) end
end

---------------------------------------------------------------- new program for the robot
-- The store puts it next to this file. From version 4 on the robot takes it over the radio.
local PROGRAM, PIECE = "/apps/GeneLab/robot.lua", 3000
local newest, up = 0, nil                        -- version of the file; a running update { text, bad, over, till }
local function readProgram(whole)                -- its version is in the first lines
  local f = io.open(PROGRAM, "r")
  local text = f and f:read(whole and "*a" or 4096) or ""
  if f then f:close() end
  newest = tonumber(text:match("local VERSION, PORT = (%d+)")) or 0
  return text
end
readProgram()

local function updateRobot()
  local text = readProgram(true)
  local good, why = load(text, "=robot.lua")
  up = { text = "The new program is on its way", want = newest }
  local mine = up
  local function fail(reason) mine.text, mine.over, mine.failed = "Update failed: " .. tostring(reason), true, true end
  if not good then return fail("robot.lua on this computer is damaged, update GeneLab again. " .. tostring(why)) end
  local parts, sum = math.ceil(#text / PIECE), 0
  for i = 1, #text do sum = (sum * 31 + text:byte(i)) % 2147483647 end
  local function piece(i)
    mine.text = ("The robot gets its new program: %d %%"):format(math.floor(i / parts * 100))
    if i == parts then mine.till = computer.uptime() + 240 end      -- its last answer can get lost in the restart, the version decides
    ask("update", i == 0 and { part = 0, of = parts, size = #text, sum = sum } or { part = i, data = text:sub((i - 1) * PIECE + 1, i * PIECE) }, function(r)
      if i == parts then
        mine.bad = r.bad
        if r.ok then mine.text = "The robot finishes its step and restarts" end
      elseif r.ok then piece(i + 1)
      else fail(r.bad) end
    end, function() if i < parts then fail("no answer from the robot") end end)
  end
  piece(0)
end
local function checkUpdate(version)              -- version: the robot just told it
  if not up or up.over or not up.till then return end
  if version == up.want then up.text, up.over = "The robot runs program version " .. version .. " now", true
  elseif version and up.bad then up.text, up.over, up.failed = "Update failed: " .. up.bad, true, true
  elseif computer.uptime() > up.till then up.text, up.over, up.failed = "Update failed: the robot does not come back, look at its window", true, true end
end

local function status()
  ask("status", { seen = log[#log] and log[#log].n or 0 }, function(r)
    if not r.cfg then return end
    checkUpdate(r.version)
    if r.logged < (log[#log] and log[#log].n or 0) then log = {} end            -- the robot was restarted
    local ordered = false                        -- this answer is older than an order still on its way
    for _, j in ipairs(jobs) do if j.cmd ~= "status" and j.cmd ~= "bees" and j.cmd ~= "stacks" and j.cmd ~= "genes" and j.cmd ~= "debug" then ordered = true end end
    if not (S and ordered) then S = r end
    for _, e in ipairs(r.log) do
      if not log[#log] or e.n > log[#log].n then log[#log + 1] = e end
    end
    while #log > 200 do table.remove(log, 1) end
  end)
end
local function loadBees(from)
  if not from then loading = {} end
  ask("bees", { from = from or 1 }, function(r)
    for _, b in ipairs(r.bees or {}) do
      loading[#loading + 1] = { uid = b[1], name = b[2], readyPrincess = b[3], ready = b[4], princess = b[5], drones = b[6] }
    end
    if r.next then loadBees(r.next) return end
    bees, beesAt = loading, computer.uptime()
    table.sort(bees, function(a, b) if a.name ~= b.name then return a.name < b.name end return a.uid < b.uid end)
  end)
end

local stacks, stacksAt, some = {}, nil, {}       -- every bee stack in the chest: { place, label, size, good, of, pure }
local function loadStacks(from)
  if not from then some = {} end
  ask("stacks", { from = from or 1 }, function(r)
    for _, b in ipairs(r.stacks or {}) do some[#some + 1] = b end
    if r.next then loadStacks(r.next) return end
    stacks, stacksAt = some, computer.uptime()
    table.sort(stacks, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1] < b[1] end)
  end)
end

local robotPage, D = { back = 0 }, nil           -- D: what the robot sees
local NEED = 4                                   -- the robot program this app belongs to
local function loadDebug()
  if S and S.version >= NEED then ask("debug", nil, function(r) if r.sides then D, robotPage.bad = r, nil else robotPage.bad = r.bad end end) end
end
local UPDATE = "wget -f https://raw.githubusercontent.com/NeuGoga/oc-ngos-apps/main/GeneLab/robot.lua /home/genelab.lua"

---------------------------------------------------------------- drawing
local buttons, page, fresh = {}, nil, true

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
  put(x, y, text, T.white, T.accent, unicode.len(text))
  if x + #text <= w then put(x + #text, y, "", nil, nil, 1) end
  area(x, x + #text - 1, y, action)
  return x + #text + 1
end
local function title(text) put(1, 1, " " .. text, T.headerText, T.header, w - 2) end   -- NgOS owns the last two cells
local function clear(from, to)
  if bgNow ~= T.bg then gpu.setBackground(T.bg) bgNow = T.bg end
  if to >= from then gpu.fill(1, from, w, to - from + 1, " ") end
end
local function open(p) page, fresh = p, true end

-- "magicbees.speedBlinding" -> "Blinding", "extrabees.flower.book" -> "book"
local function geneName(uid)
  local last = tostring(uid):match("([^%.]+)$") or tostring(uid)
  local short = last:match("^%l+(%u.*)$") or last
  return short
end
-- Two mods can have a bee of the same name.
local function modOf(uid) return (tostring(uid):match("^([^%.]+)") or "") end

---------------------------------------------------------------- pages
local mainPage, beePage, templatePage, setupPage = {}, { text = "", top = 0 }, {}, {}
local genesPage, onePage = { text = "", top = 0 }, {}
local back = 0                                   -- log lines scrolled back

local function set(key, value)
  ask("set", { key = key, value = value })
  if S then S.cfg[key] = value end
  status()
end

-- Orders show at once, the robot confirms them with its next status.
local function queued(uid)
  for i, q in ipairs(S and S.queue or {}) do if q.uid == uid then return i end end
end
local function add(b)
  ask("add", { uid = b.uid, name = b.name })
  if S and not queued(b.uid) then
    S.queue[#S.queue + 1] = { uid = b.uid, name = b.name }
    S.waiting = S.waiting + 1
  end
end
local function remove(uid)
  ask("remove", { uid = uid })
  local i = queued(uid)
  if i then table.remove(S.queue, i) S.waiting = S.waiting - 1 end
  if S and S.job and S.job.uid == uid then S.job, S.progress = nil, nil end
end

local function drawLog(y, lines)
  back = math.max(0, math.min(back, #log - lines))
  for i = 1, lines do
    local e = log[#log - lines + i - back]
    line(y + i - 1, e and (" " .. e.time .. "  " .. e.text) or "", e and (e.text:sub(1, 1) == "!" and T.warn or e.text:sub(1, 4) == "DONE" and GREEN) or nil)
  end
end

local function bar(x, y, width, part, of, text)
  local full = of > 0 and math.floor(width * math.min(1, part / of) + 0.5) or 0
  text = cut(" " .. text, width)
  if full > 0 then put(x, y, unicode.sub(text, 1, full), T.white, 0x007700, full) end
  if full < width then put(x + full, y, unicode.sub(text, full + 1), T.white, T.header, width - full) end
end

function mainPage.wheel(by) back = back + by end
function mainPage.draw()
  title("GeneLab" .. (S and S.cfg.paused and "  [PAUSED]" or ""))
  local x = button(2, 2, "Bees", function() loadBees() open(beePage) end)
  x = button(x, 2, "Template", function() open(templatePage) end)
  x = button(x, 2, "Setup", function() open(setupPage) end)
  x = button(x, 2, "Robot", function() loadDebug() open(robotPage) end)
  x = button(x, 2, "Genes", function() loadStacks() open(genesPage) end)
  if S then
    x = button(x, 2, S.cfg.paused and "Start" or "Pause", function() set("paused", not S.cfg.paused) end)
    x = button(x, 2, "Auto: " .. (S.cfg.auto and "on" or "off"), function() set("auto", not S.cfg.auto) end)
  end
  put(x, 2, "", nil, nil, w - x + 1)
  line(3, "")
  if not modem then line(4, " This computer has no network card", T.err) clear(5, h) return end
  if not S then
    line(4, " Looking for the robot...", T.warn)
    line(5, " Start genelab.lua on the robot. Both need a wireless network card.", GRAY)
    clear(6, h)
    return
  end
  local silent = computer.uptime() - (heard or 0)
  local y = 4
  if silent > 45 then line(y, " No answer from the robot for " .. math.floor(silent) .. " s", T.err)
  else line(y, " Robot: " .. S.status, S.problem and T.warn or GREEN) end
  line(y + 1, S.problem and "  ! " .. S.problem or S.energy < 20 and "  ! robot battery " .. S.energy .. " %, check the charger" or
    S.version < NEED and "  ! the robot runs an old program, press Robot" or up and not up.over and "  " .. up.text or
    S.version < newest and "  a new program for the robot is ready, press Robot" or "", T.err)
  line(y + 2, S.step and "  last step: " .. S.step or "", GRAY)
  y = y + 3
  if S.job then
    line(y, "")
    put(2, y, "Now: " .. S.job.name, T.headerText, nil, 30)
    put(33, y, "generation " .. math.floor((S.gens or 0) + 1), GRAY, nil, 16)
    button(50, y, "Stop", function() if S.job then remove(S.job.uid) status() end end)
    local p = S.progress
    line(y + 1, "") line(y + 2, "")
    if p then
      local width = math.min(50, w - 4)
      bar(3, y + 1, width, p.good, p.of, ("princess: %d of %d genes"):format(p.good, p.of))
      bar(3, y + 2, width, p.drones, p.want, ("finished drones: %d of %d"):format(p.drones, p.want))
    end
    y = y + 3
  else
    line(y, S.cfg.auto and " Auto is on: every bee in the chest gets the template genes" or " No bee chosen. Press Bees, or switch Auto on.", GRAY)
    y = y + 1
  end
  line(y, S.pending > 0 and (" In the imprinter: %d bees"):format(S.pending) or "", GRAY)
  y = y + 1
  line(y, (" WAITING  (%d)"):format(S.waiting), T.headerText, T.header)
  y = y + 1
  local logLines = math.max(5, math.floor((h - y) / 2))
  local last = h - logLines - 1
  for i, q in ipairs(S.queue) do
    if y > last then break end
    line(y, "")
    put(2, y, q.name, nil, nil, 24)
    put(27, y, q.why or "", T.warn, nil, math.max(1, w - 27 - 10))
    button(w - 8, y, "Remove", function() remove(q.uid) status() end)
    y = y + 1
  end
  clear(y, last)
  line(last + 1, " LOG" .. (back > 0 and ("  %d lines back"):format(back) or "  (mouse wheel scrolls)"), T.headerText, T.header)
  drawLog(last + 2, h - last - 1)
end

local function beeState(b)
  if S.job and S.job.uid == b.uid then return "working on it", T.warn end
  if queued(b.uid) then return "waiting", T.warn end
  if b.readyPrincess > 0 and b.ready > 0 then return "FINISHED", GREEN end
  if b.drones + b.ready == 0 then return "no drone", GRAY end
  if b.princess + b.readyPrincess == 0 then return b.drones + b.ready >= 4 and "takes a common princess" or "no princess, too few drones", b.drones + b.ready >= 4 and T.text or GRAY end
  return "click to start", T.text
end
local function shownBees()
  local out = {}
  for _, b in ipairs(bees) do
    if unicode.lower(b.name):find(unicode.lower(beePage.text), 1, true) then out[#out + 1] = b end
  end
  return out
end
function beePage.draw()
  title("Which bees should get the template genes?")
  local x = button(2, 2, "Back", function() open(mainPage) end)
  if S then
    x = button(x, 2, "Add all shown", function()
      for _, b in ipairs(shownBees()) do
        local state = beeState(b)
        if state == "click to start" or state == "takes a common princess" then add(b) end
      end
      status()
    end)
  end
  x = button(x, 2, "Read again", function() loadBees() end)
  put(x, 2, beesAt and "" or "reading...", GRAY, nil, w - x + 1)
  line(3, " Search: " .. beePage.text .. "_", T.white, T.header)
  line(4, (" %s %-12s %-14s %s"):format(cut("BEE", 24), "PRINCESS", "DRONES", "STATE"), T.headerText)
  local rows, size = shownBees(), h - 4
  beePage.top = math.max(0, math.min(beePage.top, #rows - size))
  for i = 1, size do
    local b, y = rows[i + beePage.top], 4 + i
    if b and S then
      local state, color = beeState(b)
      line(y, (" %s %-12s %-14s %s  "):format(cut(b.name, 24),
        b.readyPrincess > 0 and b.readyPrincess .. " finished" or b.princess > 0 and tostring(b.princess) or "-",
        b.ready > 0 and b.ready .. " finished" or b.drones > 0 and tostring(b.drones) or "-", cut(state, 26)) .. modOf(b.uid), color)
      area(1, w, y, function()
        if state == "waiting" or state == "working on it" then remove(b.uid) else add(b) end
        status()
      end)
    else line(y, i == 1 and beesAt and " No pure bees in the chest" or "", GRAY) end
  end
end
function beePage.key(char, code)
  if code == 14 then beePage.text = unicode.sub(beePage.text, 1, -2)
  elseif code == 200 then beePage.top = beePage.top - 1
  elseif code == 208 then beePage.top = beePage.top + 1
  elseif char >= 32 and char ~= 127 then beePage.text, beePage.top = beePage.text .. unicode.char(char), 0 end
end
function beePage.wheel(by) beePage.top = beePage.top - by * 3 end

-- chromosome, name, good value, where the gene comes from
local GENES = {
  { 1, "Speed", "Blinding", "Stardust bee (GregTech)" },
  { 2, "Lifespan", "Shortest", "Cultivated bee" },
  { 3, "Fertility", "Maximum (4)", "Wintry bee" },
  { 4, "Temperature", "Both5", "any bee from the Acclimatiser" },
  { 7, "Humidity", "Both2 or more", "any bee from the Acclimatiser" },
  { 5, "Works at night", "True", "Rocky bee" },
  { 8, "Flies in rain", "True", "Rocky bee" },
  { 9, "Lives in caves", "True", "Rocky bee" },
  { 10, "Flowers", "one you can place", "Vanilla: any Forest bee" },
  { 11, "Pollination", "Slowest", "" },
  { 12, "Territory", "Average", "" },
  { 13, "Effect", "None", "" },
  { 0, "SPECIES", "MUST BE EMPTY", "else every bee becomes that one" },
}
function templatePage.draw()
  title("The template in the imprinter")
  local x = button(2, 2, "Back", function() open(mainPage) end)
  put(x, 2, "", nil, nil, w - x + 1)
  line(3, "")
  line(4, (" %s %s %s %s"):format(cut("GENE", 14), cut("NOW", 13), cut("GOOD", 17), "FROM"), T.headerText, T.header)
  local t = S and S.template
  for i, g in ipairs(GENES) do
    local now = t and t[g[1]]
    line(4 + i, (" %s %s %s %s"):format(cut(g[2], 14), cut(now and geneName(now) or "-", 13), cut(g[3], 17), g[4]),
      g[1] == 0 and (now and T.err or GRAY) or now and GREEN or T.warn)
  end
  local y = 5 + #GENES
  line(y, "")
  line(y + 1, t and " A gene marked - stays as it is in each bee." or " The robot has not read a template yet.", GRAY)
  line(y + 2, " Make it once: take the genes with a Genetic Sampler and blank Gene Samples,", GRAY)
  line(y + 3, " then craft the samples together with a blank Genetic Template.", GRAY)
  clear(y + 4, h)
end

-- All genes of a bee, without analyzing it: first the list of the chest, then one bee.
local function shownStacks()
  local out, text = {}, unicode.lower(genesPage.text)
  for _, b in ipairs(stacks) do if unicode.lower(b[2]):find(text, 1, true) then out[#out + 1] = b end end
  return out
end
function genesPage.draw()
  title("Genes: which bee?")
  local x = button(2, 2, "Back", function() open(mainPage) end)
  x = button(x, 2, "Read again", function() loadStacks() end)
  put(x, 2, S and S.version < NEED and "the robot runs an old program, press Robot" or stacksAt and "" or "reading...", T.warn, nil, w - x + 1)
  line(3, " Search: " .. genesPage.text .. "_", T.white, T.header)
  line(4, (" %s %-7s %-16s %s"):format(cut("BEE", 34), "COUNT", "TEMPLATE GENES", "SPECIES"), T.headerText)
  local rows, size = shownStacks(), h - 4
  genesPage.top = math.max(0, math.min(genesPage.top, #rows - size))
  for i = 1, size do
    local b, y = rows[i + genesPage.top], 4 + i
    if b then
      line(y, (" %s %-7d %-16s %s"):format(cut(b[2], 34), b[3], b[5] > 0 and ("%d of %d"):format(b[4], b[5]) or "-", b[6] == 1 and "pure" or "hybrid"),
        b[6] ~= 1 and T.warn or b[5] > 0 and b[4] == b[5] and GREEN or nil)
      area(1, w, y, function()
        onePage.bee = nil
        ask("genes", { at = b[1], label = b[2] }, function(r) onePage.bee = r end)
        open(onePage)
      end)
    else line(y, i == 1 and stacksAt and " No bees in the chest" or "", GRAY) end
  end
end
function genesPage.key(char, code)
  if code == 14 then genesPage.text = unicode.sub(genesPage.text, 1, -2)
  elseif code == 200 then genesPage.top = genesPage.top - 1
  elseif code == 208 then genesPage.top = genesPage.top + 1
  elseif char >= 32 and char ~= 127 then genesPage.text, genesPage.top = genesPage.text .. unicode.char(char), 0 end
end
function genesPage.wheel(by) genesPage.top = genesPage.top - by * 3 end
function onePage.draw()
  local b = onePage.bee
  title("Genes" .. (b and b.label and " of " .. b.label or ""))
  local x = button(2, 2, "Back", function() loadStacks() open(genesPage) end)
  put(x, 2, "", nil, nil, w - x + 1)
  line(3, "")
  if not b or not b.genes then line(4, " " .. (b and b.bad or "reading..."), b and T.warn or GRAY) clear(5, h) return end
  line(4, (" %s %s %s %s"):format(cut("GENE", 15), cut("FIRST", 19), cut("SECOND", 19), "TEMPLATE"), T.headerText, T.header)
  local mine, t = {}, S and S.template or {}
  for _, g in ipairs(b.genes) do mine[g[1]] = g end
  local y = 5
  local function row(chromosome, name)
    local g, want = mine[chromosome], t[chromosome]
    if g then
      local good = want and g[2] == want and g[3] == want
      line(y, (" %s %s %s %s"):format(cut(name, 15), cut(geneName(g[2]), 19), cut(geneName(g[3]), 19), want and geneName(want) or "-"),
        good and GREEN or want and T.warn or g[2] ~= g[3] and T.warn or nil)
      y = y + 1
    end
  end
  row(0, "Species")
  for _, g in ipairs(GENES) do if g[1] ~= 0 then row(g[1], g[2]) end end
  line(y, "")
  line(y + 1, " Green: both genes are those of the template. Yellow: not yet, or two different ones.", GRAY)
  line(y + 2, (b.kind == "drone" or not b.kind) and "" or b.natural and " Pristine: this line never dies out." or
    (" Ignoble, generation %d: old lines can die out."):format(math.floor(b.gen or 0)), GRAY)
  clear(y + 3, h)
end

function setupPage.draw()
  title("Setup")
  local x = button(2, 2, "Back", function() open(mainPage) end)
  put(x, 2, "", nil, nil, w - x + 1)
  if not S then line(4, " No robot yet", T.warn) clear(5, h) return end
  local c, y = S.cfg, 4
  line(3, "")
  local function setting(name, value, explain, action)
    line(y, "") line(y + 1, "")
    put(2, y, name, nil, nil, 24)
    button(27, y, value, action)
    put(4, y + 1, explain, GRAY, nil, w - 4)
    y = y + 2
  end
  local function cycle(key, list)
    return function()
      for i, v in ipairs(list) do if v == c[key] then set(key, list[i % #list + 1]) return end end
      set(key, list[1])
    end
  end
  setting("Finished drones", tostring(c.drones), "how many finished drones of each bee; click changes 4, 8, 16, 32, 64", cycle("drones", { 4, 8, 16, 32, 64 }))
  setting("Princesses", ({ own = "only its own", common = "own or a common bee", any = "any pure princess" })[c.donors] or c.donors,
    "a bee without a princess can take over one of another kind", cycle("donors", { "own", "common", "any" }))
  setting("Imprint princesses", c.risk and "yes" or "no",
    "faster, but 20 % die (40 % if not pristine); never the last one of a bee", function() set("risk", not c.risk) end)
  setting("Old drones when done", c.oldDrones, "drones of a finished bee that still have the old genes: keep or trash", cycle("oldDrones", { "keep", "trash" }))
  setting("Combs", c.products, "keep: in the chest while it has room. trash: always into the trash can", cycle("products", { "keep", "trash" }))
  line(y, "")
  x = button(2, y, "Look around again", function() ask("look") status() end)
  button(x, y, setupPage.sure and "Really forget?" or "Forget the queen", function()
    if not setupPage.sure then setupPage.sure = true return end
    setupPage.sure = nil
    ask("forget")
    status()
  end)
  line(y + 1, "    Forget: only when the robot waits for a queen although the apiary is empty", GRAY)
  local names = {}
  for _, n in ipairs(S.places) do names[#names + 1] = n end
  table.sort(names)
  line(y + 2, " The robot touches: " .. (names[1] and table.concat(names, ", ") or "nothing yet"), GREEN)
  line(y + 3, (" Battery %d %%   robot program version %d"):format(S.energy, S.version), GRAY)
  clear(y + 4, h)
end

local PARTS = { "chest", "imprinter", "apiary", "trash can", "acclimatiser" }
function robotPage.wheel(by) robotPage.back = robotPage.back + by end
function robotPage.draw()
  title("What the robot sees and does")
  local x = button(2, 2, "Back", function() open(mainPage) end)
  if S and S.version >= NEED then
    x = button(x, 2, "Look around", function() ask("look") status() loadDebug() end)
    x = button(x, 2, S.cfg.paused and "Start" or "Pause", function() set("paused", not S.cfg.paused) end)
    if S.cfg.paused then x = button(x, 2, "One step", function() ask("step") status() loadDebug() end) end
    if S.version < newest and (not up or up.over) then x = button(x, 2, "Update robot", updateRobot) end
  end
  put(x, 2, "", nil, nil, w - x + 1)
  line(3, up and " " .. up.text or "", up and (up.failed and T.err or up.over and GREEN) or T.warn)
  if not S then line(4, " No robot yet", T.warn) clear(5, h) return end
  if S.version < NEED then
    line(4, " The robot runs an old program. Type this on the robot, then restart it:", T.warn)
    line(5, "")
    for i = 0, 2 do line(6 + i, " " .. unicode.sub(UPDATE, i * (w - 2) + 1, (i + 1) * (w - 2))) end
    line(9, "")
    line(10, " Later updates come from here: press Update robot.", GRAY)
    clear(11, h)
    return
  end
  if not D then line(4, robotPage.bad and " " .. robotPage.bad or " reading...", GRAY) clear(5, h) return end
  local silent = computer.uptime() - (heard or 0)
  line(4, silent > 45 and " No answer from the robot for " .. math.floor(silent) .. " s" or " Robot: " .. S.status, (silent > 45 or S.problem) and T.warn or GREEN)
  line(5, S.problem and "  ! " .. S.problem or "", T.err)
  line(6, (" %s %s %s"):format(cut("SIDE", 6), cut("USED AS", 22), "BLOCK"), T.headerText, T.header)
  local y, have = 7, {}
  for _, s in ipairs(D.sides) do
    if s.what then have[s.what] = true end
    line(y, (" %s %s %s"):format(cut(s.where, 6), cut(s.what and (s.extra and "second " .. s.what .. ", unused" or s.what) or s.name and "not used" or "-", 22),
      s.name and s.name .. ", " .. math.floor(s.size) .. " slots" or "nothing with slots"), s.what and not s.extra and GREEN or s.name and T.warn or GRAY)
    y = y + 1
  end
  local missing = {}
  for _, p in ipairs(PARTS) do if not have[p] then missing[#missing + 1] = p end end
  local function row(text, color) line(y, " " .. text, color) y = y + 1 end
  row(missing[1] and "Not found: " .. table.concat(missing, ", ") .. "   Bee houses: " .. D.houses or "All machines found.   Bee houses: " .. D.houses,
    (missing[1] or D.houses ~= 1) and T.warn or GREEN)
  local b = D.bees
  row(("Chest: %d of %d slots free. Bees: %d princess, %d drones"):format(D.free, D.size, b.princess, b.drone)
    .. (b.hybrid > 0 and ", " .. b.hybrid .. " of them hybrids" or "") .. (b.bad > 0 and ", " .. b.bad .. " unreadable" or ""), (b.princess + b.drone == 0 or b.bad > 0) and T.warn or nil)
  row(("Labware %d, Blaze Rods %d, Ice or Snow %d, Water %d, Sand %d"):format(D.labware, D.hot, D.cold, D.wet, D.dry), D.labware == 0 and T.warn or nil)
  row(("Hands: %d of %d slots. Battery %d %%. Memory: %d of %d KB free. On: %d min"):format(D.hands, D.slots, S.energy, D.memory, D.total, D.up),
    (S.energy < 20 or D.memory < 60) and T.warn or GRAY)
  if D.error then
    local text = "Last error " .. D.error.time .. ": " .. D.error.text:gsub("[\r\n\t]+", " ")
    for i = 0, h > 30 and 4 or 1 do
      local part = unicode.sub(text, i * (w - 2) + 1, (i + 1) * (w - 2))
      if part ~= "" then row(part, T.err) end
    end
  end
  line(y, " LAST STEPS", T.headerText, T.header)
  local n = h - y
  robotPage.back = math.max(0, math.min(robotPage.back, #D.steps - n))
  for i = 1, n do
    local s = D.steps[#D.steps - n + i - robotPage.back]
    if #D.steps < n then s = D.steps[i] end
    line(y + i, s and (" %s  %s%s"):format(s[1], s[2], s[3] > 1 and ("  (%d times)"):format(s[3]) or "") or "",
      s and (s[2]:find("NOT") or s[2]:find("ERROR")) and T.warn or nil)
  end
end

---------------------------------------------------------------- main loop
-- computer.freeMemory counts garbage as used, and NgOS closes an app when it falls below 16 KB. Asking for
-- more memory than there is makes Lua clean up completely.
local tidyAt = 0
local function tidy()
  if computer.uptime() < tidyAt or computer.freeMemory() > 48 * 1024 then return end
  tidyAt = computer.uptime() + 0.5
  pcall(table.unpack, {}, 1, 900000)             -- 14 MB; string.rep would not do, Lua 5.3 fails there without cleaning
end
page = mainPage
status()
local nextDraw, nextStatus = 0, computer.uptime() + 2
gpu.setBackground(T.bg)
gpu.fill(1, 1, w, h, " ")
while true do
  local now = computer.uptime()
  if now >= nextStatus then
    nextStatus = now + 2
    checkUpdate()
    if #jobs == 0 then
      status()
      if page == robotPage then loadDebug() end
      if page == genesPage and now - (stacksAt or 0) > 20 then loadStacks() end
      if page == beePage and now - (beesAt or 0) > 20 then loadBees() end
    end
  end
  send()
  tidy()
  if now >= nextDraw then
    nextDraw = now + 1
    buttons, bgNow, fgNow = {}, nil, nil
    if fresh then clear(2, h) fresh = false end
    page.draw()
  end
  local ev
  if ngos then ev = { coroutine.yield() } else ev = { event.pull(0.5) } end
  if ev[1] == "touch" then
    local sure = setupPage.sure
    for _, b in ipairs(buttons) do
      if ev[4] == b.y and ev[3] >= b.x1 and ev[3] <= b.x2 then b.action() break end
    end
    if sure then setupPage.sure = nil end
    nextDraw = 0
  elseif ev[1] == "key_down" and page.key then
    page.key(ev[3] or 0, ev[4] or 0)
    nextDraw = 0
  elseif ev[1] == "scroll" and page.wheel then
    page.wheel(ev[5] or 0)
    nextDraw = 0
  elseif ev[1] == "refresh" or ev[1] == "screen_resized" then
    w, h = gpu.getResolution()
    T = ngos and ngos.theme or T
    fresh, nextDraw = true, 0
  elseif ev[1] == "modem_message" then
    nextDraw = math.min(nextDraw, now + 0.3)
  elseif ev[1] == "interrupted" and not ngos then
    event.ignore("modem_message", onRadio)
    _G.genelabApp = nil
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    require("term").clear()
    print("GeneLab closed. The robot goes on working.")
    return
  end
end

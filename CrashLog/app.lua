-- CrashLog: NgOS Crash Log Viewer
-- Reads /var/log/ngos_crashes.tbl (newest first, capped at 20 entries with dedup counts).
local component = require("component")
local fs = require("filesystem")

local gpu = component.gpu
local w, h = gpu.getResolution()
local T = _G.ngos.theme

local LOG_PATH = (_G.ngos and _G.ngos.crashLogPath) or "/var/log/ngos_crashes.tbl"

local function loadCodec()
    local ok, mod = pcall(require, "cfg")
    if ok and mod and mod.decode then return mod.decode end
    if fs.exists("/ngos/lib/cfg.lua") then
        local ok2, mod2 = pcall(dofile, "/ngos/lib/cfg.lua")
        if ok2 and mod2 and mod2.decode then return mod2.decode end
    end
    local ok3, ser = pcall(require, "serialization")
    if ok3 and ser and ser.unserialize then return ser.unserialize end
    return nil
end

local decode = loadCodec()

local KIND_LABELS = {
    crash = "App Crash",
    bg_crash = "BG Crash",
    sys_bg = "Sys BG Err",
    launch = "Launch Err",
    load = "Load Err",
    low_mem = "Low Memory",
    desktop = "Desktop Err",
    kernel = "Kernel Err"
}

local entries = {}
local selectedIndex = 1
local scrollOffset = 0
local mobileDetail = false
local confirmClear = false
local statusMsg = ""
local hitboxes = {}

local function clip(str, maxLen)
    str = tostring(str or "")
    if maxLen <= 0 then return "" end
    if #str <= maxLen then return str end
    if maxLen <= 2 then return str:sub(1, maxLen) end
    return str:sub(1, maxLen - 2) .. ".."
end

local function formatUptime(sec)
    sec = tonumber(sec)
    if not sec or sec < 0 then return "?" end
    sec = math.floor(sec)
    local hrs = math.floor(sec / 3600)
    local mins = math.floor((sec % 3600) / 60)
    local rem = sec % 60
    if hrs > 0 then
        return string.format("%dh %dm %ds", hrs, mins, rem)
    elseif mins > 0 then
        return string.format("%dm %ds", mins, rem)
    end
    return string.format("%ds", rem)
end

local function wrapText(text, maxW)
    local lines = {}
    if maxW < 4 then maxW = 4 end
    text = tostring(text or ""):gsub("\r", "")
    for para in (text .. "\n"):gmatch("([^\n]*)\n") do
        if para == "" then
            table.insert(lines, "")
        else
            local pos = 1
            while pos <= #para do
                local chunk = para:sub(pos, pos + maxW - 1)
                if pos + maxW - 1 < #para then
                    local sp = chunk:match(".*()%s+")
                    if sp and sp > 1 then
                        chunk = para:sub(pos, pos + sp - 2)
                        pos = pos + sp
                    else
                        pos = pos + maxW
                    end
                else
                    pos = #para + 1
                end
                table.insert(lines, chunk)
            end
        end
    end
    return lines
end

local function loadLogs()
    entries = {}
    confirmClear = false
    if not fs.exists(LOG_PATH) then
        statusMsg = "No crash log file yet"
        selectedIndex = 1
        scrollOffset = 0
        mobileDetail = false
        return
    end
    local f = io.open(LOG_PATH, "r")
    if not f then
        statusMsg = "Could not open crash log"
        return
    end
    local raw = f:read("*a")
    f:close()
    if not decode then
        statusMsg = "No config decoder available"
        return
    end
    local ok, data = pcall(decode, raw)
    if not ok or type(data) ~= "table" then
        statusMsg = "Crash log could not be parsed"
        return
    end
    for i = 1, #data do
        if type(data[i]) == "table" then
            table.insert(entries, data[i])
        end
    end
    if #entries == 0 then
        selectedIndex = 1
        scrollOffset = 0
        mobileDetail = false
        statusMsg = "No crashes recorded"
    else
        if selectedIndex > #entries then selectedIndex = #entries end
        if selectedIndex < 1 then selectedIndex = 1 end
        statusMsg = #entries .. " crash" .. (#entries == 1 and "" or "es") .. " logged"
    end
end

local function clearLogs()
    confirmClear = false
    if fs.exists(LOG_PATH) then
        local ok, err = fs.remove(LOG_PATH)
        if not ok then
            statusMsg = "Clear failed: " .. tostring(err or "io")
            return
        end
    end
    entries = {}
    selectedIndex = 1
    scrollOffset = 0
    mobileDetail = false
    statusMsg = "Crash logs cleared"
end

local function addHitbox(x, y, bw, bh, action)
    table.insert(hitboxes, { x1 = x, y1 = y, x2 = x + bw - 1, y2 = y + bh - 1, action = action })
end

local function drawBtn(x, y, label, bg, fg, action)
    local text = " " .. label .. " "
    gpu.setBackground(bg)
    gpu.setForeground(fg)
    gpu.set(x, y, text)
    addHitbox(x, y, #text, 1, action)
    return x + #text + 1
end

local function drawDetail(x, y, dw, dh, entry)
    if not entry then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        gpu.set(x, y + 1, clip("Select a crash to inspect.", dw))
        return
    end

    local row = y
    local maxY = y + dh - 1
    local kindLabel = KIND_LABELS[entry.kind] or tostring(entry.kind or "Crash")
    local count = tonumber(entry.count) or 1

    gpu.setBackground(T.bg)
    gpu.setForeground(T.accent)
    local header = tostring(entry.app or "System")
    if count > 1 then header = header .. " (x" .. count .. ")" end
    gpu.set(x, row, clip(header, dw))
    row = row + 1
    if row > maxY then return end

    gpu.setForeground(T.gray)
    gpu.set(x, row, clip("Type: " .. kindLabel .. "   OS: v" .. tostring(entry.osVer or "?"), dw))
    row = row + 1
    if row > maxY then return end

    local whenStr = tostring(entry.time or "??:??:??")
    if entry.day and entry.day ~= "" then
        whenStr = tostring(entry.day) .. " " .. whenStr
    end
    whenStr = whenStr .. "  (up " .. formatUptime(entry.uptime) .. ")"
    gpu.setForeground(T.text)
    gpu.set(x, row, clip("When: " .. whenStr, dw))
    row = row + 1
    if row > maxY then return end

    local freeKB = tonumber(entry.ramFreeKB)
    local totalKB = tonumber(entry.ramTotalKB)
    local ramStr = (freeKB and totalKB and totalKB > 0)
        and (freeKB .. "K free / " .. totalKB .. "K")
        or (freeKB and (freeKB .. "K free") or "?")
    gpu.setForeground(T.text)
    gpu.set(x, row, clip("RAM:  " .. ramStr, dw))
    row = row + 1
    if row > maxY then return end

    if entry.path and entry.path ~= "" then
        gpu.setForeground(T.gray)
        gpu.set(x, row, clip("Path: " .. tostring(entry.path), dw))
        row = row + 1
        if row > maxY then return end
    end

    gpu.setForeground(T.gray)
    gpu.set(x, row, string.rep("-", math.max(1, dw)))
    row = row + 1
    if row > maxY then return end

    gpu.setForeground(T.err)
    local errLines = wrapText(entry.error or "No error message recorded.", dw)
    for _, line in ipairs(errLines) do
        if row > maxY then break end
        gpu.set(x, row, line)
        row = row + 1
    end
end

local function draw()
    w, h = gpu.getResolution()
    hitboxes = {}
    local split = (w >= 65)

    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    -- Top bar (leaves top-right _ and X for NgOS kernel)
    gpu.setBackground(T.header)
    gpu.fill(1, 1, w, 1, " ")
    gpu.setForeground(T.accent)
    gpu.set(2, 1, "Crash Logs")
    gpu.setForeground(T.gray)
    local countTag = "(" .. #entries .. "/20)"
    if w >= 30 then
        gpu.set(13, 1, countTag)
    end

    local bodyTop = 2
    local bodyH = math.max(1, h - 2)
    local footerY = h

    if #entries == 0 then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        gpu.set(3, bodyTop + 2, "No crashes recorded.")
        gpu.set(3, bodyTop + 4, clip("Logs save to: " .. LOG_PATH, w - 4))
    elseif split then
        local listW = math.min(28, math.max(20, math.floor(w * 0.36)))
        -- Vertical separator
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        for ry = bodyTop, bodyTop + bodyH - 1 do
            gpu.set(listW + 1, ry, "|")
        end

        -- Clamp scroll offset so selection stays visible
        local visibleRows = math.max(1, math.floor(bodyH / 2))
        if selectedIndex < scrollOffset + 1 then
            scrollOffset = selectedIndex - 1
        elseif selectedIndex > scrollOffset + visibleRows then
            scrollOffset = selectedIndex - visibleRows
        end
        if scrollOffset < 0 then scrollOffset = 0 end

        for i = 1, visibleRows do
            local idx = scrollOffset + i
            local entry = entries[idx]
            if not entry then break end
            local ry = bodyTop + (i - 1) * 2
            local isSel = (idx == selectedIndex)
            gpu.setBackground(isSel and T.accent or T.bg)
            gpu.setForeground(isSel and T.bg or T.text)
            gpu.fill(1, ry, listW, 2, " ")

            local count = tonumber(entry.count) or 1
            local badge = (count > 1) and (" x" .. count) or ""
            local nameMax = math.max(4, listW - 2 - #badge)
            gpu.set(2, ry, clip(entry.app or "System", nameMax) .. badge)

            gpu.setForeground(isSel and T.bg or T.gray)
            local sub = (KIND_LABELS[entry.kind] or "Crash") .. "  " .. tostring(entry.time or "")
            gpu.set(2, ry + 1, clip(sub, listW - 2))

            addHitbox(1, ry, listW, 2, function()
                selectedIndex = idx
                confirmClear = false
                draw()
            end)
        end

        local detailX = listW + 3
        local detailW = math.max(10, w - detailX)
        drawDetail(detailX, bodyTop + 1, detailW, math.max(1, bodyH - 1), entries[selectedIndex])
    else
        -- Compact Tier 1 layout: list OR detail
        if mobileDetail and entries[selectedIndex] then
            drawDetail(2, bodyTop + 1, math.max(10, w - 2), math.max(1, bodyH - 1), entries[selectedIndex])
        else
            local visibleRows = math.max(1, math.floor(bodyH / 2))
            if selectedIndex < scrollOffset + 1 then
                scrollOffset = selectedIndex - 1
            elseif selectedIndex > scrollOffset + visibleRows then
                scrollOffset = selectedIndex - visibleRows
            end
            if scrollOffset < 0 then scrollOffset = 0 end

            for i = 1, visibleRows do
                local idx = scrollOffset + i
                local entry = entries[idx]
                if not entry then break end
                local ry = bodyTop + (i - 1) * 2
                local isSel = (idx == selectedIndex)
                gpu.setBackground(isSel and T.accent or T.bg)
                gpu.setForeground(isSel and T.bg or T.text)
                gpu.fill(1, ry, w, 2, " ")

                local count = tonumber(entry.count) or 1
                local badge = (count > 1) and (" x" .. count) or ""
                local nameMax = math.max(4, w - 3 - #badge)
                gpu.set(2, ry, clip(entry.app or "System", nameMax) .. badge)

                gpu.setForeground(isSel and T.bg or T.gray)
                local sub = (KIND_LABELS[entry.kind] or "Crash") .. "  " .. tostring(entry.time or "")
                gpu.set(2, ry + 1, clip(sub, w - 3))

                addHitbox(1, ry, w, 2, function()
                    selectedIndex = idx
                    mobileDetail = true
                    confirmClear = false
                    draw()
                end)
            end
        end
    end

    -- Footer bar
    gpu.setBackground(T.header)
    gpu.fill(1, footerY, w, 1, " ")
    local bx = 2
    if not split and mobileDetail and #entries > 0 then
        bx = drawBtn(bx, footerY, "Back", T.accent, T.bg, function()
            mobileDetail = false
            draw()
        end)
    end
    bx = drawBtn(bx, footerY, "Refresh", T.bg, T.text, function()
        loadLogs()
        draw()
    end)
    if #entries > 0 then
        local clrLabel = confirmClear and "Confirm?" or "Clear"
        local clrBg = confirmClear and T.err or T.bg
        local clrFg = confirmClear and T.white or T.err
        bx = drawBtn(bx, footerY, clrLabel, clrBg, clrFg, function()
            if confirmClear then
                clearLogs()
            else
                confirmClear = true
                statusMsg = "Tap Confirm? to wipe logs"
            end
            draw()
        end)
    end

    if #entries > 0 and (split or not mobileDetail) then
        bx = drawBtn(bx, footerY, "^", T.bg, T.text, function()
            if selectedIndex > 1 then
                selectedIndex = selectedIndex - 1
                confirmClear = false
                draw()
            end
        end)
        bx = drawBtn(bx, footerY, "v", T.bg, T.text, function()
            if selectedIndex < #entries then
                selectedIndex = selectedIndex + 1
                confirmClear = false
                draw()
            end
        end)
    end

    if bx < w - 2 and statusMsg ~= "" then
        gpu.setBackground(T.header)
        gpu.setForeground(T.gray)
        gpu.set(bx, footerY, clip(statusMsg, w - bx))
    end
end

loadLogs()
draw()

while true do
    local eventData = { coroutine.yield() }
    local ev = eventData[1]

    if ev == "touch" then
        local x, y = eventData[3], eventData[4]
        local hit = false
        for _, box in ipairs(hitboxes) do
            if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then
                hit = true
                box.action()
                break
            end
        end
        if not hit and confirmClear then
            confirmClear = false
            statusMsg = #entries .. " crash" .. (#entries == 1 and "" or "es") .. " logged"
            draw()
        end
    elseif ev == "key_down" then
        local ch, code = eventData[3], eventData[4]
        if code == 200 and selectedIndex > 1 then -- Up
            selectedIndex = selectedIndex - 1
            confirmClear = false
            draw()
        elseif code == 208 and selectedIndex < #entries then -- Down
            selectedIndex = selectedIndex + 1
            confirmClear = false
            draw()
        elseif (code == 28 or ch == 13) and w < 65 and #entries > 0 then -- Enter
            mobileDetail = true
            draw()
        elseif (code == 14 or code == 1) and mobileDetail then -- Backspace / Esc
            mobileDetail = false
            draw()
        elseif ch == 114 or ch == 82 then -- r / R
            loadLogs()
            draw()
        end
    elseif ev == "refresh" or ev == "screen_resized" then
        draw()
    end
end

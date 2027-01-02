-- Todo: Jira-lite Task Board for NgOS
-- Features: add/edit/delete tasks with assignee & priority, clickable status cycling,
-- persistent /etc/ngos_todo.tbl storage, and a fullscreen 3-column Wallboard mode.
local component = require("component")
local fs = require("filesystem")

local gpu = component.gpu
local w, h = gpu.getResolution()
local T = _G.ngos.theme

local DATA_PATH = "/etc/ngos_todo.tbl"
local MAX_TITLE = 48
local MAX_WHO = 18

local function loadCodec()
    local ok, mod = pcall(require, "cfg")
    if ok and mod and mod.encode and mod.decode then return mod.encode, mod.decode end
    if fs.exists("/ngos/lib/cfg.lua") then
        local ok2, mod2 = pcall(dofile, "/ngos/lib/cfg.lua")
        if ok2 and mod2 and mod2.encode and mod2.decode then return mod2.encode, mod2.decode end
    end
    local ok3, ser = pcall(require, "serialization")
    if ok3 and ser and ser.serialize and ser.unserialize then return ser.serialize, ser.unserialize end
    return nil, nil
end

local encode, decode = loadCodec()

local PRIO_RANK = { high = 1, med = 2, low = 3 }
local PRIO_TAG = { high = "HIGH", med = "MED", low = "LOW" }
local PRIO_ICON = { high = "!", med = "-", low = "." }
local STATUS_ORDER = { todo = "doing", doing = "done", done = "todo" }
local STATUS_LABEL = { todo = "TODO", doing = "DOING", done = "DONE" }
local FILTER_ORDER = { all = "open", open = "done", done = "all" }
local FILTER_LABEL = { all = "All", open = "Open", done = "Done" }

local state = {
    nextId = 1,
    tasks = {}
}

local view = "list"       -- "list" | "wall" | "form"
local prevView = "list"
local filterMode = "all"  -- "all" | "open" | "done"
local scrollOffset = 0
local wallScroll = 0
local selectedId = nil
local lastAssignee = ""
local confirmClearDone = false
local confirmDelete = false
local statusMsg = ""
local hitboxes = {}

-- Form state
local form = {
    editingId = nil,
    title = "",
    assignee = "",
    priority = "med",
    status = "todo",
    focus = "title" -- "title" | "assignee"
}

local function clip(str, maxLen)
    str = tostring(str or "")
    if maxLen <= 0 then return "" end
    if #str <= maxLen then return str end
    if maxLen <= 2 then return str:sub(1, maxLen) end
    return str:sub(1, maxLen - 2) .. ".."
end

local function trim(str)
    return (tostring(str or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function wrapText(text, maxW)
    local lines = {}
    if maxW < 4 then maxW = 4 end
    text = tostring(text or ""):gsub("\r", "")
    local pos = 1
    while pos <= #text do
        local chunk = text:sub(pos, pos + maxW - 1)
        if pos + maxW - 1 < #text then
            local sp = chunk:match(".*()%s+")
            if sp and sp > 1 then
                chunk = text:sub(pos, pos + sp - 2)
                pos = pos + sp
            else
                pos = pos + maxW
            end
        else
            pos = #text + 1
        end
        table.insert(lines, chunk)
    end
    if #lines == 0 then lines[1] = "" end
    return lines
end

local function prioColor(prio)
    if prio == "high" then return T.err end
    if prio == "med" then return T.warn end
    return T.gray
end

local function statusColors(status)
    if status == "done" then return T.gray, T.bg end
    if status == "doing" then return T.accent, T.bg end
    return T.header, T.text
end

local function loadData()
    state = { nextId = 1, tasks = {} }
    if not fs.exists(DATA_PATH) or not decode then
        return
    end
    local f = io.open(DATA_PATH, "r")
    if not f then
        statusMsg = "Could not read task file"
        return
    end
    local raw = f:read("*a")
    f:close()
    local ok, data = pcall(decode, raw)
    if not ok or type(data) ~= "table" then
        statusMsg = "Task file invalid; starting fresh"
        return
    end
    local maxId = 0
    if type(data.tasks) == "table" then
        for _, item in ipairs(data.tasks) do
            if type(item) == "table" and item.title then
                local id = tonumber(item.id) or (maxId + 1)
                if id > maxId then maxId = id end
                local pr = PRIO_RANK[item.priority] and item.priority or "med"
                local st = STATUS_LABEL[item.status] and item.status or "todo"
                table.insert(state.tasks, {
                    id = id,
                    title = tostring(item.title),
                    assignee = tostring(item.assignee or ""),
                    priority = pr,
                    status = st,
                    created = tostring(item.created or "")
                })
            end
        end
    end
    state.nextId = math.max(tonumber(data.nextId) or 1, maxId + 1)
end

local function saveData()
    if not encode then
        statusMsg = "No encoder available"
        return false
    end
    local tmpPath = DATA_PATH .. ".tmp"
    local f = io.open(tmpPath, "w")
    if not f then
        statusMsg = "Failed to save tasks"
        return false
    end
    local okWrite = pcall(function()
        f:write(encode(state))
        f:close()
    end)
    if not okWrite then
        fs.remove(tmpPath)
        statusMsg = "Failed to write tasks"
        return false
    end
    if fs.exists(DATA_PATH) then
        fs.remove(DATA_PATH)
    end
    if not fs.rename(tmpPath, DATA_PATH) then
        fs.remove(tmpPath)
        statusMsg = "Failed to commit save"
        return false
    end
    return true
end

local function sortTasks(list, groupByStatus)
    table.sort(list, function(a, b)
        if groupByStatus then
            local sa = (a.status == "done") and 2 or 1
            local sb = (b.status == "done") and 2 or 1
            if sa ~= sb then return sa < sb end
        end
        local pa = PRIO_RANK[a.priority] or 2
        local pb = PRIO_RANK[b.priority] or 2
        if pa ~= pb then return pa < pb end
        return (a.id or 0) < (b.id or 0)
    end)
    return list
end

local function getCounts()
    local cTodo, cDoing, cDone = 0, 0, 0
    for _, t in ipairs(state.tasks) do
        if t.status == "done" then cDone = cDone + 1
        elseif t.status == "doing" then cDoing = cDoing + 1
        else cTodo = cTodo + 1 end
    end
    return cTodo, cDoing, cDone
end

local function getFilteredTasks()
    local out = {}
    for _, t in ipairs(state.tasks) do
        if filterMode == "all" then
            table.insert(out, t)
        elseif filterMode == "open" and t.status ~= "done" then
            table.insert(out, t)
        elseif filterMode == "done" and t.status == "done" then
            table.insert(out, t)
        end
    end
    return sortTasks(out, true)
end

local function getTasksByStatus(status)
    local out = {}
    for _, t in ipairs(state.tasks) do
        if t.status == status then
            table.insert(out, t)
        end
    end
    return sortTasks(out, false)
end

local function findTask(id)
    for i, t in ipairs(state.tasks) do
        if t.id == id then return t, i end
    end
    return nil, nil
end

local function cycleTaskStatus(task)
    task.status = STATUS_ORDER[task.status] or "todo"
    saveData()
    statusMsg = clip(task.title, 20) .. " -> " .. STATUS_LABEL[task.status]
end

local function openAddForm()
    prevView = view
    confirmClearDone = false
    confirmDelete = false
    form = {
        editingId = nil,
        title = "",
        assignee = lastAssignee,
        priority = "med",
        status = "todo",
        focus = "title"
    }
    view = "form"
end

local function openEditForm(task)
    prevView = view
    confirmClearDone = false
    confirmDelete = false
    form = {
        editingId = task.id,
        title = task.title,
        assignee = task.assignee,
        priority = task.priority,
        status = task.status,
        focus = "title"
    }
    view = "form"
end

local function submitForm()
    local title = trim(form.title)
    if title == "" then
        statusMsg = "Enter a task name first"
        form.focus = "title"
        return false
    end
    local who = trim(form.assignee)
    if who ~= "" then
        lastAssignee = who
    end
    if form.editingId then
        local task = findTask(form.editingId)
        if task then
            task.title = title
            task.assignee = who
            task.priority = form.priority
            task.status = form.status
            statusMsg = "Task updated"
        end
    else
        local okDate, timeStr = pcall(os.date, "%H:%M")
        table.insert(state.tasks, {
            id = state.nextId,
            title = title,
            assignee = who,
            priority = form.priority,
            status = "todo",
            created = (okDate and type(timeStr) == "string") and timeStr or ""
        })
        state.nextId = state.nextId + 1
        statusMsg = "Task added"
    end
    saveData()
    view = prevView
    return true
end

local function deleteEditingTask()
    if not form.editingId then return end
    local _, idx = findTask(form.editingId)
    if idx then
        table.remove(state.tasks, idx)
        saveData()
        statusMsg = "Task deleted"
    end
    confirmDelete = false
    view = prevView
end

local function clearDoneTasks()
    local kept = {}
    local removed = 0
    for _, t in ipairs(state.tasks) do
        if t.status == "done" then
            removed = removed + 1
        else
            table.insert(kept, t)
        end
    end
    state.tasks = kept
    saveData()
    confirmClearDone = false
    statusMsg = "Cleared " .. removed .. " done task" .. (removed == 1 and "" or "s")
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

local draw

local function drawListView()
    local cTodo, cDoing, cDone = getCounts()
    local filtered = getFilteredTasks()

    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    -- Header bar (keep w-1, w clear for NgOS _ and X buttons)
    gpu.setBackground(T.header)
    gpu.fill(1, 1, w, 1, " ")
    local bx = 2
    gpu.setForeground(T.accent)
    gpu.set(bx, 1, "Todo")
    bx = bx + 5

    if w >= 60 then
        gpu.setForeground(T.gray)
        local stats = string.format("%d/%d/%d", cTodo, cDoing, cDone)
        gpu.set(bx, 1, stats)
        bx = bx + #stats + 2
    end

    bx = drawBtn(bx, 1, "+ Add", T.accent, T.bg, function()
        openAddForm()
        draw()
    end)
    bx = drawBtn(bx, 1, "Wall", T.bg, T.text, function()
        confirmClearDone = false
        wallScroll = 0
        view = "wall"
        draw()
    end)
    bx = drawBtn(bx, 1, FILTER_LABEL[filterMode], T.bg, T.text, function()
        filterMode = FILTER_ORDER[filterMode]
        scrollOffset = 0
        confirmClearDone = false
        draw()
    end)

    local listTop = 2
    local listH = math.max(1, h - 2)
    local footerY = h

    -- Column labels on wider screens
    if h >= 18 then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        local statusW = 9
        local whoW = (w >= 65) and 16 or 12
        local titleX = 5
        local whoX = w - statusW - whoW - 1
        local statusX = w - statusW + 1
        gpu.set(2, listTop, "P")
        gpu.set(titleX, listTop, "TASK")
        if whoX > titleX + 8 then
            gpu.set(whoX, listTop, "WHO")
        end
        gpu.set(statusX, listTop, "STATUS")
        listTop = listTop + 1
        listH = math.max(1, listH - 1)
    end

    if #filtered == 0 then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.gray)
        local msg = (#state.tasks == 0)
            and "No tasks yet. Tap + Add to create one."
            or ("No " .. FILTER_LABEL[filterMode]:lower() .. " tasks.")
        gpu.set(3, listTop + 1, clip(msg, w - 4))
    else
        if scrollOffset > math.max(0, #filtered - listH) then
            scrollOffset = math.max(0, #filtered - listH)
        end
        if scrollOffset < 0 then scrollOffset = 0 end

        local statusW = 9
        local whoW = (w >= 65) and 16 or 11
        local statusX = w - statusW + 1
        local whoX = statusX - whoW - 1
        local titleX = 5
        local titleMax = math.max(8, whoX - titleX - 1)

        for i = 1, listH do
            local idx = scrollOffset + i
            local task = filtered[idx]
            if not task then break end
            local ry = listTop + i - 1
            local isSel = (task.id == selectedId)

            gpu.setBackground(isSel and T.header or T.bg)
            gpu.fill(1, ry, w, 1, " ")

            -- Priority badge
            gpu.setForeground(task.status == "done" and T.gray or prioColor(task.priority))
            gpu.set(2, ry, "[" .. PRIO_ICON[task.priority] .. "]")

            -- Title
            gpu.setForeground(task.status == "done" and T.gray or T.text)
            gpu.set(titleX, ry, clip(task.title, titleMax))

            -- Assignee
            if whoX > titleX + 6 then
                gpu.setForeground(task.status == "done" and T.gray or T.accent)
                local whoText = (task.assignee ~= "") and ("@" .. task.assignee) or "-"
                gpu.set(whoX, ry, clip(whoText, whoW))
            end

            -- Clickable status chip
            local sBg, sFg = statusColors(task.status)
            gpu.setBackground(sBg)
            gpu.setForeground(sFg)
            local sText = " " .. STATUS_LABEL[task.status] .. " "
            local pad = math.max(0, 7 - #sText)
            local badge = sText .. string.rep(" ", pad)
            gpu.set(statusX, ry, badge)

            -- Hitbox: status chip cycles status immediately
            addHitbox(statusX, ry, #badge, 1, function()
                selectedId = task.id
                confirmClearDone = false
                cycleTaskStatus(task)
                draw()
            end)

            -- Hitbox: rest of row opens Edit form
            addHitbox(1, ry, math.max(1, statusX - 1), 1, function()
                selectedId = task.id
                openEditForm(task)
                draw()
            end)
        end
    end

    -- Footer bar
    gpu.setBackground(T.header)
    gpu.fill(1, footerY, w, 1, " ")
    local fx = 2
    if #filtered > listH then
        fx = drawBtn(fx, footerY, "^", T.bg, T.text, function()
            if scrollOffset > 0 then scrollOffset = scrollOffset - 1 end
            draw()
        end)
        fx = drawBtn(fx, footerY, "v", T.bg, T.text, function()
            if scrollOffset < #filtered - listH then scrollOffset = scrollOffset + 1 end
            draw()
        end)
    end
    if cDone > 0 then
        local lbl = confirmClearDone and "Confirm?" or "Clear Done"
        local cbg = confirmClearDone and T.err or T.bg
        local cfg = confirmClearDone and T.white or T.err
        fx = drawBtn(fx, footerY, lbl, cbg, cfg, function()
            if confirmClearDone then
                clearDoneTasks()
            else
                confirmClearDone = true
                statusMsg = "Tap Confirm? to remove done tasks"
            end
            draw()
        end)
    end

    if fx < w - 1 then
        gpu.setBackground(T.header)
        gpu.setForeground(T.gray)
        local msg = (statusMsg ~= "") and statusMsg or "Tap status to cycle | Tap task to edit"
        gpu.set(fx, footerY, clip(msg, w - fx))
    end
end

local function drawWallCard(x, y, cw, maxY, task)
    if y > maxY then return y end
    local cardBg = (task.status == "done") and T.bg or T.header
    local titleLines = wrapText(task.title, math.max(6, cw - 2))
    local maxTitleLines = (cw >= 32 and h >= 24) and 2 or 1
    local showLines = math.min(#titleLines, maxTitleLines)
    local cardH = 1 + showLines + ((h >= 24) and 1 or 0)
    if cardH < 2 then cardH = 2 end
    if y + cardH - 1 > maxY then return maxY + 1 end

    gpu.setBackground(cardBg)
    gpu.fill(x, y, cw, cardH, " ")

    -- Left priority stripe
    local pCol = (task.status == "done") and T.gray or prioColor(task.priority)
    gpu.setBackground(pCol)
    gpu.fill(x, y, 1, cardH, " ")

    -- Row 1: Priority tag + Assignee
    gpu.setBackground(cardBg)
    gpu.setForeground(pCol)
    local pLabel = PRIO_TAG[task.priority] or "MED"
    gpu.set(x + 2, y, pLabel)
    local whoText = (task.assignee ~= "") and ("@" .. task.assignee) or ""
    if whoText ~= "" then
        local maxWho = math.max(3, cw - 3 - #pLabel)
        local clippedWho = clip(whoText, maxWho)
        gpu.setForeground(task.status == "done" and T.gray or T.accent)
        gpu.set(x + cw - #clippedWho, y, clippedWho)
    end

    -- Title lines
    gpu.setForeground(task.status == "done" and T.gray or T.text)
    for i = 1, showLines do
        local txt = titleLines[i]
        if i == showLines and #titleLines > showLines then
            txt = clip(txt .. "..", cw - 2)
        else
            txt = clip(txt, cw - 2)
        end
        gpu.set(x + 2, y + i, txt)
    end

    -- Clicking ANY card cycles its status directly on the wallboard!
    addHitbox(x, y, cw, cardH, function()
        cycleTaskStatus(task)
        draw()
    end)

    return y + cardH + 1
end

local function drawWallView()
    local cTodo, cDoing, cDone = getCounts()
    local cols = (w >= 65)

    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    -- Minimal fullscreen top bar (keep w-1, w clear for NgOS _ and X)
    gpu.setBackground(T.header)
    gpu.fill(1, 1, w, 1, " ")
    local bx = 2
    bx = drawBtn(bx, 1, "Menu", T.bg, T.text, function()
        view = "list"
        draw()
    end)
    bx = drawBtn(bx, 1, "+ Add", T.accent, T.bg, function()
        openAddForm()
        draw()
    end)
    gpu.setBackground(T.header)
    gpu.setForeground(T.headerText)
    if w >= 54 then
        gpu.set(bx, 1, "TASK BOARD")
    end
    local summary = string.format("TODO:%d  DOING:%d  DONE:%d", cTodo, cDoing, cDone)
    local sumX = w - #summary - 3
    if sumX > bx + 12 then
        gpu.setForeground(T.gray)
        gpu.set(sumX, 1, summary)
    end

    local bodyTop = 2
    local bodyBottom = h - 1
    local footerY = h

    if cols then
        local gap = 1
        local colW = math.floor((w - 2 - gap * 2) / 3)
        local defs = {
            { key = "todo",  label = "TO DO",       col = T.text,   tasks = getTasksByStatus("todo") },
            { key = "doing", label = "IN PROGRESS", col = T.accent, tasks = getTasksByStatus("doing") },
            { key = "done",  label = "DONE",        col = T.gray,   tasks = getTasksByStatus("done") },
        }

        local maxLen = math.max(#defs[1].tasks, #defs[2].tasks, #defs[3].tasks)
        for ci, colDef in ipairs(defs) do
            local cx = 2 + (ci - 1) * (colW + gap)
            -- Column header
            gpu.setBackground(T.bg)
            gpu.setForeground(colDef.col)
            local hdr = colDef.label .. " (" .. #colDef.tasks .. ")"
            gpu.set(cx, bodyTop, clip(hdr, colW))
            gpu.setForeground(T.gray)
            gpu.set(cx, bodyTop + 1, string.rep("-", colW))

            local cy = bodyTop + 2
            local startIdx = 1 + wallScroll
            if #colDef.tasks == 0 then
                gpu.setForeground(T.gray)
                gpu.set(cx + 1, cy, "(empty)")
            else
                for ti = startIdx, #colDef.tasks do
                    if cy > bodyBottom then break end
                    cy = drawWallCard(cx, cy, colW, bodyBottom, colDef.tasks[ti])
                end
            end

            -- Vertical divider between columns
            if ci < 3 then
                local divX = cx + colW
                gpu.setBackground(T.bg)
                gpu.setForeground(T.gray)
                for dy = bodyTop, bodyBottom do
                    gpu.set(divX, dy, "|")
                end
            end
        end

        -- Footer controls
        gpu.setBackground(T.header)
        gpu.fill(1, footerY, w, 1, " ")
        local fx = 2
        if maxLen > 1 then
            fx = drawBtn(fx, footerY, "^", T.bg, T.text, function()
                if wallScroll > 0 then wallScroll = wallScroll - 1 end
                draw()
            end)
            fx = drawBtn(fx, footerY, "v", T.bg, T.text, function()
                if wallScroll < maxLen - 1 then wallScroll = wallScroll + 1 end
                draw()
            end)
        end
        gpu.setBackground(T.header)
        gpu.setForeground(T.gray)
        local hint = (statusMsg ~= "") and statusMsg or "Click any task card to advance status"
        if fx < w - 1 then
            gpu.set(fx, footerY, clip(hint, w - fx))
        end
    else
        -- Narrow Tier 1 fullscreen priority-sorted clickable board
        local all = sortTasks({ table.unpack(state.tasks) }, true)
        local cy = bodyTop
        if #all == 0 then
            gpu.setBackground(T.bg)
            gpu.setForeground(T.gray)
            gpu.set(3, cy + 1, "No tasks yet.")
        else
            for ti = 1 + wallScroll, #all do
                if cy > bodyBottom then break end
                cy = drawWallCard(2, cy, math.max(10, w - 2), bodyBottom, all[ti])
            end
        end
        gpu.setBackground(T.header)
        gpu.fill(1, footerY, w, 1, " ")
        local fx = 2
        fx = drawBtn(fx, footerY, "^", T.bg, T.text, function()
            if wallScroll > 0 then wallScroll = wallScroll - 1 end
            draw()
        end)
        fx = drawBtn(fx, footerY, "v", T.bg, T.text, function()
            if wallScroll < math.max(0, #all - 1) then wallScroll = wallScroll + 1 end
            draw()
        end)
        gpu.setBackground(T.header)
        gpu.setForeground(T.gray)
        gpu.set(fx, footerY, clip("Tap card -> next status", w - fx))
    end
end

local function drawFormView()
    gpu.setBackground(T.bg)
    gpu.fill(1, 1, w, h, " ")

    local isEdit = (form.editingId ~= nil)
    local mw = math.min(54, math.max(36, w - 4))
    local mh = isEdit and 13 or 11
    local mx = math.max(1, math.floor((w - mw) / 2))
    local my = math.max(2, math.floor((h - mh) / 2))
    if my + mh - 1 > h then my = math.max(1, h - mh + 1) end

    -- Modal frame
    gpu.setBackground(T.header)
    gpu.fill(mx, my, mw, mh, " ")
    gpu.setBackground(T.accent)
    gpu.setForeground(T.bg)
    gpu.fill(mx, my, mw, 1, " ")
    gpu.set(mx + 2, my, isEdit and "Edit Task" or "New Task")

    local innerX = mx + 2
    local fieldW = mw - 4

    -- Task input
    gpu.setBackground(T.header)
    gpu.setForeground(form.focus == "title" and T.accent or T.gray)
    gpu.set(innerX, my + 2, "Task Name:")
    gpu.setBackground(T.bg)
    gpu.fill(innerX, my + 3, fieldW, 1, " ")
    gpu.setForeground(T.text)
    local titleDisp = form.title .. (form.focus == "title" and "_" or "")
    if #titleDisp > fieldW - 1 then titleDisp = titleDisp:sub(-(fieldW - 1)) end
    gpu.set(innerX + 1, my + 3, titleDisp)
    addHitbox(innerX, my + 3, fieldW, 1, function()
        form.focus = "title"
        draw()
    end)

    -- Assignee input
    gpu.setBackground(T.header)
    gpu.setForeground(form.focus == "assignee" and T.accent or T.gray)
    gpu.set(innerX, my + 5, "Assigned To (name):")
    gpu.setBackground(T.bg)
    gpu.fill(innerX, my + 6, fieldW, 1, " ")
    gpu.setForeground(T.text)
    local whoDisp = form.assignee .. (form.focus == "assignee" and "_" or "")
    if #whoDisp > fieldW - 1 then whoDisp = whoDisp:sub(-(fieldW - 1)) end
    gpu.set(innerX + 1, my + 6, whoDisp)
    addHitbox(innerX, my + 6, fieldW, 1, function()
        form.focus = "assignee"
        draw()
    end)

    -- Priority selector
    gpu.setBackground(T.header)
    gpu.setForeground(T.gray)
    gpu.set(innerX, my + 8, "Priority:")
    local px = innerX + 10
    for _, p in ipairs({ "high", "med", "low" }) do
        local sel = (form.priority == p)
        local bg = sel and prioColor(p) or T.bg
        local fg = sel and T.bg or T.text
        px = drawBtn(px, my + 8, PRIO_TAG[p], bg, fg, function()
            form.priority = p
            draw()
        end)
    end

    local btnY = my + 10
    if isEdit then
        gpu.setBackground(T.header)
        gpu.setForeground(T.gray)
        gpu.set(innerX, my + 10, "Status:")
        local sx = innerX + 8
        for _, s in ipairs({ "todo", "doing", "done" }) do
            local sel = (form.status == s)
            local sBg, sFg = statusColors(s)
            if not sel then sBg, sFg = T.bg, T.text end
            sx = drawBtn(sx, my + 10, STATUS_LABEL[s], sBg, sFg, function()
                form.status = s
                draw()
            end)
        end
        btnY = my + 12
    end

    -- Buttons
    local bx = innerX
    bx = drawBtn(bx, btnY, "Save", T.accent, T.bg, function()
        submitForm()
        draw()
    end)
    bx = drawBtn(bx, btnY, "Cancel", T.bg, T.text, function()
        confirmDelete = false
        view = prevView
        draw()
    end)
    if isEdit then
        local dLabel = confirmDelete and "Confirm?" or "Delete"
        local dBg = confirmDelete and T.err or T.bg
        local dFg = confirmDelete and T.white or T.err
        drawBtn(bx, btnY, dLabel, dBg, dFg, function()
            if confirmDelete then
                deleteEditingTask()
            else
                confirmDelete = true
            end
            draw()
        end)
    end

    if statusMsg ~= "" and my + mh < h then
        gpu.setBackground(T.bg)
        gpu.setForeground(T.warn)
        gpu.set(mx, my + mh, clip(statusMsg, mw))
    end
end

draw = function()
    w, h = gpu.getResolution()
    hitboxes = {}
    if view == "form" then
        drawFormView()
    elseif view == "wall" then
        drawWallView()
    else
        drawListView()
    end
end

loadData()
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
        if not hit and (confirmClearDone or confirmDelete) then
            confirmClearDone = false
            confirmDelete = false
            draw()
        end

    elseif ev == "key_down" then
        local ch, code = eventData[3], eventData[4]
        if view == "form" then
            if code == 1 then -- Esc
                confirmDelete = false
                view = prevView
                draw()
            elseif code == 15 then -- Tab
                form.focus = (form.focus == "title") and "assignee" or "title"
                draw()
            elseif code == 28 then -- Enter
                if form.focus == "title" and trim(form.title) ~= "" and not form.editingId then
                    form.focus = "assignee"
                else
                    submitForm()
                end
                draw()
            elseif code == 14 then -- Backspace
                if form.focus == "title" and #form.title > 0 then
                    form.title = form.title:sub(1, -2)
                elseif form.focus == "assignee" and #form.assignee > 0 then
                    form.assignee = form.assignee:sub(1, -2)
                end
                draw()
            elseif type(ch) == "number" and ch >= 32 and ch <= 126 then
                if form.focus == "title" and #form.title < MAX_TITLE then
                    form.title = form.title .. string.char(ch)
                elseif form.focus == "assignee" and #form.assignee < MAX_WHO then
                    form.assignee = form.assignee .. string.char(ch)
                end
                draw()
            end
        elseif view == "wall" then
            if code == 1 or ch == 102 or ch == 70 then -- Esc / F
                view = "list"
                draw()
            elseif ch == 97 or ch == 65 or ch == 43 then -- a / A / +
                openAddForm()
                draw()
            elseif code == 200 and wallScroll > 0 then
                wallScroll = wallScroll - 1
                draw()
            elseif code == 208 then
                wallScroll = wallScroll + 1
                draw()
            end
        else
            if ch == 97 or ch == 65 or ch == 43 then -- a / A / +
                openAddForm()
                draw()
            elseif ch == 102 or ch == 70 then -- f / F -> Wall mode
                wallScroll = 0
                view = "wall"
                draw()
            elseif code == 200 and scrollOffset > 0 then
                scrollOffset = scrollOffset - 1
                draw()
            elseif code == 208 then
                scrollOffset = scrollOffset + 1
                draw()
            end
        end

    elseif ev == "clipboard" and view == "form" then
        local pasted = tostring(eventData[3] or ""):gsub("[%c]", "")
        if form.focus == "title" then
            form.title = (form.title .. pasted):sub(1, MAX_TITLE)
        else
            form.assignee = (form.assignee .. pasted):sub(1, MAX_WHO)
        end
        draw()

    elseif ev == "refresh" or ev == "screen_resized" then
        draw()
    end
end

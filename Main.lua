--[[
LibMultiplayerDebug
Two accounts: /lmp, enter the other character, then Send or Start Test.

Both sides join the hidden channel LMPDebug and share the prefix LMPDebug.
Find, Send, Broadcast, and Lobby are the library's basic commands. Start Test
runs a coordinated suite against the named partner: resolve, echo, order,
chunk, discover, broadcast, lobby, a password lobby, then the peer is asked
to /reload so the session restore and retries while they are down can be checked.
]]

local ADDON = "LibMultiplayerDebug"
local PREFIX = "LMPDebug"
local CHANNEL = "LMPDebug"
local MARK = "LMPD"
local SUITE = 2

local app = {}
local session
local DB
local found = {}
local lobbies = {}
local lobbySummary = ""
local lines = {}
local logFrame

local suite = {
    gen = 0,
    run = nil,
    last = nil,
}

local STEPS = {
    "resolve",
    "echo",
    "order",
    "chunk",
    "discover",
    "broadcast",
    "lobby",
    "password",
    "persist",
}

local STEP_WAIT = {
    resolve = 8,
    echo = 12,
    order = 12,
    chunk = 15,
    discover = 20,
    broadcast = 16,
    lobby = 32,
    password = 45,
    persist = 85,
}

local function trim(text)
    if type(text) ~= "string" then return "" end
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function wipe(list)
    for i = #list, 1, -1 do list[i] = nil end
end

local function paint(texture, r, g, b, a)
    if texture.SetColorTexture then
        texture:SetColorTexture(r, g, b, a)
    else
        texture:SetTexture(r, g, b, a)
    end
end

local function log(kind, text, r, g, b)
    r, g, b = r or 0.9, g or 0.9, b or 0.9
    local line = date("%H:%M:%S") .. "  " .. kind .. "  " .. tostring(text)
    lines[#lines + 1] = { line, r, g, b }
    if #lines > 200 then table.remove(lines, 1) end
    if logFrame then logFrame:AddMessage(line, r, g, b) end
end

local function describe(player)
    if type(player) ~= "table" or not player.DisplayName then return "unknown" end
    local parts = { player:DisplayName() }
    local tag = player:BattleTag()
    if tag and tag ~= "" then parts[#parts + 1] = tag end
    if player:HasBattleNet() and not tag then parts[#parts + 1] = "bnet" end
    if player:IsOnline() == false then parts[#parts + 1] = "offline" end
    local address = player:Address()
    if address and address ~= parts[1] then parts[#parts + 1] = address end
    return table.concat(parts, " | ")
end

local function payloadText(value)
    if type(value) == "string" then return '"' .. value .. '"' end
    if type(value) ~= "table" then return tostring(value) end
    if value._t == MARK then
        local parts = { value.op or "?" }
        if value.step then parts[#parts + 1] = tostring(value.step) end
        if value.n then parts[#parts + 1] = "#" .. tostring(value.n) end
        if type(value.text) == "string" and #value.text <= 40 then
            parts[#parts + 1] = '"' .. value.text .. '"'
        end
        return table.concat(parts, " ")
    end
    if type(value.text) == "string" then
        local n = value.n and (" #" .. tostring(value.n)) or ""
        return '"' .. value.text .. '"' .. n
    end
    local parts = {}
    for key, item in pairs(value) do
        parts[#parts + 1] = tostring(key) .. "=" .. tostring(item)
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function isTest(payload)
    return type(payload) == "table" and payload._t == MARK
end

local function samePlayer(a, b)
    return a and b and a.Same and a:Same(b)
end

local function foldName(player)
    if not player then return "" end
    local text = player.Address and player:Address() or ""
    if text == "" and player.DisplayName then text = player:DisplayName() end
    return text:gsub("[%s%-]", ""):lower()
end

local function isPartner(player, partner)
    if samePlayer(player, partner) then return true end
    local a, b = foldName(player), foldName(partner)
    return a ~= "" and a == b
end

local function routesOf(player)
    if not session or not player then return {} end
    return session:Routes(player, true)
end

local function routeLabel(player)
    local routes = routesOf(player)
    if #routes == 0 then return "none" end
    local parts = {}
    for i = 1, #routes do
        local route = routes[i]
        parts[#parts + 1] = route.kind .. (route.channel and (" " .. tostring(route.channel)) or "")
    end
    return table.concat(parts, ", ")
end

local function lobbyHas(lobby, player)
    if not lobby or not player then return false end
    local members = lobby:Members()
    for i = 1, #members do
        if members[i]:Same(player) then return true end
    end
    return false
end

local function findLobby(title)
    if not session or not title then return nil end
    local list = session:Lobbies()
    for i = 1, #list do
        if list[i]:Title() == title then return list[i] end
    end
end

local function bulkyText()
    local parts = {}
    for i = 1, 36 do
        parts[i] = string.format("%02d:%s/%d", i, "The quick brown fox 0123456789", (i * 17) % 97)
    end
    return table.concat(parts, "|")
end

local function later(seconds, fn)
    if session then
        session:After(seconds, fn)
    end
end

local function resultsText(results)
    if not results or #results == 0 then return "" end
    local parts = {}
    for i = 1, #results do
        local item = results[i]
        parts[i] = item.id .. (item.ok and " ok" or " FAIL")
    end
    return table.concat(parts, "   ")
end

local function callbacks(label)
    return {
        onAck = function(player)
            log("ack", describe(player) .. " " .. label, 0.45, 0.9, 1)
        end,
        onTimeout = function(player, seq)
            log("timeout", describe(player) .. " " .. label .. " seq " .. tostring(seq), 1, 0.45, 0.3)
        end,
        onFail = function(player, reason)
            log("fail", describe(player) .. " " .. label .. " " .. tostring(reason), 1, 0.35, 0.35)
        end,
    }
end

function app:ResolveTarget()
    local text = trim(self.targetBox and self.targetBox:GetText() or DB.target or "")
    if text == "" then return nil end
    if self.target and self.targetKey == text then return self.target end
    if not session then return nil end
    return session:Player(text)
end

function app:SetTarget(player)
    if not player then return end
    self.target = player
    self.targetKey = player:Address()
    DB.target = self.targetKey
    if self.targetBox then self.targetBox:SetText(self.targetKey) end
    log("target", describe(player), 0.8, 0.8, 1)
end

function app:Who()
    local player = self:ResolveTarget()
    if not player then
        log("who", "no player for that name", 1, 0.45, 0.3)
        return
    end
    self:SetTarget(player)
    local me = session:Me()
    if me and me:Same(player) then
        log("who", "that player is you")
        return
    end
    local label = routeLabel(player)
    if label == "none" then
        log("route", "none", 1, 0.45, 0.3)
        return
    end
    log("route", label, 0.8, 0.8, 1)
end

local function busyTest()
    if suite.run then
        log("test", "self-test is running; abort it first", 1, 0.75, 0.4)
        return true
    end
end

function app:Send(text)
    if busyTest() then return end
    text = trim(text)
    if text == "" then
        log("send", "message is empty", 1, 0.45, 0.3)
        return
    end
    local player = self:ResolveTarget()
    if not player then
        log("send", "set a partner first", 1, 0.45, 0.3)
        return
    end
    DB.sent = (DB.sent or 0) + 1
    local payload = { n = DB.sent, text = text }
    local ok = session:Send(player, payload, callbacks("#" .. DB.sent))
    log("send", (ok and "queued " or "rejected ") .. describe(player) .. " " .. payloadText(payload), 1, 0.9, 0.45)
end

function app:Discover(where)
    if busyTest() then return end
    local label = where == "all" and "all" or table.concat(where, ",")
    log("discover", label, 0.6, 1, 0.7)
    wipe(found)
    self:RefreshFound()
    local ok = session:Discover({
        where = where,
        wait = 4,
        onPlayer = function(player)
            for i = 1, #found do
                if found[i]:Same(player) then
                    found[i] = player
                    self:RefreshFound()
                    return
                end
            end
            found[#found + 1] = player
            log("found", describe(player), 0.6, 1, 0.7)
            self:RefreshFound()
        end,
        onDone = function(list, reason)
            wipe(found)
            for i = 1, #list do found[i] = list[i] end
            log("discover done", tostring(#list) .. (reason and (" " .. reason) or ""), 0.6, 1, 0.7)
            self:RefreshFound()
        end,
    })
    if ok == false then log("discover", "failed", 1, 0.45, 0.3) end
end

function app:Broadcast(channel, text)
    if busyTest() then return end
    text = trim(text)
    if text == "" then
        log("broadcast", "message is empty", 1, 0.45, 0.3)
        return
    end
    local where = channel or "all"
    local ok = session:Broadcast({ text = text, from = "debug" }, channel)
    log("broadcast", (ok and "queued " or "rejected ") .. where .. " " .. payloadText({ text = text }), 1, 0.75, 0.4)
end

function app:ResetLobby()
    if not session then return end
    session:Leave()
    session:DelistLobby()
    if session.ForgetListings then session:ForgetListings() end
end

function app:ListLobby()
    if busyTest() then return end
    local title = trim(self.titleBox and self.titleBox:GetText() or DB.title or "")
    if title == "" then title = "Debug" end
    local capacity = tonumber(self.capBox and self.capBox:GetText() or DB.capacity) or 2
    DB.title = title
    DB.capacity = tostring(capacity)
    local lobby = session:ListLobby({ title = title, capacity = capacity, info = { from = "LibMultiplayerDebug" } })
    if not lobby then
        log("lobby", "list failed; leave the lobby you joined first", 1, 0.45, 0.3)
        return
    end
    log("lobby", "listed " .. lobby:Id() .. " " .. lobby:Title() .. " cap " .. tostring(lobby:Capacity()), 0.7, 0.85, 1)
end

function app:Announce()
    if busyTest() then return end
    local ok = session:Announce()
    log("lobby", ok and "announced" or "you are not hosting", ok and 0.7 or 1, ok and 0.85 or 0.45, ok and 1 or 0.3)
end

function app:Delist()
    if busyTest() then return end
    local ok = session:DelistLobby()
    log("lobby", ok and "delisted" or "you are not hosting", ok and 0.7 or 1, ok and 0.85 or 0.45, ok and 1 or 0.3)
end

function app:Leave()
    if busyTest() then return end
    local ok = session:Leave()
    log("lobby", ok and "left" or "you are not in a lobby", ok and 0.7 or 1, ok and 0.85 or 0.45, ok and 1 or 0.3)
end

function app:Join(lobby)
    if busyTest() then return end
    if type(lobby) == "string" then
        local id = lobby
        lobby = session:GetLobby(id)
        if not lobby then
            log("lobby", "no lobby " .. id, 1, 0.45, 0.3)
            return
        end
    end
    local ok = session:Join(lobby)
    log("lobby", (ok and "join sent " or "join failed ") .. lobby:Id(), ok and 0.7 or 1, ok and 0.85 or 0.45, ok and 1 or 0.3)
end

function app:RefreshStatus()
    if not self.statusName or not session then return end
    local me = session:Me()
    self.statusName:SetText(me and ("Me  " .. describe(me)) or "Me  unknown")
    local channel
    if session.channelId then
        channel = "hidden channel #" .. tostring(session.channelId)
    elseif (session.joinTries or 0) >= 5 then
        channel = "hidden channel failed"
    else
        channel = "hidden channel joining"
    end
    local gate = session:IsBlocked() and "send blocked" or "send open"
    if session:IsTrial() then gate = gate .. ", trial" end
    self.statusGate:SetText(channel .. "    " .. gate)
    self:RefreshTest()
end

function app:RefreshFound()
    if not self.playerRows then return end
    for i = 1, #self.playerRows do
        local row = self.playerRows[i]
        local player = found[i]
        if player then
            row:Show()
            row.label:SetText(describe(player))
        else
            row:Hide()
        end
    end
    if self.foundMore then
        if #found > #self.playerRows then
            self.foundMore:SetText("+" .. tostring(#found - #self.playerRows) .. " more in the log")
            self.foundMore:Show()
        else
            self.foundMore:Hide()
        end
    end
end

local function inLobby(lobby)
    local me = session and session:Me()
    if not me then return false end
    if lobby:IsMine() then return true end
    local members = lobby:Members()
    for i = 1, #members do
        if members[i]:Same(me) then return true end
    end
    return false
end

local function rosterText(lobby)
    local names = {}
    local members = lobby:Members()
    for i = 1, #members do names[i] = members[i]:DisplayName() end
    return table.concat(names, ", ")
end

function app:RefreshLobbies()
    if not self.lobbyRows then return end
    for i = 1, #self.lobbyRows do
        local row = self.lobbyRows[i]
        local lobby = lobbies[i]
        if lobby then
            row:Show()
            local cap = lobby:Capacity()
            row.label:SetText(lobby:Id() .. "  " .. lobby:Title() .. "  " .. lobby:Count() .. "/" .. tostring(cap or "?") .. "  " .. rosterText(lobby))
            if inLobby(lobby) then
                row.join:SetText("In")
                row.join:Disable()
            else
                row.join:SetText("Join")
                row.join:Enable()
            end
        else
            row:Hide()
        end
    end
end

function app:RefreshTest()
    if not self.testStatus then return end
    local run = suite.run
    local last = suite.last
    if self.startTest then
        if run then self.startTest:Disable() else self.startTest:Enable() end
    end
    if self.abortTest then
        if run then self.abortTest:Enable() else self.abortTest:Disable() end
    end
    if self.reloadNow then
        if run and run.inbox and run.inbox.needReload then
            self.reloadNow:Enable()
        else
            self.reloadNow:Disable()
        end
    end
    if run then
        local n = run.stepIndex or 0
        local name = STEPS[n] or "handshake"
        local role = run.role == "lead" and "lead" or "peer"
        local extra = (run.inbox and run.inbox.needReload) and "  — reload now" or ""
        self.testStatus:SetText("Self-test " .. role .. "  " .. n .. "/" .. #STEPS .. "  " .. name .. "  run " .. tostring(run.id) .. extra)
        if run.inbox and run.inbox.needReload then
            self.testStatus:SetTextColor(1, 0.75, 0.2)
        else
            self.testStatus:SetTextColor(1, 0.9, 0.45)
        end
    elseif last then
        local passed, failed = last.passed or 0, last.failed or 0
        self.testStatus:SetText("Last self-test  " .. passed .. " passed, " .. failed .. " failed")
        if failed > 0 then
            self.testStatus:SetTextColor(1, 0.45, 0.3)
        else
            self.testStatus:SetTextColor(0.55, 1, 0.6)
        end
    else
        self.testStatus:SetText("Self-test idle. Enter the other character, then Start Test on one client.")
        self.testStatus:SetTextColor(0.75, 0.75, 0.8)
    end
    if self.testResults then
        local results = (run and run.results) or (last and last.results)
        local text = resultsText(results)
        self.testResults:SetText(text)
        if text == "" then
            self.testResults:SetTextColor(0.7, 0.7, 0.75)
        elseif run then
            self.testResults:SetTextColor(0.9, 0.9, 0.7)
        elseif last and (last.failed or 0) > 0 then
            self.testResults:SetTextColor(1, 0.55, 0.4)
        else
            self.testResults:SetTextColor(0.6, 0.95, 0.65)
        end
    end
end

local function noteLobbies(list)
    lobbies = list or {}
    app:RefreshLobbies()
    local parts = {}
    for i = 1, #lobbies do
        local lobby = lobbies[i]
        parts[#parts + 1] = lobby:Id() .. " " .. lobby:Title() .. (lobby:HasPassword() and " lock" or "") .. " [" .. rosterText(lobby) .. "]"
    end
    table.sort(parts)
    local summary = table.concat(parts, " | ")
    if summary ~= lobbySummary then
        lobbySummary = summary
        log("lobbies", summary == "" and "none" or summary, 0.7, 0.85, 1)
    end
    if suite.run then app:OnTestLobbies() end
end

local function button(parent, text, width, height)
    local widget = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    widget:SetSize(width, height or 20)
    widget:SetText(text)
    return widget
end

local function editbox(parent, width)
    local widget = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    widget:SetSize(width, 20)
    widget:SetAutoFocus(false)
    widget:SetFontObject(ChatFontNormal)
    widget:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    widget:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    return widget
end

local function font(parent, text, template)
    local widget = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
    widget:SetJustifyH("LEFT")
    widget:SetText(text or "")
    return widget
end

local function rowButton(parent, width)
    local widget = CreateFrame("Button", nil, parent)
    widget:SetSize(width, 16)
    local label = widget:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT")
    label:SetPoint("RIGHT")
    label:SetJustifyH("LEFT")
    widget.label = label
    widget:SetScript("OnEnter", function() label:SetTextColor(1, 0.82, 0) end)
    widget:SetScript("OnLeave", function() label:SetTextColor(0.9, 0.9, 0.9) end)
    label:SetTextColor(0.9, 0.9, 0.9)
    return widget
end

local function testPayload(op, fields)
    local run = suite.run
    local payload = { _t = MARK, op = op, run = run and run.id or nil }
    if fields then
        for key, value in pairs(fields) do payload[key] = value end
    end
    return payload
end

function app:TestSend(op, fields, hooks)
    local run = suite.run
    if not run or not run.partner then return false end
    hooks = hooks or {}
    local label = "test " .. op
    return session:Send(run.partner, testPayload(op, fields), {
        onAck = function(player)
            if hooks.onAck then hooks.onAck(player) end
        end,
        onTimeout = function(player, seq)
            log("timeout", describe(player) .. " " .. label .. " seq " .. tostring(seq), 1, 0.45, 0.3)
            if hooks.onTimeout then hooks.onTimeout(player, seq) end
        end,
        onFail = function(player, reason)
            log("fail", describe(player) .. " " .. label .. " " .. tostring(reason), 1, 0.35, 0.35)
            if hooks.onFail then hooks.onFail(player, reason) end
        end,
    })
end

local function still(run, stepIndex)
    return suite.run == run and run.gen == suite.gen and (not stepIndex or run.stepIndex == stepIndex)
end

local function pulseLobbyCast(run, token, delays)
    for i = 1, #delays do
        later(delays[i], function()
            if not still(run, run.stepIndex) or run.closed then return end
            if run.inbox.heard == token then return end
            local lobby = run.inbox.listed
            if not lobby then return end
            lobby:Broadcast(testPayload("lobby-cast", { token = token }))
        end)
    end
end

function app:FinishTest()
    local run = suite.run
    if not run then return end
    local passed, failed = 0, 0
    for i = 1, #run.results do
        if run.results[i].ok then passed = passed + 1 else failed = failed + 1 end
    end
    run.passed, run.failed = passed, failed
    if run.role == "lead" then
        self:TestSend("done", { passed = passed, failed = failed, results = run.results })
    end
    self:ResetLobby()
    DB.suite = nil
    DB.session = nil
    suite.last = {
        id = run.id,
        results = run.results,
        passed = passed,
        failed = failed,
        role = run.role,
    }
    suite.run = nil
    local summary = passed .. "/" .. (passed + failed) .. " passed"
    if failed == 0 then
        log("test", "done  " .. summary, 0.45, 1, 0.55)
        print("|cff88ccffLMP|r self-test " .. summary)
    else
        log("test", "done  " .. summary, 1, 0.45, 0.3)
        print("|cffff4040LMP|r self-test " .. summary)
    end
    self:RefreshTest()
end

function app:AbortTest(reason, silent)
    local run = suite.run
    if not run then return end
    reason = reason or "aborted"
    if not silent and run.partner then
        session:Send(run.partner, { _t = MARK, op = "abort", run = run.id, reason = reason }, {})
    end
    self:ResetLobby()
    DB.suite = nil
    DB.session = nil
    suite.last = {
        id = run.id,
        results = run.results,
        passed = 0,
        failed = 1,
        role = run.role,
        aborted = reason,
    }
    suite.run = nil
    log("test", reason, 1, 0.45, 0.3)
    self:RefreshTest()
end

function app:SaveSession()
    if session then DB.session = session:Serialize() end
end

function app:CheckpointSuite()
    local run = suite.run
    if not run then return end
    local lobbyId = run.inbox and run.inbox.lobbyId
    if not lobbyId and session.joined then lobbyId = session.joined.id end
    DB.suite = {
        id = run.id,
        role = run.role,
        step = run.step,
        stepIndex = run.stepIndex,
        partner = (run.partner and run.partner:Address()) or DB.target,
        token = run.inbox and run.inbox.token,
        lobbyTitle = run.inbox and run.inbox.lobbyTitle,
        lobbyId = lobbyId,
        lobby = lobbyId and session:SerializeLobby(lobbyId) or nil,
        results = run.results,
    }
    self:SaveSession()
end

function app:ResumeSuite()
    local saved = DB.suite
    if type(saved) ~= "table" or not saved.id then return false end
    local player = session:Player(saved.partner or DB.target or "")
    suite.gen = suite.gen + 1
    suite.run = {
        id = saved.id,
        gen = suite.gen,
        role = saved.role or "peer",
        partner = player,
        results = saved.results or {},
        inbox = { token = saved.token, lobbyTitle = saved.lobbyTitle, lobbyId = saved.lobbyId },
        step = saved.step,
        stepIndex = saved.stepIndex or 0,
        started = true,
    }
    if player then self:SetTarget(player) end
    if type(saved.lobby) == "table" then
        local lobby = session:DeserializeLobby(saved.lobby)
        if lobby then
            suite.run.inbox.lobbyId = lobby:Id()
            log("test", "restored lobby " .. lobby:Id(), 0.6, 1, 0.7)
        end
    end
    log("test", "resumed " .. tostring(saved.step) .. " run " .. tostring(saved.id) .. " after reload", 0.6, 1, 0.7)
    self:RefreshTest()
    if saved.step == "persist" then
        later(0.5, function()
            app:ReportPersistRestore(saved.token)
        end)
    end
    return true
end

function app:ReloadNow()
    local run = suite.run
    if not run or not run.inbox or not run.inbox.needReload then return end
    self:CheckpointSuite()
    if C_UI and C_UI.Reload then
        C_UI.Reload()
    elseif ReloadUI then
        ReloadUI()
    else
        log("test", "type /reload", 1, 0.9, 0.45)
    end
end

function app:ReportPersistRestore(token)
    local run = suite.run
    if not run or run.role ~= "peer" or run.step ~= "persist" then return end
    if run.inbox.needReload then return end
    if run.inbox.reportedRestore then return end
    run.inbox.reportedRestore = true
    local lobbyOk, id = false, nil
    local lobby = (run.inbox.lobbyId and session:GetLobby(run.inbox.lobbyId))
        or (session.joined and session:GetLobby(session.joined.id))
    if lobby then
        lobbyOk = lobbyHas(lobby, session:Me()) and true or false
        id = lobby:Id()
    end
    log("test", "reload restore lobby " .. (lobbyOk and tostring(id) or "missing"), lobbyOk and 0.45 or 1, lobbyOk and 1 or 0.45, lobbyOk and 0.55 or 0.3)
    self:TestSend("pong", { token = token, text = token })
    self:TestSend("result", { step = "persist", restored = true, lobbyOk = lobbyOk, lobby = id })
end

function app:SettleStep(ok, detail)
    local run = suite.run
    if not run or run.closed then return end
    run.closed = true
    local name = STEPS[run.stepIndex] or run.step or "?"
    run.results[#run.results + 1] = { id = name, ok = ok and true or false, detail = detail }
    if ok then
        log("pass", name .. (detail and ("  " .. detail) or ""), 0.45, 1, 0.55)
    else
        log("fail", name .. (detail and ("  " .. detail) or ""), 1, 0.4, 0.3)
    end
    self:RefreshTest()
    if run.role ~= "lead" then return end
    later(0.4, function()
        if not still(run) then return end
        run.closed = false
        self:LeadNext()
    end)
end

function app:ArmStep(seconds)
    local run = suite.run
    if not run then return end
    local gen, stepIndex = run.gen, run.stepIndex
    later(seconds, function()
        if not still(run) or run.gen ~= gen or run.stepIndex ~= stepIndex then return end
        if run.closed then return end
        self:SettleStep(false, "timeout")
    end)
end

function app:WaitFor(pred, timeout, onYes, onNo)
    local run = suite.run
    if not run then return end
    local gen, stepIndex = run.gen, run.stepIndex
    local deadline = (GetTime and GetTime() or 0) + timeout
    local function tick()
        if not still(run) or run.gen ~= gen or run.stepIndex ~= stepIndex then return end
        if run.closed then return end
        if pred() then
            onYes()
            return
        end
        if (GetTime and GetTime() or 0) >= deadline then
            if onNo then onNo() end
            return
        end
        later(0.2, tick)
    end
    tick()
end

function app:WaitChannel(thenFn)
    local run = suite.run
    if not run then return end
    if session.channelId then
        thenFn()
        return
    end
    self:WaitFor(function()
        return session.channelId ~= nil
    end, 8, thenFn)
end

function app:LeadBegin(step, fields)
    fields = fields or {}
    fields.step = step
    local run = suite.run
    if run then run.inbox.beginAck = false end
    local ok = self:TestSend("begin", fields, {
        onAck = function()
            if run then run.inbox.beginAck = true end
        end,
        onFail = function(_, reason)
            self:SettleStep(false, "begin failed " .. tostring(reason))
        end,
        onTimeout = function()
            self:SettleStep(false, "begin timeout")
        end,
    })
    if not ok then
        self:SettleStep(false, "begin rejected")
        return false
    end
    return true
end

function app:LeadNext()
    local run = suite.run
    if not run or run.role ~= "lead" then return end
    run.stepIndex = (run.stepIndex or 0) + 1
    run.inbox = {}
    run.closed = false
    local name = STEPS[run.stepIndex]
    if not name then
        self:FinishTest()
        return
    end
    run.step = name
    log("test", "step " .. run.stepIndex .. "/" .. #STEPS .. "  " .. name, 1, 0.9, 0.45)
    self:RefreshTest()
    self:ArmStep(STEP_WAIT[name] or 12)
    local fn = self.LeadSteps[name]
    if fn then fn(self, run) else self:SettleStep(false, "unknown step") end
end

function app:PeerBegin(step, fields)
    local run = suite.run
    if not run then return end
    run.step = step
    for i = 1, #STEPS do
        if STEPS[i] == step then run.stepIndex = i end
    end
    run.inbox = {}
    run.closed = false
    log("test", "peer  " .. step, 0.85, 0.85, 0.55)
    self:RefreshTest()
    local fn = self.PeerSteps[step]
    if fn then fn(self, run, fields or {}) end
end

app.LeadSteps = {}
app.PeerSteps = {}

function app.LeadSteps.resolve(self, run)
    local player = run.partner
    local me = session:Me()
    if not player then return self:SettleStep(false, "no partner") end
    if me and me:Same(player) then return self:SettleStep(false, "partner is you") end
    if #routesOf(player) == 0 then return self:SettleStep(false, "no route") end
    if not self:LeadBegin("resolve") then return end
    self:WaitFor(function()
        return run.inbox.resolved
    end, STEP_WAIT.resolve - 1, function()
        local info = run.inbox.resolved
        self:SettleStep(true, "routes " .. routeLabel(player) .. "; peer " .. tostring(info.name))
    end)
end

function app.PeerSteps.resolve(self, run)
    local me = session:Me()
    self:TestSend("resolved", {
        name = me and me:DisplayName() or "?",
        address = me and me:Address() or "?",
        routes = #routesOf(run.partner),
    })
end

function app.LeadSteps.echo(self, run)
    if not self:LeadBegin("echo") then return end
    local token = "echo-" .. run.id
    later(0.3, function()
        if not still(run, run.stepIndex) or run.closed then return end
        local ok = self:TestSend("ping", { n = 1, text = token }, {
            onAck = function() run.inbox.echoAck = true end,
            onFail = function(_, reason) self:SettleStep(false, "send failed " .. tostring(reason)) end,
            onTimeout = function() self:SettleStep(false, "send timeout") end,
        })
        if not ok then self:SettleStep(false, "send rejected") end
    end)
    self:WaitFor(function()
        local pong = run.inbox.pong
        return run.inbox.echoAck and pong and pong.text == token
    end, STEP_WAIT.echo - 1, function()
        self:SettleStep(true, "acked and echoed")
    end)
end

function app.PeerSteps.echo()
end

function app.LeadSteps.order(self, run)
    if not self:LeadBegin("order") then return end
    later(0.3, function()
        if not still(run, run.stepIndex) or run.closed then return end
        for i = 1, 3 do
            local ok = self:TestSend("seq", { n = i, text = "seq-" .. i })
            if not ok then
                self:SettleStep(false, "seq " .. i .. " rejected")
                return
            end
        end
    end)
    self:WaitFor(function()
        local list = run.inbox.ordered
        return list and list[1] == 1 and list[2] == 2 and list[3] == 3
    end, STEP_WAIT.order - 1, function()
        if run.sawGap then
            self:SettleStep(false, "gap during ordered send")
        else
            self:SettleStep(true, "1,2,3")
        end
    end)
end

function app.PeerSteps.order(self, run)
    run.inbox.seq = {}
end

function app.LeadSteps.chunk(self, run)
    if not self:LeadBegin("chunk") then return end
    local blob = bulkyText()
    run.inbox.blob = blob
    later(0.3, function()
        if not still(run, run.stepIndex) or run.closed then return end
        local ok = self:TestSend("blob", { n = 1, text = blob, bytes = #blob }, {
            onAck = function() run.inbox.blobAck = true end,
            onFail = function(_, reason) self:SettleStep(false, "send failed " .. tostring(reason)) end,
            onTimeout = function() self:SettleStep(false, "send timeout") end,
        })
        if not ok then self:SettleStep(false, "send rejected") end
    end)
    self:WaitFor(function()
        local pong = run.inbox.pong
        return run.inbox.blobAck and pong and pong.text == blob
    end, STEP_WAIT.chunk - 1, function()
        self:SettleStep(true, tostring(#blob) .. " bytes round-trip")
    end)
end

function app.PeerSteps.chunk()
end

function app.LeadSteps.discover(self, run)
    if not self:LeadBegin("discover") then return end
    self:WaitChannel(function()
        if not still(run, run.stepIndex) or run.closed then return end
        session:Discover({
            where = "all",
            wait = 8,
            onDone = function(list)
                if not still(run, run.stepIndex) or run.closed then return end
                local saw = false
                local names = {}
                for i = 1, #list do
                    names[i] = describe(list[i])
                    if isPartner(list[i], run.partner) then saw = true end
                end
                run.inbox.foundPeer = saw
                if not saw then
                    log("discover", #list == 0 and "self-test saw nobody" or ("self-test saw " .. table.concat(names, "; ")), 1, 0.75, 0.4)
                end
            end,
        })
    end)
    self:WaitFor(function()
        return run.inbox.foundPeer ~= nil and run.inbox.peerFound ~= nil
    end, STEP_WAIT.discover - 1, function()
        if run.inbox.foundPeer and run.inbox.peerFound then
            self:SettleStep(true, "each side found the other")
        elseif not run.inbox.foundPeer then
            self:SettleStep(false, "you did not discover the partner")
        else
            self:SettleStep(false, "partner did not discover you")
        end
    end)
end

function app.PeerSteps.discover(self, run)
    self:WaitChannel(function()
        if not still(run) or run.closed then return end
        session:Discover({
            where = "all",
            wait = 8,
            onDone = function(list)
                if not still(run) then return end
                local saw = false
                for i = 1, #list do
                    if isPartner(list[i], run.partner) then saw = true end
                end
                self:TestSend("result", { step = "discover", found = saw })
            end,
        })
    end)
end

function app.LeadSteps.broadcast(self, run)
    local token = "bc-" .. run.id
    if not self:LeadBegin("broadcast", { token = token }) then return end
    self:WaitFor(function()
        return run.inbox.beginAck
    end, 8, function()
        self:WaitChannel(function()
            if not still(run, run.stepIndex) or run.closed then return end
            later(0.4, function()
                if not still(run, run.stepIndex) or run.closed then return end
                local ok = session:Broadcast(testPayload("cast", { token = token }), "CHANNEL")
                if not ok then self:SettleStep(false, "broadcast rejected") end
            end)
        end)
        self:WaitFor(function()
            return run.inbox.heard == token
        end, STEP_WAIT.broadcast - 1, function()
            self:SettleStep(true, "peer heard CHANNEL")
        end)
    end, function()
        self:SettleStep(false, "begin not acked")
    end)
end

function app.PeerSteps.broadcast(self, run, fields)
    run.inbox.expectCast = fields.token
end

function app.LeadSteps.lobby(self, run)
    local title = "T" .. run.id
    run.inbox.lobbyTitle = title
    self:ResetLobby()
    if not self:LeadBegin("lobby", { title = title }) then return end
    self:WaitFor(function()
        return run.inbox.beginAck
    end, 8, function()
    self:WaitChannel(function()
        if not still(run, run.stepIndex) or run.closed then return end
        later(0.4, function()
            if not still(run, run.stepIndex) or run.closed then return end
            local lobby = session:ListLobby({
                title = title,
                capacity = 2,
                info = { suite = SUITE },
            })
            if not lobby then
                self:SettleStep(false, "list failed")
                return
            end
            run.inbox.listed = lobby
            later(2, function()
                if still(run, run.stepIndex) then session:Announce() end
            end)
        end)
    end)
    self:WaitFor(function()
        local lobby = run.inbox.listed
        return lobby and lobbyHas(lobby, run.partner)
    end, 16, function()
        local token = "lb-" .. run.id
        run.inbox.lobbyToken = token
        pulseLobbyCast(run, token, { 1.5, 3, 5, 8 })
        self:WaitFor(function()
            return run.inbox.heard == token
        end, 12, function()
            self:WaitFor(function()
                local lobby = run.inbox.listed
                return lobby and not lobbyHas(lobby, run.partner)
            end, 6, function()
                self:ResetLobby()
                self:SettleStep(true, "join, broadcast, leave")
            end, function()
                self:SettleStep(false, "peer did not leave")
            end)
        end, function()
            self:SettleStep(false, "lobby broadcast not heard")
        end)
    end)
    end, function()
        self:SettleStep(false, "begin not acked")
    end)
end

function app.PeerSteps.lobby(self, run, fields)
    run.inbox.lobbyTitle = fields.title
    self:ResetLobby()
    self:WaitFor(function()
        return findLobby(run.inbox.lobbyTitle) ~= nil
    end, 20, function()
        local lobby = findLobby(run.inbox.lobbyTitle)
        local ok = session:Join(lobby)
        if not ok then
            self:TestSend("result", { step = "lobby", ok = false, detail = "join rejected" })
        end
    end)
end

function app.LeadSteps.password(self, run)
    local title = "P" .. run.id
    run.inbox.lobbyTitle = title
    self:ResetLobby()
    if not self:LeadBegin("password", { title = title, password = "lmp-debug" }) then return end
    self:WaitFor(function()
        return run.inbox.beginAck
    end, 8, function()
    self:WaitChannel(function()
        if not still(run, run.stepIndex) or run.closed then return end
        later(0.5, function()
            if not still(run, run.stepIndex) or run.closed then return end
            local lobby = session:ListLobby({
                title = title,
                capacity = 2,
                password = "lmp-debug",
                info = { suite = SUITE },
            })
            if not lobby then
                self:SettleStep(false, "list failed")
                return
            end
            run.inbox.listed = lobby
            later(2, function()
                if still(run, run.stepIndex) then session:Announce() end
            end)
        end)
    end)
        self:WaitFor(function()
        local lobby = run.inbox.listed
        return lobby and lobbyHas(lobby, run.partner)
    end, 20, function()
        local token = "pw-" .. run.id
        pulseLobbyCast(run, token, { 1.5, 3, 5, 8, 12 })
        self:WaitFor(function()
            return run.inbox.heard == token
        end, 16, function()
            self:WaitFor(function()
                local lobby = run.inbox.listed
                return lobby and not lobbyHas(lobby, run.partner)
            end, 8, function()
                self:ResetLobby()
                self:SettleStep(true, "password join and sealed broadcast")
            end, function()
                self:SettleStep(false, "peer did not leave")
            end)
        end, function()
            self:SettleStep(false, "sealed broadcast not heard")
        end)
    end, function()
        self:SettleStep(false, "peer did not join")
    end)
    end, function()
        self:SettleStep(false, "begin not acked")
    end)
end

function app.PeerSteps.password(self, run, fields)
    run.inbox.lobbyTitle = fields.title
    run.inbox.password = fields.password
    self:ResetLobby()
    self:WaitFor(function()
        return findLobby(run.inbox.lobbyTitle) ~= nil
    end, 20, function()
        local lobby = findLobby(run.inbox.lobbyTitle)
        if lobby:HasPassword() then
            local blocked = session:Join(lobby)
            if blocked then
                self:TestSend("result", { step = "password", ok = false, detail = "open join was accepted" })
                return
            end
        else
            log("test", "password lobby missing lock flag", 1, 0.75, 0.4)
        end
        later(0.4, function()
            if not still(run) then return end
            lobby = findLobby(run.inbox.lobbyTitle) or lobby
            local ok = session:Join(lobby, run.inbox.password)
            if not ok then
                self:TestSend("result", { step = "password", ok = false, detail = "password join rejected" })
            end
        end)
    end, function()
        local names = {}
        local list = session:Lobbies()
        for i = 1, #list do names[i] = tostring(list[i]:Title()) end
        self:TestSend("result", { step = "password", ok = false, detail = "lobby not seen (" .. table.concat(names, ", ") .. ")" })
    end)
end

function app.LeadSteps.persist(self, run)
    local title = "R" .. run.id
    local token = "rl-" .. run.id
    run.inbox.lobbyTitle = title
    run.inbox.token = token
    self:ResetLobby()
    if not self:LeadBegin("persist", { title = title, token = token }) then return end
    self:WaitChannel(function()
        if not still(run, run.stepIndex) or run.closed then return end
        later(0.4, function()
            if not still(run, run.stepIndex) or run.closed then return end
            local lobby = session:ListLobby({
                title = title,
                capacity = 2,
                info = { suite = SUITE },
            })
            if not lobby then
                self:SettleStep(false, "list failed")
                return
            end
            run.inbox.listed = lobby
            later(2, function()
                if still(run, run.stepIndex) then session:Announce() end
            end)
        end)
    end)
    self:WaitFor(function()
        return run.inbox.reloading
    end, 18, function()
        log("test", "peer is reloading; sending retry probe", 1, 0.9, 0.45)
        later(1.2, function()
            if not still(run, run.stepIndex) or run.closed then return end
            local ok = self:TestSend("persist-ping", { token = token }, {
                onAck = function() run.inbox.persistAck = true end,
                onFail = function(_, reason) self:SettleStep(false, "retry failed " .. tostring(reason)) end,
                onTimeout = function() self:SettleStep(false, "retry timeout") end,
            })
            if not ok then self:SettleStep(false, "retry rejected") end
        end)
        self:WaitFor(function()
            local pong = run.inbox.pong
            return run.inbox.persistAck and pong and (pong.token == token or pong.text == token) and run.inbox.restored
        end, 70, function()
            local lobby = run.inbox.listed
            local seated = lobby and lobbyHas(lobby, run.partner)
            if seated and run.inbox.lobbyOk then
                self:ResetLobby()
                self:SettleStep(true, "lobby restored, retry acked")
            elseif not seated then
                self:SettleStep(false, "partner missing from lobby after reload")
            else
                self:SettleStep(false, "peer did not restore the lobby")
            end
        end)
    end)
end

function app.PeerSteps.persist(self, run, fields)
    run.inbox.lobbyTitle = fields.title
    run.inbox.token = fields.token
    self:ResetLobby()
    self:WaitFor(function()
        return findLobby(run.inbox.lobbyTitle) ~= nil
    end, 12, function()
        local lobby = findLobby(run.inbox.lobbyTitle)
        local ok = session:Join(lobby)
        if not ok then
            self:TestSend("result", { step = "persist", ok = false, detail = "join rejected" })
        end
    end)
end

function app:OnTestJoinResult(id, accepted, reason)
    local run = suite.run
    if not run or run.role ~= "peer" then return end
    if run.step == "lobby" then
        if accepted then
            log("test", "joined " .. tostring(id), 0.7, 0.85, 1)
        else
            self:TestSend("result", { step = "lobby", ok = false, detail = tostring(reason) })
        end
    elseif run.step == "persist" then
        if accepted then
            run.inbox.lobbyId = id
            run.inbox.needReload = true
            self:CheckpointSuite()
            self:TestSend("reloading", { step = "persist" })
            log("test", "reload now  click Reload now or type /reload", 1, 0.75, 0.2)
            self:RefreshTest()
        else
            self:TestSend("result", { step = "persist", ok = false, detail = tostring(reason) })
        end
    elseif run.step == "password" then
        if not accepted then
            if reason == "password" and not run.inbox.denied then
                run.inbox.denied = true
                log("test", "open join denied", 0.7, 0.85, 1)
            else
                self:TestSend("result", { step = "password", ok = false, detail = tostring(reason) })
            end
        else
            log("test", "password join accepted", 0.7, 0.85, 1)
        end
    end
end

function app:OnTestLobbies()
    local run = suite.run
    if not run or run.role ~= "peer" then return end
    if run.step ~= "lobby" and run.step ~= "password" then return end
    if run.inbox.left then return end
    local title = run.inbox.lobbyTitle
    local lobby = title and findLobby(title)
    if lobby and lobbyHas(lobby, session:Me()) and not run.inbox.seated then
        run.inbox.seated = true
        log("test", "seated in " .. lobby:Id(), 0.7, 0.85, 1)
    end
end

function app:OnTestBroadcast(player, payload, channel)
    local run = suite.run
    if not run or not isTest(payload) then return false end
    if payload.run ~= run.id then return true end
    if payload.op == "cast" and run.role == "peer" and run.step == "broadcast" then
        if payload.token and payload.token == run.inbox.expectCast then
            self:TestSend("result", { step = "broadcast", heard = payload.token })
        end
        return true
    end
    if payload.op == "lobby-cast" and run.role == "peer" then
        if run.step == "lobby" or run.step == "password" then
            self:TestSend("result", { step = run.step, heard = payload.token })
            later(0.4, function()
                if not still(run) then return end
                run.inbox.left = true
                session:Leave()
            end)
        end
        return true
    end
    return true
end

function app:OnTestMessage(player, payload)
    if not isTest(payload) then return false end
    local op = payload.op
    if op == "hello" then
        self:OnTestHello(player, payload)
        return true
    end
    local run = suite.run
    if not run then return true end
    if payload.run and payload.run ~= run.id then return true end
    if not isPartner(player, run.partner) then return true end
    if op == "abort" then
        self:AbortTest("peer aborted", true)
        return true
    end
    if op == "busy" then
        self:AbortTest("peer is busy", true)
        return true
    end
    if op == "ready" and run.role == "lead" and not run.started then
        run.started = true
        log("test", "peer ready", 0.45, 1, 0.55)
        self:LeadNext()
        return true
    end
    if op == "done" and run.role == "peer" then
        run.results = payload.results or run.results
        run.passed = payload.passed
        run.failed = payload.failed
        self:FinishTest()
        return true
    end
    if op == "begin" and run.role == "peer" then
        self:PeerBegin(payload.step, payload)
        return true
    end
    if op == "resolved" and run.role == "lead" then
        run.inbox.resolved = payload
        return true
    end
    if op == "ping" and run.role == "peer" then
        self:TestSend("pong", { n = payload.n, text = payload.text })
        return true
    end
    if op == "pong" and run.role == "lead" then
        run.inbox.pong = payload
        return true
    end
    if op == "reloading" and run.role == "lead" then
        run.inbox.reloading = true
        log("test", "peer reloading", 1, 0.9, 0.45)
        return true
    end
    if op == "persist-ping" and run.role == "peer" then
        self:ReportPersistRestore(payload.token)
        return true
    end
    if op == "seq" and run.role == "peer" then
        local list = run.inbox.seq or {}
        run.inbox.seq = list
        list[#list + 1] = payload.n
        if #list >= 3 then
            self:TestSend("ordered", { list = list })
        end
        return true
    end
    if op == "ordered" and run.role == "lead" then
        run.inbox.ordered = payload.list
        return true
    end
    if op == "blob" and run.role == "peer" then
        self:TestSend("pong", { n = payload.n, text = payload.text, bytes = payload.bytes })
        return true
    end
    if op == "result" and run.role == "lead" then
        if payload.step == "discover" then
            run.inbox.peerFound = payload.found and true or false
        elseif payload.step == "persist" then
            if payload.ok == false then
                self:SettleStep(false, payload.detail or "peer persist failed")
            else
                run.inbox.restored = payload.restored and true or false
                run.inbox.lobbyOk = payload.lobbyOk and true or false
            end
        elseif payload.heard then
            run.inbox.heard = payload.heard
        elseif payload.ok == false then
            self:SettleStep(false, payload.detail or "peer failed")
        end
        return true
    end
    return true
end

function app:BecomePeer(player, runId)
    suite.gen = suite.gen + 1
    session:DropSendQueue()
    self:ResetLobby()
    suite.run = {
        id = runId,
        gen = suite.gen,
        role = "peer",
        partner = player,
        results = {},
        inbox = {},
        stepIndex = 0,
    }
    self:SetTarget(player)
    log("test", "peer for run " .. tostring(runId) .. " with " .. describe(player), 0.6, 1, 0.7)
    self:RefreshTest()
    self:TestSend("ready")
end

function app:OnTestHello(player, payload)
    if not player or session:IsMe(player) then return end
    if (payload.suite or SUITE) ~= SUITE then
        log("test", "ignored hello from incompatible suite", 1, 0.45, 0.3)
        return
    end
    local want = self:ResolveTarget()
    if want and not want:Same(player) then
        log("test", "ignored hello from " .. describe(player) .. "; partner is " .. describe(want), 1, 0.75, 0.4)
        return
    end
    local run = suite.run
    if run then
        if run.role == "lead" and samePlayer(player, run.partner) then
            if tostring(payload.run) < tostring(run.id) then
                log("test", "yielding lead to " .. tostring(payload.run), 1, 0.9, 0.45)
                self:BecomePeer(player, payload.run)
            end
            return
        end
        if run.id == payload.run then
            self:TestSend("ready")
            return
        end
        session:Send(player, { _t = MARK, op = "busy", run = payload.run }, {})
        return
    end
    self:BecomePeer(player, payload.run)
end

function app:StartTest()
    if not session then
        log("test", "LibMultiplayer is not loaded", 1, 0.45, 0.3)
        return
    end
    if suite.run then
        log("test", "already running", 1, 0.75, 0.4)
        return
    end
    local player = self:ResolveTarget()
    if not player then
        log("test", "enter the other character name first", 1, 0.45, 0.3)
        return
    end
    self:SetTarget(player)
    session:DropSendQueue()
    local me = session:Me()
    if me and me:Same(player) then
        log("test", "that player is you", 1, 0.45, 0.3)
        return
    end
    if session:IsTrial() then
        log("test", "trial accounts cannot send", 1, 0.45, 0.3)
        return
    end
    suite.gen = suite.gen + 1
    self:ResetLobby()
    local id = string.format("%s-%04d", date("%H%M%S"), math.random(0, 9999))
    suite.run = {
        id = id,
        gen = suite.gen,
        role = "lead",
        partner = player,
        results = {},
        inbox = {},
        stepIndex = 0,
        started = false,
    }
    log("test", "starting run " .. id .. " with " .. describe(player), 0.6, 1, 0.7)
    self:RefreshTest()
    local ok = self:TestSend("hello", { suite = SUITE }, {
        onFail = function(_, reason)
            self:AbortTest("hello failed " .. tostring(reason), true)
        end,
        onTimeout = function()
            self:AbortTest("hello timeout", true)
        end,
    })
    if not ok then
        self:AbortTest("hello rejected", true)
        return
    end
    local run = suite.run
    later(10, function()
        if not still(run) then return end
        if not run.started then
            self:AbortTest("partner did not answer. Open the addon there and enter this character name.", true)
        end
    end)
end

function app:LogText()
    local parts = {}
    for i = 1, #lines do
        parts[i] = lines[i][1]
    end
    return table.concat(parts, "\n")
end

function app:HideCopyBox()
    if self.copyBox then
        self.copyBox:SetText("")
        self.copyBox:ClearFocus()
    end
    if self.copyFrame then self.copyFrame:Hide() end
    if logFrame then logFrame:Show() end
end

function app:ShowCopyBox(text)
    if not self.copyFrame or not self.copyBox then return end
    if logFrame then logFrame:Hide() end
    self.copyBox:SetText(text)
    self.copyBox:HighlightText()
    self.copyBox:SetFocus()
    self.copyFrame:Show()
end

function app:CopyLog()
    if self.copyFrame and self.copyFrame:IsShown() then
        self:HideCopyBox()
        return
    end
    local text = self:LogText()
    if text == "" then
        log("log", "nothing to copy", 1, 0.75, 0.4)
        return
    end
    self:ShowCopyBox(text)
end

function app:Build()
    local frame = CreateFrame("Frame", "LibMultiplayerDebugFrame", UIParent)
    frame:SetSize(520, 590)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    if type(DB.point) == "table" and type(DB.point[1]) == "string" then
        frame:SetPoint(DB.point[1], UIParent, DB.point[2] or "CENTER", DB.point[3] or 0, DB.point[4] or 0)
    else
        frame:SetPoint("CENTER")
    end
    local bg = frame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    paint(bg, 0.05, 0.05, 0.07, 0.92)
    local edge = frame:CreateTexture(nil, "BORDER")
    edge:SetPoint("TOPLEFT")
    edge:SetPoint("BOTTOMRIGHT")
    paint(edge, 0.75, 0.62, 0.28, 0.9)
    edge:SetDrawLayer("BORDER", 0)
    local inset = frame:CreateTexture(nil, "BORDER")
    inset:SetPoint("TOPLEFT", 1, -1)
    inset:SetPoint("BOTTOMRIGHT", -1, 1)
    paint(inset, 0.05, 0.05, 0.07, 0.92)

    local drag = CreateFrame("Frame", nil, frame)
    drag:SetPoint("TOPLEFT")
    drag:SetPoint("TOPRIGHT")
    drag:SetHeight(24)
    drag:EnableMouse(true)
    drag:RegisterForDrag("LeftButton")
    drag:SetScript("OnDragStart", function() frame:StartMoving() end)
    drag:SetScript("OnDragStop", function()
        frame:StopMovingOrSizing()
        local point, _, relative, x, y = frame:GetPoint(1)
        DB.point = { point, relative, x, y }
    end)
    frame:SetMovable(true)

    local title = font(drag, "LibMultiplayer Debug", "GameFontNormal")
    title:SetPoint("LEFT", 12, 0)
    local close = CreateFrame("Button", nil, drag, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)
    close:SetScript("OnClick", function() app:Hide() end)

    local hint = font(frame, "Two accounts: enter the other character, then Start Test. Send and Find still work by hand. /lmp")
    hint:SetPoint("TOPLEFT", 12, -28)
    hint:SetWidth(496)

    self.statusName = font(frame, "Me")
    self.statusName:SetPoint("TOPLEFT", 12, -46)
    self.statusName:SetWidth(496)
    self.statusGate = font(frame, "")
    self.statusGate:SetPoint("TOPLEFT", 12, -60)
    self.statusGate:SetWidth(496)

    local targetLabel = font(frame, "Partner")
    targetLabel:SetPoint("TOPLEFT", 12, -82)
    self.targetBox = editbox(frame, 238)
    self.targetBox:SetPoint("LEFT", targetLabel, "RIGHT", 10, 0)
    self.targetBox:SetText(DB.target or "")
    self.targetBox:SetScript("OnEnterPressed", function(selfBox)
        selfBox:ClearFocus()
        app:Who()
    end)
    self.targetBox:SetScript("OnEditFocusLost", function(selfBox) DB.target = selfBox:GetText() end)
    local targetButton = button(frame, "Target", 64)
    targetButton:SetPoint("LEFT", self.targetBox, "RIGHT", 6, 0)
    targetButton:SetScript("OnClick", function()
        local player = session:Player("target")
        if player then app:SetTarget(player) else log("target", "no target", 1, 0.45, 0.3) end
    end)
    local who = button(frame, "Who", 50)
    who:SetPoint("LEFT", targetButton, "RIGHT", 4, 0)
    who:SetScript("OnClick", function() app:Who() end)

    self.startTest = button(frame, "Start Test", 96)
    self.startTest:SetPoint("TOPLEFT", 12, -108)
    self.startTest:SetScript("OnClick", function() app:StartTest() end)
    self.abortTest = button(frame, "Abort", 64)
    self.abortTest:SetPoint("LEFT", self.startTest, "RIGHT", 4, 0)
    self.abortTest:SetScript("OnClick", function() app:AbortTest("aborted") end)
    self.abortTest:Disable()
    self.reloadNow = button(frame, "Reload now", 90)
    self.reloadNow:SetPoint("LEFT", self.abortTest, "RIGHT", 4, 0)
    self.reloadNow:SetScript("OnClick", function() app:ReloadNow() end)
    self.reloadNow:Disable()

    self.testStatus = font(frame, "")
    self.testStatus:SetPoint("TOPLEFT", 12, -132)
    self.testStatus:SetWidth(496)
    self.testResults = font(frame, "")
    self.testResults:SetPoint("TOPLEFT", 12, -146)
    self.testResults:SetWidth(496)

    local messageLabel = font(frame, "Message")
    messageLabel:SetPoint("TOPLEFT", 12, -170)
    self.messageBox = editbox(frame, 314)
    self.messageBox:SetPoint("LEFT", messageLabel, "RIGHT", 6, 0)
    self.messageBox:SetText(DB.message or "hello")
    self.messageBox:SetScript("OnEnterPressed", function(selfBox)
        selfBox:ClearFocus()
        DB.message = selfBox:GetText()
        app:Send(selfBox:GetText())
    end)
    self.messageBox:SetScript("OnEditFocusLost", function(selfBox) DB.message = selfBox:GetText() end)
    local send = button(frame, "Send", 64)
    send:SetPoint("LEFT", self.messageBox, "RIGHT", 6, 0)
    send:SetScript("OnClick", function()
        DB.message = self.messageBox:GetText()
        app:Send(self.messageBox:GetText())
    end)

    local findLabel = font(frame, "Find")
    findLabel:SetPoint("TOPLEFT", 12, -196)
    local filters = {
        { "All", "all" },
        { "Guild", { "guild" } },
        { "Group", { "group" } },
        { "Friends", { "friends" } },
        { "BNet", { "battlenet" } },
        { "Channel", { "channel" } },
    }
    local previous = findLabel
    for i = 1, #filters do
        local item = filters[i]
        local widget = button(frame, item[1], 64)
        widget:SetPoint("LEFT", previous, "RIGHT", i == 1 and 12 or 3, 0)
        widget:SetScript("OnClick", function() app:Discover(item[2]) end)
        previous = widget
    end

    local castLabel = font(frame, "Cast")
    castLabel:SetPoint("TOPLEFT", 12, -220)
    local casts = {
        { "All", nil },
        { "Guild", "GUILD" },
        { "Party", "PARTY" },
        { "Raid", "RAID" },
        { "Channel", "CHANNEL" },
    }
    previous = castLabel
    for i = 1, #casts do
        local item = casts[i]
        local widget = button(frame, item[1], 64)
        widget:SetPoint("LEFT", previous, "RIGHT", i == 1 and 8 or 3, 0)
        widget:SetScript("OnClick", function() app:Broadcast(item[2], self.messageBox:GetText()) end)
        previous = widget
    end

    local lobbyLabel = font(frame, "Lobby")
    lobbyLabel:SetPoint("TOPLEFT", 12, -246)
    self.titleBox = editbox(frame, 120)
    self.titleBox:SetPoint("LEFT", lobbyLabel, "RIGHT", 8, 0)
    self.titleBox:SetText(DB.title or "Debug")
    self.titleBox:SetScript("OnEditFocusLost", function(selfBox) DB.title = selfBox:GetText() end)
    self.capBox = editbox(frame, 36)
    self.capBox:SetPoint("LEFT", self.titleBox, "RIGHT", 8, 0)
    self.capBox:SetText(DB.capacity or "2")
    self.capBox:SetNumeric(true)
    self.capBox:SetScript("OnEditFocusLost", function(selfBox) DB.capacity = selfBox:GetText() end)
    local list = button(frame, "List", 52)
    list:SetPoint("LEFT", self.capBox, "RIGHT", 6, 0)
    list:SetScript("OnClick", function() app:ListLobby() end)
    local delist = button(frame, "Delist", 58)
    delist:SetPoint("LEFT", list, "RIGHT", 3, 0)
    delist:SetScript("OnClick", function() app:Delist() end)
    local leave = button(frame, "Leave", 56)
    leave:SetPoint("LEFT", delist, "RIGHT", 3, 0)
    leave:SetScript("OnClick", function() app:Leave() end)
    local announce = button(frame, "Announce", 72)
    announce:SetPoint("LEFT", leave, "RIGHT", 3, 0)
    announce:SetScript("OnClick", function() app:Announce() end)

    local foundLabel = font(frame, "Found  (click to set partner)")
    foundLabel:SetPoint("TOPLEFT", 12, -272)
    self.playerRows = {}
    for i = 1, 3 do
        local index = i
        local row = rowButton(frame, 496)
        row:SetPoint("TOPLEFT", 12, -288 - (index - 1) * 16)
        row:SetScript("OnClick", function()
            if found[index] then app:SetTarget(found[index]) end
        end)
        row:Hide()
        self.playerRows[index] = row
    end
    self.foundMore = font(frame, "")
    self.foundMore:SetPoint("TOPLEFT", 12, -336)
    self.foundMore:Hide()

    local lobbyHead = font(frame, "Lobbies  (capacity counts the host)")
    lobbyHead:SetPoint("TOPLEFT", 12, -352)
    self.lobbyRows = {}
    for i = 1, 2 do
        local index = i
        local row = CreateFrame("Frame", nil, frame)
        row:SetSize(496, 18)
        row:SetPoint("TOPLEFT", 12, -368 - (index - 1) * 18)
        local label = font(row, "")
        label:SetPoint("LEFT")
        label:SetWidth(430)
        row.label = label
        local join = button(row, "Join", 52, 18)
        join:SetPoint("RIGHT")
        join:SetScript("OnClick", function()
            if lobbies[index] then app:Join(lobbies[index]) end
        end)
        row.join = join
        row:Hide()
        self.lobbyRows[index] = row
    end

    local logLabel = font(frame, "Log")
    logLabel:SetPoint("TOPLEFT", 12, -412)
    local clear = button(frame, "Clear", 52, 18)
    clear:SetPoint("LEFT", logLabel, "RIGHT", 8, 0)
    clear:SetScript("OnClick", function()
        app:HideCopyBox()
        wipe(lines)
        if logFrame then logFrame:Clear() end
    end)
    local copy = button(frame, "Copy", 52, 18)
    copy:SetPoint("LEFT", clear, "RIGHT", 3, 0)
    copy:SetScript("OnClick", function() app:CopyLog() end)

    logFrame = CreateFrame("ScrollingMessageFrame", nil, frame)
    logFrame:SetPoint("TOPLEFT", 12, -432)
    logFrame:SetPoint("BOTTOMRIGHT", -12, 10)
    logFrame:SetJustifyH("LEFT")
    logFrame:SetFading(false)
    logFrame:SetMaxLines(200)
    logFrame:EnableMouseWheel(true)
    local face, size = GameFontHighlightSmall:GetFont()
    logFrame:SetFont(face, size or 11, "")
    logFrame:SetScript("OnMouseWheel", function(selfFrame, delta)
        if delta > 0 then selfFrame:ScrollUp() else selfFrame:ScrollDown() end
    end)
    for i = 1, #lines do
        logFrame:AddMessage(lines[i][1], lines[i][2], lines[i][3], lines[i][4])
    end

    local copyFrame = CreateFrame("Frame", nil, frame)
    copyFrame:SetPoint("TOPLEFT", 12, -432)
    copyFrame:SetPoint("BOTTOMRIGHT", -12, 10)
    copyFrame:Hide()
    copyFrame:EnableMouse(true)
    local copyBg = copyFrame:CreateTexture(nil, "BACKGROUND")
    copyBg:SetAllPoints()
    paint(copyBg, 0.08, 0.08, 0.1, 0.96)
    local copyHint = font(copyFrame, "Ctrl+C to copy, Esc to close")
    copyHint:SetPoint("TOPLEFT", 4, -2)
    copyHint:SetTextColor(0.85, 0.8, 0.55)
    local copyScroll = CreateFrame("ScrollFrame", nil, copyFrame, "UIPanelScrollFrameTemplate")
    copyScroll:SetPoint("TOPLEFT", 4, -18)
    copyScroll:SetPoint("BOTTOMRIGHT", -26, 4)
    local copyBox = CreateFrame("EditBox", nil, copyScroll)
    copyBox:SetMultiLine(true)
    copyBox:SetAutoFocus(true)
    copyBox:SetFontObject(ChatFontNormal)
    copyBox:SetWidth(460)
    copyBox:SetMaxLetters(100000)
    copyBox:SetScript("OnEscapePressed", function() app:HideCopyBox() end)
    copyBox:SetScript("OnEditFocusLost", function()
        if copyFrame:IsShown() then copyBox:HighlightText() end
    end)
    copyScroll:SetScrollChild(copyBox)
    self.copyFrame = copyFrame
    self.copyBox = copyBox

    local elapsed = 0
    frame:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed < 0.5 then return end
        elapsed = 0
        app:RefreshStatus()
    end)

    self.frame = frame
    tinsert(UISpecialFrames, "LibMultiplayerDebugFrame")
    self:RefreshStatus()
    self:RefreshFound()
    self:RefreshLobbies()
    self:RefreshTest()
    if DB.shown == false then frame:Hide() else frame:Show() end
end

function app:Show()
    DB.shown = true
    if self.frame then self.frame:Show() end
end

function app:Hide()
    DB.shown = false
    self:HideCopyBox()
    if self.frame then self.frame:Hide() end
end

function app:Toggle()
    if not self.frame then
        print("|cffff4040LMP|r window is unavailable")
        return
    end
    if self.frame:IsShown() then self:Hide() else self:Show() end
end

local FILTERS = {
    all = "all",
    guild = { "guild" },
    group = { "group" },
    friends = { "friends" },
    friend = { "friends" },
    battlenet = { "battlenet" },
    bnet = { "battlenet" },
    channel = { "channel" },
    chan = { "channel" },
}

local CASTS = {
    all = nil,
    guild = "GUILD",
    party = "PARTY",
    raid = "RAID",
    channel = "CHANNEL",
    chan = "CHANNEL",
}

local function slash(msg)
    if not DB then
        print("|cff88ccffLMP|r still loading")
        return
    end
    local cmd, rest = trim(msg):match("^(%S*)%s*(.*)$")
    cmd = (cmd or ""):lower()
    if cmd == "" or cmd == "show" or cmd == "toggle" then
        app:Toggle()
    elseif cmd == "help" then
        print("|cff88ccffLMP|r /lmp test    /lmp abort    /lmp reload")
        print("|cff88ccffLMP|r /lmp to <name>    /lmp send <text>    /lmp who")
        print("|cff88ccffLMP|r /lmp find all|guild|group|friends|bnet|channel")
        print("|cff88ccffLMP|r /lmp bc [guild|party|raid|channel] <text>")
        print("|cff88ccffLMP|r /lmp list [title]    /lmp announce    /lmp delist    /lmp join <id>    /lmp leave")
    elseif not session then
        print("|cffff4040LMP|r LibMultiplayer is not loaded")
    elseif cmd == "test" or cmd == "selftest" then
        if trim(rest) ~= "" then
            DB.target = trim(rest)
            if app.targetBox then app.targetBox:SetText(DB.target) end
            app.target, app.targetKey = nil, nil
        end
        app:StartTest()
        app:Show()
    elseif cmd == "abort" then
        app:AbortTest("aborted")
    elseif cmd == "reload" then
        app:ReloadNow()
    elseif cmd == "find" or cmd == "discover" then
        local where = FILTERS[(trim(rest):lower())] or "all"
        if rest == "" then where = "all" end
        app:Discover(where)
        app:Show()
    elseif cmd == "to" or cmd == "target" then
        DB.target = trim(rest)
        if app.targetBox then app.targetBox:SetText(DB.target) end
        app.target, app.targetKey = nil, nil
        app:Who()
    elseif cmd == "send" then
        app:Send(rest)
    elseif cmd == "bc" or cmd == "broadcast" then
        local first, tail = rest:match("^(%S+)%s*(.*)$")
        local key = first and first:lower() or ""
        if key == "guild" or key == "party" or key == "raid" or key == "channel" or key == "chan" then
            app:Broadcast(CASTS[key], tail)
        elseif key == "all" then
            app:Broadcast(nil, tail)
        else
            app:Broadcast(nil, rest)
        end
    elseif cmd == "list" then
        if trim(rest) ~= "" and app.titleBox then app.titleBox:SetText(trim(rest)) end
        app:ListLobby()
    elseif cmd == "announce" or cmd == "ad" then
        app:Announce()
    elseif cmd == "delist" then
        app:Delist()
    elseif cmd == "join" then
        app:Join(trim(rest))
    elseif cmd == "leave" then
        app:Leave()
    elseif cmd == "who" then
        if trim(rest) ~= "" then
            DB.target = trim(rest)
            if app.targetBox then app.targetBox:SetText(DB.target) end
            app.target, app.targetKey = nil, nil
        end
        app:Who()
    else
        print("|cff88ccffLMP|r unknown command. /lmp help")
    end
end

local function start()
    local lib = LibStub and LibStub("LibMultiplayer-1.0", true)
    if not lib then
        local ok = LoadAddOn("LibMultiplayer")
        lib = ok and LibStub and LibStub("LibMultiplayer-1.0", true) or nil
    end
    if not lib then
        print("|cffff4040LibMultiplayerDebug:|r could not load LibMultiplayer")
        return
    end
    local ok, result = pcall(lib.New, lib, {
        prefix = PREFIX,
        timeout = 90,
        backoff = 2,
        backoffFactor = 2,
        backoffMax = 30,
        blockInCombat = "auto",
        blockInInstance = "auto",
    })
    if not ok then
        print("|cffff4040LibMultiplayerDebug:|r " .. tostring(result))
        return
    end
    session = result
    session:OnMessage(function(player, payload)
        if app:OnTestMessage(player, payload) then return end
        log("message", describe(player) .. "  " .. payloadText(payload), 0.45, 1, 0.55)
    end)
    session:OnGap(function(player, seq)
        if suite.run and samePlayer(player, suite.run.partner) then
            suite.run.sawGap = true
        end
        log("gap", describe(player) .. " seq " .. tostring(seq), 1, 0.45, 0.3)
    end)
    session:OnBroadcast(function(player, payload, channel)
        if app:OnTestBroadcast(player, payload, channel) then return end
        log("heard", tostring(channel) .. "  " .. describe(player) .. "  " .. payloadText(payload), 1, 0.75, 0.4)
    end)
    session:OnLobbies(noteLobbies)
    session:OnJoinResult(function(id, accepted, reason)
        log("join", tostring(id) .. "  " .. (accepted and "accepted" or ("rejected " .. tostring(reason))), accepted and 0.7 or 1, accepted and 0.85 or 0.45, accepted and 1 or 0.3)
        app:OnTestJoinResult(id, accepted, reason)
    end)
    local resumePersist = type(DB.suite) == "table" and DB.suite.step == "persist" and DB.suite.id
    if resumePersist and type(DB.session) == "table" then
        local restored = session:Deserialize(DB.session)
        log("ready", restored and "restored session from saved variables" or "saved session was not restored", restored and 0.6 or 1, restored and 1 or 0.45, restored and 0.7 or 0.3)
    else
        DB.session = nil
    end
    session:EnableChannel(CHANNEL)
    log("ready", "prefix " .. PREFIX .. ", channel " .. CHANNEL, 0.6, 1, 0.7)
    app:Build()
    app:ResumeSuite()
    app:RefreshStatus()
end

SLASH_LIBMULTIPLAYERDEBUG1 = "/lmp"
SLASH_LIBMULTIPLAYERDEBUG2 = "/lmpdebug"
SlashCmdList.LIBMULTIPLAYERDEBUG = slash

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGOUT")
events:SetScript("OnEvent", function(_, event, name)
    if event == "PLAYER_LOGOUT" then
        local persist = (suite.run and suite.run.step == "persist") or (DB.suite and DB.suite.step == "persist")
        if persist and session then
            DB.session = session:Serialize()
        else
            DB.session = nil
        end
        return
    end
    if name ~= ADDON then return end
    events:UnregisterEvent("ADDON_LOADED")
    LibMultiplayerDebugDB = LibMultiplayerDebugDB or {}
    DB = LibMultiplayerDebugDB
    start()
end)

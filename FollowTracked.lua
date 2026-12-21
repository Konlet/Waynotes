local _, ns = ...

-- Follow the quest log's selected / super-tracked quest as a bottom-pinned
-- tracker row. Guide steps win when one matches; otherwise QuestieDB fills in.

local state = {
    questId = nil,
    done = nil,
    missingPin = false,
}

local function settingOn()
    return ns.db and ns.db.followTrackedQuest and true or false
end

local function markDirty()
    if ns.MarkTrackerDirty then
        ns.MarkTrackerDirty(true)
    elseif ns.RefreshTracker then
        ns.RefreshTracker(true)
    end
end

local function resolveQuestIdFromLogIndex(index)
    if type(index) ~= "number" or index < 1 then
        return nil
    end
    if C_QuestLog and C_QuestLog.GetQuestIDForLogIndex then
        local ok, qid = pcall(C_QuestLog.GetQuestIDForLogIndex, index)
        if ok and type(qid) == "number" and qid > 0 then
            return qid
        end
    end
    if C_QuestLog and C_QuestLog.GetInfo then
        local ok, info = pcall(C_QuestLog.GetInfo, index)
        if ok and type(info) == "table" and not info.isHeader and type(info.questID) == "number" and info.questID > 0 then
            return info.questID
        end
    end
    if GetQuestLogTitle then
        local _, _, _, isHeader, _, _, _, questID = GetQuestLogTitle(index)
        if not isHeader and type(questID) == "number" and questID > 0 then
            return questID
        end
    end
end

-- Only the super-tracked quest. Do not fall back to quest-log selection:
-- untracking clears super-track while the log often still has a row selected.
function ns.GetTrackedQuestId()
    if C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID then
        local ok, qid = pcall(C_SuperTrack.GetSuperTrackedQuestID)
        if ok and type(qid) == "number" and qid > 0 then
            return qid
        end
    end
    if GetSuperTrackedQuestID then
        local ok, qid = pcall(GetSuperTrackedQuestID)
        if ok and type(qid) == "number" and qid > 0 then
            return qid
        end
    end
end

local function questStillOn(questId)
    if type(questId) ~= "number" or questId <= 0 then
        return false
    end
    if C_QuestLog and C_QuestLog.IsOnQuest then
        local ok, on = pcall(C_QuestLog.IsOnQuest, questId)
        if ok and on then
            return true
        end
    end
    if IsOnQuest then
        local ok, on = pcall(IsOnQuest, questId)
        if ok and on then
            return true
        end
    end
    if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
        local ok, index = pcall(C_QuestLog.GetLogIndexForQuestID, questId)
        if ok and type(index) == "number" and index > 0 then
            return true
        end
    end
    -- Forever can miss IsOnQuest for logged quests; confirm with a log scan.
    if not GetNumQuestLogEntries or not GetQuestLogTitle then
        return false
    end
    local count = GetNumQuestLogEntries() or 0
    for index = 1, count do
        if resolveQuestIdFromLogIndex(index) == questId then
            return true
        end
    end
    return false
end

local function questName(questId)
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
        local ok, name = pcall(C_QuestLog.GetTitleForQuestID, questId)
        if ok and type(name) == "string" and name ~= "" then
            return name
        end
    end
    local facts = ns.QuestFacts and ns.QuestFacts(questId)
    if facts and type(facts.name) == "string" and facts.name ~= "" then
        return facts.name
    end
    return "Quest " .. tostring(questId)
end

local function worldPoint(pin)
    if not pin or type(pin.x) ~= "number" or type(pin.y) ~= "number" then
        return nil
    end
    if not ns.PinToPlayerWorld then
        return nil
    end
    local wx, wy, instance = ns.PinToPlayerWorld(pin.map, pin.x, pin.y, pin.zone)
    if type(wx) ~= "number" or type(wy) ~= "number" then
        return nil
    end
    return { wx = wx, wy = wy, instance = instance }
end

local function itemHasQuest(item, questId)
    if item.questId == questId then
        return true
    end
    if type(item.stepQuests) == "table" then
        for _, entry in ipairs(item.stepQuests) do
            if entry and entry.id == questId then
                return true
            end
        end
    end
    return false
end

local function itemLooksTurnIn(item)
    if type(item) ~= "table" then
        return false
    end
    if type(item.headline) == "string" and item.headline:find("Turn in", 1, true) then
        return true
    end
    return false
end

-- Hide the follow row when the tracker already shows this quest. After
-- objectives finish, keep showing follow unless a listed row is already the
-- turn-in (the kill/collect step can stay listed with auto-progress off).
local function alreadyListed(items, questId, stepIndex, done)
    if type(items) ~= "table" then
        return false
    end
    for _, item in ipairs(items) do
        if item and not item.moreSteps and not item.followTracked then
            local sameStep = type(stepIndex) == "number" and item.stepIndex == stepIndex
            if done then
                if sameStep or (itemHasQuest(item, questId) and itemLooksTurnIn(item)) then
                    return true
                end
            elseif sameStep or itemHasQuest(item, questId) then
                return true
            end
        end
    end
    return false
end

local function attachPin(item, pin)
    if not pin or type(pin.x) ~= "number" or type(pin.y) ~= "number" then
        return
    end
    local place = {
        map = pin.map,
        x = pin.x,
        y = pin.y,
        zone = pin.zone,
    }
    item.places = { place }
    item.place = place
    item.waypoint = worldPoint(pin)
    item.travel = nil
end

local function clearPin(item)
    if type(item) ~= "table" then
        return
    end
    item.places = nil
    item.place = nil
    item.waypoint = nil
    item.travel = nil
end

local function stepHasAuthoredPin(step)
    if type(step) ~= "table" then
        return false
    end
    if type(step.map) == "number" and type(step.x) == "number" and type(step.y) == "number" then
        return true
    end
    if type(step.pins) == "table" then
        for _, entry in ipairs(step.pins) do
            if type(entry) == "table" and type(entry.x) == "number" and type(entry.y) == "number" then
                return true
            end
        end
    end
    return false
end

local function makeGamePin(mapId, x, y)
    if type(mapId) ~= "number" or mapId <= 0 then
        return nil
    end
    if type(x) ~= "number" or type(y) ~= "number" then
        return nil
    end
    if x < 0 or y < 0 or (x <= 0 and y <= 0) then
        return nil
    end
    if x <= 1 and y <= 1 then
        x = x * 100
        y = y * 100
    end
    return {
        map = mapId,
        x = x,
        y = y,
        zone = ns.MapName and ns.MapName(mapId) or nil,
    }
end

local function isBroadMap(mapId)
    if not (C_Map and C_Map.GetMapInfo and type(mapId) == "number" and mapId > 0) then
        return false
    end
    local ok, info = pcall(C_Map.GetMapInfo, mapId)
    return ok and type(info) == "table" and type(info.mapType) == "number" and info.mapType <= 2
end

local function questPinOnMap(questId, mapId)
    if not (C_QuestLog and C_QuestLog.GetQuestsOnMap and type(mapId) == "number" and mapId > 0) then
        return nil
    end
    local ok, quests = pcall(C_QuestLog.GetQuestsOnMap, mapId)
    if not ok or type(quests) ~= "table" then
        return nil
    end
    for _, info in ipairs(quests) do
        if type(info) == "table" and info.questID == questId and not info.isQuestStart then
            local pin = makeGamePin(info.mapID or mapId, info.x, info.y)
            if pin then
                return pin
            end
        end
    end
end

-- Read Blizzard's own objective/turn-in waypoint for this quest without
-- mutating the world map's POI map selection.
local function gameQuestPin(questId, done)
    local broadPin
    if C_QuestLog and C_QuestLog.GetNextWaypoint then
        local ok, mapId, x, y = pcall(C_QuestLog.GetNextWaypoint, questId)
        if ok then
            local pin = makeGamePin(mapId, x, y)
            if pin then
                if not isBroadMap(mapId) then
                    return pin
                end
                broadPin = pin
            end
        end
    end
    local playerMap
    if C_Map and C_Map.GetBestMapForUnit then
        local ok, mapId = pcall(C_Map.GetBestMapForUnit, "player")
        if ok and type(mapId) == "number" and mapId > 0 then
            playerMap = mapId
        end
    end
    if playerMap and C_QuestLog and C_QuestLog.GetNextWaypointForMap then
        local ok, x, y = pcall(C_QuestLog.GetNextWaypointForMap, questId, playerMap)
        if ok then
            local pin = makeGamePin(playerMap, x, y)
            if pin then
                return pin
            end
        end
    end
    local poiMap
    if C_QuestLog and C_QuestLog.GetMapForQuestPOIs then
        local ok, mapId = pcall(C_QuestLog.GetMapForQuestPOIs)
        if ok and type(mapId) == "number" and mapId > 0 then
            poiMap = mapId
        end
    end
    if playerMap then
        local pin = questPinOnMap(questId, playerMap)
        if pin then
            return pin
        end
    end
    if poiMap and poiMap ~= playerMap then
        local pin = questPinOnMap(questId, poiMap)
        if pin then
            return pin
        end
    end
    if QuestPOIGetIconInfo then
        local ok, completed, x, y = pcall(QuestPOIGetIconInfo, questId)
        if ok and (done or not completed) then
            local pin = makeGamePin(poiMap or playerMap, x, y)
            if pin then
                return pin
            end
        end
    end
    return broadPin
end

-- Incomplete: curated guide objective pin, QuestieDB objective pin, then the
-- game's own waypoint/POI. Never fall back to the quest giver (usually turn-in)
-- while objectives are still open.
local function attachFollowPin(item, questId, step)
    local done = ns.QuestObjectivesDone and ns.QuestObjectivesDone(questId)
    local facts = ns.QuestFacts and ns.QuestFacts(questId)
    if done then
        if step and step.when == "complete" and stepHasAuthoredPin(step) and item.places and #item.places > 0 then
            return
        end
        local pin = (facts and facts.turnInPin)
            or gameQuestPin(questId, true)
            or (facts and facts.pin)
        if pin then
            attachPin(item, pin)
        else
            clearPin(item)
        end
        return
    end
    if step and (step.when == "objectives" or step.when == nil) and stepHasAuthoredPin(step) and item.places and #item.places > 0 then
        return
    end
    local pin = (facts and facts.objectivePin) or gameQuestPin(questId, false)
    if pin then
        attachPin(item, pin)
    else
        clearPin(item)
    end
end

local function syntheticItem(questId)
    local done = ns.QuestObjectivesDone and ns.QuestObjectivesDone(questId)
    local facts = ns.QuestFacts and ns.QuestFacts(questId)
    local name = questName(questId)
    local headline
    if done then
        headline = "Turn in: " .. name
    else
        headline = name
    end
    local details = {}
    local lines = ns.QuestLogObjectiveLines and ns.QuestLogObjectiveLines(questId)
    if type(lines) == "table" then
        for _, line in ipairs(lines) do
            details[#details + 1] = line
        end
    end
    if #details == 0 and facts and type(facts.lines) == "table" then
        for _, line in ipairs(facts.lines) do
            details[#details + 1] = line
        end
    end
    if #details == 0 then
        if done then
            details[1] = "Ready to turn in."
        elseif facts and facts.giver and facts.giver.name then
            details[1] = "From " .. facts.giver.name
        end
    end
    local item = {
        number = 0,
        headline = headline,
        details = details,
        actions = {},
        names = {},
        quests = { name },
        stepQuests = {
            {
                id = questId,
                name = name,
                on = true,
            },
        },
        questId = questId,
        questName = name,
        sticky = true,
        followTracked = true,
        -- Hermes reads this: leave quest icons to Questie on the compass.
        skipCompass = true,
    }
    if facts then
        if facts.giver and facts.giver.name then
            item.names[#item.names + 1] = facts.giver.name
        end
        if facts.turnIn and facts.turnIn.name then
            item.names[#item.names + 1] = facts.turnIn.name
        end
    end
    attachFollowPin(item, questId, nil)
    return item
end

local function guideItem(questId, step)
    if type(step) ~= "table" or not ns.BuildGuideObjectiveItem then
        return nil
    end
    local item = ns.BuildGuideObjectiveItem(step)
    if type(item) ~= "table" then
        return nil
    end
    item.sticky = true
    item.followTracked = true
    item.skipCompass = true
    item.questId = item.questId or questId
    if not item.questName then
        item.questName = questName(questId)
    end
    -- Guide stickies often own one board (objective = N or a single LOOT detail)
    -- for routing. Following the quest from the log should still show every
    -- unfinished objective (Badlands Reagent Run: gizzard + fang + shard).
    if ns.QuestLogObjectiveLines then
        local lines = ns.QuestLogObjectiveLines(questId)
        local shown = type(item.details) == "table" and #item.details or 0
        if type(lines) == "table" and #lines > shown then
            item.details = lines
            if step.objective or #lines > 1 then
                item.headline = questName(questId)
            end
        end
    end
    attachFollowPin(item, questId, step)
    return item
end

function ns.FollowTrackedIsActive()
    if not settingOn() then
        return false
    end
    local questId = ns.GetTrackedQuestId()
    return questId and questStillOn(questId) and true or false
end

function ns.AppendFollowTrackedObjective(items)
    if type(items) ~= "table" or not settingOn() then
        state.missingPin = false
        return items
    end
    local questId = ns.GetTrackedQuestId()
    state.questId = questId
    if not questId or not questStillOn(questId) then
        state.missingPin = false
        return items
    end
    local done = ns.QuestObjectivesDone and ns.QuestObjectivesDone(questId)
    state.done = done and true or false
    local step = ns.FindGuideStepForQuest and ns.FindGuideStepForQuest(questId)
    local stepIndex = step and step.index
    if alreadyListed(items, questId, stepIndex, done) then
        state.missingPin = false
        return items
    end
    -- Objectives finished but no turn-in guide step: still switch the pin.
    if done and (not step or step.when ~= "complete") then
        step = nil
    end
    local item = guideItem(questId, step) or syntheticItem(questId)
    if not item then
        state.missingPin = false
        return items
    end
    state.missingPin = not (item.places and #item.places > 0)
    -- Keep above the "More steps..." chrome so the pin is the last content row.
    local moreIndex
    for index, entry in ipairs(items) do
        if entry and entry.moreSteps then
            moreIndex = index
            break
        end
    end
    if moreIndex then
        table.insert(items, moreIndex, item)
    else
        items[#items + 1] = item
    end
    return items
end

local function noteTrackedQuest()
    if not settingOn() then
        if state.questId ~= nil or state.done ~= nil then
            state.questId = nil
            state.done = nil
            markDirty()
        end
        return
    end
    local questId = ns.GetTrackedQuestId()
    if not questId or not questStillOn(questId) then
        questId = nil
    end
    local done = questId and ns.QuestObjectivesDone and ns.QuestObjectivesDone(questId) and true or false
    if questId ~= state.questId or done ~= state.done then
        state.questId = questId
        state.done = done
        markDirty()
    end
end

do
    local watcher = CreateFrame("Frame")
    watcher:RegisterEvent("PLAYER_LOGIN")
    watcher:RegisterEvent("PLAYER_ENTERING_WORLD")
    watcher:RegisterEvent("QUEST_LOG_UPDATE")
    watcher:RegisterEvent("QUEST_ACCEPTED")
    watcher:RegisterEvent("QUEST_TURNED_IN")
    watcher:RegisterEvent("QUEST_REMOVED")
    pcall(watcher.RegisterEvent, watcher, "QUEST_COMPLETE")
    pcall(watcher.RegisterEvent, watcher, "QUEST_WATCH_UPDATE")
    watcher:RegisterEvent("UNIT_QUEST_LOG_CHANGED")
    pcall(watcher.RegisterEvent, watcher, "SUPER_TRACKING_CHANGED")
    pcall(watcher.RegisterEvent, watcher, "QUEST_POI_UPDATE")
    local elapsed = 0
    watcher:SetScript("OnEvent", function(_, event, unit)
        if event == "UNIT_QUEST_LOG_CHANGED" and unit ~= "player" then
            return
        end
        if event == "QUEST_POI_UPDATE" then
            -- The game swaps the objective POI for the turn-in when the quest
            -- becomes ready. Rebuild even if the done flag has not flipped yet.
            if settingOn() and state.questId then
                state.missingPin = false
                markDirty()
            end
            return
        end
        noteTrackedQuest()
    end)
    watcher:SetScript("OnUpdate", function(_, delta)
        if not settingOn() then
            elapsed = 0
            return
        end
        elapsed = elapsed + (delta or 0)
        if elapsed < 0.35 then
            return
        end
        elapsed = 0
        noteTrackedQuest()
    end)
end

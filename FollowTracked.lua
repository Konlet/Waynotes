local _, ns = ...

-- Follow the quest log's selected / super-tracked quest as a bottom-pinned
-- tracker row. Guide steps win when one matches; otherwise QuestieDB fills in.

local state = {
    questId = nil,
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

local function alreadyListed(items, questId, stepIndex)
    if type(items) ~= "table" then
        return false
    end
    for _, item in ipairs(items) do
        if item and not item.moreSteps and not item.followTracked then
            if type(stepIndex) == "number" and item.stepIndex == stepIndex then
                return true
            end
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
        if done then
            attachPin(item, facts.turnInPin or facts.pin)
        else
            attachPin(item, facts.pin or facts.turnInPin)
        end
    end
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
    if (not item.places or #item.places == 0) and ns.QuestFacts then
        local facts = ns.QuestFacts(questId)
        if facts then
            local done = ns.QuestObjectivesDone and ns.QuestObjectivesDone(questId)
            if done then
                attachPin(item, facts.turnInPin or facts.pin)
            else
                attachPin(item, facts.pin or facts.turnInPin)
            end
        end
    end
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
        return items
    end
    local questId = ns.GetTrackedQuestId()
    state.questId = questId
    if not questId or not questStillOn(questId) then
        return items
    end
    local step = ns.FindGuideStepForQuest and ns.FindGuideStepForQuest(questId)
    local stepIndex = step and step.index
    if alreadyListed(items, questId, stepIndex) then
        return items
    end
    local item = guideItem(questId, step) or syntheticItem(questId)
    if not item then
        return items
    end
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
        if state.questId ~= nil then
            state.questId = nil
            markDirty()
        end
        return
    end
    local questId = ns.GetTrackedQuestId()
    if not questId or not questStillOn(questId) then
        questId = nil
    end
    if questId ~= state.questId then
        state.questId = questId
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
    watcher:RegisterEvent("UNIT_QUEST_LOG_CHANGED")
    pcall(watcher.RegisterEvent, watcher, "SUPER_TRACKING_CHANGED")
    pcall(watcher.RegisterEvent, watcher, "QUEST_WATCH_UPDATE")
    local elapsed = 0
    watcher:SetScript("OnEvent", function(_, event, unit)
        if event == "UNIT_QUEST_LOG_CHANGED" and unit ~= "player" then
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

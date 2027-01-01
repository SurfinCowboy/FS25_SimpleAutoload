-- Simple Autoload: which mod works a trailer when Universal Autoload (UAL) is in the game too.
--
-- A trailer's load lives on the server, so two autoload mods can not work the same trailer: both would pick up the same
-- bale, and U and Insert would do two things. So each trailer has one owner, decided on the server and sent to every
-- player (SaSpec's streams):
--   UAL not in the game, or not on this trailer        this mod (nothing to choose, no switch key)
--   UAL switched off for this kind of trailer          this mod (UAL's own "enable autoload" box in the shop, or no
--                                                      UAL settings for the trailer)
--   both could work it                                 UAL, until a player presses the switch key (Ctrl+U); the choice
--                                                      is saved with the trailer (SaSave, #simple)
--
-- How UAL is kept off a trailer: UAL has its own off switch per trailer, the field autoloadDisabled on its table. With
-- it on, UAL makes no keys and does not load, unload or collect [read 2026-12-24, UAL 1.0.2.9]. This file only sets and
-- clears that field, and asks UAL to forget things that are no longer on the deck through the function UAL gives the
-- vehicle for that. None of UAL's code is copied.
--
-- The switch only works on an empty trailer with its belts off, so neither mod is ever handed the other one's load.

SaOwner = SaOwner or {}

-- UAL forgets a thing it lists as "beside the trailer" when that is farther away than this (metres), when the trailer
-- goes back to UAL.
SaOwner.FORGET_DISTANCE = 20

-- UAL's table on this trailer, or nil when UAL is not in the game or does not work this trailer at all.
function SaOwner.ual(vehicle)
    local ual = rawget(vehicle, "spec_universalAutoload")
    if type(ual) ~= "table" or ual.isAutoloadAvailable ~= true then
        return nil
    end
    return ual
end

-- UAL's list of things to load the moment they touch the deck. UAL works through it without looking at its off switch,
-- opening the belts first, and puts anything "mounted" on it, which everything this mod holds is. So while the trailer
-- is ours UAL gets a list that stays empty whatever is put in, and an ordinary empty one when it goes back.
SaOwner.CLOSED_LIST = SaOwner.CLOSED_LIST or setmetatable({}, { __newindex = function() end })

-- Set or clear UAL's off switch on this trailer. ualOffByUs remembers that it was this mod that set it, so a trailer
-- whose UAL was switched off by a player is told apart (that one is never switched on from here).
function SaOwner.setUalOff(vehicle, off)
    local spec, ual = SaSpec.get(vehicle), SaOwner.ual(vehicle)
    if spec == nil or ual == nil then
        return
    end
    if off then
        ual.autoloadDisabled = true
        spec.ualOffByUs = true
        SaOwner.closeUalList(ual)
    elseif spec.ualOffByUs == true then
        ual.autoloadDisabled = false
        spec.ualOffByUs = false
        if rawget(ual, "autoLoadingObjects") == SaOwner.CLOSED_LIST then
            ual.autoLoadingObjects = {}
        end
    end
end

function SaOwner.closeUalList(ual)
    if type(rawget(ual, "autoLoadingObjects")) == "table" then
        ual.autoLoadingObjects = SaOwner.CLOSED_LIST
    end
end

-- Whether this mod has something on the trailer: held, given to the belts, or waiting from the savegame.
function SaOwner.hasOwnLoad(vehicle)
    local spec = SaSpec.get(vehicle)
    return next(spec.held) ~= nil
        or (type(spec.pendingHeld) == "table" and #spec.pendingHeld > 0)
        or (type(spec.pendingStrapped) == "table" and #spec.pendingStrapped > 0)
        or (SaBelts ~= nil and SaBelts.hasStrapped(vehicle))
end

-- Server, from SaSpec.evaluate: true when this mod works the trailer. qualifies: whether the trailer is one this mod
-- can work at all (SaArea.qualifies).
function SaOwner.decide(vehicle, qualifies)
    local spec, ual = SaSpec.get(vehicle), SaOwner.ual(vehicle)
    if ual == nil or not qualifies then
        SaOwner.setUalOff(vehicle, false)
        spec.switchable = false
        return qualifies == true
    end
    if ual.autoloadDisabled == true and spec.ualOffByUs ~= true then
        spec.switchable = false
        SaOwner.closeUalList(ual)
        return true
    end
    -- (a load of ours in a savegame made while UAL was not in the game: the trailer stays ours, or the load would
    -- come off it)
    if spec.simpleChosen ~= true and SaOwner.hasOwnLoad(vehicle) then
        spec.simpleChosen = true
        SaConfig.log("%s: holds a Simple Autoload load, so it stays with Simple Autoload", tostring(vehicle:getName()))
    end
    spec.switchable = true
    SaOwner.setUalOff(vehicle, spec.simpleChosen == true)
    return spec.simpleChosen == true
end

-- What UAL is in the middle of on this trailer, or nil. (Each of these makes UAL do something later, even switched off.)
function SaOwner.ualBusy(vehicle)
    local ual = SaOwner.ual(vehicle)
    if ual == nil then
        return nil
    end
    for _, name in ipairs({ "autoCollectionMode", "baleCollectionModeDeactivated", "aiLoadingActive", "isLoading",
        "isUnloading", "doPostLoadDelay", "palletsRemovedFromPhysics", "needsBeltResetAfterSave" }) do
        if ual[name] == true then
            return "UAL: " .. name
        end
    end
    if type(ual.ridingObjects) == "table" and next(ual.ridingObjects) ~= nil then
        return "UAL: pallets riding"
    end
    -- (logs: this mod's own look at the deck does not see them)
    for object in pairs(type(ual.loadedObjects) == "table" and ual.loadedObjects or {}) do
        if type(object) == "table" and object.isSplitShape then
            return "UAL: logs on the trailer"
        end
    end
    return nil
end

-- Why the trailer can not be switched now, or nil. The deck itself is looked at in SaOwner.switch.
function SaOwner.busy(vehicle)
    if SaOwner.hasOwnLoad(vehicle) then
        return "holds a load"
    end
    if SaUnload.isShown(vehicle) then
        return "unload outline shown"
    end
    if SaBelts ~= nil and SaBelts.anyFastened(vehicle) then
        return "belts fastened"
    end
    return SaOwner.ualBusy(vehicle)
end

-- The trailer goes back to UAL with an empty deck: UAL drops what it still lists. (A thing this mod held was linked to
-- the trailer, and the game may not have told UAL's boxes that it left.)
function SaOwner.tidyUal(vehicle)
    local ual = SaOwner.ual(vehicle)
    if ual == nil then
        return
    end
    local function forget(list, functionName, test)
        if type(list) ~= "table" or type(vehicle[functionName]) ~= "function" then
            return 0
        end
        local gone = {}
        for object in pairs(list) do
            if test == nil or test(object) then
                gone[#gone + 1] = object
            end
        end
        for _, object in ipairs(gone) do
            vehicle[functionName](vehicle, object)
        end
        return #gone
    end
    local x, _, z = getWorldTranslation(vehicle.rootNode)
    local loaded = forget(ual.loadedObjects, "ualOnDeleteLoadedObject_Callback")
    local beside = forget(ual.availableObjects, "ualOnDeleteAvailableObject_Callback", function(object)
        local node = not object.isDeleted and SaLoadObject.nodeOf(object) or nil
        if node == nil or not entityExists(node) then
            return true
        end
        local ox, _, oz = getWorldTranslation(node)
        return (ox - x) ^ 2 + (oz - z) ^ 2 > SaOwner.FORGET_DISTANCE ^ 2
    end)
    if loaded + beside > 0 then
        SaConfig.log("%s: UAL told to forget %d item(s) on the deck and %d beside it that are gone",
            tostring(vehicle:getName()), loaded, beside)
    end
end

-- One line for the log: which mod has the trailer, and whether UAL agrees (its off switch, and how many keys it has).
function SaOwner.describe(vehicle)
    local spec, ual = SaSpec.get(vehicle), SaOwner.ual(vehicle)
    if ual == nil then
        return "UAL is not on this trailer"
    end
    local keys = 0
    for _ in pairs(type(ual.actionEvents) == "table" and ual.actionEvents or {}) do
        keys = keys + 1
    end
    return string.format("worked by %s; switch key %s; UAL's off switch %s%s, UAL keys %d", spec.available
        and "Simple Autoload" or "UAL", spec.switchable and "yes" or "no", ual.autoloadDisabled and "on" or "off",
        spec.ualOffByUs and " (set by this mod)" or "", keys)
end

-- Who may press the switch key in multiplayer (server). The trailer's own farm has been checked already
-- (SaActionEvent.runOnServer). connection: the player who pressed, or nil when that player is on this machine.
function SaOwner.maySwitch(connection)
    return true
end

-- Server, the switch key: hand the trailer to the other mod. Returns true or false, and the text key to show.
function SaOwner.switch(vehicle, how)
    local spec = SaSpec.get(vehicle)
    local name = tostring(vehicle:getName())
    if spec == nil or not vehicle.isServer or spec.switchable ~= true then
        return false, "sa_noticeNotAvailable"
    end
    local toSimple = spec.simpleChosen ~= true
    local why = SaOwner.busy(vehicle)
    -- (the deck is looked at in this mod's own area: known already when it is ours, worked out below when it is not)
    if why == nil and not toSimple and spec.area and #SaPickup.foreignOnDeck(vehicle) > 0 then
        why = "something on the deck"
    end
    if why ~= nil then
        SaConfig.log("%s: not switched: %s (%s)", name, why, how or "direct call")
        return false, "sa_noticeSwitchEmpty"
    end
    if not toSimple then
        SaSpec.setPickup(vehicle, false, "switched to UAL")
        spec.simpleChosen = false
        SaSpec.evaluate(vehicle)
        SaOwner.tidyUal(vehicle)
        SaConfig.log("%s: now worked by Universal Autoload (%s)", name, how or "direct call")
        return true, "sa_noticeNowUal"
    end
    spec.simpleChosen = true
    SaSpec.evaluate(vehicle)
    local refused = nil
    if not spec.available or not spec.area then
        why, refused = tostring(spec.reason), "sa_noticeNotAvailable"
    elseif #SaPickup.foreignOnDeck(vehicle) > 0 then
        why, refused = "something on the deck", "sa_noticeSwitchEmpty"
    end
    if refused ~= nil then
        spec.areaPending = false
        spec.simpleChosen = false
        SaSpec.evaluate(vehicle)
        SaConfig.log("%s: not switched: %s (%s)", name, why, how or "direct call")
        return false, refused
    end
    SaConfig.log("%s: now worked by Simple Autoload (%s)", name, how or "direct call")
    return true, "sa_noticeNowSimple"
end

-- The two facts every player's machine needs (SaSpec's streams; written and read in the same order).
function SaOwner.writeStream(streamId, spec)
    streamWriteBool(streamId, spec.switchable == true)
    streamWriteBool(streamId, spec.simpleChosen == true)
end

-- Returns true when something changed (the keys are made again then).
function SaOwner.readStream(streamId, vehicle)
    local spec = SaSpec.get(vehicle)
    local switchable, simpleChosen = streamReadBool(streamId), streamReadBool(streamId)
    local changed = spec.switchable ~= switchable or spec.simpleChosen ~= simpleChosen
    spec.switchable, spec.simpleChosen = switchable, simpleChosen
    if switchable then
        -- (UAL makes its keys on this machine from its own copy of the off switch)
        SaOwner.setUalOff(vehicle, simpleChosen)
    end
    return changed
end

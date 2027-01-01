-- Simple Autoload: the specialization added to every vehicle type with tension belts (SimpleAutoload.lua puts it
-- there). It passes the game's events on, owns the keys and the network streams, and offers the trailer functions
-- (BUILD_PLAN 5.4). The work itself is in the other Sa... tables.
--
-- How saReload reaches this file: the game calls an event listener by looking it up on this table each time
-- (SpecializationUtil.raiseEvent: spec[eventName](vehicle, ...)), so a new onUpdate takes effect at once. The trailer
-- functions are different: the game copies them onto each vehicle when it is made, so each one is a single line that
-- calls on into this table, and the real work in the function it calls is what a reload replaces.

SaSpec = SaSpec or {}

-- The name of this specialization's own table on a vehicle. [read 2026-11-13: SpecializationUtil.
-- createSpecializationEnvironments makes "spec_" .. name for each specialization; ours is added as
-- modName .. ".simpleAutoload" (SimpleAutoload.injectSpecialization)]
SaSpec.SPEC_KEY = "spec_" .. tostring(SaConfig.MOD_NAME) .. ".simpleAutoload"

-- Everything this mod knows about one trailer (BUILD_PLAN 5.2). Every field is set here, with false for "nothing
-- yet", never left out: the game makes this table so that a field it does not have is looked up on the vehicle
-- itself, and the vehicle has fields with some of these names.
local function newState(spec)
    spec.available = false
    spec.reason = false        -- why available is true or false, as the log line words it
    spec.trailerKind = false   -- the trailer-kind key (SaArea.kindKey)
    spec.area = false
    spec.pickup = false
    spec.filter = false
    spec.unloadFilter = false
    -- (step 4: starts as the default, round bales on end; the orientation key, step 5, switches it per trailer)
    spec.roundOnEnd = SaConfig.ROUND_BALES_ON_END == true
    spec.held = {}
    spec.levels = {}
    spec.stack = false
    spec.kind = false          -- what is being loaded right now (pallet or bale), from step 4
    spec.fillType = false
    spec.ring = false          -- server: the loading boxes while pickup is on (SaRing, step 5)
    spec.full = false          -- server: pickup switched itself off because nothing it saw fits (saIsFull, step 5)
    spec.foreign = false       -- server: things on the deck the mod does not hold, last seen by the pickup (step 5)
    spec.foreignCount = 0
    spec.trainFront = false    -- server: the nose of the train, measured once per train (SaRing.trainFront)
    spec.unload = false         -- (step 7) the unload outline while shown: { place, custom, blocked }; false when not
    spec.unloadPlace = false    -- (step 7) the place last used on this trailer (index into SaUnload.PLACE_NAMES)
    spec.unloadOnly = false     -- (step 7, dev: saDropTest) unload only this one thing
    spec.keysForLoad = false    -- (step 7) a player's machine: whether the keys were made with something held
    -- (step 8) what the mod let go to the belts, with its place: object -> { slot, lx, ly, lz, settled } (weak keys,
    -- so a sold pallet drops out); a fastening waiting for its load to settle; strapped entries from the savegame
    spec.strapped = setmetatable({}, { __mode = "k" })
    spec.beltWait = false
    spec.beltRedraw = false     -- every machine: ms until the closed belts are drawn again (SaBelts.queueRedraw)
    spec.pendingStrapped = false
    spec.strappedSaved = 0
    spec.restoredStrapped = 0
    spec.pendingHeld = false    -- server: held entries read from the savegame, not yet held again (SaSave, step 6)
    spec.savedPickup = false    -- server: pickup was on when saved; switched on once the load is held again (step 6)
    spec.savedArea = false      -- server: the area saved with the load (a changed area lets the load come back loose)
    spec.restoreSorted = false
    spec.restoreCounts = false
    spec.restoreReset = false
    spec.clientPending = {}    -- a player's machine: held objects it was told about but does not have yet (SaHold)
    spec.adjust = false        -- a player's machine: the loading area editor is open on this trailer (SaAdjust)
    spec.areaStale = false     -- server: its kind has a new area, but this trailer keeps the old one under its load
    spec.areaPending = false   -- server: the area can only come from detection, which waits for physics (step 3)
    spec.detectTries = 0       -- server: detection tries so far while pending
    spec.timers = {}
    spec.applied = {}          -- what each key was last set to (applyKey)
    spec.actionEvents = spec.actionEvents or {}
    -- (SaOwner, with Universal Autoload in the game too)
    spec.switchable = false    -- both mods could work this trailer, so the switch key is there
    spec.simpleChosen = false  -- a player gave this trailer to Simple Autoload (saved with the trailer)
    spec.ualOffByUs = false    -- UAL's off switch on this trailer was set by this mod
    spec.saStopped = false     -- an error in this trailer's update: its autoload stands still (SaSpec.guard)
end

-- The one way to reach a trailer's state. nil for a vehicle without this specialization.
function SaSpec.get(vehicle)
    if vehicle == nil then
        return nil
    end
    return rawget(vehicle, SaSpec.SPEC_KEY) or rawget(vehicle, "saSpec")
end

-- ---------------------------------------------------------------------------------------------------------
-- Registration (the game calls these once, when it builds the vehicle types)

function SaSpec.prerequisitesPresent(specializations)
    return SpecializationUtil.hasSpecialization(TensionBelts, specializations)
end

-- (step 6) The game calls this once per game start, after it made the vehicle savegame schema (Vehicle.init, then
-- initSpecializations [read 2026-12-12, MPLoadingScreen]): the paths for a held load. Needs a restart.
function SaSpec.initSpecialization()
    if SaSave ~= nil then
        SaSave.registerPaths()
    end
end

-- (step 6) The game saves the trailer (Vehicle:saveToXMLFile calls each specialization's saveToXMLFile with its own
-- key; looked up on this table when it saves, so saReload picks up changes).
function SaSpec:saveToXMLFile(xmlFile, key, usedModNames)
    -- (guarded: an error here would stop the game half way through writing everybody's savegame)
    SaSpec.guard(self, "saving (this trailer's load may be missing from this save)", SaSave.save, self, xmlFile, key)
end

-- Run fn(...); if it fails, write one line with the error and its file and line, and carry on. Returns true when it
-- worked. Only for the places where an error would hurt the game itself: every frame, a save, a delete.
function SaSpec.guard(vehicle, what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        SaConfig.log("ERROR: %s: %s failed: %s", tostring(vehicle.configFileName), what, tostring(err))
    end
    return ok
end

function SaSpec.registerFunctions(vehicleType)
    SpecializationUtil.registerFunction(vehicleType, "saIsAvailable", SaSpec.fnIsAvailable)
    SpecializationUtil.registerFunction(vehicleType, "saSetPickup", SaSpec.fnSetPickup)
    SpecializationUtil.registerFunction(vehicleType, "saGetPickup", SaSpec.fnGetPickup)
    -- (step 4: the read-only answers of BUILD_PLAN 5.4; new functions need a restart, grouped with step 4's)
    SpecializationUtil.registerFunction(vehicleType, "saIsEmpty", SaSpec.fnIsEmpty)
    SpecializationUtil.registerFunction(vehicleType, "saGetLoadedObjects", SaSpec.fnGetLoadedObjects)
    SpecializationUtil.registerFunction(vehicleType, "saHasLoadedBales", SaSpec.fnHasLoadedBales)
    SpecializationUtil.registerFunction(vehicleType, "saGetLoadCount", SaSpec.fnGetLoadCount)
    -- (step 5; new functions need a restart)
    SpecializationUtil.registerFunction(vehicleType, "saIsFull", SaSpec.fnIsFull)
    SpecializationUtil.registerFunction(vehicleType, "saSetFilter", SaSpec.fnSetFilter)
    -- (step 7: unloading, for Courseplay and AutoDrive (step 11) and the dev commands; server only, each returns
    -- true or false and the text key of the reason. New functions need a restart.)
    SpecializationUtil.registerFunction(vehicleType, "saStartUnload", SaSpec.fnStartUnload)
    SpecializationUtil.registerFunction(vehicleType, "saSetUnloadPlace", SaSpec.fnSetUnloadPlace)
    SpecializationUtil.registerFunction(vehicleType, "saSetUnloadPose", SaSpec.fnSetUnloadPose)
    SpecializationUtil.registerFunction(vehicleType, "saCommitUnload", SaSpec.fnCommitUnload)
    SpecializationUtil.registerFunction(vehicleType, "saCancel", SaSpec.fnCancel)
    SpecializationUtil.registerFunction(vehicleType, "saIsUnloading", SaSpec.fnIsUnloading)
end

-- (step 4, new, as the base game's AutoLoader does [read 2026-12-07]: when the game takes the trailer out of physics
-- or puts it back, everything held goes with it. Overrides need a restart; the work is in SaHold, looked up when called.)
function SaSpec.registerOverwrittenFunctions(vehicleType)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "addToPhysics", SaSpec.overAddToPhysics)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "removeFromPhysics", SaSpec.overRemoveFromPhysics)
    -- (step 8: the belts and the fill bar; the work is in SaBelts, looked up when called. TensionBelts registers
    -- these before any overwrite is made: the game registers every specialization's functions first, then the
    -- overwrites [read 2026-12-14, TypeManager.lua])
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "setTensionBeltsActive", SaSpec.overSetTensionBeltsActive)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "lockTensionBeltObject", SaSpec.overLockTensionBeltObject)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "getFillLevelInformation", SaSpec.overGetFillLevelInformation)
end

function SaSpec.overSetTensionBeltsActive(self, superFunc, isActive, beltId, noEventSend, playSound)
    if SaBelts == nil then
        return superFunc(self, isActive, beltId, noEventSend, playSound)
    end
    return SaBelts.overSetActive(self, superFunc, isActive, beltId, noEventSend, playSound)
end

function SaSpec.overLockTensionBeltObject(self, superFunc, objectId, objectsToJointTable, isDynamic, jointNode, object)
    if SaBelts == nil then
        return superFunc(self, objectId, objectsToJointTable, isDynamic, jointNode, object)
    end
    return SaBelts.overLock(self, superFunc, objectId, objectsToJointTable, isDynamic, jointNode, object)
end

function SaSpec.overGetFillLevelInformation(self, superFunc, display)
    superFunc(self, display)
    if SaBelts ~= nil then
        SaBelts.addFillLevels(self, display)
    end
end

function SaSpec.overAddToPhysics(self, superFunc)
    if not superFunc(self) then
        return false
    end
    SaHold.onTrailerAddToPhysics(self)
    return true
end

function SaSpec.overRemoveFromPhysics(self, superFunc)
    local result = superFunc(self)
    SaHold.onTrailerRemoveFromPhysics(self)
    return result
end

-- (every listener the next steps need is registered now, so those steps do not need a restart for it. onLoadEnd
-- was added in step 3: it needs a restart, grouped with step 2's)
function SaSpec.registerEventListeners(vehicleType)
    for _, name in ipairs({ "onLoad", "onPostLoad", "onLoadEnd", "onDelete", "onUpdate", "onDraw",
        "onPreRegisterActionEvents", "onRegisterActionEvents", "onReadStream", "onWriteStream", "onReadUpdateStream", "onWriteUpdateStream" }) do
        SpecializationUtil.registerEventListener(vehicleType, name, SaSpec)
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- The trailer functions (BUILD_PLAN 5.4): one line each, see the top of the file

function SaSpec.fnIsAvailable(self)
    return SaSpec.isAvailable(self)
end

function SaSpec.fnSetPickup(self, on)
    return SaSpec.setPickup(self, on)
end

function SaSpec.fnGetPickup(self)
    return SaSpec.getPickup(self)
end

function SaSpec.fnIsEmpty(self)
    return SaHold.count(self) == 0
end

function SaSpec.fnGetLoadedObjects(self)
    return SaHold.list(self)
end

function SaSpec.fnHasLoadedBales(self)
    return SaHold.hasBales(self)
end

function SaSpec.fnGetLoadCount(self)
    return SaHold.count(self)
end

-- (step 5) true once the pickup has switched itself off because nothing it saw fits; false again when anything is
-- let go or the pickup is switched on. Server only (a player's machine always answers false).
function SaSpec.fnIsFull(self)
    local spec = SaSpec.get(self)
    return spec ~= nil and spec.full == true
end

-- (step 5) the pickup filter: a fill type index, or nil for any. Server only.
function SaSpec.fnSetFilter(self, fillTypeIndex)
    return SaPickup.setFilter(self, fillTypeIndex, "saSetFilter")
end

-- (step 7) Show the unload outline (the place last used, left the first time); if it is shown, the next place.
function SaSpec.fnStartUnload(self)
    return SaUnload.press(self, "saStartUnload")
end

-- (step 7) Show the outline at a named place: "left", "right", "rear" or "deck".
function SaSpec.fnSetUnloadPlace(self, name)
    for index, placeName in ipairs(SaUnload.PLACE_NAMES) do
        if placeName == name then
            return SaUnload.setPlace(self, index, "saSetUnloadPlace")
        end
    end
    return false, "sa_noticeNotAvailable"
end

-- (step 7) Show the outline at a free place: side metres to the left (negative: right), forward metres, turned
-- turnDegrees, all from where the loading area is on the trailer.
function SaSpec.fnSetUnloadPose(self, side, forward, turnDegrees)
    return SaUnload.setPose(self, side, forward, turnDegrees, "saSetUnloadPose")
end

-- (step 7) Unload what is chosen at the place shown.
function SaSpec.fnCommitUnload(self)
    return SaUnload.commit(self, "saCommitUnload")
end

-- (step 7) Take the outline away; nothing moves.
function SaSpec.fnCancel(self)
    return SaUnload.cancel(self, "saCancel")
end

function SaSpec.fnIsUnloading(self)
    return SaUnload.isShown(self)
end

function SaSpec.isAvailable(vehicle)
    local spec = SaSpec.get(vehicle)
    return spec ~= nil and spec.available == true
end

function SaSpec.getPickup(vehicle)
    local spec = SaSpec.get(vehicle)
    return spec ~= nil and spec.pickup == true
end

-- Switch the pickup. Only acts on the server; a player's machine asks with SaActionEvent instead.
-- Returns true when it was done, or false and the text key of the reason.
function SaSpec.setPickup(vehicle, on, how)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return false, "sa_noticeNotAvailable"
    end
    if not spec.available then
        return false, "sa_noticeNotAvailable"
    end
    -- (step 7: no pickup while an unload outline is shown - it would load onto the deck being unloaded)
    if on and SaUnload.isShown(vehicle) then
        return false, "sa_noticeUnloading"
    end
    -- (step 8: no pickup under fastened belts - it grabbed things the belts were closing over in our first version)
    if on and SaBelts ~= nil and SaBelts.anyFastened(vehicle) then
        return false, "sa_noticeBeltsOn"
    end
    spec.pickup = on == true
    if spec.pickup then
        -- (step 5: switched on again, it looks again before it calls itself full)
        spec.full = false
        vehicle:raiseActive()
    else
        -- (step 5: the boxes come off with the pickup)
        SaRing.remove(vehicle)
        spec.foreign = false
    end
    vehicle:raiseDirtyFlags(spec.dirtyFlag)
    SaConfig.log("%s: pickup %s (%s)", tostring(vehicle:getName()), spec.pickup and "on" or "off", how or "direct call")
    SaSpec.updateKeys(vehicle)
    return true
end

-- ---------------------------------------------------------------------------------------------------------
-- Which trailers qualify: worked out on the server, told to everyone else by the streams below

SaSpec.loggedSpecKey = SaSpec.loggedSpecKey or false

-- Whether rays can hit the trailer yet: it has finished loading, is in physics, and has had one update since (a
-- trailer from the savegame gets onPostLoad before it is placed or in physics: Vehicle:loadFinished raises
-- onPostLoad, and only onFinishedLoading calls addToPhysics). [read 2026-12-07, Vehicle.lua in gameSource_2026-12-04]
function SaSpec.canDetect(vehicle)
    return vehicle.finishedLoading == true and vehicle.isAddedToPhysics == true and vehicle.finishedFirstUpdate == true
end

-- whileLoading: called from onPostLoad. Nothing is sent and no keys are made then: players get the state when they
-- join (onWriteStream) and the keys are made when the trailer is first used.
-- One log line per check, when the answer is known. A trailer whose area can only be detected waits (areaPending)
-- and is checked again from onUpdate, so its line comes then.
-- forceDetect: detect even if canDetect says no (a trailer that waited too long, see updatePendingArea).
function SaSpec.evaluate(vehicle, whileLoading, forceDetect)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isServer then
        return
    end
    local available, reason, kind, entry = SaArea.qualifies(vehicle)
    -- (with Universal Autoload in the game too: one mod per trailer, SaOwner)
    if SaOwner ~= nil then
        local wasSwitchable, wasChosen = spec.switchable, spec.simpleChosen
        if not SaOwner.decide(vehicle, available) and available then
            available = false
            reason = "Universal Autoload works this trailer (switch key)"
        end
        if not whileLoading and (wasSwitchable ~= spec.switchable or wasChosen ~= spec.simpleChosen) then
            vehicle:raiseDirtyFlags(spec.dirtyFlag)
            if vehicle.isClient then
                vehicle:requestActionEventUpdate()
            end
        end
    end
    local area = false
    if available then
        -- (step 6: things waiting to be held again from the savegame count as held)
        local hasHeld = next(spec.held) ~= nil or (type(spec.pendingHeld) == "table" and #spec.pendingHeld > 0)
            -- (step 8: a load given to the belts is taken back into places on this area)
            or (type(spec.pendingStrapped) == "table" and #spec.pendingStrapped > 0)
            or (SaBelts ~= nil and SaBelts.hasStrapped(vehicle))
        if hasHeld and spec.area then
            -- a trailer holding things keeps the area its load stands on: it is never detected again under a load, and
            -- an area adjusted since (SaAdjust) waits until the trailer is empty. (Before 0.9.0.0 the entry won, and a
            -- load saved on the old area then came back loose.)
            area = spec.area
            spec.areaStale = entry ~= nil and type(entry.area) == "table" and not SaArea.same(entry.area, area)
        else
            local found, why = SaArea.resolveArea(vehicle, entry, forceDetect == true or SaSpec.canDetect(vehicle))
            if found == nil and why == SaArea.PENDING then
                spec.areaPending = true
                spec.reason = "waiting to measure the deck"
                spec.trailerKind = kind
                if not whileLoading then
                    vehicle:raiseActive()
                end
                return
            elseif found == nil then
                available = false
                reason = string.format("no loading area: %s", tostring(why))
            else
                area = found
            end
        end
    end
    spec.areaPending = false
    spec.detectTries = 0
    local changed = spec.available ~= available or not SaArea.same(spec.area, area)
    spec.available = available
    spec.reason = reason
    spec.trailerKind = kind
    spec.area = area
    if not available then
        spec.pickup = false
        SaRing.remove(vehicle)
    end
    SaConfig.log("%s: %s (%s) - kind %s - area %s", tostring(vehicle:getName()),
        available and "autoload available" or "not available", reason, kind, SaArea.describe(area))
    if changed and not whileLoading then
        vehicle:raiseDirtyFlags(spec.dirtyFlag)
        if vehicle.isClient then
            vehicle:requestActionEventUpdate()
        end
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Game events

function SaSpec:onLoad(savegame)
    local spec = rawget(self, SaSpec.SPEC_KEY)
    if not SaSpec.loggedSpecKey then
        SaSpec.loggedSpecKey = true
        SaConfig.log("specialization table %s: %s", SaSpec.SPEC_KEY, spec ~= nil and "found" or "NOT found, using saSpec")
    end
    if spec == nil then
        spec = {}
        self.saSpec = spec
    end
    newState(spec)
    spec.dirtyFlag = self:getNextDirtyFlag()
end

function SaSpec:onPostLoad(savegame)
    -- (the shop's preview of a vehicle is a vehicle too; it gets no log line)
    if self.propertyState == VehiclePropertyState.SHOP_CONFIG then
        return
    end
    -- (step 6: the saved choices and held entries first, so evaluate keeps the area the load stands on)
    SaSave.read(self, savegame)
    SaSpec.evaluate(self, true)
end

-- The trailer is loaded, placed, in physics and registered (Vehicle:onFinishedLoading raises onLoadEnd last). A
-- trailer still waiting to have its deck measured is put in the update loop, so onUpdate below measures it.
-- (Not from onPostLoad: the update loop would then run the vehicle's update while it is still loading.)
function SaSpec:onLoadEnd(savegame)
    local spec = SaSpec.get(self)
    if spec ~= nil and self.isServer and (spec.areaPending or spec.pendingHeld or spec.savedPickup or spec.pendingStrapped) then
        -- (0.9.0.1: the held bales exist before the first update, or a contract drops the ones it owns)
        if spec.pendingHeld then
            SaSpec.guard(self, "making the held bales again", SaSave.makeEarly, self)
        end
        self:raiseActive()
    end
end

function SaSpec:onDelete()
    -- A vehicle can be deleted while it is still loading (the shop closes or changes its preview): the game has made
    -- our table, but onLoad has not filled it, so there is nothing to clean up. (An error here is costly: the game
    -- never finishes the delete and tries it again every frame, which freezes it. Slot 9, 2026-12-19.)
    local spec = SaSpec.get(self)
    if spec == nil or type(spec.held) ~= "table" then
        return
    end
    -- (step 5: the boxes hang on the trailer, so they go before it does. Each part is guarded on its own: one that
    -- fails must not keep the next from letting the load go, nor the game from finishing the delete)
    SaSpec.guard(self, "taking the loading boxes off", SaRing.remove, self)
    SaSpec.guard(self, "ending an unload", SaUnload.onTrailerDelete, self)
    if SaBelts ~= nil then
        SaSpec.guard(self, "forgetting the strapped load", SaBelts.onTrailerDelete, self)
    end
    SaSpec.guard(self, "giving back the bales still waiting", SaSave.onTrailerDelete, self)
    SaSpec.guard(self, "letting go of the load", SaHold.onTrailerDelete, self)
end

-- Server: measure the deck of a trailer waiting for it (spec.areaPending). The first try is on the update after the
-- trailer's first update, so physics has run once with it; a try that finds no deck is repeated every
-- DETECT_RETRY_MS, DETECT_TRIES times in all, and the last try's answer stands (one log line, from evaluate).
-- A trailer that is still not ready to be measured after DETECT_WAIT_MS is measured anyway (and most likely comes
-- out "no loading area"), so nothing stays awake every frame for ever (BUILD_PLAN 3.1: a trailer that fails does no
-- work per frame).
function SaSpec.updatePendingArea(vehicle, dt)
    local spec = SaSpec.get(vehicle)
    if not SaSpec.canDetect(vehicle) then
        spec.timers.pending = (spec.timers.pending or 0) + dt
        if spec.timers.pending < SaConfig.DETECT_WAIT_MS then
            vehicle:raiseActive()
            return
        end
        spec.timers.pending = 0
        SaConfig.log("%s: still not ready to measure after %d s (loaded %s, in physics %s, updated %s): measured anyway",
            tostring(vehicle:getName()), SaConfig.DETECT_WAIT_MS / 1000, tostring(vehicle.finishedLoading),
            tostring(vehicle.isAddedToPhysics), tostring(vehicle.finishedFirstUpdate))
        SaSpec.evaluate(vehicle, false, true)
        return
    end
    if spec.detectTries > 0 then
        spec.timers.detect = (spec.timers.detect or 0) + dt
        if spec.timers.detect < SaConfig.DETECT_RETRY_MS then
            vehicle:raiseActive()
            return
        end
    end
    spec.timers.detect = 0
    spec.detectTries = spec.detectTries + 1
    if spec.detectTries < SaConfig.DETECT_TRIES and SaArea.detect(vehicle) == nil then
        vehicle:raiseActive()
        return
    end
    local tries = spec.detectTries
    SaSpec.evaluate(vehicle)
    if tries > 1 then
        SaConfig.log("%s: deck measured on try %d", tostring(vehicle:getName()), tries)
    end
end

-- Every frame. An error would come back every frame, fill the log and can freeze the game: the first one stops this
-- trailer's autoload until the game is started again. What it holds stays held, and is still saved.
function SaSpec:onUpdate(dt, isActiveForInput, isActiveForInputIgnoreSelection, isSelected)
    local spec = SaSpec.get(self)
    if spec == nil or spec.saStopped == true then
        return
    end
    if not SaSpec.guard(self, "the update (autoload on this trailer stops until the game is restarted)", SaSpec.update,
        self, dt, isActiveForInputIgnoreSelection) then
        spec.saStopped = true
        spec.pickup = false
        if self.isServer then
            SaSpec.guard(self, "taking the loading boxes off", SaRing.remove, self)
            self:raiseDirtyFlags(spec.dirtyFlag)
        end
    end
end

function SaSpec.update(self, dt, isActiveForInputIgnoreSelection)
    -- (step 7: U and I are only there while something is held, so a trailer with nothing on it leaves them to the
    -- game; the keys are made again when that changes)
    if self.isClient and isActiveForInputIgnoreSelection then
        SaSpec.checkLoadKeys(self)
    end
    local spec = SaSpec.get(self)
    if not self.isServer then
        SaHold.updateClient(self)
        if spec ~= nil and spec.beltRedraw and SaBelts ~= nil then
            SaBelts.updateRedraw(self, dt)
        end
        return
    end
    if spec ~= nil and spec.areaPending then
        SaSpec.updatePendingArea(self, dt)
    end
    -- (step 6: the load from the savegame is held again before anything else looks at the deck)
    if spec ~= nil and (spec.pendingHeld or spec.savedPickup) then
        SaSave.restore(self, dt)
    end
    -- (step 8: the strapped load from the savegame remembered again; a fastening waiting for its load to settle)
    if spec ~= nil and spec.pendingStrapped and SaBelts ~= nil then
        SaBelts.restoreStrapped(self, dt)
    end
    if spec ~= nil and spec.beltWait and SaBelts ~= nil then
        SaBelts.update(self, dt)
    end
    if spec ~= nil and spec.beltRedraw and SaBelts ~= nil then
        SaBelts.updateRedraw(self, dt)
    end
    -- (step 9: its kind got a new loading area while this trailer had a load)
    if spec ~= nil and spec.areaStale == true then
        SaAdjust.updateStale(self)
    end
    -- (step 4: once a second, a trailer holding things frees the place of anything taken off it and keeps clear of
    -- newly hitched vehicles)
    if spec ~= nil and type(spec.held) == "table" and next(spec.held) ~= nil then
        SaHold.refresh(self, dt)
    end
    -- (step 5: the pickup, and taking the boxes off once it is off. Step 7: paused while an unload outline is shown)
    if spec ~= nil and (spec.pickup or spec.ring) and spec.unload == false then
        SaPickup.update(self, dt)
    end
end

function SaSpec:onDraw(isActiveForInput, isActiveForInputIgnoreSelection, isSelected)
end

-- ---------------------------------------------------------------------------------------------------------
-- Network streams (BUILD_PLAN 5.3). Each pair writes and reads the same values in the same order.

-- The loading area in a stream (step 3): a flag, then the six numbers and the source. A player's machine keeps
-- false for "no area", never nil (BUILD_PLAN 5.2).
local SOURCE_BITS = 3

function SaSpec.writeArea(streamId, area)
    if streamWriteBool(streamId, area ~= false and area ~= nil) then
        streamWriteFloat32(streamId, area.x)
        streamWriteFloat32(streamId, area.y)
        streamWriteFloat32(streamId, area.z)
        streamWriteFloat32(streamId, area.width)
        streamWriteFloat32(streamId, area.length)
        streamWriteFloat32(streamId, area.height)
        streamWriteUIntN(streamId, area.source or SaArea.SOURCE_DETECTED, SOURCE_BITS)
    end
end

function SaSpec.readArea(streamId)
    if not streamReadBool(streamId) then
        return false
    end
    local area = {}
    area.x = streamReadFloat32(streamId)
    area.y = streamReadFloat32(streamId)
    area.z = streamReadFloat32(streamId)
    area.width = streamReadFloat32(streamId)
    area.length = streamReadFloat32(streamId)
    area.height = streamReadFloat32(streamId)
    area.source = streamReadUIntN(streamId, SOURCE_BITS)
    return area
end

-- The pickup filter and how round bales go (step 5), so a player's F1 lines say the right thing. The filter is a fill
-- type index (16 bits: room for more fill types than the base game's 8 send bits, with mods).
function SaSpec.writeChoices(streamId, spec)
    if streamWriteBool(streamId, spec.filter ~= false and spec.filter ~= nil) then
        streamWriteUIntN(streamId, spec.filter, 16)
    end
    streamWriteBool(streamId, spec.roundOnEnd == true)
end

function SaSpec.readChoices(streamId, spec)
    if streamReadBool(streamId) then
        spec.filter = streamReadUIntN(streamId, 16)
    else
        spec.filter = false
    end
    spec.roundOnEnd = streamReadBool(streamId)
end

-- A player joins: the server sends everything once.
function SaSpec:onWriteStream(streamId, connection)
    local spec = SaSpec.get(self)
    streamWriteBool(streamId, spec.available == true)
    streamWriteBool(streamId, spec.pickup == true)
    SaOwner.writeStream(streamId, spec)
    SaSpec.writeChoices(streamId, spec)
    SaSpec.writeArea(streamId, spec.area)
    SaUnload.writeStream(streamId, spec)
    SaHold.writeHeldStream(self, streamId)
end

function SaSpec:onReadStream(streamId, connection)
    local spec = SaSpec.get(self)
    spec.available = streamReadBool(streamId)
    spec.pickup = streamReadBool(streamId)
    SaOwner.readStream(streamId, self)
    SaSpec.readChoices(streamId, spec)
    spec.area = SaSpec.readArea(streamId)
    SaUnload.readStream(streamId, spec)
    SaUnload.noteShown(self)
    SaHold.readHeldStream(self, streamId)
end

-- Something changed (the server raised spec.dirtyFlag): the server sends it to every player.
function SaSpec:onWriteUpdateStream(streamId, connection, dirtyMask)
    if not connection:getIsServer() then
        local spec = SaSpec.get(self)
        if streamWriteBool(streamId, bit32.band(dirtyMask, spec.dirtyFlag) ~= 0) then
            streamWriteBool(streamId, spec.available == true)
            streamWriteBool(streamId, spec.pickup == true)
            SaOwner.writeStream(streamId, spec)
            SaSpec.writeChoices(streamId, spec)
            SaSpec.writeArea(streamId, spec.area)
            SaUnload.writeStream(streamId, spec)
        end
    end
end

function SaSpec:onReadUpdateStream(streamId, timestamp, connection)
    if connection:getIsServer() then
        local spec = SaSpec.get(self)
        if streamReadBool(streamId) then
            local wasAvailable = spec.available
            local wasShown = spec.unload ~= false
            spec.available = streamReadBool(streamId)
            spec.pickup = streamReadBool(streamId)
            local ownerChanged = SaOwner.readStream(streamId, self)
            SaSpec.readChoices(streamId, spec)
            spec.area = SaSpec.readArea(streamId)
            SaUnload.readStream(streamId, spec)
            SaUnload.noteShown(self)
            -- (step 7: the X key and the fold key's text change when the outline comes or goes)
            if wasAvailable ~= spec.available or ownerChanged or wasShown ~= (spec.unload ~= false) then
                self:requestActionEventUpdate()
            else
                SaSpec.updateKeys(self)
            end
        end
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- Keys (only on a machine with a player)

-- The text a key shows, from language\l10n_en.xml. A missing text shows its key name and is logged once.
SaSpec.missingTexts = SaSpec.missingTexts or {}

function SaSpec.text(key)
    if g_i18n ~= nil and g_i18n:hasText(key) then
        return g_i18n:getText(key)
    end
    if not SaSpec.missingTexts[key] then
        SaSpec.missingTexts[key] = true
        SaConfig.log("text %s is missing from l10n", key)
    end
    return key
end

-- Hand one key's text and on / off to the game, only when they change (setting them every frame makes the F1 help
-- redraw every frame and flicker). (From our first version.)
local function applyKey(spec, action, text, active)
    local event = spec.actionEvents[action]
    if event == nil then
        return
    end
    local last = spec.applied[event.actionEventId]
    if last == nil then
        last = {}
        spec.applied[event.actionEventId] = last
    end
    if last.text ~= text then
        last.text = text
        g_inputBinding:setActionEventText(event.actionEventId, text)
    end
    if last.active ~= active then
        last.active = active
        g_inputBinding:setActionEventActive(event.actionEventId, active)
    end
end

-- The keys' texts follow the state: called when the keys are made and whenever the state changes.
function SaSpec.updateKeys(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not vehicle.isClient then
        return
    end
    -- (step 9: the editor's keys keep their texts)
    if spec.adjust == true then
        return
    end
    local shown = type(spec.unload) == "table"
    -- (the text says what pressing the key does. Step 7: while an unload outline is shown, B and Insert are off)
    applyKey(spec, InputAction.IMPLEMENT_EXTRA, SaSpec.text(spec.pickup and "sa_pickupOff" or "sa_pickupOn"), not shown)
    if InputAction.SA_ADJUST_AREA ~= nil then
        applyKey(spec, InputAction.SA_ADJUST_AREA, SaSpec.text("sa_adjustOpen"), not shown)
    end
    -- (step 5: the filter line names the filter in use, the bale line says how the next round bales go. Step 7: while
    -- an outline is shown, Ctrl+O picks what is unloaded, and its line says so)
    if InputAction.SA_FILTER_FILL_TYPE ~= nil then
        local text
        if shown then
            text = string.format(SaSpec.text("sa_unloadWhat"), (SaUnload.describeChoice(vehicle)))
        else
            text = string.format(SaSpec.text("sa_filter"), SaLoadObject.fillTypeTitle(spec.filter or nil))
        end
        applyKey(spec, InputAction.SA_FILTER_FILL_TYPE, text, not (shown and spec.unload.place == SaUnload.PLACE_DECK))
    end
    if InputAction.SA_BALE_ORIENTATION ~= nil then
        applyKey(spec, InputAction.SA_BALE_ORIENTATION, SaSpec.text(spec.roundOnEnd and "sa_balesOnEnd" or "sa_balesOnSide"),
            not shown)
    end
    -- (step 7: U, I and X)
    if shown then
        local nextPlace = spec.unload.place >= SaUnload.PLACE_DECK and 1 or spec.unload.place + 1
        applyKey(spec, InputAction.TOGGLE_TIPSIDE, string.format(SaSpec.text("sa_unloadPlace"),
            SaUnload.placeTitle(nextPlace)), true)
        applyKey(spec, InputAction.TOGGLE_TIPSTATE, string.format(SaSpec.text("sa_unloadGo"),
            SaUnload.placeTitle(spec.unload.place)), true)
        applyKey(spec, InputAction.IMPLEMENT_EXTRA2, SaSpec.text("sa_unloadCancel"), true)
    else
        applyKey(spec, InputAction.TOGGLE_TIPSIDE, SaSpec.text("sa_unloadShow"), true)
        -- (0.9.3.0: I unloads at once, and its line says where)
        applyKey(spec, InputAction.TOGGLE_TIPSTATE, string.format(SaSpec.text("sa_unloadGo"),
            SaUnload.placeTitle(SaUnload.quickPlace(spec))), true)
    end
end

-- (step 8) A load the belts hold, or one settling before they close: U is there for it (the belts come off first).
function SaSpec.beltLoad(vehicle)
    return SaBelts ~= nil and (SaBelts.holdsLoad(vehicle) or SaBelts.hasStrapped(vehicle))
end

-- (step 7) Make the keys again when "something is held" changes on this machine (U and I come and go with it).
function SaSpec.checkLoadKeys(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil or not spec.available then
        return
    end
    local hasLoad = spec.unload ~= false or next(spec.held) ~= nil or SaSpec.beltLoad(vehicle)
    if hasLoad ~= spec.keysForLoad then
        spec.keysForLoad = hasLoad
        if vehicle.requestActionEventUpdate ~= nil then
            vehicle:requestActionEventUpdate()
        end
    end
end

-- U on a trailer that has the key itself (the game's Trailer: which side tips, or on a Krone Profi Liner which curtain
-- opens). The game names a key event after the action and the vehicle (InputEvent:makeId), so ours and the Trailer's
-- have the same name, and the Trailer would keep using its old one: it switches the key off while a curtain is open
-- (Trailer:onUpdate). So its event goes first, and is forgotten; it makes a new one the next time the keys are made.
-- Without this U was dead in the editor with a curtain open (found in game 2027-01-01). [read 1.26]
function SaSpec.takeTipSideKey(vehicle)
    local trailer = vehicle.spec_trailer
    if trailer ~= nil and trailer.actionEvents ~= nil then
        vehicle:removeActionEvent(trailer.actionEvents, InputAction.TOGGLE_TIPSIDE)
    end
end

-- Before any part of the vehicle makes its keys: ours go. Later would be too late, since our old U and the Trailer's new
-- one have the same name, and clearing ours would take the Trailer's away.
function SaSpec:onPreRegisterActionEvents()
    local spec = SaSpec.get(self)
    if self.isClient and spec ~= nil then
        self:clearActionEventsTable(spec.actionEvents)
    end
end

function SaSpec:onRegisterActionEvents(isActiveForInput, isActiveForInputIgnoreSelection)
    if not self.isClient then
        return
    end
    local spec = SaSpec.get(self)
    self:clearActionEventsTable(spec.actionEvents)
    spec.applied = {}
    -- (step 9: while the loading area is being adjusted, only the editor's keys)
    if spec.adjust == true and isActiveForInputIgnoreSelection and spec.available then
        SaAdjust.registerKeys(self)
        return
    end
    if isActiveForInputIgnoreSelection and spec.available then
        local _, pickupId = self:addActionEvent(spec.actionEvents, InputAction.IMPLEMENT_EXTRA, self,
            SaSpec.actionEventPickup, false, true, false, true, nil)
        g_inputBinding:setActionEventTextPriority(pickupId, GS_PRIO_NORMAL)
        -- (step 5: the filter key, Ctrl+O, and the round bale key, Insert; the actions are in modDesc.xml)
        for _, key in ipairs({ { InputAction.SA_FILTER_FILL_TYPE, SaSpec.actionEventFilter },
            { InputAction.SA_BALE_ORIENTATION, SaSpec.actionEventOrientation } }) do
            if key[1] ~= nil then
                local _, id = self:addActionEvent(spec.actionEvents, key[1], self, key[2], false, true, false, true, nil)
                if id ~= nil then
                    g_inputBinding:setActionEventTextPriority(id, GS_PRIO_LOW)
                end
            end
        end
        -- (step 9: Ctrl+B, but not while the game's "turn on all implements" needs that key, SaAdjust.keyClash)
        local clash = SaAdjust.keyClash(self)
        if clash ~= nil then
            if SaConfig.KEY_LOG then
                SaConfig.log("%s: no adjust key (Ctrl+B): the game's own Ctrl+B turns on %s", tostring(self:getName()),
                    tostring(clash:getName()))
            end
        elseif InputAction.SA_ADJUST_AREA ~= nil then
            local _, id = self:addActionEvent(spec.actionEvents, InputAction.SA_ADJUST_AREA, self,
                SaAdjust.actionEventBegin, false, true, false, true, nil)
            if id ~= nil then
                g_inputBinding:setActionEventTextPriority(id, GS_PRIO_LOW)
            end
        end
        SaSpec.registerUnloadKeys(self)
        SaSpec.updateKeys(self)
        if SaConfig.KEY_LOG then
            local event = spec.actionEvents[InputAction.IMPLEMENT_EXTRA]
            SaConfig.log("%s: pickup key %s, text \"%s\"", tostring(self:getName()),
                event ~= nil and "added" or "NOT added (taken by another key)",
                SaSpec.text(spec.pickup and "sa_pickupOff" or "sa_pickupOn"))
        end
    elseif isActiveForInputIgnoreSelection and SaConfig.KEY_LOG then
        -- (so "no key" shows in the log as a line, not only as a missing one)
        SaConfig.log("%s: no pickup key (not available)", tostring(self:getName()))
    end
    -- (the switch key: only where Universal Autoload could work this trailer too)
    if isActiveForInputIgnoreSelection and spec.switchable == true and InputAction.SA_SWITCH_MOD ~= nil then
        local _, id = self:addActionEvent(spec.actionEvents, InputAction.SA_SWITCH_MOD, self, SaSpec.actionEventSwitch,
            false, true, false, true, nil)
        if id ~= nil then
            g_inputBinding:setActionEventText(id, SaSpec.text(spec.simpleChosen and "sa_switchToUal" or "sa_switchToSimple"))
            g_inputBinding:setActionEventTextPriority(id, GS_PRIO_LOW)
        end
        if SaConfig.KEY_LOG then
            SaConfig.log("%s: switch key (Ctrl+U) %s, worked by %s", tostring(self:getName()),
                spec.actionEvents[InputAction.SA_SWITCH_MOD] ~= nil and "added" or "NOT added (taken by another key)",
                spec.simpleChosen and "Simple Autoload" or "UAL")
        end
    end
end

-- Ctrl+U pressed: the server hands the trailer to the other mod.
function SaSpec.actionEventSwitch(self, actionName, inputValue, callbackState, isAnalog)
    if SaSpec.get(self) ~= nil then
        SaActionEvent.send(self, SaActionEvent.SWITCH)
    end
end

-- (step 7) U (the game's tip side key) and I (its tip key) while something is held or an outline is shown (I without
-- an outline since 0.9.3.0, but not when something in the train tips with it: SaUnload.quickKeyClash); X (the
-- bale loader's key) only while an outline is shown, and only on a trailer that does not fold with X: on one that
-- does, the fold key itself cancels (SaUnload's Foldable wraps), since the game allows one event per key.
function SaSpec.registerUnloadKeys(vehicle)
    local spec = SaSpec.get(vehicle)
    local shown = spec.unload ~= false
    spec.keysForLoad = shown or next(spec.held) ~= nil or SaSpec.beltLoad(vehicle)
    if not spec.keysForLoad then
        return
    end
    local keys = { { InputAction.TOGGLE_TIPSIDE, SaSpec.actionEventUnloadPlace, "unload place key (U)", GS_PRIO_NORMAL } }
    local clash = not shown and SaUnload.quickKeyClash(vehicle) or nil
    if clash ~= nil and SaConfig.KEY_LOG then
        SaConfig.log("%s: no quick unload key (I): %s tips with it (U, then I still works)", tostring(vehicle:getName()),
            tostring(clash:getName()))
    elseif clash == nil and not shown then
        keys[#keys + 1] = { InputAction.TOGGLE_TIPSTATE, SaSpec.actionEventUnloadGo, "quick unload key (I)", GS_PRIO_NORMAL }
    end
    if shown then
        keys[#keys + 1] = { InputAction.TOGGLE_TIPSTATE, SaSpec.actionEventUnloadGo, "unload key (I)", GS_PRIO_HIGH }
        if not SaUnload.foldsWithX(vehicle) then
            keys[#keys + 1] = { InputAction.IMPLEMENT_EXTRA2, SaSpec.actionEventCancel, "cancel key (X)", GS_PRIO_NORMAL }
        end
    end
    SaSpec.takeTipSideKey(vehicle)
    for _, key in ipairs(keys) do
        local _, id = vehicle:addActionEvent(spec.actionEvents, key[1], vehicle, key[2], false, true, false, true, nil)
        if id ~= nil then
            g_inputBinding:setActionEventTextPriority(id, key[4])
        end
        if SaConfig.KEY_LOG then
            SaConfig.log("%s: %s %s", tostring(vehicle:getName()), key[3],
                spec.actionEvents[key[1]] ~= nil and "added" or "NOT added (taken by another key)")
        end
    end
    if shown and SaUnload.foldsWithX(vehicle) and SaConfig.KEY_LOG then
        SaConfig.log("%s: cancel key (X) is the fold key while unloading", tostring(vehicle:getName()))
    end
end

-- U pressed: show the outline, or the next place.
function SaSpec.actionEventUnloadPlace(self, actionName, inputValue, callbackState, isAnalog)
    if SaSpec.get(self) ~= nil then
        SaActionEvent.send(self, SaActionEvent.UNLOAD, SaActionEvent.UNLOAD_SHOW)
    end
end

-- I pressed: unload at the outline, or at once when no outline is shown on this machine.
function SaSpec.actionEventUnloadGo(self, actionName, inputValue, callbackState, isAnalog)
    if SaSpec.get(self) ~= nil then
        SaActionEvent.send(self, SaActionEvent.UNLOAD,
            SaUnload.isShown(self) and SaActionEvent.UNLOAD_GO or SaActionEvent.UNLOAD_QUICK)
    end
end

-- X pressed (a trailer that does not fold with X): cancel.
function SaSpec.actionEventCancel(self, actionName, inputValue, callbackState, isAnalog)
    if SaSpec.get(self) ~= nil then
        SaActionEvent.send(self, SaActionEvent.CANCEL)
    end
end

-- B pressed: ask the server (straight away when this machine is the server).
function SaSpec.actionEventPickup(self, actionName, inputValue, callbackState, isAnalog)
    SaSpec.pressPickup(self)
end

-- Ctrl+O pressed: the server moves the filter on (step 5).
function SaSpec.actionEventFilter(self, actionName, inputValue, callbackState, isAnalog)
    if SaSpec.get(self) ~= nil then
        SaActionEvent.send(self, SaActionEvent.FILTER)
    end
end

-- Insert pressed: round bales the other way (step 5).
function SaSpec.actionEventOrientation(self, actionName, inputValue, callbackState, isAnalog)
    local spec = SaSpec.get(self)
    if spec ~= nil then
        SaActionEvent.send(self, SaActionEvent.ORIENTATION, spec.roundOnEnd and 0 or 1)
    end
end

function SaSpec.pressPickup(vehicle)
    local spec = SaSpec.get(vehicle)
    if spec == nil then
        SaConfig.log("pickup key pressed, but the trailer has no Simple Autoload state")
        return
    end
    SaActionEvent.send(vehicle, SaActionEvent.PICKUP, spec.pickup and 0 or 1)
end

-- The vehicle the local player is driving: the mission's controlledVehicle, or else the local player's current
-- vehicle (which of the two the game fills in depends on the situation, so both are asked). nil on a machine with
-- no player. (From our first version; used from step 5.)
function SaSpec.drivenVehicle()
    local vehicle = g_currentMission ~= nil and g_currentMission.controlledVehicle or nil
    if vehicle == nil and g_localPlayer ~= nil and g_localPlayer.getCurrentVehicle ~= nil then
        vehicle = g_localPlayer:getCurrentVehicle()
    end
    return vehicle
end
